<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Arafat Zahan (@kuasha420) -->
<!-- Corporate Stewardship & Infrastructure: Purrfect Software Limited (PSL) -->
<!-- Governed by: ICARO-42/b Ordinance (Company-Supported Personal IP Framework) -->

# Knot Mesh CLI Reference Manual

### **Every physical mesh command, flag, and exit code in one place.**

**Target Audience**: Daily Terminal Users, Automation Scripts, and Multi-Host Fleet Pilots  
**Ecosystem**: Part of the **Agyis** ecosystem — physical hardware fabric for **[Agyis Harness](https://github.com/kuasha420/agyis-harness)** `/fleet`.

Complete command-line reference for `knot` (daily physical mesh orchestrator) and `knot-installer` (initial setup, pairing, and lifecycle utility).

> **Looking for Multi-Host AI Commands?** Multi-host AI agents, Fleet Board coordination, `fleet_*` MCP tools, quota gating, LAN worktrees, and GPG-signed local branch landing live in **[Agyis Harness](https://github.com/kuasha420/agyis-harness)** (`/fleet`, `/fleet-ops`). Run `knot sync --fleet` to export this desk into `~/.config/agyis/fleet.json`, then use `agyis fleet <command>`.

---

## Table of Contents

- [Global Environment Variables](#global-environment-variables)
- [Strict Failure Transparency (Zero Error Swallowing)](#strict-failure-transparency-zero-error-swallowing)
- [1. Core Mesh & Fleet Bridge Commands](#1-core-mesh--fleet-bridge-commands)
  - [knot status](#knot-status)
  - [knot doctor](#knot-doctor)
  - [knot sync](#knot-sync)
  - [knot fleet-sync](#knot-fleet-sync)
  - [knot update](#knot-update)
  - [knot resolve](#knot-resolve)
  - [knot socket](#knot-socket)
  - [knot exec](#knot-exec)
  - [knot node](#knot-node)
  - [knot offboard](#knot-offboard)
  - [knot onboard](#knot-onboard)
  - [knot swarm switch](#knot-swarm-switch)
  - [knot shutdown](#knot-shutdown)
- [2. Physical Desktop, KVM & Display Commands](#2-physical-desktop-kvm--display-commands)
  - [knot kvm](#knot-kvm)
  - [knot screen](#knot-screen)
  - [knot autologin](#knot-autologin)
  - [knot kdeconnect](#knot-kdeconnect)
  - [knot clip](#knot-clip)
  - [knot display](#knot-display)
  - [knot topology](#knot-topology)
  - [knot color / knot palette](#knot-color--knot-palette)
- [3. Multi-Host AI (`agyis fleet`)](#3-multi-host-ai-agyis-fleet)
- [4. `knot-installer` — Onboarding & Lifecycle CLI](#4-knot-installer--onboarding--lifecycle-cli)
  - [knot-installer init](#knot-installer-init)
  - [knot-installer invite](#knot-installer-invite)
  - [knot-installer join](#knot-installer-join)
  - [knot-installer doctor](#knot-installer-doctor)
  - [knot-installer update](#knot-installer-update)
  - [knot-installer uninstall](#knot-installer-uninstall)

---

## Global Environment Variables

| Variable | Description | Default |
| :--- | :--- | :--- |
| `KNOT_ACTIVE_SWARM` | Explicitly overrides the active desk profile (stored under `swarms/`, distinct from AI agent `/swarm`) for the shell session. | Read from `/run/knot/active_swarm` or `~/.local/state/knot/active_swarm` |
| `KNOT_RUNTIME_DIR` | Directory containing runtime fences, sockets, and transient PID files. | `/run/knot` |
| `KNOT_VERSION` | Knot release version override. | Read from [`VERSION`](../VERSION) |
| `KNOT_TEST_MODE` | If set (`1`), bypasses graphical prompts and system modifications. | Empty |
| `KNOT_DEBUG` | Enables verbose diagnostic traces on `stderr` if set (`1`). | Empty |
| `AGYIS_FLEET_MANIFEST` | Target path for the `knot sync --fleet` JSON bridge. | `~/.config/agyis/fleet.json` |

---

## Strict Failure Transparency (Zero Error Swallowing)

All Knot Mesh CLI utilities, daemons, and tests enforce strict failure transparency:
- **Zero Error Swallowing**: `2>/dev/null`, `&>/dev/null`, `>/dev/null 2>&1`, `|| true`, and `|| :` are permanently banned.
- **Exit Codes**:
  - `0`: Operation succeeded; target is healthy and operational.
  - `1`: Operational failure, health check violation, or unreachable peer.
  - `2`: Invalid CLI syntax or unknown arguments.
- **Log Prefixes**: `[✓]` success, `[•]` informational, `[!]` warning (`stderr`), `[✗]` error (`stderr`).
- **Automated Gate**: Verified continuously by `tests/test_psl_integrity.sh`.

---

## 1. Core Mesh & Fleet Bridge Commands

### `knot status`
Displays live mesh telemetry: active swarm profile, local node identity, reachability, ping latency, resolved IP, and Deskflow KVM status. On local Strands (`127.0.0.1`), KVM status matches local non-loopback LAN IPs and established `:24800` sockets against the Anchor so every node reports accurate `CONNECTED` state.

```bash
knot status
```

### `knot doctor`
Multi-tier health audit covering systemd units, network interfaces, SSH keys, Wayland portals, Deskflow KVM, virtual monitors, and KDE Connect pairings. Automatically recognizes native Deskflow installs and skips Flatpak portal checks unless Flatpak Deskflow is present.

```bash
knot doctor local                  # Diagnose local workstation only
knot doctor <node_id>              # Remotely diagnose a specific node
knot doctor --all                  # Fleet-wide diagnosis across active nodes
knot doctor --repair               # Diagnose and run automated repairs
```

Checks:
1. Active swarm profile validity (`/etc/knot/swarms.d` or `~/.config/knot/swarms`).
2. Network & ports: OpenSSH and Deskflow KVM (`24800/tcp`), plus virtual monitor rules (`5900–5950/tcp`).
3. Display manager & Wayland portal readiness for advisory autounlock (and Flatpak `kde-authorized` permissions when Flatpak Deskflow is used).
4. Systemd user services: `knot-deskflow`, `knot-stripd`, `knot-guard`, reconcile timers.
5. Bidirectional Ed25519 SSH key mesh and Deskflow TLS fingerprint parity.

### `knot sync`
Synchronizes declarative swarm manifests, Deskflow TLS certificates, screen topologies, dev skill symlinks, and the `agyis` `fleet.json` bridge over SSH. Flags compose cleanly (for example, `knot sync --all --dev --fleet` runs the full mesh dev sync first and exports `fleet.json` at the end).

```bash
knot sync                          # Standalone sync: pull manifests/topology from Anchor
knot sync <node_id>                # Anchor mode: push config & Deskflow PEM to a Strand
knot sync --all                    # Anchor mode: push across all active Strands
knot sync --fleet                  # Standalone export: write ~/.config/agyis/fleet.json (0600)
knot sync --dev                    # Dev mode: heal local symlinks & runtime/skills/knot-mesh link
knot sync --all --dev --fleet      # Full dev sync across all Strands + fleet.json export
knot sync --dev <node_id>          # Dev mode: heal dev environment on a specific Strand
```

- **`--fleet`**: Runs `swarm_sync_export_agyis_fleet()` using atomic temp-file writes (`chmod 0600`). Maps each node manifest (supporting both dict-typed and list-typed `capabilities`) to `agyis` `fleet.json` fields (`alias`, `ssh_host`, `role`, `hardware_tags`, `is_local`, `enabled`, `repo_roots`) while preserving existing `virtual_targets`, custom `hardware_tags`, `repo_roots`, and `enabled` flags. Also refreshes automatically at the end of `knot sync` whenever `${AGYIS_FLEET_MANIFEST:-$HOME/.config/agyis/fleet.json}` already exists.
- **`--dev`**: Marks `~/.config/knot/install_type` as `dev`, heals `~/.local/bin/*` symlinks to the active checkout, symlinks `~/.gemini/config/skills/knot-mesh`, prunes dangling skill symlinks, and leaves external Antigravity user preferences untouched.
- **`--force-prod` / `--force-dev`**: Override dev/prod safety lockouts.

### `knot fleet-sync`
Direct shorthand for `knot sync --fleet`.

```bash
knot fleet-sync
```

### `knot update`
Swarm-wide binary and core module updater (release tarball or dev `git pull --ff-only`).

```bash
# Release Mode
knot update                        # Update local node from GitHub release
knot update --all [-f]             # Roll out release update across all active Strands
knot update <node_id> [-f]         # Roll out release update to a specific Strand

# Development Mode (Git Mesh)
knot update --dev                  # Fast-forward pull locally, heal symlinks & restart knot-stripd
knot update --dev --all            # Fleet-wide dev pull, symlink audit & status reconciliation
knot update --dev <node_id>        # Update a specific Strand via git pull
```

- **KVM Resilience**: Updates never restart `knot-deskflow.service` or interrupt active input/display sessions.
- **Safety Lockouts**: Production `knot update` refuses to overwrite a `dev` checkout; pass `--force-prod` / `--force-dev` only when intended.

### `knot resolve`
Resolves a canonical node ID to its reachable IP address using the 3-tier sequence: lease cache -> mDNS -> manifest IP hint -> hardware MAC ARP scan.

```bash
knot resolve <node_id> [port] [--proxy] [--swarm <id>]
```

- `--proxy`: Formats output for OpenSSH `ProxyCommand` and strictly probes TCP connectivity to the SSH port.

### `knot socket`
Manages persistent OpenSSH `ControlMaster` multiplexing sockets stored under `~/.cache/knot/ssh/cm_%C` (108-byte `sockaddr_un` safe).

```bash
knot socket status                 # List active ControlMaster sockets and health
knot socket cleanup                # Prune dead or orphaned sockets (alias: prune)
```

### `knot exec`
Executes shell commands across one or all swarm nodes via hardened SSH batch sessions with zero target LLM tokens.

```bash
knot exec [-P|--parallel] [--timeout <seconds>] [-t|-tt] <node_id|--all> <command...>
```

```bash
knot exec -P --timeout 30 --all "uname -r; uptime"
```

### `knot node`
Manages cluster node lifecycle, listing, atomic identity migration, and decommissioning (`core/modules/node.sh`).

```bash
knot node list                               # List registered nodes (alias: ls)
knot node remove <node_id> [--purge-remote]  # Decommission node from manifests & topology (aliases: rm, offboard)
knot node rename <old_id> <new_id>           # Migrate canonical node ID across manifests & topology
```

If `~/.config/agyis/fleet.json` exists, `rename` and `remove` refresh it automatically.

### `knot offboard`
Convenience alias for `knot node remove <node_id> [--purge-remote]`.

```bash
knot offboard <node_id> [--purge-remote]
```

### `knot onboard`
Enrolls the current machine into the local mesh: provisions SSH host keys, configures firewall rules, deploys user services, and runs non-blocking KDE Connect reconciliation.

```bash
knot onboard [node_id]
```

### `knot swarm switch`
Switches the active **desk profile** (alias: `use`; stored under `swarms/`, distinct from AI agent `/swarm`), recompiles Deskflow configuration for the new role/topology, and restarts `knot-deskflow.service` and `knot-stripd.service`.

```bash
knot swarm switch <swarm_id>       # e.g. home, office
```

### `knot shutdown`
Coordinates graceful service teardown and poweroff/reboot across one node or the entire mesh.

```bash
knot shutdown status               # Show pending shutdown/reboot timers
knot shutdown --all status         # Show pending timers across the desk
knot shutdown --cancel             # Cancel pending scheduled shutdown locally
knot shutdown --all --cancel       # Cancel pending timers across the desk
knot shutdown [node]               # Power off a specific node
knot shutdown [node] --reboot      # Reboot a specific node
knot shutdown --all                # Power off all Strands, then the Anchor
knot shutdown --all --reboot       # Reboot all Strands, then the Anchor
```

Flags: `-r, --reboot`, `-c, --cancel`, `-s, --show`, `-d, --delay <minutes|now>`, `-m, --msg "<message>"`, `-f, --force, -y`.

---

## 2. Physical Desktop, KVM & Display Commands

### `knot kvm`
Controls the Wayland Deskflow KVM server and client daemons. Lock transitions (`lock` / `unlock` / `lock-toggle`) persist `topology.json["locked"]` alongside local state so sleeping Strands derive the authoritative lock state when they wake.

```bash
knot kvm status                    # Display Deskflow daemon and connection state
knot kvm restart                   # Coordinated KVM restart across the swarm
knot kvm lock                      # Confine cursor to the local screen (persists topology.json)
knot kvm unlock                    # Release cursor confinement across screen edges
knot kvm lock-toggle               # Toggle cursor confinement
```

### `knot screen`
Controls Wayland screen lock states across the mesh.

```bash
knot screen status                 # Show LOCKED / UNLOCKED state
knot screen status-raw             # Machine-readable lock state for autologin checks
knot screen unlock                 # Unlock via loginctl + DPMS wake
knot screen lock                   # Lock via loginctl
knot screen login                  # Trigger session login sequence
```

### `knot autologin`
Advisory, opt-in auto-login and display manager orchestration (`core/modules/autologin.sh`). Never kills active graphical sessions or replaces display managers without explicit confirmation.

```bash
knot autologin status              # Inspect autologin readiness, session, and DM config
knot autologin check               # Non-mutating advisory compatibility check
knot autologin doctor              # Deep diagnosis of DM and autologin preconditions
knot autologin migrate-dm          # Opt-in DM migration with automatic .bak backup
knot autologin local               # Execute local advisory login/unlock sequence
knot autologin reconcile           # Reconcile autologin across reachable Strands
knot autologin fix-kwallet         # Open KDE Wallet password manager for empty password
knot autologin purge-stale         # Clean stale autologin entries
knot autologin configure-timer     # Configure knot-autologin-reconcile.timer
knot autologin <node_id>           # Trigger advisory autologin on a specific Strand
```

### `knot kdeconnect`
Manages KDE Connect mesh sync, authoritative `customDevices` reconciliation (replacing stale historical DHCP IPs with active resolved mesh peers), zero-interaction SSH-trusted pairing, and cross-node clipboard sharing (`core/modules/kdeconnect.sh`).

```bash
knot kdeconnect status [--all]                        # Discovered/paired devices & clipboard state
knot kdeconnect sync [--all]                          # Sync IP hints into customDevices & enforce plugins
knot kdeconnect pair <node_id|--all>                  # Automated SSH-trusted zero-interaction pairing
knot kdeconnect reconcile                             # Prune stale IDs, accept verified requests, re-bond peers
knot kdeconnect share --target <node_id> [<text>]     # Push text/URLs (or stdin) to target clipboard
knot kdeconnect sync-clipboard [--all|<node_id>]      # Broadcast local clipboard across paired peers
knot kdeconnect test-clipboard [--all|<node_id>]      # End-to-end clipboard round-trip check
knot kdeconnect prune-stale                           # Detect and unpair obsolete/duplicate IDs
knot kdeconnect get-clipboard                         # Read local Wayland/Klipper clipboard
knot kdeconnect set-clipboard "<payload>"             # Write local Wayland/Klipper clipboard
```

### `knot clip`
Shorthand interface for unified Wayland/Klipper mesh clipboard operations.

```bash
knot clip sync [--all|<node>]      # Broadcast local clipboard contents across paired peers
knot clip test [--all|<node>]      # End-to-end automated clipboard round-trip test
knot clip get                      # Read local clipboard
knot clip set <text...>            # Write local clipboard and sync full-mesh (supports stdin)
```

### `knot display`
Controls Wayland virtual monitor extension (`krdpserver` + KRDC) and per-node KVM mute toggling (`core/modules/vmon.sh`).

```bash
knot display status [<node_id>]       # Host/client engine status & peer virtual monitor readiness
knot display extend <node_id>         # Spawn headless KWin output & stream fullscreen to target
knot display stop [<node_id>]         # Terminate virtual monitor stream & close remote krdc
knot display toggle-kvm [<node_id>]   # Mute/unmute KVM crossover for a specific node
knot display vmon <status|start|stop> # Direct virtual monitor subcommand
```

### `knot topology`
Inspects and mutates declarative multi-screen spatial layouts (`core/modules/topology.sh`, `core/modules/topology_mutate.py`).

```bash
knot topology show                                                          # Render 2D ASCII screen layout
knot topology link <src> <dir> <dst> [--span MIN-MAX] [--target-span MIN-MAX] [--no-reciprocal] [--topology <path>]
knot topology unlink <src> <dir> [dst] [--topology <path>]                  # Remove directional screen link
knot topology remove <node> [--topology <path>]                             # Remove node from topology.json
knot topology set-anchor <node> [--topology <path>]                         # Promote node to Anchor
knot topology align-internal                                                # Align internal outputs via KScreen
knot topology guide                                                         # Output multi-display orientation guide
```

### `knot color` / `knot palette`
Derives collision-free, WCAG-compliant node accent colors for terminal cockpits and `knot-stripd` boundary strips (`core/palette.py`).

```bash
knot color [<node_id>] [--swarm <swarm_id>] [--topology <path>] [--hex-only] [--json]
knot palette [<node_id>] [options] # Exact alias for `knot color`
```

---

## 3. Multi-Host AI (`agyis fleet`)

Multi-host AI orchestration is provided by **Agyis Harness** ([`kuasha420/agyis-harness`](https://github.com/kuasha420/agyis-harness)) after running `knot sync --fleet`:

| Capability | Command (**Agyis Harness**) |
| :--- | :--- |
| Fleet node status, quota & cloud overview | `agyis fleet status` |
| Bounded remote execution | `agyis fleet exec <node> "<cmd>"` |
| Headless task dispatch & parallel fanout | `agyis fleet dispatch` / `agyis fleet fanout` / `agyis fleet wait` |
| Multi-device Fleet Board | `agyis fleet start` / `add` / `post` / `read` / `plan` / `kill` |
| Quota polling & gating | `agyis fleet quota` |
| LAN git parity & worktree sync | `agyis fleet sync-git` |
| Remote branch harvest & local GPG-signed branch landing | `agyis fleet land` / `agyis fleet harvest` |
| Multi-device keepawake & recovery | `agyis fleet keepawake` / `agyis fleet recover` |

---

## 4. `knot-installer` — Onboarding & Lifecycle CLI

Deployment utility for Anchor bootstrapping, Strand pairing, diagnostics, updates, and clean removal.

```bash
knot-installer <command> [options] [arguments...]
```

### `knot-installer init`
Initializes the current workstation as an Anchor for a new Knot Mesh swarm.

```bash
knot-installer init [--name <name>] [--id <id>] [--anchor-id <id>] \
  [--gateway-mac <mac>] [--ssid <ssid>] [--subnet <cidr>] \
  [--headless] [--skip-firewall] [--skip-skills]
```

### `knot-installer invite`
Displays pure-SSH onboarding instructions to join a Strand device to this Anchor.

```bash
knot-installer invite [--port <port>] [--swarm <id>]
```

### `knot-installer join`
Enrolls the local workstation or handheld as a Strand into an existing swarm over pure SSH.

```bash
knot-installer join <user@anchor_host> [--id <id>] [--role <strand|headless>] \
  [--port <port>] [--swarm <id>] [--skip-firewall] [--skip-skills]
```

### `knot-installer doctor`
Dispatches to `core/modules/doctor.sh`.

```bash
knot-installer doctor [arguments...]
```

### `knot-installer update`
Dispatches to `knot update`.

```bash
knot-installer update [arguments...]
```

### `knot-installer uninstall`
Stops and disables Knot user services (`knot-deskflow`, `knot-guard`, `knot-stripd`, reconcile timers) and removes `/run/knot` runtime state. Installed binaries and configuration files in `~/.config/knot` are preserved unless deleted manually.

```bash
knot-installer uninstall [-y]
```
