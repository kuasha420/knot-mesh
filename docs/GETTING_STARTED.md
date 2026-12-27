<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Arafat Zahan (@kuasha420) -->
<!-- Corporate Stewardship & Infrastructure: Purrfect Software Limited (PSL) -->
<!-- Governed by: ICARO-42/b Ordinance (Company-Supported Personal IP Framework) -->

# Getting Started with Knot Mesh

### **Go from separate Arch Linux machines to one seamless desk in five minutes.**

**Target Audience**: Arch Linux, EndeavourOS, and SteamOS Users Building a Multi-Device Wayland Desk  
**Ecosystem**: Part of the **Agyis** ecosystem — physical hardware fabric for **[Agyis Harness](https://github.com/kuasha420/agyis-harness)** `/fleet`.

This guide walks you through installing **Knot Mesh**, pairing your desktop, laptop, and handheld on KDE Plasma 6 Wayland, testing KVM/clipboard/virtual displays, and optionally exporting your machines into **Agyis Harness** `/fleet`.

---

## Table of Contents

- [How Node Roles Work](#how-node-roles-work)
- [Before You Start](#before-you-start)
- [Step 1: Install Knot Mesh](#step-1-install-knot-mesh)
- [Step 2: Set Up Your Anchor Desktop](#step-2-set-up-your-anchor-desktop)
- [Step 3: Pair Your Laptops & Handhelds (Strands)](#step-3-pair-your-laptops--handhelds-strands)
- [Step 4: Match Your Physical Desk Layout](#step-4-match-your-physical-desk-layout)
- [Step 5: Verify Health, Clipboard & Virtual Monitors](#step-5-verify-health-clipboard--virtual-monitors)
- [Step 6: Connect to Agyis Harness `/fleet` (Optional)](#step-6-connect-to-agyis-harness-fleet-optional)
- [Common Day-One Questions](#common-day-one-questions)
- [Next Steps](#next-steps)

---

## How Node Roles Work

Every machine in a Knot desk has one simple role:

1. **Anchor** *(your home-base workstation)*:
   - Usually your stationary desktop with your main keyboard and mouse.
   - Runs the Deskflow KVM server (`24800/tcp`) and holds the single source of truth for screen layout (`topology.json`), node manifests, and the Deskflow TLS certificate.
   - Pushes updates and certificates to other machines over key-authenticated SSH.

2. **Strand** *(your roaming laptops & handhelds)*:
   - Connects automatically to your Anchor over LAN or Wi-Fi whenever you are on your trusted network.
   - Watches your router's physical hardware identity via `knot-guard` — so when you take your laptop to a café or hotel, it automatically isolates into Standalone Mode and stops KVM/passwordless `sudo`.

3. **Headless** *(optional compute box without monitors)*:
   - Joins zero-config LAN resolution, `ControlMaster` SSH, and `agyis fleet.json` export while staying out of your Deskflow screen graph.

```text
                    ┌─────────────────────────────────────────┐
                    │         Anchor (Primary Desktop)        │
                    │  - Deskflow KVM Server (:24800/tcp)     │
                    │  - Desk Layout Compiler (topology.json) │
                    │  - Authoritative SSH & TLS Pinning      │
                    └───────────────────▲─────────────────────┘
                                        │
                 OpenSSH ControlMaster  │  Deskflow Wayland KVM
                 & TLS Fingerprint Sync │  + InputCapture Shim
                                        │
                    ┌───────────────────▼─────────────────────┐
                    │       Strand (Laptop / Handheld)        │
                    │  - Roaming Network Guard (knot-guard)   │
                    │  - Dynamic PAM Subnet Sudo Gate         │
                    │  - Optional Virtual Monitor (KRDC)      │
                    └─────────────────────────────────────────┘
```

---

## Before You Start

Make sure each machine has:

- **OS**: Arch Linux, EndeavourOS, or SteamOS 3.5+ (developer mode).
- **Desktop**: KDE Plasma 6 running a **native Wayland session** (for interactive Anchor/Strand machines).
- **Account**: A standard user account with `sudo` access.
- **Network**: All devices connected to the same trusted home or studio LAN / Wi-Fi subnet.
- **Core Packages**: `openssh`, `deskflow`, `python`, `jq`. *(For virtual monitors, install `krdp` on the Anchor and `krdc` + `freerdp` on the Strand.)*

---

## Step 1: Install Knot Mesh

Run the installer on your Anchor and each Strand:

```bash
curl -fsSL https://raw.githubusercontent.com/kuasha420/knot-mesh/main/install.sh | bash
```

Prefer an Arch package built from source?

```bash
git clone https://github.com/kuasha420/knot-mesh.git
cd knot-mesh
makepkg -si
```

This installs the `knot` and `knot-installer` CLIs, core Wayland/SSH modules, systemd user services, and the single-source `knot-mesh` operational skill.

---

## Step 2: Set Up Your Anchor Desktop

On your primary desktop, initialize your first **desk profile** (stored under `swarms/` and switched via `knot swarm switch` — distinct from AI agent `/swarm`):

```bash
knot-installer init --name "Home Studio" --id "home"
```

What `init` sets up for you:
1. **Reads your real monitors** via `kscreen-doctor` (resolution, refresh rate, scale, and layout).
2. **Pins your trusted network** using the active router's Gateway MAC, Wi-Fi SSID, and subnet CIDR (`/etc/knot/swarms.d/home.conf` and `~/.config/knot/swarms/home/swarm.conf`).
3. **Configures subnet-scoped firewall rules** for UFW or firewalld (`22`, `24800`, `5353`, `1714–1764`, `5900–5910`; pass `--skip-firewall` to manage them yourself).
4. **Links the agent skill** ([`runtime/skills/knot-mesh/SKILL.md`](../runtime/skills/knot-mesh/SKILL.md)) to `~/.gemini/config/skills/knot-mesh`.
5. **Starts core services**: `knot-deskflow.service`, `knot-stripd.service`, and `knot-guard.service`.

---

## Step 3: Pair Your Laptops & Handhelds (Strands)

On your **Anchor**, print the pure-SSH join command for your active desk:

```bash
knot-installer invite
```

On your **laptop or handheld**, run the `join` command printed by `invite`:

```bash
knot-installer join <user@anchor_host> --port <ssh_port> --swarm <swarm_id>
```

Pairing automatically:
1. Exchanges Ed25519 SSH keys between Anchor and Strand.
2. Captures the Strand's Wayland display geometry and saves its manifest in `~/.config/knot/swarms/<swarm_id>/nodes/`.
3. Copies and SHA-256-verifies the Anchor's Deskflow TLS certificate (`~/.config/Deskflow/tls/deskflow.pem`, `0600`) directly over SSH.
4. Starts `knot-deskflow.service` and `knot-guard.service`, and runs non-blocking KDE Connect discovery.

---

## Step 4: Match Your Physical Desk Layout

Tell Knot where each laptop or handheld physically sits relative to your desktop monitors:

```bash
knot topology show                                      # Preview your 2D desk map in ASCII
knot topology link <anchor_id> left <laptop_id>         # Put laptop on the left edge (auto-links return path)
knot topology link <anchor_id> below <handheld_id> --span 25-75
knot topology align-internal                            # Align multi-monitor internal geometry via KScreen
```

Apply layout changes across every machine:

```bash
knot kvm restart
```

---

## Step 5: Verify Health, Clipboard & Virtual Monitors

Confirm everything is green from your Anchor (or any Strand):

```bash
knot status                              # Shows ONLINE, ping latency, and KVM CONNECTED on every node
knot doctor --all                        # Verifies SSH, Deskflow TLS parity, portals, firewall, and services
knot exec -P --all "hostname; uptime"    # Sub-second parallel SSH check at zero AI tokens
```

*(Note: When native Deskflow is installed, `knot doctor` automatically recognizes it and skips unnecessary Flatpak portal warnings.)*

Enable unified clipboard sharing and test a virtual monitor:

```bash
# 1. Zero-interaction SSH-trusted KDE Connect pairing across all Strands
knot kdeconnect pair --all

# 2. Confirm pairings and run an end-to-end clipboard round-trip check
knot kdeconnect status --all
knot clip test --all

# 3. Copy text everywhere at once
knot clip set "Hello from Knot Mesh"

# 4. Turn a docked handheld or laptop into a fullscreen Wayland virtual monitor
knot display extend <node_id>
knot display stop <node_id>
```

---

## Step 6: Connect to Agyis Harness `/fleet` (Optional)

If you use **[Agyis Harness](https://github.com/kuasha420/agyis-harness)** to orchestrate multi-host AI agents across your machines, export your Knot desk into `~/.config/agyis/fleet.json` (`0600`):

```bash
knot sync --fleet          # Export or refresh ~/.config/agyis/fleet.json
agyis fleet status         # Confirm all physical nodes appear in Agyis Harness /fleet
```

You can also combine mesh sync and fleet export in one command (`knot sync --all --dev --fleet`). Once `fleet.json` exists, `knot sync`, `knot node rename`, and `knot offboard` keep it updated automatically while preserving custom `virtual_targets`, `hardware_tags`, `repo_roots`, and `enabled` flags.

---

## Common Day-One Questions

- **How do I lock my mouse to one screen while gaming or presenting?**  
  Run `knot kvm lock-toggle` (or bind it to a KDE shortcut). Anchor persists the lock state into `topology.json` so even a sleeping handheld stays in sync when it wakes.
- **What happens when I take my laptop to a coffee shop?**  
  `knot-guard` checks the router's Gateway MAC and Wi-Fi BSSID. Because the café network is untrusted, it drops into Standalone Mode, stops Deskflow KVM, and disables dynamic passwordless `sudo` automatically.
- **One of my secondary screens went to sleep — how do I wake it without walking over?**  
  Run `knot exec <node_id> "knot screen unlock"` (or `knot screen unlock` locally) to unlock the Wayland session and wake DPMS.
- **How do I keep a git development checkout synced across all my devices?**  
  Run `knot update --dev --all && knot sync --all --dev --fleet` from the Anchor — KVM stays connected throughout the update.

---

## Next Steps

- **[CLI Reference Manual](CLI_REFERENCE.md)**: Every `knot` and `knot-installer` subcommand and flag.
- **[Firewall & Security Guide](FIREWALL.md)**: Exact LAN ports and UFW / firewalld / nftables rules.
- **[System Architecture](../ARCHITECTURE.md)**: Deep technical specification of the physical substrate and `fleet.json` bridge.
