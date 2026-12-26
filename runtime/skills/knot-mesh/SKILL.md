---
name: knot-mesh
description: >-
  Coordinate and operate across a Knot hardware mesh: zero-token CLI commands,
  3-tier dynamic resolution, the 4 canonical MCP tools, dynamic hardware role
  routing, and frontier multi-agent execution via native /swarm, specialist-roles,
  and Knot Hub tasks.
---
<!-- SPDX-License-Identifier: MIT -->

# Knot Mesh Skill

High-signal runbook for zero-token remote execution, live topology inspection, fleet maintenance, and frontier multi-agent coordination across a Knot mesh.

---

## 1. Execution Rule: Zero-Token CLI vs. Autonomous Delegation

| Scenario | Mechanism | Target Token Cost | Latency |
| :--- | :--- | :---: | :---: |
| Deterministic command (inspect, build, test, sync, restart) | `knot_exec_command` or `knot exec -P` | **0 tokens** | < 150 ms |
| Autonomous multi-file reasoning or parallel engineering | Native `/swarm` + `specialist-roles` or `knot task` | Active LLM turn | Minutes |

Never spawn an autonomous LLM task merely to run a shell command, read a file, or check host health on another node.

---

## 2. Canonical MCP Tool Suite (4 Tools)

The Knot MCP gateway exposes exactly four stateless tools over Hub (`:4242`):

| Tool | Arguments | Purpose |
| :--- | :--- | :--- |
| `knot_node_status` | *(none)* | Live health, reachability, role, IP, architecture, and capability tags for every registered node. |
| `knot_quota_matrix` | `target` *(optional, default `"all"`)* | Remaining 5-hour and weekly Gemini 4 quota budgets and reset countdowns. |
| `knot_swarm_topology` | *(none)* | Single-turn snapshot of online nodes, IPs, assigned models, GPU backends, active work, and quotas. |
| `knot_exec_command` | `target` *(required: `<node_id>` or `"--all"`)*, `command` *(required)*, `timeout` *(optional, default `30`)* | Execute bash directly via SSH ControlMaster multiplexing with zero target LLM tokens; returns exit code, stdout, and stderr. |

Call `knot_swarm_topology` once instead of polling manifests individually. Example:

```json
{
  "name": "knot_exec_command",
  "arguments": {
    "target": "<node_id>",
    "command": "uname -a && free -h",
    "timeout": 30
  }
}
```

---

## 3. Dynamic Hardware Role Routing

Node identities, addresses, and capabilities load dynamically from `~/.config/knot/swarms/<swarm_id>/nodes/` — never hardcode hostnames, usernames, or IPs.

| Role | Typical Capabilities | Routing Guidance |
| :--- | :--- | :--- |
| `anchor` | High RAM/storage, Hub TLS authority (`:4242`), GPG signer | Coordinator, synthesis, merge gates, durable storage |
| `compute-node` | Multi-core CPU, optional discrete GPU (detected at runtime) | Parallel builds, automated test suites, GPU workloads |
| `handheld-node` | Compact APU, touch/gamepad display, Wayland compositor | Compact UX checks, Wayland/input validation, monitoring |

---

## 4. Zero-Token CLI Reference

All probes enforce bounded timeouts (`ConnectTimeout=2`, explicit `set -euo pipefail`, zero error suppression).

### Discovery, Execution & SSH Multiplexing
```bash
knot status                                          # Live reachability, IP, ping, KVM state
knot resolve <node_id> [port] [--proxy]              # 3-tier resolution (cache -> mDNS -> ARP/hint)
knot exec -P --timeout 30 --all "<command>"          # Parallel zero-token broadcast execution
knot socket <status|cleanup>                         # Inspect or prune ~/.cache/knot/ssh/cm_%C sockets
```

### Fleet Sync, Updates & Diagnostics
```bash
knot sync --dev [--all|<node_id>]                    # Sync manifests, trust, and dev skill symlinks
knot update --dev [--all|<node_id>]                  # Roll out dev updates without dropping active KVM
knot doctor [local|<node_id>|--all] [--repair]       # Diagnose mesh, KVM, display, and portal health
knot auth <status|list|switch|login|import|remove|sync>  # Manage shared authentication profiles
knot quota [node|--all] [watch|live]                 # View live 5h/weekly Gemini 4 quota matrix
```

### Display, Topology, Nodes & Worktrees
```bash
knot display <status|extend|stop|toggle-kvm|vmon>    # Manage virtual monitors and KVM display links
knot topology <show|align-internal|link|unlink|remove|set-anchor>  # Inspect or mutate KVM layout
knot node <list|rename|remove>                       # Inspect, rename, or remove swarm nodes
knot offboard <node_id> [--purge-remote]             # Decommission a node cleanly from active swarm
knot worktree <add|remove|list|normalize|provision|rebase-mesh>    # Coordinate git worktrees
```

### Asynchronous Hub Tasks
```bash
knot task post "<prompt>" [--plane <role>] [--title <title>]
knot task list [status]
knot task wait <task_id> [--timeout <secs>]
```

---

## 5. Frontier Multi-Agent Execution

Use **Gemini 4** frontier models across coordinated roles (configured dynamically via Hub `/swarm/models`):

- **Primary / Coordinator**: `gemini-4-neon-high` (or `gemini-4-neon-xhigh` for hardest synthesis; `gemini-4-neon-medium` for routine steps)
- **Deep Architecture**: `gemini-4-carbon-high`
- **Fast / Parallel Throughput**: `gemini-helium-high`, `gemini-helium-medium`, `gemini-4-hydrogen-high`

Coordination surfaces:

1. **Interactive Campaigns (Antigravity Native)**: Delegate via `/swarm` with disjoint file ownership and built-in `specialist-roles` playbooks (`agyis agents prompt <role>`). Do not create custom `.agents/agents/*.md` files.
2. **Headless Mesh Dispatch**: Post asynchronous work to Hub (`:4242`) via `knot task post --plane <role>`, then monitor with `knot task list` / `knot task wait`.
3. **Rule 5 Escalation**: If a credential, hardware link, or upstream dependency fails, stop immediately and report raw diagnostics rather than building silent workarounds.

> Install and refresh this skill globally (`~/.gemini/config/skills/knot-mesh`) via `knot sync --dev` or `knot update --dev`.
