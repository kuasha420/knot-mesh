#!/usr/bin/env python3
"""
Hermetic behavioral tests for:
1. Knot Hub node registry, ghost-node filtering, and POST /nodes/remove API
2. All-node zero-token quota visualizer (`core/hub/limit_visualizer.py`)
3. Knot MCP gateway self-test (`core/mcp/gateway.py --test`)
"""

import glob as real_glob_mod
import json
import os
import subprocess
import sys
import threading
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from unittest.mock import MagicMock, patch

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
if REPO_ROOT not in sys.path:
    sys.path.insert(0, REPO_ROOT)

from core.hub import hub as hub_mod
from core.hub.limit_visualizer import (
    LimitVisualizerRenderer,
    QuotaDataAggregator,
    extract_node_power,
    format_countdown_string,
    format_power_string,
    parse_countdown_seconds,
    render_progress_bar,
)


def test_limit_visualizer_aggregator_local_fallback(tmp_path, monkeypatch):
    nodes_dir = tmp_path / ".config" / "knot" / "swarms" / "home" / "nodes"
    nodes_dir.mkdir(parents=True)
    for nid in ("desktop", "laptop", "steamdeck"):
        (nodes_dir / f"{nid}.json").write_text(json.dumps({"id": nid, "hostname": nid}), encoding="utf-8")

    inactive_dir = tmp_path / ".config" / "knot" / "swarms" / "archive_swarm" / "nodes"
    inactive_dir.mkdir(parents=True)
    (inactive_dir / "ghost-node.json").write_text(json.dumps({"id": "ghost-node", "hostname": "ghost"}), encoding="utf-8")

    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("KNOT_ACTIVE_SWARM", "home")

    real_glob = real_glob_mod.glob

    def hermetic_glob(pattern, *args, **kwargs):
        if str(pattern).startswith("/etc/knot/"):
            return []
        return real_glob(pattern, *args, **kwargs)

    aggregator = QuotaDataAggregator(hub_url="http://127.0.0.1:1")
    with patch("core.hub.limit_visualizer.try_hub_request", return_value=None), \
         patch("core.hub.limit_visualizer.glob.glob", side_effect=hermetic_glob):
        nodes, _ = aggregator.fetch_all()
    assert aggregator.using_hub is False
    assert {n["id"] for n in nodes} == {"desktop", "laptop", "steamdeck"}

    empty_home = tmp_path / "empty_home"
    empty_home.mkdir()
    monkeypatch.setenv("HOME", str(empty_home))
    monkeypatch.delenv("KNOT_NODE_ID", raising=False)
    with patch("core.hub.limit_visualizer.try_hub_request", return_value=None), \
         patch("core.hub.limit_visualizer.glob.glob", return_value=[]):
        nodes_empty, _ = aggregator.fetch_all()
        assert {"anchor", "strand-1"}.issubset({n["id"] for n in nodes_empty})


def test_limit_visualizer_aggregator_hub_mock():
    aggregator = QuotaDataAggregator(hub_url="https://127.0.0.1:4242")
    mock_nodes = [
        {
            "id": "steamdeck",
            "hostname": "steamdeck",
            "status": "ONLINE",
            "ip": "192.0.2.14",
            "selected_model": "gemini-helium-high",
            "quota_5h_gemini": 0.50,
            "quota_weekly_gemini": 0.90,
            "quota_data": {"gemini_5h_reset_in": "in 2h 10m", "gemini_weekly_reset_in": "in 4d 12h"},
        }
    ]
    mock_power = {"steamdeck": {"battery_percent": 84, "power_source": "BATTERY"}}

    def side_effect(path, hub_url, timeout=1.5):
        if path == "/nodes":
            return mock_nodes
        if path == "/power/status":
            return mock_power
        return None

    with patch("core.hub.limit_visualizer.try_hub_request", side_effect=side_effect):
        nodes, power = aggregator.fetch_all()
        assert aggregator.using_hub is True
        assert len(nodes) == 1 and nodes[0]["id"] == "steamdeck"
        assert power["steamdeck"]["battery_percent"] == 84


def test_limit_visualizer_helpers_and_power_collision_resistance():
    assert "80%" in render_progress_bar(0.8, is_offline=False, width=10)
    assert "25%" in render_progress_bar(0.25, is_offline=False, width=10)
    assert " 5%" in render_progress_bar(0.05, is_offline=False, width=10)
    assert "OFFLINE" in render_progress_bar(None, is_offline=True, width=10)

    assert format_countdown_string(0) == "Ready"
    assert format_countdown_string(45) == "in 0m 45s"
    assert format_countdown_string(3725) == "in 1h 02m 05s"
    assert format_countdown_string(90000) == "in 1d 1h"

    future_iso = (datetime.now(timezone.utc) + timedelta(minutes=10)).isoformat()
    assert 580 <= parse_countdown_seconds(future_iso) <= 605

    assert format_power_string({"battery_percent": 84, "power_source": "BATTERY"}) == "Bat 84%"
    assert format_power_string({"battery_percent": 98, "power_source": "AC"}) == "Bat 98% (AC)"
    assert format_power_string({"on_ac": False, "battery_percent": 90}) == "Bat 90%"
    assert format_power_string({"on_ac": True}) == "AC Power"
    assert format_power_string(None, is_offline=True) == "Offline"

    hub_payload = {
        "swarm_active": True,
        "activity": {"active": True, "reasons": ["recent_activity"]},
        "nodes": [
            {"id": "activity", "power": {"on_ac": False, "battery_percent": 72}},
            {"id": "desktop", "power": {"on_ac": True}},
        ],
    }
    assert extract_node_power({"id": "activity"}, hub_payload) == {"on_ac": False, "battery_percent": 72}
    assert extract_node_power({"id": "activity"}, {"activity": {"active": True}, "nodes": [{"id": "activity", "power": {}}]}) is None


def test_limit_visualizer_rendering_compact_wide_and_starter():
    mock_agg = MagicMock(spec=QuotaDataAggregator)
    mock_agg.using_hub = True
    mock_agg.hub_url = "https://127.0.0.1:4242"
    mock_agg.fetch_all.return_value = (
        [
            {
                "id": "desktop",
                "hostname": "@desktop",
                "status": "ONLINE",
                "selected_model": "gemini-4-neon-high",
                "quota_5h_gemini": 0.95,
                "quota_weekly_gemini": 1.0,
                "account": {"email": "primary@knot.mesh", "profile": "primary"},
                "quota_data": {"gemini_5h_reset_in": "Ready", "gemini_weekly_reset_in": "in 6d 02h"},
            },
            {
                "id": "steamdeck",
                "hostname": "steamdeck-eos",
                "status": "ONLINE",
                "selected_model": "gemini-helium-high",
                "quota_5h_gemini": None,
                "quota_weekly_gemini": 1.0,
                "quota_data": {
                    "has_5h_limit": False,
                    "gemini_weekly_reset_in": "in 6d 23h",
                    "account": {"email": "starter@knot.mesh", "subscription": "Antigravity Starter Quota"},
                },
            },
        ],
        {"desktop": {"power_source": "AC"}},
    )

    renderer = LimitVisualizerRenderer(mock_agg)
    compact = renderer.render_snapshot(width=80, height=24, compact=True)
    assert "KNOT ANTIGRAVITY QUOTA MONITOR" in compact
    assert "gemini-4-neon-high" in compact
    assert "Valid (primary)" in compact
    assert "[ WEEKLY ONLY ]" in compact

    wide = renderer.render_snapshot(width=120, height=30, wide=True)
    assert "5-HOUR QUOTA" in wide
    assert "primary (primary@knot.mesh)" in wide
    assert "[WEEKLY ONLY]" in wide


def test_limit_visualizer_cli_render_once_and_zero_token():
    script = os.path.join(REPO_ROOT, "core", "hub", "limit_visualizer.py")
    for flag in ("--compact", "--wide"):
        res = subprocess.run(
            [sys.executable, script, "--hub-url", "http://127.0.0.1:1", "--render-once", flag],
            capture_output=True,
            text=True,
            check=True,
        )
        assert "KNOT" in res.stdout

    code = open(script, "r", encoding="utf-8").read()
    for forbidden in ("google.generativeai", "openai", "anthropic", "langchain", "llama_index"):
        assert forbidden not in code


def test_hub_filters_unregistered_ghost_nodes_and_deletes(tmp_path):
    db = hub_mod.Database(str(tmp_path / "hub.db"))
    db.register_node_heartbeat("desktop", "anchor-workstation", ["anchor"])
    db.register_node_heartbeat("steamdeck", "handheld-01", ["handheld"], power={"on_ac": False, "battery_percent": 90})
    db.register_node_heartbeat("rog-ally", "handheld-01", ["handheld"])

    with patch.object(hub_mod, "get_registered_swarm_node_ids", return_value={"desktop", "steamdeck"}):
        assert {n["id"] for n in db.list_nodes()} == {"desktop", "steamdeck"}

    assert db.delete_node("rog-ally") >= 1
    with patch.object(hub_mod, "get_registered_swarm_node_ids", return_value=set()):
        assert "rog-ally" not in {n["id"] for n in db.list_nodes()}


def test_hub_post_nodes_remove_endpoint(tmp_path):
    db = hub_mod.Database(str(tmp_path / "hub_remove.db"))
    db.register_node_heartbeat("rog-ally", "handheld-01", ["handheld"])
    db.set_node_activity("rog-ally", {"state": "active"})

    class TestHandler(hub_mod.HubRequestHandler):
        pass

    TestHandler.db = db
    server = hub_mod.ThreadingHTTPServer(("127.0.0.1", 0), TestHandler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
    thread.start()

    def post_remove(payload):
        req = urllib.request.Request(
            f"http://127.0.0.1:{port}/nodes/remove",
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=3) as resp:
                return resp.status, json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as err:
            return err.code, json.loads(err.read().decode("utf-8"))

    try:
        status_ok, body_ok = post_remove({"node_id": "rog-ally"})
        assert status_ok == 200 and body_ok["ok"] is True and body_ok["deleted"] >= 1
        assert db.get_node_activity("rog-ally") == {}

        for bad in ({}, {"node_id": None}, {"node_id": 12345}):
            status_err, _ = post_remove(bad)
            assert status_err == 400
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=2)


def test_mcp_gateway_selftest():
    res = subprocess.run(
        [sys.executable, os.path.join(REPO_ROOT, "core", "mcp", "gateway.py"), "--test"],
        capture_output=True,
        text=True,
        check=True,
    )
    assert res.returncode == 0
