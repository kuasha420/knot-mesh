"""Node manifest lookup, SSH enrollment helpers, and Deskflow host adapters."""

import contextlib
import json
import os
import re
import sqlite3
import subprocess
import sys
from typing import Any

from core.hub.onboarding import REPO_ROOT, get_active_swarm_info

KNOT_ROOT = REPO_ROOT
DEFAULT_DB_PATH = os.path.expanduser("~/.config/knot/hub.db")
REGISTRY_NODES_DIR = os.path.join(KNOT_ROOT, "registry", "nodes")


def resolve_hub_attr(name: str, default: Any) -> Any:
    """Resolve an attribute through core.hub.hub if loaded so monkeypatches take effect."""
    hub_mod = sys.modules.get("core.hub.hub")
    if hub_mod is not None and hasattr(hub_mod, name):
        return getattr(hub_mod, name)
    return default


def get_node_manifest(node_id: str) -> dict[str, Any]:
    """Load node manifest JSON and enrich missing IP from DB or lease cache."""
    if not re.match(r"^[a-zA-Z0-9_-]+$", str(node_id)):
        return {}
    active_swarm, _ = get_active_swarm_info()
    paths = [
        os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}/nodes/{node_id}.json"),
        os.path.join(REGISTRY_NODES_DIR, f"{node_id}.json"),
    ]
    manifest: dict[str, Any] = {}
    for path in paths:
        if os.path.isfile(path):
            try:
                with open(path, "r", encoding="utf-8") as handle:
                    manifest = json.load(handle)
                    break
            except (OSError, json.JSONDecodeError) as exc:
                sys.stderr.write(f"[knot-hub] Error reading node manifest {path}: {exc}\n")

    if not manifest.get("ip_hint") and not manifest.get("ip"):
        _fill_ip_from_db(node_id, manifest)
    if not manifest.get("ip_hint") and not manifest.get("ip"):
        _fill_ip_from_lease_cache(active_swarm, node_id, manifest)
    return manifest


def _fill_ip_from_db(node_id: str, manifest: dict[str, Any]) -> None:
    try:
        if os.path.isfile(DEFAULT_DB_PATH):
            with contextlib.closing(sqlite3.connect(DEFAULT_DB_PATH)) as conn:
                conn.row_factory = sqlite3.Row
                row = conn.execute(
                    "SELECT ip FROM nodes WHERE id = ? OR hostname = ?",
                    (node_id, node_id),
                ).fetchone()
                if row and row["ip"]:
                    manifest["ip_hint"] = row["ip"]
    except sqlite3.Error as exc:
        sys.stderr.write(f"[knot-hub] Error querying db for node {node_id} IP: {exc}\n")


def _fill_ip_from_lease_cache(active_swarm: str, node_id: str, manifest: dict[str, Any]) -> None:
    cache_dir = os.path.expanduser("~/.cache/knot/leases")
    if not os.path.isdir(cache_dir):
        return
    for lfile in (f"{active_swarm}_{node_id}", node_id):
        lpath = os.path.join(cache_dir, lfile)
        if os.path.isfile(lpath):
            try:
                with open(lpath, "r", encoding="utf-8") as handle:
                    lip = handle.read().strip()
                    if lip:
                        manifest["ip_hint"] = lip
                        return
            except OSError as exc:
                sys.stderr.write(f"[knot-hub] Error reading lease {lpath}: {exc}\n")


def get_canonical_node_id(node_id: str) -> str:
    """Resolve an alias or hostname to its canonical active-swarm manifest node ID."""
    if not node_id:
        return "unknown"
    nid_lower = str(node_id).lower().strip()
    active_swarm, _ = get_active_swarm_info()
    nodes_dir = os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}/nodes")
    if not os.path.isdir(nodes_dir):
        return node_id
    for fname in os.listdir(nodes_dir):
        if not fname.endswith(".json"):
            continue
        fpath = os.path.join(nodes_dir, fname)
        try:
            with open(fpath, "r", encoding="utf-8") as handle:
                manifest = json.load(handle)
            can_id = manifest.get("id", fname[:-5])
            m_host = (manifest.get("hostname") or "").lower()
            aliases = [str(a).lower() for a in manifest.get("aliases", [])]
            if nid_lower in (str(can_id).lower(), m_host, *aliases):
                return str(can_id)
        except (OSError, json.JSONDecodeError, TypeError) as exc:
            sys.stderr.write(f"Notice: [hub] Failed to parse node manifest {fpath}: {exc}\n")
    return node_id


def get_registered_swarm_node_ids() -> set[str]:
    """Return canonical node IDs registered in the active swarm's manifest directories."""
    active_swarm, _ = get_active_swarm_info()
    registered: set[str] = set()
    for nodes_dir in (
        os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}/nodes"),
        f"/etc/knot/swarms.d/{active_swarm}/nodes",
    ):
        if not os.path.isdir(nodes_dir):
            continue
        for fname in os.listdir(nodes_dir):
            if not fname.endswith(".json"):
                continue
            fpath = os.path.join(nodes_dir, fname)
            try:
                with open(fpath, "r", encoding="utf-8") as handle:
                    manifest = json.load(handle)
                can_id = manifest.get("id") or fname[:-5]
                if can_id:
                    registered.add(str(can_id))
            except (OSError, json.JSONDecodeError) as exc:
                sys.stderr.write(f"Notice: [hub] Failed to parse node manifest {fpath}: {exc}\n")
    return registered


def get_swarm_node_order() -> list[str]:
    """Derive deterministic node display order from the active swarm topology and manifests."""
    active_swarm, _ = get_active_swarm_info()
    swarm_dir = os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}")
    ordered: list[str] = []
    seen: set[str] = set()

    def _add(nid: str) -> None:
        if nid and nid not in seen:
            seen.add(nid)
            ordered.append(nid)

    topo_path = os.path.join(swarm_dir, "topology.json")
    if os.path.isfile(topo_path):
        try:
            with open(topo_path, "r", encoding="utf-8") as handle:
                topo = json.load(handle)
            anchor = topo.get("anchor")
            if isinstance(anchor, str):
                _add(anchor)
            for screen_id in topo.get("screens", []):
                if isinstance(screen_id, str):
                    _add(screen_id)
        except (OSError, json.JSONDecodeError) as exc:
            sys.stderr.write(f"[knot-hub] Error reading topology order {topo_path}: {exc}\n")

    anchors: list[str] = []
    strands: list[str] = []
    for nodes_dir in (
        os.path.join(swarm_dir, "nodes"),
        f"/etc/knot/swarms.d/{active_swarm}/nodes",
    ):
        if not os.path.isdir(nodes_dir):
            continue
        for fname in sorted(os.listdir(nodes_dir)):
            if not fname.endswith(".json"):
                continue
            fpath = os.path.join(nodes_dir, fname)
            try:
                with open(fpath, "r", encoding="utf-8") as handle:
                    manifest = json.load(handle)
                can_id = str(manifest.get("id") or fname[:-5])
                if manifest.get("role") == "anchor":
                    anchors.append(can_id)
                else:
                    strands.append(can_id)
            except (OSError, json.JSONDecodeError) as exc:
                sys.stderr.write(f"[knot-hub] Error reading manifest order {fpath}: {exc}\n")

    for nid in anchors + strands:
        _add(nid)
    return ordered


def install_authorized_key(pubkey: str) -> None:
    """Append an enrolled strand SSH public key to ~/.ssh/authorized_keys."""
    if not pubkey or not pubkey.strip():
        return
    ssh_dir = os.path.expanduser("~/.ssh")
    os.makedirs(ssh_dir, mode=0o700, exist_ok=True)
    auth_file = os.path.join(ssh_dir, "authorized_keys")
    existing = ""
    if os.path.exists(auth_file):
        try:
            with open(auth_file, "r", encoding="utf-8") as handle:
                existing = handle.read()
        except OSError as exc:
            sys.stderr.write(f"[knot-hub] Error reading authorized_keys: {exc}\n")
    if pubkey.strip() not in existing:
        try:
            with open(auth_file, "a", encoding="utf-8") as handle:
                if existing and not existing.endswith("\n"):
                    handle.write("\n")
                handle.write(f"{pubkey.strip()}\n")
            os.chmod(auth_file, 0o600)
        except OSError as exc:
            sys.stderr.write(f"[knot-hub] Failed to append to authorized_keys: {exc}\n")


def sync_ssh_config(repo_root: str = REPO_ROOT) -> bool:
    """Synchronize Anchor ~/.ssh/config so enrolled nodes are immediately reachable."""
    ssh_script = os.path.join(repo_root, "core/modules/ssh.sh")
    if not os.path.isfile(ssh_script):
        sys.stderr.write(f"[knot-hub] SSH sync script not found: {ssh_script}\n")
        return False
    try:
        proc = subprocess.run(
            ["bash", ssh_script, "sync-config"],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            sys.stderr.write(
                f"[knot-hub] SSH config sync exited with code {proc.returncode}: {proc.stderr.strip()}\n"
            )
            return False
        return True
    except (OSError, subprocess.SubprocessError) as exc:
        sys.stderr.write(f"[knot-hub] Error executing SSH config sync: {exc}\n")
        return False


def recompile_and_restart_deskflow(
    topo_path: str,
    nodes_dir: str,
    mode: str = "unlocked",
    restart_stripd: bool = False,
    repo_root: str = REPO_ROOT,
) -> bool:
    """Compile Deskflow server config from topology & node manifests, then restart service."""
    compile_script = os.path.join(repo_root, "core/modules/compile_deskflow.py")
    if not os.path.isfile(compile_script):
        sys.stderr.write(f"[knot-hub] Deskflow compile script not found: {compile_script}\n")
        return False

    cfg_dir = os.path.expanduser("~/.config/Deskflow")
    os.makedirs(cfg_dir, exist_ok=True)
    conf_out = os.path.join(cfg_dir, "deskflow-server.conf")

    try:
        cmd = [
            sys.executable,
            compile_script,
            "--topology",
            topo_path,
            "--nodes-dir",
            nodes_dir,
            "--mode",
            mode,
            "--output",
            conf_out,
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if proc.returncode != 0:
            sys.stderr.write(
                f"[knot-hub] Deskflow compilation failed (code {proc.returncode}): {proc.stderr.strip()}\n"
            )
            return False

        restart_proc = subprocess.run(
            ["systemctl", "--user", "restart", "knot-deskflow.service"],
            capture_output=True,
            text=True,
            check=False,
        )
        if restart_proc.returncode != 0:
            sys.stderr.write(
                f"[knot-hub] Restarting knot-deskflow.service failed (code {restart_proc.returncode}): "
                f"{restart_proc.stderr.strip()}\n"
            )

        if restart_stripd:
            stripd_proc = subprocess.run(
                ["systemctl", "--user", "restart", "knot-stripd.service"],
                capture_output=True,
                text=True,
                check=False,
            )
            if stripd_proc.returncode != 0:
                sys.stderr.write(
                    f"[knot-hub] Restarting knot-stripd.service failed (code {stripd_proc.returncode}): "
                    f"{stripd_proc.stderr.strip()}\n"
                )
        return True
    except (OSError, subprocess.SubprocessError) as exc:
        sys.stderr.write(f"[knot-hub] Error updating Deskflow configuration: {exc}\n")
        return False
