#!/usr/bin/env python3
"""
Internal Self-Test Suite for the Knot Swarm Stateless MCP Gateway.
Verifies JSON-RPC 2.0 initialize, tools/list, tools/call, error handling,
and optional live Knot Hub connectivity without external dependencies.
"""

from __future__ import annotations

import os
import sys
from typing import Any

_REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
if _REPO_ROOT not in sys.path:
    sys.path.insert(0, _REPO_ROOT)

from core.mcp.client import KnotHubClient


class MockKnotHubClient(KnotHubClient):
    """Mock client for self-check without external network dependencies."""

    def __init__(self):
        super().__init__("http://mock.hub:4242")

    def request(
        self,
        path: str,
        method: str = "GET",
        data: dict[str, Any] | None = None,
        timeout: float = 10.0,
    ) -> dict[str, Any] | list[Any]:
        if path == "/health":
            return {
                "status": "OK",
                "service": "knot-hub",
                "timestamp": 1788992000,
                "mesh_nodes": 2,
                "online_nodes": 2,
                "tasks_queued": 0,
                "tasks_active": 1,
                "total_tasks_tracked": 7,
            }
        if path == "/nodes":
            return [
                {
                    "id": "anchor-node",
                    "hostname": "workstation-anchor",
                    "ip": "10.0.0.10",
                    "capabilities": ["any", "general", "x86_64", "amd_gpu", "anchor"],
                    "status": "ONLINE",
                    "last_heartbeat": 1788992000,
                    "agy_version": "2.0.0",
                    "agy_auth": "AUTHENTICATED",
                    "quota_5h_gemini": 0.85,
                    "quota_weekly_gemini": 0.72,
                    "quota_5h_3p": 1.0,
                    "quota_weekly_3p": 1.0,
                    "quota_data": {
                        "gemini_5h_fraction": 0.85,
                        "gemini_5h_reset": "2026-09-10T02:00:00Z",
                        "gemini_weekly_fraction": 0.72,
                        "gemini_weekly_reset": "2026-09-11T00:00:00Z",
                    },
                },
                {
                    "id": "compute-node",
                    "hostname": "compute-strand",
                    "ip": "10.0.0.20",
                    "capabilities": ["any", "general", "x86_64", "gpu_cuda", "nvidia_gpu"],
                    "status": "ONLINE",
                    "last_heartbeat": 1788992000,
                    "agy_version": "2.0.0",
                    "agy_auth": "AUTHENTICATED",
                    "quota_5h_gemini": 0.40,
                    "quota_weekly_gemini": 0.52,
                    "quota_5h_3p": 1.0,
                    "quota_weekly_3p": 1.0,
                    "quota_data": {
                        "gemini_5h_fraction": 0.40,
                        "gemini_5h_reset": "2026-09-10T01:00:00Z",
                        "gemini_weekly_fraction": 0.52,
                        "gemini_weekly_reset": "2026-09-11T09:00:00Z",
                    },
                },
            ]
        if path == "/swarm/models":
            return {
                "default_model": "gemini-4-neon-high",
                "node_models": {
                    "anchor-node": "gemini-4-neon-high",
                    "compute-node": "gemini-helium-high",
                },
            }
        if path == "/mesh/exec":
            return {
                "ok": True,
                "exit_code": 0,
                "stdout": "Mock exec output",
                "stderr": "",
            }
        return {}


def run_self_test(gateway_cls: type | None = None) -> int:
    """Runs internal self-check verifying JSON-RPC initialize, tools/list, and tools/call outputs."""
    if gateway_cls is None:
        from core.mcp.gateway import KnotMCPGateway

        gateway_cls = KnotMCPGateway

    print("=== [knot-mcp-gateway] Starting Internal Self-Test Suite ===", file=sys.stderr)
    mock_hub = MockKnotHubClient()
    gateway = gateway_cls(mock_hub)

    # 1. Test initialize
    init_req = {
        "jsonrpc": "2.0",
        "id": 1,
        "method": "initialize",
        "params": {
            "protocolVersion": "2024-11-05",
            "capabilities": {},
            "clientInfo": {"name": "test-client", "version": "1.0"},
        },
    }
    init_resp = gateway.handle_request(init_req)
    assert init_resp is not None, "initialize returned None"
    assert init_resp.get("jsonrpc") == "2.0", "Invalid jsonrpc version"
    assert init_resp.get("id") == 1, "Mismatched ID on initialize"
    assert "tools" in init_resp["result"]["capabilities"], "Missing tools capability"
    assert init_resp["result"]["serverInfo"]["name"] == "knot-mcp-gateway", "Invalid server name"
    assert init_resp["result"]["serverInfo"]["version"], "Empty server version"
    print("  [PASS] JSON-RPC 'initialize'", file=sys.stderr)

    # 2. Test notifications/initialized
    notify_req = {
        "jsonrpc": "2.0",
        "method": "notifications/initialized",
    }
    notify_resp = gateway.handle_request(notify_req)
    assert notify_resp is None, "Notifications must not produce a response object"
    assert gateway.initialized is True, "Gateway should be marked initialized"
    print("  [PASS] JSON-RPC 'notifications/initialized'", file=sys.stderr)

    # 3. Test tools/list
    tools_req = {
        "jsonrpc": "2.0",
        "id": 2,
        "method": "tools/list",
        "params": {},
    }
    tools_resp = gateway.handle_request(tools_req)
    assert tools_resp is not None, "tools/list returned None"
    assert tools_resp.get("id") == 2, "Mismatched ID on tools/list"
    tools = tools_resp["result"]["tools"]
    assert len(tools) == 4, f"Expected exactly 4 tools, got {len(tools)}"

    tool_names = {t["name"] for t in tools}
    expected_tools = {
        "knot_node_status",
        "knot_quota_matrix",
        "knot_exec_command",
        "knot_swarm_topology",
    }
    assert tool_names == expected_tools, f"Tool names mismatch: {tool_names} vs {expected_tools}"

    tools_by_name = {t["name"]: t for t in tools}
    assert "properties" in tools_by_name["knot_node_status"]["inputSchema"]
    assert "target" in tools_by_name["knot_quota_matrix"]["inputSchema"]["properties"]
    assert "target" in tools_by_name["knot_exec_command"]["inputSchema"]["required"]
    assert "command" in tools_by_name["knot_exec_command"]["inputSchema"]["required"]
    assert "properties" in tools_by_name["knot_swarm_topology"]["inputSchema"]
    exec_desc = tools_by_name["knot_exec_command"]["inputSchema"]["properties"]["target"]["description"]
    assert "anchor-node" in exec_desc and "compute-node" in exec_desc, (
        f"Expected dynamic nodes in knot_exec_command schema description: {exec_desc}"
    )
    print("  [PASS] JSON-RPC 'tools/list' (all 4 essential mesh tools and dynamic schemas verified)", file=sys.stderr)

    # 4. Test tools/call
    test_calls = [
        ("knot_node_status", {}),
        ("knot_quota_matrix", {"target": "all"}),
        ("knot_swarm_topology", {}),
        ("knot_exec_command", {"target": "anchor-node", "command": "echo test"}),
    ]

    for idx, (tname, targs) in enumerate(test_calls, start=10):
        call_req = {
            "jsonrpc": "2.0",
            "id": idx,
            "method": "tools/call",
            "params": {"name": tname, "arguments": targs},
        }
        call_resp = gateway.handle_request(call_req)
        assert call_resp is not None, f"tools/call '{tname}' returned None"
        assert call_resp.get("id") == idx, f"Mismatched ID on '{tname}'"
        result = call_resp.get("result", {})
        assert "content" in result, f"Missing content in result for '{tname}'"
        assert len(result["content"]) > 0, f"Empty content in result for '{tname}'"
        assert result["content"][0]["type"] == "text", f"Expected type 'text' in '{tname}'"
        text = result["content"][0]["text"]
        assert len(text) > 0, f"Empty text in '{tname}'"
        assert result.get("isError") is False, f"Unexpected error in '{tname}': {text}"
        if tname == "knot_swarm_topology":
            assert "gemini-4-neon-high" in text, "Expected Gemini 4 primary model in topology output"
            assert "gemini-helium-high" in text, "Expected Gemini 4 fast model in topology output"
            assert "RTX 3050" not in text and "gemini-3.8" not in text, "Legacy hardware/model string leaked"
        print(f"  [PASS] tools/call '{tname}'", file=sys.stderr)

    # 5. Test error cases
    unknown_call = {
        "jsonrpc": "2.0",
        "id": 99,
        "method": "tools/call",
        "params": {"name": "non_existent_tool", "arguments": {}},
    }
    unknown_resp = gateway.handle_request(unknown_call)
    assert unknown_resp is not None and unknown_resp["result"]["isError"] is True
    print("  [PASS] Error handling: unknown tool", file=sys.stderr)

    missing_arg_call = {
        "jsonrpc": "2.0",
        "id": 100,
        "method": "tools/call",
        "params": {"name": "knot_exec_command", "arguments": {}},
    }
    missing_arg_resp = gateway.handle_request(missing_arg_call)
    assert missing_arg_resp is not None and missing_arg_resp["result"]["isError"] is True
    print("  [PASS] Error handling: missing required argument", file=sys.stderr)

    # 6. Live Hub integration test if reachable
    real_hub = KnotHubClient()
    try:
        health = real_hub.request("/health", timeout=2.0)
        if isinstance(health, dict) and health.get("status") == "OK":
            print(
                f"  [INFO] Knot Hub detected at {real_hub.resolve_url()}. Verifying live tool queries...",
                file=sys.stderr,
            )
            live_gateway = gateway_cls(real_hub)
            for live_tool, live_args in [
                ("knot_node_status", {}),
                ("knot_quota_matrix", {"target": "all"}),
                ("knot_swarm_topology", {}),
            ]:
                live_req = {
                    "jsonrpc": "2.0",
                    "id": 200,
                    "method": "tools/call",
                    "params": {"name": live_tool, "arguments": live_args},
                }
                live_resp = live_gateway.handle_request(live_req)
                assert live_resp is not None and live_resp["result"]["isError"] is False, (
                    f"Live tool {live_tool} failed: {live_resp}"
                )
                print(f"  [PASS] Live verification: '{live_tool}'", file=sys.stderr)
    except (RuntimeError, OSError, ValueError) as err:
        print(f"  [NOTE] Live hub probe skipped ({err})", file=sys.stderr)

    print("=== [knot-mcp-gateway] All Self-Checks Passed (Exit Code 0) ===", file=sys.stderr)
    return 0
