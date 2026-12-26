# Firewall & Network Configuration Guide

Knot Mesh uses subnet-scoped LAN sockets for OpenSSH administration, Deskflow Wayland KVM cursor routing, KDE Connect clipboard synchronization, mDNS peer discovery, and Wayland virtual monitor RDP streaming.

All rules must be **scoped strictly to your trusted local subnet** (e.g. `192.168.1.0/24`). Never expose these ports to the public internet.

---

## Table of Contents

- [Required Network Ports](#required-network-ports)
- [Security Architecture & Subnet Scoping](#security-architecture--subnet-scoping)
- [Automated Firewall Configuration](#automated-firewall-configuration)
- [Manual Configuration: UFW](#manual-configuration-ufw)
- [Manual Configuration: firewalld](#manual-configuration-firewalld)
- [Manual Configuration: nftables](#manual-configuration-nftables)
- [Verification & Diagnostics](#verification--diagnostics)

---

## Required Network Ports

| Port | Protocol | Service | Description | Direction |
| :--- | :--- | :--- | :--- | :--- |
| **22** | TCP | OpenSSH (standard) | Key-authenticated mesh administration, manifest sync, Deskflow PEM sync, and `agyis fleet` SSH | Ingress on all nodes |
| *(custom)* | TCP | OpenSSH (if configured) | Non-default `sshd` port auto-detected by `knot_detect_sshd_port` | Ingress on all nodes |
| **24800** | TCP | Deskflow KVM | Wayland mouse & keyboard multiplexing | Ingress on Anchor |
| **1714–1764** | TCP + UDP | KDE Connect | Full-mesh clipboard & notification sync | Bidirectional fleet |
| **5353** | UDP | mDNS / Avahi | Zero-config local hostname resolution | Multicast LAN |
| **5900–5910** *(5900–5950)* | TCP | Knot Virtual Monitor | Wayland virtual screen RDP stream (`krdpserver` / `krdc`). `firewall_configure` opens `5900–5910/tcp`; `firewall_verify_vmon` and FreeRDP pre-trust cover dynamic headroom up to `5950/tcp`. | Ingress on host |

---

## Security Architecture & Subnet Scoping

1. **Subnet-Scoped Ingress**: Accept mesh traffic only from your local LAN CIDR (e.g. `192.168.1.0/24`). Drop external ingress by default.
2. **Pure-SSH Key Authentication & Deskflow TLS Pinning**:
   - All remote execution, manifest sync, and virtual-monitor trust seeding run over key-authenticated OpenSSH.
   - Deskflow connections verify the Anchor's X.509 certificate fingerprint (`~/.config/Deskflow/tls/deskflow.pem`, `chmod 0600`) synced directly over SSH.
3. **Public Network Isolation (`knot-guard`)**: On untrusted Wi-Fi networks, `knot-guard` stops Deskflow KVM and revokes dynamic passwordless `sudo`, keeping roaming devices isolated even if LAN ports are probed.

---

## Automated Firewall Configuration

`core/modules/firewall.sh` detects `ufw` or `firewalld` and injects subnet-scoped rules automatically during `knot-installer init` and `knot-installer join`. Skip automatic edits with `--skip-firewall`:

```bash
knot-installer init --skip-firewall
knot-installer join <anchor_endpoint> <token> --skip-firewall
```

To apply rules manually using Knot's module:

```bash
source /usr/lib/knot-mesh/core/lib.sh
source /usr/lib/knot-mesh/core/modules/firewall.sh
firewall_configure
```

---

## Manual Configuration: UFW

```bash
# Replace with your actual local subnet CIDR (and custom SSH port if used)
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

# 5. Wayland Virtual Monitor RDP (use 5900:5950 for full dynamic port headroom)
sudo ufw insert 6 allow from "$SUBNET" to any port 5900:5950 proto tcp comment 'knot-vmon'

sudo ufw reload
```

---

## Manual Configuration: firewalld

```bash
# Replace with your actual local subnet CIDR
SUBNET="192.168.1.0/24"

# 1. Services
sudo firewall-cmd --permanent --zone=public --add-service=ssh
sudo firewall-cmd --permanent --zone=public --add-service=kdeconnect
sudo firewall-cmd --permanent --zone=public --add-service=mdns

# 2. Subnet-scoped rich rules for KVM & Virtual Monitor RDP
sudo firewall-cmd --permanent --zone=public --add-rich-rule="rule family=\"ipv4\" source address=\"$SUBNET\" port port=\"24800\" protocol=\"tcp\" accept"
sudo firewall-cmd --permanent --zone=public --add-rich-rule="rule family=\"ipv4\" source address=\"$SUBNET\" port port=\"5900-5950\" protocol=\"tcp\" accept"

sudo firewall-cmd --reload
```

---

## Manual Configuration: nftables

Add the following rules to your `inet filter input` chain in `/etc/nftables.conf`:

```text
table inet filter {
    chain input {
        type filter hook input priority filter; policy drop;

        iif "lo" accept
        ct state established,related accept

        # Knot Mesh subnet-scoped ingress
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

## Verification & Diagnostics

Run Knot's health diagnostic on the local host:

```bash
knot doctor local
```

It verifies the active firewall daemon (`ufw`, `firewalld`, or `none`), listening sockets for SSH and Deskflow KVM (`24800/tcp`), and peer reachability.

Inspect daemon rules directly:

```bash
sudo ufw status verbose
# or:
sudo firewall-cmd --list-all
```
