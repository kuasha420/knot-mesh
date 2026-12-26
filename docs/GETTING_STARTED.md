# Getting Started with Knot Mesh

This guide walks through setting up **Knot Mesh** (Layer 1/2 Physical Desktop, Wayland KVM, Display & LAN Mesh) on Arch Linux and KDE Plasma 6 Wayland — and optionally bridging it into [`agyis-harness`](https://github.com/kuasha420/agyis-harness) `/fleet` for Layer 3/4 multi-host AI orchestration.

---

## Table of Contents

- [Overview & Node Roles](#overview--node-roles)
- [Prerequisites](#prerequisites)
- [Step 1: Install Knot Mesh](#step-1-install-knot-mesh)
- [Step 2: Bootstrap the Anchor Workstation](#step-2-bootstrap-the-anchor-workstation)
- [Step 3: Pair Strands (Laptops & Handhelds)](#step-3-pair-strands-laptops--handhelds)
- [Step 4: Configure Spatial Screen Topology](#step-4-configure-spatial-screen-topology)
- [Step 5: Verify Mesh Health & Features](#step-5-verify-mesh-health--features)
- [Step 6: Bridge into `agyis-harness` `/fleet` (Optional)](#step-6-bridge-into-agyis-harness-fleet-optional)
- [Next Steps](#next-steps)

---

## Overview & Node Roles

A Knot Mesh swarm consists of two interactive roles (plus optional headless compute nodes):

1. **Anchor**:
   - The primary stationary workstation (e.g. multi-monitor desktop).
   - Runs the **Deskflow KVM Server** (`knot-deskflow.service`) on port `24800/tcp`.
   - Holds the authoritative swarm manifests, `topology.json`, and Deskflow TLS certificate (`~/.config/Deskflow/tls/deskflow.pem`).
   - Synchronizes configuration and certificates to Strands over key-authenticated OpenSSH.

2. **Strand**:
   - Roaming or secondary machines (laptops, handheld PCs).
   - Connects to the Anchor over LAN / Wi-Fi using persistent SSH `ControlMaster` sockets and Deskflow KVM.
   - Monitors physical networks via `knot-guard.service` to switch active swarms or isolate safely in Standalone Mode on public Wi-Fi.

```text
                    ┌─────────────────────────────────────────┐
                    │          Anchor (Workstation)           │
                    │  - Deskflow Server (KVM :24800/tcp)     │
                    │  - Spatial Topology Compiler            │
                    │  - Authoritative SSH & PEM Distribution │
                    └───────────────────▲─────────────────────┘
                                        │
                 OpenSSH ControlMaster  │  Deskflow Wayland
                 & TLS Fingerprint Sync │  Input Capture Shim
                                        │
                    ┌───────────────────▼─────────────────────┐
                    │             Roaming Strand              │
                    │  - NetworkManager Dispatcher Guard      │
                    │  - Dynamic PAM Sudo Gate                │
                    │  - Wayland LayerShell Boundary Strip    │
                    └─────────────────────────────────────────┘
```

---

## Prerequisites

Ensure all machines meet these requirements:

- **Operating System**: Arch Linux, EndeavourOS, or SteamOS 3.5+ (developer mode).
- **Desktop Environment**: KDE Plasma 6 running a **native Wayland session**.
- **User Account**: Standard user with `sudo` privileges.
- **Network**: Devices reachable on the same trusted local LAN / Wi-Fi subnet.
- **Packages**: `openssh`, `deskflow`, `python`, `jq`. (For virtual monitors, install `krdp` on the host and `krdc` / `freerdp` on the client.)

---

## Step 1: Install Knot Mesh

Install on every workstation and strand:

```bash
curl -fsSL https://raw.githubusercontent.com/kuasha420/knot-mesh/main/install.sh | bash
```

Or build from source via `makepkg`:

```bash
git clone https://github.com/kuasha420/knot-mesh.git
cd knot-mesh
makepkg -si
```

This installs:
- Binaries (`knot`, `knot-installer`, `knot-autounlock`, `knot-stripd`, `knot-vmon-keepalive`, `knot-vmon-patch-krdp`) into `/usr/bin/` (package) or `~/.local/bin/` (user/dev install).
- Core modules and shims into `/usr/lib/knot-mesh/` (package) or `~/.local/share/knot-mesh/` (user install).
- Systemd user units (`knot-deskflow`, `knot-guard`, `knot-stripd`, `knot-autologin-reconcile.{service,timer}`, `knot-kdeconnect-reconcile.{service,timer}`) into `~/.config/systemd/user/`.

---

## Step 2: Bootstrap the Anchor Workstation

On your primary workstation, initialize a new swarm:

```bash
knot-installer init --name "Home Studio" --id "home"
```

### What `init` Performs
1. **Wayland Display Probing**: Queries `kscreen-doctor` for display resolution, refresh rate, scale factor, and geometry.
2. **Swarm Profile Creation**: Writes `/etc/knot/swarms.d/home.conf` and `~/.config/knot/swarms/home/swarm.conf` pinned to the active Gateway MAC, Wi-Fi SSID, and subnet CIDR.
3. **Firewall Configuration**: Opens subnet-scoped mesh ports (`22`, `24800`, `5353`, `1714–1764`, `5900–5910`) in UFW or firewalld (bypass with `--skip-firewall`).
4. **Skill Symlink**: Links [`runtime/skills/knot-mesh/SKILL.md`](../runtime/skills/knot-mesh/SKILL.md) to `~/.gemini/config/skills/knot-mesh`.
5. **Service Launch**: Enables and starts `knot-deskflow.service`, `knot-stripd.service`, and `knot-guard.service`.

---

## Step 3: Pair Strands (Laptops & Handhelds)

Generate a pairing invitation on the Anchor:

```bash
knot-installer invite
```

On the Strand, enroll into the swarm using the displayed Anchor address and token:

```bash
knot-installer join <anchor_endpoint> <token>
```

### What Pairing Configures
1. Exchanges Ed25519 SSH public keys between Anchor and Strand.
2. Captures the Strand's Wayland display geometry via `kscreen-doctor`.
3. Writes the swarm profile and node manifest under `~/.config/knot/swarms/<swarm_id>/nodes/`.
4. Synchronizes the Anchor's Deskflow TLS certificate (`~/.config/Deskflow/tls/deskflow.pem`) over SSH with SHA-256 fingerprint verification.
5. Starts `knot-deskflow.service`, `knot-stripd.service`, and `knot-guard.service`, and runs non-blocking KDE Connect reconciliation.

---

## Step 4: Configure Spatial Screen Topology

Inspect and adjust screen positions relative to the Anchor:

```bash
knot topology show                                      # Render 2D ASCII screen layout
knot topology link <anchor_id> left <strand_id>         # Place strand to the left (reciprocal auto-link)
knot topology link <anchor_id> below <handheld_id> --span 25-75
knot topology align-internal                            # Align internal displays via KScreen
```

Reload KVM across the mesh when topology changes:

```bash
knot kvm restart
```

---

## Step 5: Verify Mesh Health & Features

Run diagnostics and smoke tests from the Anchor:

```bash
knot doctor local                    # Check active swarm, SSH, Deskflow, guard, firewall, portals
knot status                          # Live reachability, latency, IP, and KVM state
knot exec -P --all "hostname; uptime"  # Zero-token parallel SSH execution across the mesh
```

Bootstrap and verify KDE Connect clipboard sharing and virtual monitors:

```bash
# 1. Zero-interaction SSH-trusted pairing across all strands
knot kdeconnect pair --all

# 2. Verify fleet-wide pairing & clipboard round-trip
knot kdeconnect status --all
knot clip test --all

# 3. Broadcast clipboard content
knot clip set "Hello from Knot Mesh"

# 4. Extend Anchor desktop onto a strand as a Wayland virtual monitor
knot display extend <node_id>
knot display stop <node_id>
```

---

## Step 6: Bridge into `agyis-harness` `/fleet` (Optional)

If you use [`agyis-harness`](https://github.com/kuasha420/agyis-harness) for multi-host AI orchestration (Fleet Board, `fleet_*` MCP tools, quota gating, LAN worktrees, Gate 2 landing), export your Knot node manifests into `~/.config/agyis/fleet.json`:

```bash
knot sync --fleet          # Non-destructive merge into ~/.config/agyis/fleet.json (0600)
agyis fleet status         # Verify nodes appear in Ring 3 /fleet
```

Once `~/.config/agyis/fleet.json` exists, subsequent `knot sync`, `knot node rename`, and `knot offboard` runs keep it automatically refreshed while preserving custom `virtual_targets`, `hardware_tags`, `repo_roots`, and `enabled` flags.

---

## Next Steps

- **[CLI Reference Manual](CLI_REFERENCE.md)**: Full command syntax and options.
- **[Firewall & Network Configuration](FIREWALL.md)**: Subnet-scoped ports and manual UFW/firewalld/nftables rules.
- **[System Architecture](../ARCHITECTURE.md)**: Deep dive into the Layer 1/2 substrate and `fleet.json` bridge.
