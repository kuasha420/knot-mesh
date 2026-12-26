#!/usr/bin/env python3
"""
Knot Swarm Stateless MCP Gateway Core
Lightweight, zero-external-dependency Model Context Protocol (MCP) server over stdio (JSON-RPC 2.0).

Exposes Knot Swarm blackboard and node coordination tools to any MCP-compliant LLM agent:
- knot_node_status (no required args)
- knot_quota_matrix (args: target='all')
- knot_exec_command (args: target=<node_id|'--all'>, command, timeout=30)
- knot_swarm_topology (no required args)

Zero external dependencies: uses standard library Python 3 only.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
import os
import shutil
import subprocess
import sys
import time
from typing import Any

_REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
if _REPO_ROOT not in sys.path:
    sys.path.insert(0, _REPO_ROOT)

from core.mcp.client import KnotHubClient

__all__ = ["KnotHubClient", "KnotMCPGateway", "load_gateway_version", "run_stdio_server"]

DEFAULT_VERSION = "1.0.0-rc6"
DEFAULT_PRIMARY_MODEL = os.environ.get("KNOT_ANCHOR_MODEL", "gemini-4-neon-high")
DEFAULT_FAST_MODEL = os.environ.get("KNOT_STRAND_MODEL", "gemini-helium-high")


def load_gateway_version() -> str:
    """Read gateway version from repository root VERSION file if present."""
    version_path = os.path.join(_REPO_ROOT, "VERSION")
    if os.path.isfile(version_path):
        try:
            with open(version_path, "r", encoding="utf-8") as vf:
                ver = vf.read().strip()
                if ver:
                    return ver
        except OSError as err:
            sys.stderr.write(f"Notice: [mcp-gateway] Could not read {version_path}: {err}\n")
    return DEFAULT_VERSION


def _rpc_result(req_id: Any, result: dict[str, Any]) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": req_id, "result": result}


def _rpc_error(req_id: Any, code: int, message: str) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": message}}


def _tool_text(text: str, is_error: bool = False) -> dict[str, Any]:
    return {"content": [{"type": "text", "text": text}], "isError": is_error}


def _format_exec_output(header: str, stdout: str, stderr: str, exit_code: int) -> str:
    parts = [header]
    if stdout:
        parts.append(stdout.rstrip())
    if stderr:
        parts.append(f"[STDERR]\n{stderr.rstrip()}")
    if not stdout and not stderr:
        parts.append("(No output produced)")
    parts.append(f"\n[Exit code: {exit_code}]")
    return "\n".join(parts)


class KnotMCPGateway:
    """Stateless MCP Server implementing JSON-RPC 2.0 over stdio."""

    PROTOCOL_VERSION = "2024-11-05"

    def __init__(self, hub_client: KnotHubClient):
        self.hub = hub_client
        self.initialized = False

    def handle_request(self, req: dict[str, Any]) -> dict[str, Any] | None:
        if not isinstance(req, dict):
            return _rpc_error(None, -32600, "Invalid Request: expected JSON object")

        req_id = req.get("id")
        method = req.get("method")
        params = req.get("params") or {}
        if not method or not isinstance(method, str):
            return None if req_id is None else _rpc_error(req_id, -32600, "Invalid Request: missing or invalid method")

        is_notification = req_id is None
        try:
            if method == "initialize":
                return _rpc_result(req_id, self._handle_initialize(params))
            if method == "notifications/initialized":
                self.initialized = True
                return None if is_notification else _rpc_result(req_id, {})
            if method == "tools/list":
                return _rpc_result(req_id, self._handle_tools_list(params))
            if method == "tools/call":
                return _rpc_result(req_id, self._handle_tools_call(params))
            if method == "ping":
                return None if is_notification else _rpc_result(req_id, {})
            return None if is_notification else _rpc_error(req_id, -32601, f"Method '{method}' not found")
        except Exception as err:
            sys.stderr.write(f"Error: [mcp-gateway] Request '{method}' failed: {err}\n")
            return None if is_notification else _rpc_error(req_id, -32603, f"Internal error: {err}")

    def _handle_initialize(self, params: dict[str, Any]) -> dict[str, Any]:
        self.initialized = True
        return {
            "protocolVersion": params.get("protocolVersion", self.PROTOCOL_VERSION),
            "capabilities": {"tools": {"listChanged": False}},
            "serverInfo": {"name": "knot-mcp-gateway", "version": load_gateway_version()},
        }

    def _discover_node_ids(self) -> list[str]:
        """Query live Hub /nodes to populate dynamic node hints without hardcoded topologies."""
        try:
            nodes = self.hub.request("/nodes", method="GET", timeout=1.5)
            if isinstance(nodes, list):
                return [
                    str(n.get("id") or n.get("node_id"))
                    for n in nodes
                    if isinstance(n, dict) and (n.get("id") or n.get("node_id"))
                ]
        except (RuntimeError, OSError, ValueError) as err:
            sys.stderr.write(f"Notice: [mcp-gateway] Dynamic node discovery skipped: {err}\n")
        return []

    def _discover_swarm_models(self) -> tuple[str, dict[str, str]]:
        """Query live Hub /swarm/models with Gemini 4 frontier defaults."""
        try:
            models_resp = self.hub.request("/swarm/models", method="GET", timeout=3.0)
            if isinstance(models_resp, dict):
                default_model = str(models_resp.get("default_model") or DEFAULT_PRIMARY_MODEL)
                node_models = models_resp.get("node_models")
                return default_model, node_models if isinstance(node_models, dict) else {}
        except (RuntimeError, OSError, ValueError) as err:
            sys.stderr.write(f"Notice: [mcp-gateway] Failed to fetch /swarm/models: {err}\n")
        return DEFAULT_PRIMARY_MODEL, {}

    def _handle_tools_list(self, params: dict[str, Any]) -> dict[str, Any]:
        node_ids = self._discover_node_ids()
        if node_ids:
            node_list = ", ".join(f"'{nid}'" for nid in node_ids)
            quota_desc = f"Target node to inspect ('all' or registered node ID: {node_list})."
            exec_desc = f"Target registered mesh node ({node_list}, or '--all')."
            default_target = node_ids[0]
        else:
            quota_desc = "Target node to inspect ('all' or a specific registered swarm node ID)."
            exec_desc = "Target registered mesh node ID or '--all'."
            default_target = "--all"

        return {
            "tools": [
                {
                    "name": "knot_node_status",
                    "description": "Check mesh health, active nodes, hardware architecture, and capabilities across the Knot Swarm.",
                    "inputSchema": {"type": "object", "properties": {}},
                },
                {
                    "name": "knot_quota_matrix",
                    "description": "Render the 5-hour and weekly Google AI Pro/Ultra model quota matrix with progress bars and reset countdowns.",
                    "inputSchema": {"type": "object", "properties": {"target": {"type": "string", "description": quota_desc, "default": "all"}}},
                },
                {
                    "name": "knot_exec_command",
                    "description": "Execute shell commands directly across registered Knot Swarm mesh nodes (specific node ID or '--all') via fast SSH transport with zero LLM token consumption on the target node. Ideal for remote environment inspection, hardware queries, file checks, service status, and benchmark execution.",
                    "inputSchema": {
                        "type": "object",
                        "properties": {
                            "target": {"type": "string", "description": exec_desc, "default": default_target},
                            "command": {"type": "string", "description": "The bash shell command to execute on the target node."},
                            "timeout": {"type": "integer", "description": "Command execution timeout in seconds (default: 30).", "default": 30},
                        },
                        "required": ["target", "command"],
                    },
                },
                {
                    "name": "knot_swarm_topology",
                    "description": "Get a consolidated snapshot of the entire Knot Swarm: online nodes, IPs, assigned LLM models, GPU backends (CUDA/ROCm/UMA), active tasks/activity, and 5h/weekly quota percentages in a single call. Eliminates repetitive multi-step inspection loops.",
                    "inputSchema": {"type": "object", "properties": {}},
                },
            ]
        }

    def _handle_tools_call(self, params: dict[str, Any]) -> dict[str, Any]:
        tool_name = params.get("name")
        args = params.get("arguments") or {}
        if not tool_name:
            return _tool_text("Error: missing 'name' in tools/call parameters", is_error=True)

        handlers = {
            "knot_node_status": self._call_knot_node_status,
            "knot_quota_matrix": self._call_knot_quota_matrix,
            "knot_exec_command": self._call_knot_exec_command,
            "knot_swarm_topology": self._call_knot_swarm_topology,
        }
        handler = handlers.get(tool_name)
        if not handler:
            return _tool_text(f"Error: Unknown tool '{tool_name}'", is_error=True)

        try:
            text_result, is_error = handler(args)
            return _tool_text(text_result, is_error=is_error)
        except Exception as err:
            sys.stderr.write(f"Error: [mcp-gateway] Tool '{tool_name}' failed: {err}\n")
            return _tool_text(f"Error executing tool '{tool_name}': {err}", is_error=True)

    # ---------------- Tool Implementations ----------------

    def _call_knot_node_status(self, args: dict[str, Any]) -> tuple[str, bool]:
        health = self.hub.request("/health", method="GET")
        nodes = self.hub.request("/nodes", method="GET")

        lines = [
            "--- Knot Swarm Mesh Status ---",
            f"Mesh Health: {health.get('status', 'OK')} ({health.get('service', 'knot-hub')})",
            f"Total Nodes: {health.get('mesh_nodes', len(nodes))} | Online: {health.get('online_nodes', 0)}",
            (
                f"Tasks: {health.get('tasks_active', 0)} active, "
                f"{health.get('tasks_queued', 0)} queued, "
                f"{health.get('total_tasks_tracked', 0)} tracked"
            ),
            "",
            "--- Registered Mesh Nodes ---",
        ]

        now = int(time.time())
        for n in nodes:
            nid = n.get("id", "unknown")
            host = n.get("hostname", nid)
            status = n.get("status", "UNKNOWN")
            caps = n.get("capabilities", [])
            last_hb = n.get("last_heartbeat", 0)
            ago = f"{now - last_hb}s ago" if last_hb else "never"
            lines.extend([
                f"• {nid} ({host}) - {status}",
                f"  Status: {status} (Last Heartbeat: {ago})",
                f"  Antigravity: v{n.get('agy_version') or 'unknown'} [{n.get('agy_auth') or 'unknown'}]",
                f"  Capabilities: {', '.join(caps) if caps else 'none'}",
            ])

        return "\n".join(lines), False

    def _call_knot_quota_matrix(self, args: dict[str, Any]) -> tuple[str, bool]:
        target = args.get("target", "all")
        nodes = self.hub.request("/nodes", method="GET")

        if target not in ("all", "--all", None, ""):
            nodes = [n for n in nodes if n.get("id") == target or n.get("hostname") == target]
            if not nodes:
                return f"Node '{target}' not found on Knot Hub.", True

        header_fmt = "%-12s %-20s %-32s %-32s %-18s %-18s"
        lines = [
            "--- Knot Antigravity Swarm Quota Matrix ---",
            header_fmt % ("NODE", "MODEL GROUP", "5-HOUR LIMIT", "WEEKLY LIMIT", "NEXT 5H REFRESH", "NEXT WEEKLY REFRESH"),
            header_fmt % ("----", "-----------", "------------", "------------", "---------------", "-------------------"),
        ]

        for n in nodes:
            nid = n.get("id", "unknown")
            status = n.get("status", "ONLINE")
            is_offline = status == "OFFLINE"
            qdata = n.get("quota_data") or {}
            if isinstance(qdata, str):
                try:
                    qdata = json.loads(qdata)
                except (json.JSONDecodeError, TypeError) as err:
                    sys.stderr.write(f"Notice: [mcp-gateway] Invalid quota_data JSON for node '{nid}': {err}\n")
                    qdata = {}

            node_label = f"{nid} ({status})" if is_offline else nid
            rows = (
                (node_label, "Gemini (Neon/Helium)", n.get("quota_5h_gemini") if qdata else None, n.get("quota_weekly_gemini") if qdata else None, qdata.get("gemini_5h_reset", ""), qdata.get("gemini_weekly_reset", "")),
                ("", "Claude & GPT", n.get("quota_5h_3p", 1.0) if qdata else None, n.get("quota_weekly_3p", 1.0) if qdata else None, qdata.get("third_party_5h_reset", ""), qdata.get("third_party_weekly_reset", "")),
            )
            for label, group, q5h, qwk, r5h, rwk in rows:
                lines.append(header_fmt % (label, group, self._render_quota_bar(q5h, is_offline=is_offline), self._render_quota_bar(qwk, is_offline=is_offline), self._fmt_reset(r5h), self._fmt_reset(rwk)))

        return "\n".join(lines), False

    # ---------------- Formatting Helpers ----------------

    @staticmethod
    def _render_quota_bar(fraction: float | None, is_offline: bool = False, width: int = 10) -> str:
        if is_offline and (fraction is None or fraction >= 0.99):
            return "[OFFLINE   ]   -%     "
        if fraction is None:
            return "[NO DATA   ]   ?%     "
        pct = max(0, min(100, int(round(fraction * 100))))
        filled = max(0, min(width, int(round(fraction * width))))
        bar = "█" * filled + "░" * (width - filled)
        tag = "CRIT" if pct < 15 else ("LOW " if pct < 40 else "OK  ")
        return f"[{bar}] {pct:3d}% ({tag})"

    @staticmethod
    def _fmt_reset(reset_iso: str) -> str:
        if not reset_iso:
            return "-"
        try:
            dt = datetime.fromisoformat(reset_iso.replace("Z", "+00:00"))
            secs = int((dt - datetime.now(timezone.utc)).total_seconds())
            if secs <= 0:
                return "Ready"
            hrs, mins = secs // 3600, (secs % 3600) // 60
            days = hrs // 24
            return f"in {days}d {hrs % 24}h" if days > 0 else f"in {hrs}h {mins}m"
        except (ValueError, TypeError) as err:
            sys.stderr.write(f"Notice: [mcp-gateway] Could not parse reset timestamp '{reset_iso}': {err}\n")
            return str(reset_iso)[:10]

    @staticmethod
    def _describe_hardware(node: dict[str, Any]) -> str:
        explicit_gpu = node.get("gpu") or node.get("hardware")
        if isinstance(explicit_gpu, str) and explicit_gpu.strip():
            return explicit_gpu.strip()
        caps = {str(c).lower() for c in (node.get("capabilities") or [])}
        if caps & {"gpu_cuda", "nvidia_gpu"}:
            return "NVIDIA GPU (CUDA)"
        if caps & {"amd_gpu", "gpu_amd", "rocm"}:
            return "AMD GPU (ROCm/Vulkan)"
        if caps & {"gpu_intel", "intel_gpu"}:
            return "Intel GPU"
        if caps & {"handheld", "embedded_gamepad", "uma"}:
            return "APU (Handheld/UMA)"
        arch = node.get("arch")
        return arch.strip() if isinstance(arch, str) and arch.strip() else ("arm64" if "arm64" in caps else "x86_64")

    @staticmethod
    def _build_routing_guidance(nodes_data: list[dict[str, Any]], default_model: str) -> str:
        rules = (
            ("Anchor", {"anchor"}, {"anchor"}),
            ("CUDA", {"gpu_cuda", "nvidia_gpu"}, set()),
            ("ROCm/AMD", {"amd_gpu", "gpu_amd", "rocm"}, set()),
            ("Handheld", {"handheld", "embedded_gamepad"}, {"handheld"}),
        )
        buckets: dict[str, list[str]] = {label: [] for label, _, _ in rules}
        for n in nodes_data:
            nid = n.get("id") or n.get("node_id")
            if not nid:
                continue
            caps = {str(c).lower() for c in (n.get("capabilities") or [])}
            role = str(n.get("role") or "").lower()
            for label, cap_tags, role_tags in rules:
                if (caps & cap_tags) or (role in role_tags):
                    buckets[label].append(f"@{nid}")

        hints = [f"{label}: {', '.join(members)}" for label, members in buckets.items() if members]
        suffix = f" ({'; '.join(hints)})" if hints else ""
        return (
            f"3. **Hardware & Model Routing**: Route workloads dynamically to capable registered nodes"
            f"{suffix}; default primary model `{default_model}`, fast/high-throughput fallback `{DEFAULT_FAST_MODEL}`."
        )

    def _call_knot_exec_command(self, args: dict[str, Any]) -> tuple[str, bool]:
        target = str(args.get("target") or "").strip()
        command = str(args.get("command") or "").strip()
        timeout = int(args.get("timeout") or 30)

        if not target:
            return "Error: 'target' parameter is required for knot_exec_command", True
        if not command:
            return "Error: 'command' parameter is required for knot_exec_command", True

        try:
            res = self.hub.request(
                "/mesh/exec",
                method="POST",
                data={"target": target, "command": command, "timeout": timeout},
                timeout=float(timeout + 5),
            )
            if isinstance(res, dict):
                header = f"=== Knot Mesh Exec: [{target}] (Zero-Token Remote Execution) ==="
                text = _format_exec_output(header, res.get("stdout", ""), res.get("stderr", ""), res.get("exit_code", 0))
                return text, not res.get("ok", False)
        except (RuntimeError, OSError, ValueError) as err:
            sys.stderr.write(f"Notice: [mcp-gateway] Hub /mesh/exec failed ({err}); falling back to local knot exec\n")

        knot_bin = shutil.which("knot") or os.path.join(_REPO_ROOT, "bin", "knot")
        if os.path.exists(knot_bin):
            try:
                proc = subprocess.run([knot_bin, "exec", target, command], capture_output=True, text=True, timeout=timeout)
                header = f"=== Knot Mesh Exec (Local Fallback): [{target}] ==="
                return _format_exec_output(header, proc.stdout, proc.stderr, proc.returncode), proc.returncode != 0
            except subprocess.TimeoutExpired:
                return f"Error: Command timed out after {timeout} seconds on {target}", True
            except OSError as err:
                sys.stderr.write(f"Error: [mcp-gateway] Local knot exec failed: {err}\n")
                return f"Error executing command via knot exec: {err}", True

        return "Error: Failed to reach Knot Hub /mesh/exec and local knot CLI not found", True

    def _call_knot_swarm_topology(self, args: dict[str, Any]) -> tuple[str, bool]:
        """Consolidated single-turn snapshot of the entire swarm."""
        try:
            nodes_data = self.hub.request("/nodes", timeout=5.0)
            if not isinstance(nodes_data, list):
                return "Error: Unexpected response format from /nodes", True

            default_model, node_models = self._discover_swarm_models()
            lines = [
                "# Knot Swarm Consolidated Topology & Status",
                f"- **Default Swarm Model**: `{default_model}` (Fast fallback: `{DEFAULT_FAST_MODEL}`)",
                f"- **Timestamp**: {datetime.now(timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')}",
                "",
                "| Node | Status | Hostname | IP | Assigned Model | Hardware / GPU | Power & Activity | Gemini 5h Quota |",
                "| :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |",
            ]

            for n in nodes_data:
                nid = n.get("id") or n.get("node_id") or "unknown"
                status_badge = "🟢 ONLINE" if n.get("status") == "ONLINE" else "🔴 OFFLINE"
                model = n.get("selected_model") or node_models.get(nid) or default_model
                pwr = n.get("power") or {}
                act = n.get("activity") or pwr.get("activity") or {}
                pwr_desc = "AC" if pwr.get("on_ac", True) else "BAT"
                if act.get("is_executing"):
                    tool = act.get("tool_action") or act.get("tool_name") or act.get("status") or "RUNNING"
                    act_desc = f"🏃 Step {act.get('step_index', 0)}: {str(tool)[:20]}"
                else:
                    act_desc = "Idle"

                q_5h = n.get("quota_5h_gemini")
                if q_5h is not None:
                    reset_in = (n.get("quota_data") or {}).get("gemini_5h_reset_in", "")
                    q_pct = f"{round(q_5h * 100)}%" + (f" ({reset_in})" if reset_in else "")
                else:
                    q_pct = "-"

                lines.append(
                    f"| **@{nid}** | {status_badge} | `{n.get('hostname', '-')}` | `{n.get('ip') or '-'}` | "
                    f"`{model}` | {self._describe_hardware(n)} | {pwr_desc} ({act_desc}) | {q_pct} |"
                )

            lines.extend([
                "",
                "### Swarm Execution Guidelines:",
                "1. **Zero-Token CLI Execution**: Use `knot_exec_command(target, command)` to run remote shell commands, inspect files, or check processes with **0 tokens** burned on target nodes.",
                "2. **Mesh Health & Quotas**: Use `knot_node_status` and `knot_quota_matrix` to check available node capacity.",
                self._build_routing_guidance(nodes_data, default_model),
            ])
            return "\n".join(lines), False
        except (RuntimeError, OSError, ValueError, TypeError) as err:
            sys.stderr.write(f"Error: [mcp-gateway] Failed retrieving swarm topology: {err}\n")
            return f"Error retrieving swarm topology: {err}", True


def run_stdio_server(hub_client: KnotHubClient) -> None:
    """Run the stdio MCP JSON-RPC 2.0 loop."""
    server = KnotMCPGateway(hub_client)
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError as err:
            sys.stderr.write(f"Notice: [mcp-gateway] JSON parse error on stdin: {err}\n")
            sys.stdout.write(json.dumps(_rpc_error(None, -32700, f"Parse error: {err}")) + "\n")
            sys.stdout.flush()
            continue

        resp = server.handle_request(req)
        if resp is not None:
            sys.stdout.write(json.dumps(resp) + "\n")
            sys.stdout.flush()


def main() -> None:
    parser = argparse.ArgumentParser(description="Knot Swarm Stateless MCP Gateway")
    parser.add_argument("--test", action="store_true", help="Run internal self-check verifying JSON-RPC tools")
    parser.add_argument("--hub-url", type=str, default=None, help="Explicit Knot Hub URL override")
    args = parser.parse_args()

    if args.test:
        from core.mcp.selftest import run_self_test

        sys.exit(run_self_test(KnotMCPGateway))

    run_stdio_server(KnotHubClient(base_url=args.hub_url))


if __name__ == "__main__":
    main()
