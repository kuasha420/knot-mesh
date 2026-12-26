# Knot Mesh

[![Platform: Arch Linux / EndeavourOS](https://img.shields.io/badge/Platform-Arch%20Linux%20%7C%20EndeavourOS-1793d1.svg?style=flat-square&logo=arch-linux)](https://archlinux.org)
[![Desktop: KDE Plasma 6 Wayland](https://img.shields.io/badge/Desktop-KDE%20Plasma%206%20Wayland-1d99f3.svg?style=flat-square&logo=kde)](https://kde.org/plasma-desktop/)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg?style=flat-square)](LICENSE)
[![Release: v1.0.0--rc6](https://img.shields.io/badge/Release-v1.0.0--rc6-blue.svg?style=flat-square)](#)

> **Layer 1/2 Physical Desktop, Wayland KVM, Display & LAN Mesh for Arch Linux & KDE Plasma 6 Wayland.**  
> Weave multiple Linux workstations, roaming laptops, and handheld PCs into a unified physical workspace substrate — then bridge directly into [`agyis-harness`](https://github.com/kuasha420/agyis-harness) `/fleet` for Layer 3/4 multi-host AI orchestration.

---

## Ecosystem Split: Two Clean Layers

Knot Mesh owns the **physical machine, display, input, and LAN substrate**. Multi-host AI agent orchestration lives exclusively in `agyis-harness` Ring 3 `/fleet` and `/fleet-ops`:

| Layer | Owner | Responsibilities |
| :--- | :--- | :--- |
| **Layer 1/2: Physical Mesh** | **Knot Mesh** *(this repository)* | Zero-config LAN resolution (`core/resolver.sh`), OpenSSH `ControlMaster` mesh, Wayland Deskflow KVM (`knot-deskflow` + SSH PEM fingerprint sync), virtual monitors (`vmon` / `krdpserver` + KRDC), LayerShell edge strips (`knot-stripd`), lockscreen & advisory autologin sync (`knot-autounlock` / `autologin`), KDE Connect clipboard & reconciliation, roaming shield & PAM sudo gate (`knot-guard`), fleet power (`knot shutdown`), and `knot sync --fleet` (`~/.config/agyis/fleet.json` bridge). |
| **Layer 3/4: Multi-Host AI** | **`agyis-harness`** (`/fleet`, `/fleet-ops`) | Multi-host AI agents, Fleet Board (`start` / `add` / `post` / `read` / `plan` / `land` / `kill`), `fleet_*` MCP tools, quota gating, LAN worktrees & `sync-git`, and Gate 2 landing. |

The two layers meet at a single non-destructive manifest boundary:

```bash
knot sync --fleet          # Export Knot node manifests -> ~/.config/agyis/fleet.json (0600)
agyis fleet status         # Consume the mesh directly in agyis-harness Ring 3
```

---

## Quickstart

Install Knot Mesh on your primary workstation and client devices:

```bash
curl -fsSL https://raw.githubusercontent.com/kuasha420/knot-mesh/main/install.sh | bash
```

Bootstrap an Anchor workstation:

```bash
knot-installer init --name "Home Studio" --id "home"
```

Pair laptops and handhelds into the swarm:

```bash
knot-installer invite
```

Export the physical mesh to `agyis-harness` `/fleet` (optional, for AI orchestration):

```bash
knot sync --fleet
```

---

## Physical Workspace Topology

Knot compiles declarative multi-screen layouts with bidirectional edge boundaries, reciprocal fractional spans, and sub-pixel Wayland cursor routing:

```text
┌──────────────────────────────────────────────────────────────────────────────┐
│                                                                              │
│                         ANCHOR WORKSTATION (@anchor)                         │
│                         Primary Multi-Display Output                         │
│                                                                              │
└───────▲───────────────────────────▲──────────────────────────────▲───────────┘
        │ [0..25% span]             │ [25..75% span]               │ [75..100% span]
        ▼                           ▼                              ▼
┌───────────────┐           ┌───────────────┐              ┌───────────────┐
│               │           │               │              │               │
│ COMPUTE NODE  │           │ HANDHELD NODE │              │ HANDHELD NODE │
│(@compute-node)│           │(@handheld-1)  │              │(@handheld-2)  │
│  Secondary    │           │   Docked /    │              │   Docked /    │
│  Workstation  │           │  Touchscreen  │              │  Touchscreen  │
│  Left Flank   │           │  Lower Center │              │  Lower Right  │
└───────────────┘           └───────────────┘              └───────────────┘
```

---

## Core Capabilities

1. **Zero-Config LAN Resolution & SSH Multiplexing**  
   `core/resolver.sh` resolves canonical node IDs across lease cache, mDNS, declarative IP hints, and hardware MAC ARP scans. Persistent OpenSSH `ControlMaster` sockets (`~/.cache/knot/ssh/cm_%C`) keep `knot exec -P` deterministic and sub-second.

2. **Wayland-Native Spatial KVM (`knot-deskflow`)**  
   Move your mouse and keyboard fluidly across physical machines via Deskflow, a custom C `libportal` InputCapture persistence shim (`libinputcapture-persist.so`), and direct SSH-based Deskflow TLS PEM (`~/.config/Deskflow/tls/deskflow.pem`) fingerprint verification.

3. **Virtual Monitor Fabric (`knot display`)**  
   Expand the Anchor desktop onto docked handhelds or secondary laptops via KWin Wayland headless outputs, `krdpserver`, and fullscreen KRDC with automated FreeRDP port-range certificate pre-trust.

4. **Ambient Edge Strips (`knot-stripd`)**  
   Subtle PyQt6 Wayland LayerShell boundary indicators glow along active screen edges and flash directional cues when the cursor crosses between physical machines.

5. **Unified Clipboard, Lockscreen Sync & Power**  
   Autonomous KDE Connect pairing and clipboard reconciliation (`knot clip`, `knot kdeconnect`), non-destructive advisory autologin and DPMS wake/unlock (`knot-autounlock`, `knot autologin`), and coordinated fleet shutdown/reboot (`knot shutdown`).

6. **Roaming Shield & Dynamic PAM Sudo Gates (`knot-guard`)**  
   Continuously verifies router BSSIDs and default gateway MACs. On trusted home/office networks, passwordless `sudo` is gated by real-time CIDR validation; on untrusted Wi-Fi, KVM isolates cleanly into Standalone Mode.

7. **Single-Source Agent Skill**  
   [`runtime/skills/knot-mesh/SKILL.md`](runtime/skills/knot-mesh/SKILL.md) is symlinked globally to `~/.gemini/config/skills/knot-mesh` by `knot sync --dev` / `knot update --dev` so agents can operate the Layer 1/2 substrate with zero boilerplate.

---

## Documentation Suite

- **[Getting Started Guide](docs/GETTING_STARTED.md)**: Zero-to-mesh setup, Anchor bootstrap, Strand pairing, and `fleet.json` export.
- **[System Architecture](ARCHITECTURE.md)**: Two-layer ecosystem split, pure-SSH trust & Deskflow PEM sync, InputCapture shim, 3-tier resolver, virtual monitors, and PSL Gold Standard.
- **[CLI Reference Manual](docs/CLI_REFERENCE.md)**: Complete command reference for `knot` and `knot-installer`.
- **[Firewall & Ports](docs/FIREWALL.md)**: Subnet-scoped port requirements (`22`, `24800`, `5353`, `1714–1764`, `5900–5950`) and UFW/firewalld/nftables rules.
- **[Operational Skill](runtime/skills/knot-mesh/SKILL.md)**: Compact agent runbook for zero-token physical mesh commands and `agyis fleet` handoff.

---

## License

Released under the [MIT License](LICENSE). Copyright (c) 2026 kuasha420.
