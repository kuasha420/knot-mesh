---
name: knot-mesh
description: >-
  Operate a Knot Mesh Layer 1/2 physical substrate: zero-config LAN resolution,
  SSH ControlMaster mesh, Wayland Deskflow KVM, virtual monitors, edge strips,
  KDE Connect clipboard, advisory autologin/autounlock, roaming shield, fleet
  power, and the ~/.config/agyis/fleet.json bridge into agyis-harness /fleet.
---
<!-- SPDX-License-Identifier: MIT -->

# Knot Mesh Skill (Layer 1/2 Physical Substrate)

Compact runbook for operating physical machines, displays, KVM input, clipboard, and LAN connectivity. For **Layer 3/4 multi-host AI orchestration** (agents, Fleet Board, `fleet_*` MCP tools, quota gating, LAN worktrees, Gate 2 landing), use `agyis-harness` `/fleet` and `/fleet-ops`.

---

## 1. Two-Layer Split

| Layer | Surface | Use When |
| :--- | :--- | :--- |
| **Layer 1/2 — Physical Mesh** | `knot` CLI (0 tokens) | LAN resolution, SSH exec, Deskflow KVM, virtual monitors, edge strips, KDE Connect clipboard, lockscreen/autologin, roaming guard, power |
| **Layer 3/4 — Multi-Host AI** | `agyis fleet` / `/fleet` | Multi-host AI agents, Fleet Board, quota checks, `sync-git` / worktrees, Gate 2 landing |

Bridge Knot node manifests into `agyis-harness` Ring 3 whenever topology or membership changes:

```bash
knot sync --fleet          # Non-destructive merge -> ~/.config/agyis/fleet.json (0600)
agyis fleet status         # Inspect nodes in agyis-harness /fleet
```

---

## 2. Dynamic Node Identities

Node names, IPs, and roles load dynamically from `~/.config/knot/swarms/<swarm_id>/nodes/` — never hardcode hostnames, usernames, or private IPs.

| Role | Responsibility |
| :--- | :--- |
| `anchor` | Primary desktop; hosts Deskflow KVM server (`:24800/tcp`), compiles `topology.json`, distributes SSH keys & Deskflow PEM |
| `strand` | Secondary laptop or handheld; runs Deskflow client, `knot-guard`, and optional KRDC virtual monitor |
| `headless` | Compute node without display outputs; included in SSH/LAN mesh and `fleet.json`, omitted from KVM graph |

---

## 3. Zero-Token CLI Reference

All shell workflows enforce `set -euo pipefail`, bounded timeouts (`ConnectTimeout=2`), and zero error swallowing (no `2>/dev/null`, `|| true`, or `|| :`).

### Discovery, Execution & SSH Multiplexing
```bash
knot status                                          # Active swarm, IPs, latency, KVM state
knot resolve <node_id> [port] [--proxy]              # 3-tier resolution (cache -> mDNS -> hint/ARP)
knot exec -P --timeout 30 --all "<command>"          # Parallel zero-token SSH execution
knot socket <status|cleanup>                         # Manage ~/.cache/knot/ssh/cm_%C sockets
```

### Sync, Fleet Bridge, Updates & Health
```bash
knot sync [--all|<node_id>] [--dev] [--fleet]        # Composable: sync manifests/PEM, dev symlinks, and/or fleet.json
knot fleet-sync                                      # Standalone shorthand for `knot sync --fleet`
knot update --dev [--all|<node_id>]                  # Fast-forward git pull without dropping KVM
knot doctor [local|<node_id>|--all] [--repair]       # Diagnose mesh, SSH, KVM, display, guard & firewall
knot swarm switch <swarm_id>                         # Switch active swarm profile & recompile KVM
```

### KVM, Displays, Clipboard, Sessions & Power
```bash
knot kvm <status|restart|lock|unlock|lock-toggle>    # Control Wayland Deskflow KVM
knot display <status|extend|stop|toggle-kvm|vmon>    # Manage krdpserver/KRDC virtual monitors & KVM mute
knot topology <show|link|unlink|remove|set-anchor|align-internal>
knot kdeconnect <status|sync|pair|reconcile|share|sync-clipboard|test-clipboard|prune-stale>
knot clip <sync|test|get|set>                        # Unified Wayland/Klipper mesh clipboard
knot screen <status|unlock|lock|login>               # Control session lock/wake (DPMS)
knot autologin <status|check|doctor|reconcile|local> # Non-destructive advisory autologin
knot node <list|rename|remove>                       # Node lifecycle (auto-updates fleet.json if present)
knot offboard <node_id> [--purge-remote]             # Decommission node cleanly
knot shutdown [--all|<node>] [--reboot|--cancel|status] # Coordinated fleet power control
knot color [<node_id>] [--hex-only|--json]           # Per-node WCAG accent colors for knot-stripd
```

---

## 4. Escalation Rule (PSL Rule 5)

If an SSH link, Deskflow TLS fingerprint, Wayland portal, or firewall rule fails, stop immediately and report the raw diagnostic from `knot doctor` or stderr instead of building silent workarounds.

> Install/refresh this skill globally (`~/.gemini/config/skills/knot-mesh`) via `knot sync --dev` or `knot update --dev`.
