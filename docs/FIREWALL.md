<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Arafat Zahan (@kuasha420) -->
<!-- Corporate Stewardship & Infrastructure: Purrfect Software Limited (PSL) -->
<!-- Governed by: ICARO-42/b Ordinance (Company-Supported Personal IP Framework) -->

# Firewall & Network Security Guide

### **Subnet-scoped LAN sockets only — zero public ports, zero custom HTTP daemons.**

**Target Audience**: Linux Administrators, Security-Conscious Desktop Users, and Home-Lab Operators  
**Ecosystem**: Part of the **Agyis** ecosystem — Layer 1/2 physical hardware fabric for **[Agyis Harness](https://github.com/kuasha420/agyis-harness)** `/fleet`.

**TL;DR:** Knot Mesh never opens ports to the public internet and never runs an HTTP control server. Every socket below is strictly scoped to your trusted local LAN subnet (for example `192.168.1.0/24`), authenticated by Ed25519 SSH keys or SHA-256-pinned Deskflow TLS certificates, and automatically isolated by `knot-guard` whenever a roaming device leaves a trusted network.

---

## Table of Contents

- [Required Local Network Ports](#required-local-network-ports)
- [How Knot Protects Your Devices](#how-knot-protects-your-devices)
- [Automatic Firewall Setup](#automatic-firewall-setup)
- [Manual Rules: UFW](#manual-rules-ufw)
- [Manual Rules: firewalld](#manual-rules-firewalld)
- [Manual Rules: nftables](#manual-rules-nftables)
- [Verify Your Rules](#verify-your-rules)

---

## Required Local Network Ports

Scope every rule strictly to your trusted local subnet CIDR:

| Port | Protocol | Service | What It Does | Direction |
| :--- | :--- | :--- | :--- | :--- |
| **22** *(or custom `sshd`)* | TCP | OpenSSH | Key-authenticated mesh admin, manifest & Deskflow TLS cert sync, and `agyis fleet` SSH (auto-detected by `knot_detect_sshd_port`) | Ingress on all nodes |
| **24800** | TCP | Deskflow KVM | Wayland mouse & keyboard crossover | Ingress on Anchor |
| **1714–1764** | TCP + UDP | KDE Connect | Full-mesh clipboard & device signaling | Bidirectional on LAN |
| **5353** | UDP | mDNS / Avahi | Zero-config `.local` peer discovery | Multicast LAN |
| **5900–5910** *(5900–5950)* | TCP | Virtual Monitor | Wayland virtual screen RDP stream (`krdpserver` / `krdc`). `firewall_configure` opens `5900–5910/tcp`; `firewall_verify_vmon` and FreeRDP pre-trust support dynamic port headroom up to `5950/tcp`. | Ingress on Anchor / host |

---

## How Knot Protects Your Devices

1. **Strict Subnet Scoping**: Only accept mesh connections from your local LAN CIDR (e.g. `192.168.1.0/24`). External traffic stays dropped by default.
2. **Pure-SSH Trust & Pinned Deskflow TLS**:
   - All remote execution, topology distribution, and virtual-monitor cert seeding run over key-authenticated OpenSSH (`ControlMaster`).
   - Deskflow connections verify the Anchor's X.509 SHA-256 fingerprint (`~/.config/Deskflow/tls/deskflow.pem`, `0600`) distributed directly over SSH — no unverified trust-on-first-use prompts.
3. **Hardware-Anchored Roaming Isolation (`knot-guard`)**: On untrusted Wi-Fi networks (where the router's Gateway MAC and Wi-Fi BSSID don't match a registered swarm), `knot-guard` stops Deskflow KVM and revokes dynamic PAM passwordless `sudo` automatically.

---

## Automatic Firewall Setup

`core/modules/firewall.sh` detects `ufw` or `firewalld` and installs subnet-scoped rules automatically during `knot-installer init` and `knot-installer join`. Prefer to manage rules manually? Pass `--skip-firewall`:

```bash
knot-installer init --skip-firewall
knot-installer join <user@anchor_host> --skip-firewall
```

To re-apply Knot's firewall module directly later:

```bash
source /usr/lib/knot-mesh/core/lib.sh
source /usr/lib/knot-mesh/core/modules/firewall.sh
firewall_configure
```

---

## Manual Rules: UFW

```bash
# Replace with your actual local subnet CIDR (and custom SSH port if configured)
SUBNET="192.168.1.0/24"

# 1. OpenSSH
sudo ufw insert 1 allow from "$SUBNET" to any port 22 proto tcp comment 'knot-ssh'

# 2. mDNS multicast
sudo ufw insert 2 allow from "$SUBNET" to any port 5353 proto udp comment 'knot-mdns'

# 3. KDE Connect (TCP & UDP)
sudo ufw insert 3 allow from "$SUBNET" to any port 1714:1764 proto udp comment 'knot-kde-udp'
sudo ufw insert 4 allow from "$SUBNET" to any port 1714:1764 proto tcp comment 'knot-kde-tcp'

# 4. Deskflow KVM
sudo ufw insert 5 allow from "$SUBNET" to any port 24800 proto tcp comment 'knot-kvm'

# 5. Wayland Virtual Monitor RDP (5900:5950 covers full dynamic port headroom)
sudo ufw insert 6 allow from "$SUBNET" to any port 5900:5950 proto tcp comment 'knot-vmon'

sudo ufw reload
```

---

## Manual Rules: firewalld

```bash
# Replace with your actual local subnet CIDR
SUBNET="192.168.1.0/24"

# 1. Standard services
sudo firewall-cmd --permanent --zone=public --add-service=ssh
sudo firewall-cmd --permanent --zone=public --add-service=kdeconnect
sudo firewall-cmd --permanent --zone=public --add-service=mdns

# 2. Subnet-scoped rich rules for KVM & Virtual Monitor RDP
sudo firewall-cmd --permanent --zone=public --add-rich-rule="rule family=\"ipv4\" source address=\"$SUBNET\" port port=\"24800\" protocol=\"tcp\" accept"
sudo firewall-cmd --permanent --zone=public --add-rich-rule="rule family=\"ipv4\" source address=\"$SUBNET\" port port=\"5900-5950\" protocol=\"tcp\" accept"

sudo firewall-cmd --reload
```

---

## Manual Rules: nftables

Add these rules to your `inet filter input` chain in `/etc/nftables.conf`:

```text
table inet filter {
    chain input {
        type filter hook input priority filter; policy drop;

        iif "lo" accept
        ct state established,related accept

        # Knot Mesh subnet-scoped LAN ingress
        ip saddr 192.168.1.0/24 tcp dport { 22, 24800 } accept comment "Knot SSH & Deskflow KVM"
        ip saddr 192.168.1.0/24 tcp dport 5900-5950 accept comment "Knot Virtual Monitor RDP"
        ip saddr 192.168.1.0/24 tcp dport 1714-1764 accept comment "KDE Connect TCP"
        ip saddr 192.168.1.0/24 udp dport 1714-1764 accept comment "KDE Connect UDP"
        ip saddr 192.168.1.0/24 udp dport 5353 accept comment "mDNS Multicast"
    }
}
```

Reload rules:

```bash
sudo nft -f /etc/nftables.conf
```

---

## Verify Your Rules

Run Knot's built-in health check on the local machine:

```bash
knot doctor local
```

It checks the active firewall daemon (`ufw`, `firewalld`, or `none`), listening SSH and Deskflow KVM (`24800/tcp`) sockets, TLS fingerprint parity, and peer reachability.

Inspect firewall daemon state directly:

```bash
sudo ufw status verbose
# or:
sudo firewall-cmd --list-all
```
