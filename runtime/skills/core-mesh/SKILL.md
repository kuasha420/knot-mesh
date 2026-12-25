---
name: knot-core-mesh
description: Orchestrate and execute tasks across the Knot mesh (Anchor, compute nodes, handheld nodes). Use when executing commands, verifying strand status, or deploying configs across nodes.
---

# Knot Core Mesh Skill

Allows AI agents to discover, inspect, and execute commands across any active strand in the Knot mesh.

## Capabilities

### 1. Check Mesh Status & Reachability
```bash
knot status
```
Outputs online state, active IP, network interface (Wi-Fi vs Ethernet dock), and round-trip latency for all registered nodes.

### 2. Execute Commands on a Specific Strand
```bash
knot exec <strand-id> "<command>"
```
Examples:
- `knot exec <node_id> "uptime"`
- `knot exec <node_id> "systemctl status sshd"`
- `knot exec <node_id> "sudo pacman -Syu --noconfirm"`

### 3. Broadcast Commands Across All Strands
```bash
knot exec -P --all "<command>"
```
Runs the command in parallel (`-P`) or sequence across all active strands and aggregates output.

### 4. Dynamic Node Resolution
```bash
knot resolve <strand-id> [port]
```
Resolves the current reachable IP of any strand across the 3-tier hierarchy (lease cache -> mDNS -> IP hint / MAC ARP scan).
