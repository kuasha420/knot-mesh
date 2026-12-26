#!/usr/bin/env python3
"""
Hermetic behavioral tests for Knot declarative spatial topology mutations
(`core/modules/topology_mutate.py`) plus end-to-end `knot topology` CLI checks.
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from core.modules import topology_mutate as tm

KNOT_BIN = str(REPO_ROOT / "bin" / "knot")


def _seed_topology(tmp_path: Path) -> Path:
    topo_path = tmp_path / "topology.json"
    topo_path.write_text(
        json.dumps(
            {
                "anchor": "desktop",
                "screens": ["desktop", "laptop", "steamdeck", "rog-ally"],
                "layout": {},
                "locked": False,
            },
            indent=2,
        ),
        encoding="utf-8",
    )
    return topo_path


def test_link_and_reciprocal_generation(tmp_path):
    topo = _seed_topology(tmp_path)
    tm.link(str(topo), "desktop", "right", "laptop")
    data = json.loads(topo.read_text(encoding="utf-8"))

    assert data["layout"]["desktop"]["right"] == {"node": "laptop", "span": [0, 100], "target_span": [0, 100]}
    assert data["layout"]["laptop"]["left"] == {"node": "desktop", "span": [0, 100], "target_span": [0, 100]}

    # --no-reciprocal creates only forward edge
    tm.unlink(str(topo), "desktop", "right", "laptop")
    tm.link(str(topo), "desktop", "right", "laptop", reciprocal=False)
    data = json.loads(topo.read_text(encoding="utf-8"))
    assert "right" in data["layout"]["desktop"]
    assert "left" not in data["layout"].get("laptop", {})


def test_fractional_slices_bounds_overlap_and_invariance(tmp_path):
    topo = _seed_topology(tmp_path)
    tm.link(str(topo), "desktop", "down", "laptop", span_str="0-50", target_span_str="0-100")
    tm.link(str(topo), "desktop", "down", "steamdeck", span_str="50-100", target_span_str="0-100")

    data = json.loads(topo.read_text(encoding="utf-8"))
    down_links = data["layout"]["desktop"]["down"]
    assert isinstance(down_links, list) and len(down_links) == 2
    assert down_links[0] == {"node": "laptop", "span": [0, 50], "target_span": [0, 100]}
    assert down_links[1] == {"node": "steamdeck", "span": [50, 100], "target_span": [0, 100]}
    assert data["layout"]["laptop"]["up"]["target_span"] == [0, 50]
    assert data["layout"]["steamdeck"]["up"]["target_span"] == [50, 100]

    before = topo.read_text(encoding="utf-8")

    # Invalid span bounds, malformed formats, interior overlaps, reciprocal overlap, and self-link
    bad_calls = [
        ("desktop", "right", "rog-ally", "50-50", "0-100"),
        ("desktop", "right", "rog-ally", "100-0", "0-100"),
        ("desktop", "right", "rog-ally", "-10-50", "0-100"),
        ("desktop", "right", "rog-ally", "0-150", "0-100"),
        ("desktop", "right", "rog-ally", "abc-def", "0-100"),
        ("desktop", "right", "rog-ally", "50", "0-100"),
        ("desktop", "right", "rog-ally", "0-50-100", "0-100"),
        ("desktop", "right", "rog-ally", "0-100", "50-50"),
        ("desktop", "right", "rog-ally", "0-100", "0-120"),
        ("desktop", "right", "rog-ally", "0-100", "-10-50"),
        ("desktop", "right", "rog-ally", "0-100", "80-20"),
        ("desktop", "down", "rog-ally", "25-75", "0-100"),
        ("desktop", "down", "rog-ally", "0-50", "0-100"),
        ("desktop", "down", "rog-ally", "49-60", "0-100"),
        ("rog-ally", "down", "laptop", "0-100", "0-100"),
        ("desktop", "left", "desktop", "0-100", "0-100"),
    ]
    for src, direction, dst, span, target_span in bad_calls:
        with pytest.raises(ValueError):
            tm.link(str(topo), src, direction, dst, span_str=span, target_span_str=target_span)
        assert topo.read_text(encoding="utf-8") == before


def test_targeted_and_full_unlink(tmp_path):
    topo = _seed_topology(tmp_path)
    tm.link(str(topo), "desktop", "down", "laptop", span_str="0-50", target_span_str="0-100")
    tm.link(str(topo), "desktop", "down", "steamdeck", span_str="50-100", target_span_str="0-100")

    # Targeted unlink preserves sibling slice and reciprocal
    tm.unlink(str(topo), "desktop", "down", "laptop")
    data = json.loads(topo.read_text(encoding="utf-8"))
    assert data["layout"]["desktop"]["down"] == {"node": "steamdeck", "span": [50, 100], "target_span": [0, 100]}
    assert "up" not in data["layout"].get("laptop", {})
    assert data["layout"]["steamdeck"]["up"]["node"] == "desktop"

    # Full directional unlink prunes remaining slice and reciprocal
    tm.unlink(str(topo), "desktop", "down")
    data = json.loads(topo.read_text(encoding="utf-8"))
    assert "down" not in data["layout"]["desktop"]
    assert "up" not in data["layout"].get("steamdeck", {})

    with pytest.raises(ValueError):
        tm.unlink(str(topo), "desktop", "down")
    with pytest.raises(ValueError):
        tm.unlink(str(topo), "desktop", "left", "non_existent")


def test_remove_anchor_guard_cluster_purge_and_set_anchor(tmp_path):
    topo = _seed_topology(tmp_path)
    tm.link(str(topo), "desktop", "right", "laptop")
    tm.link(str(topo), "laptop", "down", "steamdeck", target_span_str="0-50")
    tm.link(str(topo), "desktop", "down", "steamdeck", target_span_str="50-100")

    # Seed legacy nodes/links entries to verify cluster-wide purge
    data = json.loads(topo.read_text(encoding="utf-8"))
    data["nodes"] = {"laptop": {"screens": ["laptop"]}, "steamdeck": {"screens": ["steamdeck"]}}
    data["links"] = [
        {"from": "desktop", "to": "laptop", "direction": "right"},
        {"from": "desktop", "to": "steamdeck", "direction": "down"},
    ]
    topo.write_text(json.dumps(data, indent=2), encoding="utf-8")

    # Active anchor removal is rejected
    with pytest.raises(SystemExit) as exc:
        tm.remove(str(topo), "desktop")
    assert exc.value.code == 1

    # Removing strand purges screens, layout, incoming edges, legacy nodes & links
    tm.remove(str(topo), "laptop")
    data = json.loads(topo.read_text(encoding="utf-8"))
    assert "laptop" not in data["screens"]
    assert "laptop" not in data["layout"]
    assert "right" not in data["layout"]["desktop"]
    assert data["layout"]["desktop"]["down"]["node"] == "steamdeck"
    assert data["layout"]["steamdeck"]["up"]["span"] == [50, 100]
    assert "laptop" not in data["nodes"]
    assert all(l.get("from") != "laptop" and l.get("to") != "laptop" for l in data["links"])
    assert any(l.get("to") == "steamdeck" for l in data["links"])

    # Switch anchor -> old anchor becomes removable, new anchor is protected
    tm.set_anchor(str(topo), "steamdeck")
    tm.remove(str(topo), "desktop")
    with pytest.raises(SystemExit) as exc2:
        tm.remove(str(topo), "steamdeck")
    assert exc2.value.code == 1


def test_cli_topology_link_recompiles_deskflow_and_renders_show(tmp_path):
    home = tmp_path / "home"
    swarm_dir = home / ".config" / "knot" / "swarms" / "testswarm"
    nodes_dir = swarm_dir / "nodes"
    nodes_dir.mkdir(parents=True)
    (home / ".config" / "Deskflow").mkdir(parents=True)
    (home / ".local" / "state" / "knot").mkdir(parents=True)

    for nid, host, role in [
        ("steamdeck", "deck-eos", "anchor"),
        ("rog-ally", "ally-arch", "strand"),
    ]:
        (nodes_dir / f"{nid}.json").write_text(
            json.dumps({"id": nid, "hostname": host, "role": role, "display": {"resolution": "1920x1080"}}),
            encoding="utf-8",
        )
    (swarm_dir / "topology.json").write_text(
        json.dumps({"anchor": "steamdeck", "screens": ["steamdeck", "rog-ally"], "layout": {}, "locked": False}),
        encoding="utf-8",
    )

    env = os.environ.copy()
    env.update(
        {
            "HOME": str(home),
            "KNOT_RUNTIME_DIR": str(tmp_path / "run"),
            "KNOT_ACTIVE_SWARM": "testswarm",
        }
    )

    res_link = subprocess.run(
        [KNOT_BIN, "topology", "link", "steamdeck", "left", "rog-ally"],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Linked steamdeck" in res_link.stdout

    df_conf = home / ".config" / "Deskflow" / "deskflow-server.conf"
    assert df_conf.is_file()
    df_text = df_conf.read_text(encoding="utf-8")
    assert "section: screens" in df_text
    assert "left(0,100) = ally-arch(0,100)" in df_text
    assert "right(0,100) = deck-eos(0,100)" in df_text

    res_show = subprocess.run(
        [KNOT_BIN, "topology", "show"],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    clean_show = re.sub(r"\x1b\[[0-9;]*[a-zA-Z]", "", res_show.stdout)
    assert "Knot Multi-Screen Mesh Topology" in clean_show
    assert "steamdeck --[left span=0-100% -> rog-ally span=0-100%]--> rog-ally" in clean_show
