<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Arafat Zahan (@kuasha420) -->
<!-- Corporate Stewardship & Infrastructure: Purrfect Software Limited (PSL) -->
<!-- Governed by: ICARO-42/b Ordinance (Company-Supported Personal IP Framework) -->

# Knot Mesh (`knot-mesh`)

### **One keyboard, one mouse, one desk — across every Linux screen you own.**

[![Platform](https://img.shields.io/badge/Platform-Arch_Linux_%C2%B7_KDE_Plasma_6_Wayland-1793d1.svg)](https://archlinux.org)
[![Tests](https://img.shields.io/badge/Tests-15_Hermetic_Suites_Passing-brightgreen.svg)](tests/run_all.sh)
[![Architecture Fitness](https://img.shields.io/badge/Architecture_Fitness-100%2F100-brightgreen.svg)](ARCHITECTURE.md)
[![Ecosystem](https://img.shields.io/badge/Ecosystem-Agyis-0E7C74.svg)](https://github.com/kuasha420/agyis-harness)
[![License](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**Knot Mesh** turns your Arch Linux desktop, roaming laptop, and docked handheld into a single physical workspace — built for Linux desktop builders, multi-device tinkerers, and multi-host AI fleet pilots who want screens, input, clipboard, and SSH to just work without hardcoded IPs, broken Wayland portals, or public-Wi-Fi compromises. When you are ready to run multi-host AI agents across those same machines, one command bridges your physical mesh straight into **[Agyis Harness](https://github.com/kuasha420/agyis-harness)** `/fleet`.

> **Supported Stack**: Arch Linux / EndeavourOS / SteamOS 3.5+ · KDE Plasma 6 Wayland · Deskflow KVM · OpenSSH `ControlMaster` · KDE Connect · KRdp / KRDC · Python `>=3.12`  
> **[Getting Started](docs/GETTING_STARTED.md)** · **[CLI Reference](docs/CLI_REFERENCE.md)** · **[Firewall & Security](docs/FIREWALL.md)** · **[Architecture](ARCHITECTURE.md)** · **[Agyis Brand Kit](https://kuasha420.github.io/agyis-harness/brand/)**

---

## 60-Second Quickstart

Install Knot Mesh on your primary workstation and any laptop or handheld you want at your desk:

```bash
# 1. Install Knot Mesh on each machine
curl -fsSL https://raw.githubusercontent.com/kuasha420/knot-mesh/main/install.sh | bash

# 2. Initialize your primary desktop as the Anchor
knot-installer init --name "Home Studio" --id "home"

# 3. Pair a laptop or handheld over pure SSH (run invite on desktop, then join on the second device)
knot-installer invite
# -> On the laptop/handheld: knot-installer join <user@anchor_host> [--port <port>] [--swarm <id>]

# 4. Verify live reachability, KVM, and health across every screen
knot status
knot doctor --all
```

*Using **[Agyis Harness](https://github.com/kuasha420/agyis-harness)** for multi-host AI fleets? Export your physical machines in one command:*

```bash
knot sync --fleet          # Non-destructive merge -> ~/.config/agyis/fleet.json (0600)
agyis fleet status         # See all your machines immediately in Agyis Harness /fleet
```

---

## What Knot Solves Automatically

Multi-device Linux desks usually fail on small, infuriating edge cases. Knot handles them deterministically in the background so you stay in flow:

| What Breaks Multi-Device Linux Setups | How Knot Solves It Automatically |
| :--- | :--- |
| **DHCP IP Drift & Dead SSH Aliases** | Resolves friendly node names (`desktop`, `laptop`, `steamdeck`) automatically through lease cache → mDNS → manifest IP hint → hardware MAC ARP scan, backed by fast `ControlMaster` SSH sockets. |
| **Wayland Cursor Barriers Dying After Sleep** | Preloads a lightweight C `libportal` persistence shim (`libinputcapture-persist.so`) so Deskflow pointer barriers survive monitor sleep and portal restarts without nagging dialogs. |
| **Public Wi-Fi Exposure on Roaming Devices** | Pins every trusted desk to your router's physical Gateway MAC and Wi-Fi BSSID (`knot-guard`). Walk into a café and your laptop drops cleanly into Standalone Mode — stopping KVM and revoking passwordless `sudo`. |
| **TLS Fingerprint Mismatches & RDP Popups** | Syncs your Anchor's Deskflow TLS certificate over key-authenticated SSH with SHA-256 verification, and pre-trusts dynamic FreeRDP ports (`5900–5950`) so virtual monitors open silently fullscreen. |
| **Split Clipboards & Forgotten Lock States** | Reconciles KDE Connect peers authoritatively (`knot clip`), syncs cursor confinement through `topology.json` so sleeping handhelds never drift, and wakes/unlocks paired displays cleanly (`knot screen unlock`). |
| **Silent Shell Failures & Flaky Scripts** | Enforces strict `set -euo pipefail` with zero error swallowing (`2>/dev/null` and `|| true` are banned and gated in CI), verified across `15` hermetic suites (`bash tests/run_all.sh`). |

---

## Your Desk, One Physical Layout

Arrange laptops and handhelds along any edge of your main monitors — including fractional spans across mismatched resolutions and DPI scales — with subtle glowing edge strips (`knot-stripd`) showing exactly where your cursor crosses:

```text
┌──────────────────────────────────────────────────────────────────────────────┐
│                                                                              │
│                         PRIMARY DESKTOP (Anchor)                             │
│                        Main Monitors · Deskflow KVM                          │
│                                                                              │
└───────▲───────────────────────────▲──────────────────────────────▲───────────┘
        │ [0..25% span]             │ [25..75% span]               │ [75..100% span]
        ▼                           ▼                              ▼
┌───────────────┐           ┌───────────────┐              ┌───────────────┐
│               │           │               │              │               │
│    LAPTOP     │           │   HANDHELD    │              │   HANDHELD    │
│   (Strand)    │           │   (Strand)    │              │   (Strand)    │
│  Left Flank   │           │  Lower Center │              │  Lower Right  │
│  KVM + Clip   │           │  KVM or VMon  │              │  KVM or VMon  │
└───────────────┘           └───────────────┘              └───────────────┘
```

Need an extra monitor right now? Turn a docked handheld or laptop into a live Wayland display in one command (`knot display extend <node>`), then return it to a standalone machine when you are done (`knot display stop <node>`).

---

## Top 10 Daily Commands

| # | Command | What It Does |
| :---: | :--- | :--- |
| 1 | `knot status` | Live reachability, latency, resolved IP, and Deskflow KVM status across every node. |
| 2 | `knot doctor [--all\|local\|--repair]` | Audit SSH keys, Wayland portals, Deskflow TLS parity, firewall rules, KDE Connect, and guard services. |
| 3 | `knot sync --all [--dev] [--fleet]` | Push manifests, screen topology, and Deskflow TLS pins across Strands (and export `fleet.json` in one pass). |
| 4 | `knot update --dev --all` | Fast-forward update every machine in the mesh without dropping active KVM input. |
| 5 | `knot kvm lock-toggle` | Confine or release your cursor on the current screen (synced via `topology.json` so sleeping Strands stay aligned). |
| 6 | `knot display extend <node>` | Expand your desktop onto a handheld or laptop as a fullscreen Wayland virtual monitor (`stop` to close). |
| 7 | `knot clip sync --all` | Share your Wayland/Klipper clipboard across paired machines (or verify round-trip with `knot clip test --all`). |
| 8 | `knot topology show` | Visualize your 2D desk layout and adjust edges with `knot topology link <src> <dir> <dst>`. |
| 9 | `knot exec -P --all "<cmd>"` | Run bounded parallel SSH commands across every machine at zero AI token cost. |
| 10 | `knot shutdown --all` | Gracefully power off Strands first, then the Anchor (`--reboot` to reboot). |

Explore every flag in the **[CLI Reference Manual](docs/CLI_REFERENCE.md)**.

---

## Two Clean Layers: Physical Desk vs. Multi-Host AI

Knot Mesh deliberately stays lean and focused on your physical hardware. Multi-host AI agent sessions, shared Fleet Boards, quota gates, and worktree landing live exclusively in **[Agyis Harness](https://github.com/kuasha420/agyis-harness)**:

| Layer | Owner | What It Handles |
| :--- | :--- | :--- |
| **Physical Desk & LAN** | **Knot Mesh** *(this repo)* | Zero-config LAN resolution, `ControlMaster` SSH, Wayland Deskflow KVM + TLS pinning, virtual monitors (`krdpserver`/KRDC), edge strips (`knot-stripd`), KDE Connect clipboard, lockscreen/autologin, roaming guard & PAM sudo gate, fleet power, and `knot sync --fleet`. |
| **Multi-Host AI Orchestration** | **[Agyis Harness](https://github.com/kuasha420/agyis-harness)** (`/fleet`, `/fleet-ops`) | Multi-host AI agents, Fleet Board (`fleet_*` MCP tools), pool-aware quota gates, LAN git worktrees, and GPG-signed local branch landing. |

Because the layers meet only at `~/.config/agyis/fleet.json` (`0600`), an AI rate limit or agent crash can never freeze your mouse, drop a virtual monitor, or break your roaming network fence.

---

## Documentation by Audience

Choose the guide written for what you are doing right now:

| Audience | Start Here | What You'll Find |
| :--- | :--- | :--- |
| **Setting up your desk** | **[Getting Started Guide](docs/GETTING_STARTED.md)** | Step-by-step install, Anchor bootstrap, Strand pairing, screen layout, virtual monitors, and optional `fleet.json` bridge. |
| **Daily terminal power users** | **[CLI Reference Manual](docs/CLI_REFERENCE.md)** | Complete `knot` and `knot-installer` command syntax, environment variables, and exit codes. |
| **Security & network reviewers** | **[Firewall & Security Guide](docs/FIREWALL.md)** | Exact subnet-scoped LAN ports (`22`, `24800`, `5353`, `1714–1764`, `5900–5950`) and UFW / firewalld / nftables rules. |
| **Contributors & architects** | **[System Architecture](ARCHITECTURE.md)** · **[AGENTS.md](AGENTS.md)** | Pure-SSH trust model, InputCapture shim, roaming guard design, `fleet.json` schema contract, and strict failure-transparency engineering rules. |
| **AI agents operating the mesh** | **[Operational Skill](runtime/skills/knot-mesh/SKILL.md)** | Compact single-source runbook symlinked globally to `~/.gemini/config/skills/knot-mesh` by `knot sync --dev`. |

---

## The Agyis Ecosystem

**Knot Mesh** provides the Arch/Wayland physical hardware fabric in the broader **Agyis** ecosystem:

| Repository | Role |
| :--- | :--- |
| **[`kuasha420/agyis-harness`](https://github.com/kuasha420/agyis-harness)** | Flagship deterministic guardrail runtime, Cockpit Director, HUD, and multi-host `/fleet` orchestration for Google Antigravity™. |
| **[`agyis-labs/opencode-connector`](https://github.com/agyis-labs/opencode-connector)** | Bidirectional Antigravity and OpenCode SQLite and MCP bridge. |
| **[`agyis-labs/opencode-zero`](https://github.com/agyis-labs/opencode-zero)** | `$0`-first open-weight workspace across 35 providers. |
| **[`agyis-labs/skills`](https://github.com/agyis-labs/skills)** | Pure-POSIX gatekeeper skills (`agentskills.io` v1.0) for 75+ coding clients. |
| **[`kuasha420/knot-mesh`](https://github.com/kuasha420/knot-mesh)** | Arch/Wayland spatial KVM and multi-host hardware fabric *(this repository)*. |

---

<details>
<summary><strong>Security, Privacy & Verification Guarantees</strong></summary>

- **Zero Public Ports & Pure-SSH Trust**: Knot never runs a custom HTTP control plane or exposes ports beyond your trusted local LAN subnet. Manifests, topologies, and Deskflow TLS certificates move strictly over key-authenticated OpenSSH.
- **Hardware-Anchored Roaming Isolation**: `knot-guard` identifies trusted networks by default Gateway MAC and Wi-Fi BSSID (never just SSID or IP), uses immutable session birth keys to avoid idle `sudo` wakeups on handheld batteries, and revokes dynamic PAM passwordless `sudo` the moment you leave a trusted network.
- **Zero Telemetry**: Everything stays 100% local on your LAN.
- **Verified Automatically**: `bash tests/run_all.sh` runs **15 hermetic test suites** (`test_psl_integrity.sh` zero-error-swallowing + AST gate, `21` `pytest` tests, and `13` isolated bash contract suites), passing Architecture Fitness (`agyis audit aff --tests`) at **`100.0/100`** and `agyis verify --anti-synthetic` with `0` warnings. Cloud remote-agent environment config lives in [`.agents/environment.json`](.agents/environment.json).

</details>

---

## License & Stewardship

Released under the **[MIT License](LICENSE)** under the **Company-Supported Personal IP (CSP-IP) Framework**.  
Copyright © 2026 Arafat Zahan (`@kuasha420`) · Corporate Stewardship & Infrastructure: **Purrfect Software Limited (PSL)** · Governed by: **ICARO-42/b Ordinance**.

*Google Antigravity™ is a trademark of Google LLC. Knot Mesh and the Agyis ecosystem are independent open-source projects and are not affiliated with, endorsed by, or sponsored by Google LLC.*
