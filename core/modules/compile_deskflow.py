#!/usr/bin/env python3
"""
Knot Dynamic Deskflow Server Configuration Compiler
Translates declarative topology.json and node manifests into deskflow-server.conf
Zero external dependencies (uses standard library Python 3).
"""

import sys
import os
import json
import argparse
import configparser
from typing import Dict, Any, List, Tuple

DIR_MAP = {
    "left": "left",
    "right": "right",
    "up": "up",
    "above": "up",
    "down": "down",
    "below": "down"
}

OPP_MAP = {
    "left": "right",
    "right": "left",
    "up": "down",
    "down": "up"
}

def parse_topology_and_nodes(
    topology_file: str,
    nodes_dir: str
) -> Tuple[Dict[str, Any], str, Dict[str, str], Dict[str, str], Dict[str, List[str]], set, List[str]]:
    if not os.path.isfile(topology_file):
        raise FileNotFoundError(f"Topology file not found: {topology_file}")

    with open(topology_file, "r") as f:
        topo = json.load(f)

    anchor = topo.get("anchor", "desktop")
    topo_nodes = topo.get("nodes", {})
    raw_screens = topo.get("screens", [])

    id_to_host: Dict[str, str] = {}
    host_to_id: Dict[str, str] = {}
    host_to_aliases: Dict[str, List[str]] = {}
    headless_nodes = set()

    if os.path.isdir(nodes_dir):
        for fname in sorted(os.listdir(nodes_dir)):
            if not fname.endswith(".json"):
                continue
            fpath = os.path.join(nodes_dir, fname)
            try:
                with open(fpath, "r") as mf:
                    data = json.load(mf)
                    nid = data.get("id")
                    hname = data.get("hostname")
                    if nid and hname:
                        id_to_host[nid] = hname
                        host_to_id[hname] = nid
                        aliases: List[str] = []
                        if "aliases" in data and isinstance(data["aliases"], list):
                            for a in data["aliases"]:
                                if a and a != hname and a not in aliases:
                                    aliases.append(a)
                        if nid != hname and nid not in aliases:
                            aliases.append(nid)
                        host_to_aliases[hname] = aliases
                    if (
                        data.get("role") == "headless"
                        or data.get("headless") is True
                        or ("display" in data and data.get("display") is None)
                    ):
                        if nid:
                            headless_nodes.add(nid)
            except (OSError, json.JSONDecodeError, ValueError) as e:
                sys.stderr.write(f"[compile_deskflow] Warning: failed reading manifest {fpath}: {e}\n")

    # Check topology nodes for headless property
    for nid, ndata in topo_nodes.items():
        if (
            ndata.get("headless") is True
            or ndata.get("role") == "headless"
            or ("display" in ndata and ndata.get("display") is None)
        ):
            headless_nodes.add(nid)

    # Determine candidate screen list
    candidate_screens = []
    if raw_screens:
        candidate_screens = raw_screens
    elif topo_nodes:
        candidate_screens = list(topo_nodes.keys())

    screen_hostnames: List[str] = []
    for s in candidate_screens:
        if s in headless_nodes or ":" in s:
            continue
        h = id_to_host.get(s, s)
        if h not in screen_hostnames:
            screen_hostnames.append(h)

    return topo, anchor, id_to_host, host_to_id, host_to_aliases, headless_nodes, screen_hostnames


def _resolve_screen_aliases(
    screen_hostnames: List[str],
    host_to_aliases: Dict[str, List[str]],
    host_to_id: Dict[str, str],
) -> Dict[str, List[str]]:
    """Build sorted, deduplicated alias lists for each active screen hostname."""
    resolved: Dict[str, List[str]] = {}
    for host in screen_hostnames:
        aliases = list(host_to_aliases.get(host, []))
        nid = host_to_id.get(host)
        if nid and nid != host and nid not in aliases:
            aliases.append(nid)
        resolved[host] = sorted(aliases)
    return resolved


def update_or_create_deskflow_conf(
    conf_path: str,
    anchor_host: str,
    screen_hostnames: List[str],
    host_to_aliases: Dict[str, List[str]],
    host_to_id: Dict[str, str],
    server_conf_path: str = None
) -> None:
    cp = configparser.ConfigParser(interpolation=None)
    cp.optionxform = str
    if os.path.isfile(conf_path):
        try:
            cp.read(conf_path)
        except (OSError, configparser.Error) as e:
            sys.stderr.write(f"[compile_deskflow] Warning: error reading existing {conf_path}: {e}\n")

    if "core" not in cp:
        cp["core"] = {}
    cp["core"]["computerName"] = anchor_host

    if "server" not in cp:
        cp["server"] = {}
    cp["server"]["externalConfig"] = "true"
    if server_conf_path:
        cp["server"]["externalConfigFile"] = server_conf_path

    # Clean old computer_ sections that are no longer active screens
    for sec in list(cp.sections()):
        if sec.startswith("computer_"):
            cname = sec[len("computer_"):]
            if cname not in screen_hostnames:
                cp.remove_section(sec)

    # Add/update computer sections for Deskflow 1.27
    resolved_aliases = _resolve_screen_aliases(screen_hostnames, host_to_aliases, host_to_id)
    for h in screen_hostnames:
        sec = f"computer_{h}"
        if sec not in cp:
            cp[sec] = {}
        cp[sec]["name"] = h
        aliases = resolved_aliases.get(h, [])
        if aliases:
            cp[sec]["aliases"] = ",".join(aliases)
        elif "aliases" in cp[sec]:
            del cp[sec]["aliases"]

    os.makedirs(os.path.dirname(os.path.abspath(conf_path)), exist_ok=True)
    with open(conf_path, "w") as f:
        cp.write(f, space_around_delimiters=False)


def _add_layout_edge(
    full_layout: Dict[str, Dict[str, List[Dict[str, Any]]]],
    headless_nodes: set,
    src: str,
    direction: str,
    tgt: str,
    span: List[int],
    target_span: List[int],
) -> None:
    """Register a single deduplicated directional edge in full_layout."""
    if src in headless_nodes or tgt in headless_nodes or not tgt:
        return
    if ":" in src or ":" in tgt:
        return
    edge_list = full_layout.setdefault(src, {}).setdefault(direction, [])
    for existing in edge_list:
        if existing["target"] == tgt and existing["span"] == span:
            return
    edge_list.append({
        "target": tgt,
        "span": span,
        "target_span": target_span,
    })


def _iter_layout_specs(spec: Any) -> List[Tuple[str, List[int], List[int]]]:
    """Normalize a layout edge spec (str, dict, or list) into (target, span, target_span) tuples."""
    specs = spec if isinstance(spec, list) else [spec]
    entries: List[Tuple[str, List[int], List[int]]] = []
    for item in specs:
        if isinstance(item, str):
            entries.append((item, [0, 100], [0, 100]))
        elif isinstance(item, dict) and item.get("node"):
            entries.append((
                item["node"],
                item.get("span", [0, 100]),
                item.get("target_span", [0, 100]),
            ))
    return entries


def _ensure_reciprocal_edges(
    full_layout: Dict[str, Dict[str, List[Dict[str, Any]]]],
    headless_nodes: set,
) -> None:
    """Coordinate spans on existing reciprocal edges and synthesize missing reciprocals."""
    for src, dirs in list(full_layout.items()):
        for d, link_list in list(dirs.items()):
            opp_d = OPP_MAP.get(d)
            if not opp_d:
                continue
            for info in link_list:
                tgt = info["target"]
                if tgt in headless_nodes:
                    continue
                recip_list = full_layout.get(tgt, {}).get(opp_d, [])
                matched = next((r for r in recip_list if r["target"] == src), None)
                if matched is not None:
                    info["target_span"] = matched["span"]
                    matched["target_span"] = info["span"]
                else:
                    _add_layout_edge(
                        full_layout,
                        headless_nodes,
                        tgt,
                        opp_d,
                        src,
                        info.get("target_span", [0, 100]),
                        info["span"],
                    )


def _compile_layout_edges(
    topo: Dict[str, Any],
    headless_nodes: set,
) -> Dict[str, Dict[str, List[Dict[str, Any]]]]:
    """Compile topology layout dict and links list into normalized bidirectional edge lists."""
    full_layout: Dict[str, Dict[str, List[Dict[str, Any]]]] = {}

    for node_id, directions in topo.get("layout", {}).items():
        if node_id in headless_nodes:
            continue
        for d, spec in directions.items():
            norm_d = DIR_MAP.get(d.lower())
            if not norm_d:
                continue
            for target_node, span, target_span in _iter_layout_specs(spec):
                _add_layout_edge(full_layout, headless_nodes, node_id, norm_d, target_node, span, target_span)

    for link in topo.get("links", []):
        source = link.get("from")
        target = link.get("to")
        d = link.get("direction")
        norm_d = DIR_MAP.get(d.lower()) if d else None
        if not source or not target or not norm_d:
            continue
        _add_layout_edge(
            full_layout,
            headless_nodes,
            source,
            norm_d,
            target,
            link.get("span", [0, 100]),
            link.get("target_span", [0, 100]),
        )

    _ensure_reciprocal_edges(full_layout, headless_nodes)
    return full_layout


def _render_links_section(
    screen_hostnames: List[str],
    full_layout: Dict[str, Dict[str, List[Dict[str, Any]]]],
    anchor: str,
    id_to_host: Dict[str, str],
    host_to_id: Dict[str, str],
    mode: str,
    mute_set: set,
) -> List[str]:
    """Render the Deskflow 'section: links' lines honoring locked confinement and muted nodes."""
    anchor_host = id_to_host.get(anchor)
    lines = ["section: links"]
    for hname in screen_hostnames:
        nid = host_to_id.get(hname, hname)
        lines.append(f"\t{hname}:")

        if nid in mute_set or hname in mute_set:
            continue

        is_anchor = nid == anchor or hname == anchor or hname == anchor_host
        if is_anchor and mode == "locked":
            continue

        node_links = full_layout.get(nid, {})
        for direction in ("left", "right", "up", "down"):
            for spec in node_links.get(direction, []):
                target_node = spec["target"]
                target_host = id_to_host.get(target_node, target_node)
                if target_host not in screen_hostnames:
                    continue
                if target_node in mute_set or target_host in mute_set:
                    continue
                span = spec.get("span", [0, 100])
                target_span = spec.get("target_span", [0, 100])
                lines.append(
                    f"\t\t{direction}({span[0]},{span[1]}) = {target_host}({target_span[0]},{target_span[1]})"
                )
    lines.append("end\n")
    return lines


def _render_deskflow_sections(
    screen_hostnames: List[str],
    resolved_aliases: Dict[str, List[str]],
    full_layout: Dict[str, Dict[str, List[Dict[str, Any]]]],
    anchor: str,
    id_to_host: Dict[str, str],
    host_to_id: Dict[str, str],
    mode: str,
    mute_nodes: List[str] = None,
) -> str:
    """Render all Deskflow server configuration sections (screens, aliases, links, options)."""
    lines: List[str] = []

    lines.append("section: screens")
    for h in screen_hostnames:
        lines.append(f"\t{h}:")
    lines.append("end\n")

    lines.append("section: aliases")
    for h in screen_hostnames:
        aliases = resolved_aliases.get(h, [])
        if aliases:
            lines.append(f"\t{h}:")
            for a in aliases:
                lines.append(f"\t\t{a}")
    lines.append("end\n")

    mute_set = set(mute_nodes) if mute_nodes else set()
    lines.extend(
        _render_links_section(
            screen_hostnames, full_layout, anchor, id_to_host, host_to_id, mode, mute_set
        )
    )

    lines.extend([
        "section: options",
        "\trelativeMouseMoves = false",
        "\tclipboardSharing = false",
        "\tswitchCorners = none",
        "\tswitchCornerSize = 0",
        "\tswitchDelay = 0",
        "\tkeystroke(ScrollLock) = lockCursorToScreen(toggle)",
        "\tkeystroke(super+Escape) = lockCursorToScreen(toggle)",
        "end",
    ])

    return "\n".join(lines) + "\n"


def compile_deskflow(
    topology_file: str,
    nodes_dir: str,
    mode: str = "unlocked",
    mute_nodes: List[str] = None
) -> str:
    topo, anchor, id_to_host, host_to_id, host_to_aliases, headless_nodes, screen_hostnames = parse_topology_and_nodes(
        topology_file, nodes_dir
    )
    resolved_aliases = _resolve_screen_aliases(screen_hostnames, host_to_aliases, host_to_id)
    full_layout = _compile_layout_edges(topo, headless_nodes)
    return _render_deskflow_sections(
        screen_hostnames=screen_hostnames,
        resolved_aliases=resolved_aliases,
        full_layout=full_layout,
        anchor=anchor,
        id_to_host=id_to_host,
        host_to_id=host_to_id,
        mode=mode,
        mute_nodes=mute_nodes,
    )


def main():
    parser = argparse.ArgumentParser(description="Compile Knot Deskflow server layout")
    parser.add_argument("--topology", required=True, help="Path to topology.json")
    parser.add_argument("--nodes-dir", required=True, help="Path to nodes manifests directory")
    parser.add_argument("--mode", choices=["unlocked", "locked"], default="unlocked", help="KVM cursor confinement mode")
    parser.add_argument("--locked", type=str, choices=["true", "false", "True", "False"], default=None, help="KVM cursor confinement locked boolean")
    parser.add_argument("--mute-node", action="append", default=[], help="Node IDs or hostnames to mute/omit links for")
    parser.add_argument("--output", help="Output file path (default: stdout)")
    parser.add_argument("--deskflow-conf", help="Path to Deskflow.conf to generate/update with computer sections")

    args = parser.parse_args()

    mode = args.mode
    if args.locked is not None:
        mode = "locked" if args.locked.lower() == "true" else "unlocked"

    try:
        conf = compile_deskflow(
            args.topology,
            args.nodes_dir,
            mode=mode,
            mute_nodes=args.mute_node
        )

        if args.output:
            os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
            with open(args.output, "w") as f:
                f.write(conf)
        else:
            sys.stdout.write(conf)

        if args.deskflow_conf:
            topo, anchor, id_to_host, host_to_id, host_to_aliases, headless_nodes, screen_hostnames = parse_topology_and_nodes(
                args.topology, args.nodes_dir
            )
            anchor_host = id_to_host.get(anchor, anchor)
            update_or_create_deskflow_conf(
                conf_path=args.deskflow_conf,
                anchor_host=anchor_host,
                screen_hostnames=screen_hostnames,
                host_to_aliases=host_to_aliases,
                host_to_id=host_to_id,
                server_conf_path=os.path.abspath(args.output) if args.output else None
            )
    except Exception as e:
        sys.stderr.write(f"[compile_deskflow] Error: {e}\n")
        sys.exit(1)


if __name__ == "__main__":
    main()
