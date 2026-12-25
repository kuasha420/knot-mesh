---
name: mesh-ops
description: >-
  Standardized Knot hardware mesh coordination runbook for multi-node topology inspection,
  3-tier dynamic node resolution, SSH ControlMaster multiplexing, remote execution,
  and state synchronization across Anchor, compute, and handheld nodes.
---
<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Arafat Zahan (@kuasha420) -->

# Knot Mesh Operations: Fleet Coordination & Connectivity Runbook

Standardized runbooks for Knot hardware mesh coordination, 3-tier dynamic node resolution, OpenSSH ControlMaster multiplexing, zero-token remote execution, and cross-node state synchronization.

## Table of Contents
1. [Dynamic Node Discovery and Topology Inspection](#1-dynamic-node-discovery-and-topology-inspection)
2. [SSH Multiplexing and ControlMaster Management](#2-ssh-multiplexing-and-controlmaster-management)
3. [Remote Execution and Diagnostics](#3-remote-execution-and-diagnostics)
4. [Cross-Strand State Synchronization](#4-cross-strand-state-synchronization)

---

## 1. Dynamic Node Discovery and Topology Inspection

### Invariant: Bounded Timeouts on Mesh Probes
All remote probes must enforce strict network timeouts (`ConnectTimeout=2`, bounded ping count `-c 2`) to prevent hung agent turns when nodes are asleep or off-mesh.

### 1.1 Knot Fleet Roles
Roles are assigned dynamically in `~/.config/knot/swarms/<swarm_id>/nodes/`:
- **`anchor` (Anchor Architect)**: Primary workstation, storage hub, Knot Hub TLS authority (`:4242`).
- **`compute-node` (Compute Worker)**: Secondary workstation or laptop strand, parallel build/test executor, optional GPU acceleration.
- **`handheld-node` (Handheld Controller)**: Compact portable strand, Wayland display/input testbed, optional telemetry HUD.

### 1.2 3-Tier Mesh Resolution & Liveness Probes
Knot resolves peer addresses directly without external VPN overlays using the 3-tier hierarchy (Lease Cache $\to$ mDNS `.local` $\to$ Manifest IP Hint & MAC ARP Scan):
```bash
# Consolidated fleet status and reachability
knot status

# Resolve a specific node ID across all 3 tiers (exits 0 with IP on stdout)
knot resolve <target_node>

# Resolve and validate SSH port readiness for ProxyCommand
knot resolve <target_node> 22 --proxy
```

### 1.3 Rapid Strand Liveness Check
Quickly test SSH reachability without interactive authentication prompts:
```bash
# Fast batch liveness probe (exits 0 if reachable, non-zero if offline)
ssh -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=accept-new <target_node> "echo OK"
```

---

## 2. SSH Multiplexing and ControlMaster Management

### Invariant: 108-Byte Socket Path Safety (`~/.cache/knot/ssh/cm_%C`)
Knot stores OpenSSH `ControlMaster` sockets under `~/.cache/knot/ssh/cm_%C` (using SHA-1 hash `%C` to stay safely under Linux's 108-byte `sockaddr_un.sun_path` limit).

### 2.1 ControlMaster Inspection via Knot CLI
```bash
# List active ControlMaster sockets and health
knot socket status

# Test target node reachability through active socket
ssh -O check <target_node> && echo "Socket active" || ( [ $? -eq 255 ] && echo "No active socket" )
```

### 2.2 Socket Cleanup
Prune dead or hung connection sockets:
```bash
# Graceful single-target socket exit
ssh -O check <target_node> && ssh -O exit <target_node> || [ $? -eq 255 ]

# Fleet-wide socket cleanup via Knot CLI
knot socket cleanup
```

---

## 3. Remote Execution and Diagnostics

### 3.1 Zero-Token Remote Execution
Run deterministic commands on one or all nodes without burning target LLM tokens:
```bash
# Single target
knot exec <target_node> "<command>"

# Parallel fleet-wide execution with bounded timeout
knot exec -P --timeout 30 --all "<command>"
```

### 3.2 Fleet Health & Telemetry Ledger
Run multi-component diagnostics or emit a deterministic JSON cluster ledger:
```bash
# Local or fleet diagnostics
knot doctor local
knot doctor --all

# Machine-readable telemetry ledger
knot ledger generate --json
```

---

## 4. Cross-Strand State Synchronization

### 4.1 Knot Config & Codebase Synchronization
```bash
# Synchronize manifests, topology, and SSH trust across all strands
knot sync --all

# In dev installations, heal worktree symlinks, global skills, and hooks
knot sync --dev --all

# Fast-forward git pull across dev fleet (without interrupting active KVM)
knot update --dev --all
```

### 4.2 Safe Arbitrary Directory Sync
When transferring scratch trees without clobbering local secrets:
```bash
rsync -azP --delete \
    --exclude=".env" \
    --exclude=".git" \
    --exclude="data/*.db" \
    --exclude="__pycache__" \
    ./ <target_node>:/path/to/target/dir/
```

### 4.3 KDE Connect Local Notification Dispatch
Send non-intrusive operator alerts to nearby paired devices:
```bash
# List available paired KDE Connect devices
kdeconnect-cli --list-available

# Send notification ping to paired device
kdeconnect-cli --device <device_id> --ping-msg "Knot Swarm Phase Complete"
```
