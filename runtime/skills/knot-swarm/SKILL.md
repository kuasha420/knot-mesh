---
name: knot-swarm
description: Coordination skill for the Knot Swarm mesh. Covers zero-token remote command execution, consolidated topology inspection, the 4 canonical MCP tools, and dynamic hardware role routing across configured mesh nodes.
---

# Knot Swarm Coordination Skill

Guides autonomous agents across the Knot mesh to operate with maximum efficiency, zero token waste, and dynamic capability-based routing.

---

## 1. Golden Rule: Zero-Token CLI vs. Autonomous Delegation

Before triggering any remote operation, choose the right execution path:

| Scenario | Mechanism to Use | Token Burn on Target | Latency |
| :--- | :--- | :---: | :---: |
| **Deterministic Command** (e.g. `free -m`, `git pull`, `cargo build`, `pacman -S`, test runs) | `knot_exec_command(target, command)` or `knot exec [-P]` | **0 Tokens** | < 150 ms |
| **Autonomous Reasoning** (e.g. debugging complex failures, multi-file refactors) | Native `/swarm` + `specialist-roles` or `knot task post` / `knot council` | Active LLM Turn | Minutes |

> [!IMPORTANT]
> **NEVER** spin up an autonomous LLM task just to run a shell command, inspect a file, or check system metrics on another machine. Use `knot_exec_command` (or `knot exec`) to avoid unnecessary token consumption.

---

## 2. Canonical MCP Tool Suite (4 Tools)

The Knot MCP Gateway (`core/mcp/gateway.py`) exposes exactly 4 stateless tools:

1. **`knot_node_status`**: Inspect mesh health, reachability, architecture, and dynamic capability tags across all registered nodes.
2. **`knot_quota_matrix`**: Inspect remaining 5-hour and weekly frontier Gemini 4 (`Gemini Neon`, `Gemini Helium`) quota budgets across all registered nodes.
3. **`knot_exec_command`**: Execute shell commands directly across the mesh (`<node_id>` or `--all`) via SSH transport with **0 tokens burned** on the target.
4. **`knot_swarm_topology`**: Consolidated single-turn snapshot of online nodes, resolved IPs, assigned models (e.g. `gemini-4-neon-high`, `gemini-helium-high`), active activity, and quotas.

Call `knot_swarm_topology` once instead of iteratively probing individual manifests.

---

## 3. Dynamic Hardware Role Routing

Node identities and hardware capabilities are resolved dynamically from `~/.config/knot/swarms/<swarm_id>/nodes/` — never hardcoded:

| Role | Typical Capabilities | Routing Guidance |
| :--- | :--- | :--- |
| **`anchor`** | High RAM/storage, Hub TLS authority (`:4242`), GPG signer | Coordinator, synthesis, merge gates, heavy storage |
| **`compute-node`** | Multi-core CPU, optional discrete GPU (detected at runtime) | Parallel builds, automated test suites, GPU jobs |
| **`handheld-node`** | Compact APU, touch/gamepad display, Wayland compositor | Compact UX validation, Wayland/input tests, HUD monitoring |

---

## 4. Zero-Token Remote Command Execution (`knot_exec_command`)

Executes commands via OpenSSH ControlMaster multiplexing (`~/.cache/knot/ssh/cm_%C`) directly on target nodes with exit code, stdout, and stderr returned:

```json
{
  "name": "knot_exec_command",
  "arguments": {
    "target": "<node_id>",
    "command": "free -h && uname -a"
  }
}
```

Broadcast across all online nodes:
```json
{
  "name": "knot_exec_command",
  "arguments": {
    "target": "--all",
    "command": "uptime -p"
  }
}
```

For shell-based parallel fanout, use:
```bash
knot exec -P --all "<command>"
```

---

## 5. Blackboard Tasks & Coordinated Verification

For background asynchronous tasks coordinated through Knot Hub (`:4242`):
```bash
knot task post "<prompt>" [--plane <role>] [--title <title>]
knot task list [status]
knot task wait <task_id>
```

For interactive multi-agent campaigns inside Antigravity, delegate via native `/swarm` + `specialist-roles` (Agyis Harness v2). Durable findings belong in Git-tracked documentation or operator artifacts — not obsolete external memory stores.
