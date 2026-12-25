# Swarm Operations & Roaming Guide 🪢🌐

This manual details multi-tenant swarm management, automated hardware network fencing, roaming security guards, and distributed fleet operations across the Knot Mesh.

---

## Table of Contents

- [Declarative Swarm Architecture](#declarative-swarm-architecture)
- [Swarm Profile Structure](#swarm-profile-structure)
- [Network Roaming & Hardware Fencing](#network-roaming--hardware-fencing)
- [Knot Guard & Standalone Mode](#knot-guard--standalone-mode)
- [Switching Active Swarms](#switching-active-swarms)
- [Dynamic PAM Sudo Gate](#dynamic-pam-sudo-gate)
- [Antigravity Multi-Agent Orchestration](#antigravity-multi-agent-orchestration)
- [Fleet Operations & Maintenance](#fleet-operations--maintenance)
- [Power & Sleep Coordination](#power--sleep-coordination)

---

## Declarative Swarm Architecture

Knot Mesh isolates workstations into distinct, self-contained **swarms** (such as `home`, `office`, or `lab`).

Each swarm defines:
- An **Anchor** workstation that hosts the local Hub and coordinates KVM cursor routing.
- A set of **Strand** nodes enrolled via cryptographic pairing tokens.
- A **Network Fence** defined by Wi-Fi SSIDs, default gateway BSSIDs/MAC addresses, and IP CIDR subnets.
- A spatial screen layout (`topology.json`) defining physical screen adjacency.

Swarm configurations are stored across two complementary locations:
1. **User Scope**: `~/.config/knot/swarms/<swarm_id>/` (contains `swarm.conf`, `topology.json`, and `nodes/*.json`).
2. **System Scope**: `/etc/knot/swarms.d/<swarm_id>.conf` (used by systemd daemons and PAM security modules).

---

## Swarm Profile Structure

A swarm profile is defined in `swarm.conf`:

```bash
# Example: ~/.config/knot/swarms/office/swarm.conf
SWARM_ID="office"
SWARM_NAME="Office Studio Swarm"
ANCHOR_ID="desktop"
ANCHOR_HOST="desktop"
HUB_PORT=4242

# Physical Network Fence
GATEWAY_MACS="40:3f:8c:b3:6f:3c 00:11:22:33:44:55"
SSID="Studio-Mesh-5G"
SUBNET="192.168.1.0/24"

# Policy Gates
ALLOW_NOPASSWD_SUDO="true"
ALLOW_DESKFLOW_KVM="true"
```

### Key Parameters:
- `GATEWAY_MACS`: Space-separated list of hardware MAC addresses for your network router/gateway. Knot matches ARP tables against this list to prevent spoofing.
- `SUBNET`: Network CIDR block (e.g. `192.168.1.0/24`). Connections originating outside this block are denied by PAM gates and UFW rules.
- `ALLOW_NOPASSWD_SUDO`: If `"true"`, passwordless `sudo` is dynamically enabled when the device is physically located inside this swarm fence.

---

## Network Roaming & Hardware Fencing

Laptops and handhelds roam frequently between home, office, and public Wi-Fi. Knot Mesh eliminates manual re-configuration through the **NetworkManager Dispatcher Guard** (`knot-guard.service`).

### How Hardware Fencing Works:
1. NetworkManager triggers `/etc/NetworkManager/dispatcher.d/99-knot-guard` on every interface `up` or `dhcp4-change` event.
2. `knot-guard` inspects:
   - Current default gateway IP via `ip route show default`.
   - Hardware MAC address of the gateway via `ip neigh` / `/proc/net/arp`.
   - Current connected Wi-Fi SSID via `iwgetid -r` or `nmcli`.
3. `knot-guard` iterates through all registered swarm profiles:
   - If the active MAC/SSID matches a profile, it executes `knot_set_active_swarm <swarm_id>`.
   - If no profile matches, it enters **Standalone Mode**.

---

## Knot Guard & Standalone Mode

When you connect to an unknown network (coffee shop, airport, university public Wi-Fi):

1. **KVM Boundary Isolation**:
   - `knot-guard` immediately disables `knot-deskflow.service`.
   - Your keyboard and mouse remain 100% local; external cursor transitions are disabled.
2. **PAM Sudo Demotion**:
   - Dynamic passwordless sudo is immediately deactivated.
   - Sudo falls back to requiring your master user password.
3. **Tuplespace Agent Disconnection**:
   - `knot-agent.service` pauses mesh polling.
4. **Hardened SSH Fallback**:
   - OpenSSH remains active for authorized key logins, but non-subnet access is dropped by the local firewall.

When you return to your desk at home or office, `knot-guard` detects the matching Gateway MAC and re-enables all services automatically within 1.5 seconds.

---

## Switching Active Swarms

To manually switch profiles (or force a specific swarm profile):

```bash
# Switch active profile to 'office'
knot swarm switch office

# Switch active profile to 'home'
knot swarm switch home
```

To view current swarm status and fence match:

```bash
knot swarm status
```

---

## Dynamic PAM Sudo Gate

Knot Mesh implements passwordless `sudo` that is physically contingent on being connected to your verified hardware network.

- **Configuration**: `/etc/pam.d/sudo` includes `/etc/pam.d/knot-pam-sudo`.
- **Validation**:
  - The PAM module verifies that `/run/knot/active_swarm` is set to a valid swarm.
  - Checks that `ALLOW_NOPASSWD_SUDO="true"` in the active profile.
  - Verifies that the client IP matches the configured `SUBNET`.
  - Confirms the gateway MAC matches `GATEWAY_MACS`.

If any condition fails, standard password authentication is enforced.

---

## Antigravity Multi-Agent Orchestration

Knot integrates natively with Google Antigravity (AGY) to enable distributed multi-agent pair programming and headless task dispatch across all swarm nodes.

### 1. Unified MCP Gateway
- All nodes expose `core/mcp/gateway.py` via `~/.gemini/config/mcp_config.json` or native Antigravity MCP integration.
- The 4 canonical mesh tools include:
  - `knot_node_status`: Check mesh health, active nodes, hardware architecture, and capabilities across the swarm.
  - `knot_quota_matrix`: Render the real-time 5-hour and weekly Gemini 4 (`Gemini Neon`, `Gemini Helium`) model quota consumption matrix.
  - `knot_exec_command`: Execute bash commands across configured mesh nodes (or `--all`) via fast SSH transport with 0 prompt tokens consumed.
  - `knot_swarm_topology`: Consolidated snapshot of online nodes, IPs, assigned LLM models, GPU backends, active tasks, and quota status.

### 2. Single-Source Operational Skills (`runtime/skills/`)
Mesh nodes maintain standardized open-spec skill bundles in `runtime/skills/` (symlinked globally to `~/.gemini/config/skills/` by `knot sync --dev`):
- `core-mesh`: Core remote command execution, reachability checks, and dynamic node resolution.
- `knot-swarm`: Fleet-wide agent discovery, quota tracking, and zero-token SSH execution.
- `hardware-profiles`: Dynamic node-role definitions (`anchor_architect`, `compute_worker`, `handheld_controller`).
- `mesh-ops`: Standardized mesh connectivity, SSH ControlMaster multiplexing, and cross-strand sync runbooks.
- `swarm-council`: Confluence cockpit coordination, multi-agent steering, and discussion thread reconciliations.
- `swarm-orchestrator`: Multi-node campaign coordination enforcing the Conductor Invariant and native `/swarm` + `specialist-roles` delegation.
- `goal-with-lease`: Autonomous goal execution with leased delegation boundaries and PSL invariant checks.

### 3. Swarm Telemetry & Authentication
To inspect swarm status and verify Antigravity credentials across the mesh:

```bash
knot swarm status                 # Inspect active Antigravity swarm state
knot auth status --all            # Verify OAuth credentials across entire fleet
```

### 4. Multi-Tenant Profile Sandboxing & Fleet Account Switching (`knot auth`)
Knot Mesh implements local profile sandboxing under `~/.config/knot/auth/` (Issue #60), enabling multiple Google accounts (e.g. `primary` and `secondary`) per node with instantaneous atomic switching:

- **Isolated Keyring & Token Sandboxes**: Each profile (`~/.config/knot/auth/profiles/<alias>/`) maintains its own `oauth-token.json` (`0600`) and metadata (`0700`).
- **Atomic Switching**: `knot auth switch <alias>` atomically repoints the upstream CLI symlink, updating FreeDesktop Secret Service / KWallet without intermediate read race conditions.
- **Node-Targeted Dispatch**: Switch profiles remotely across the fleet without SSH boilerplate:
  ```bash
  knot auth <node_id> switch secondary
  knot auth <other_node_id> switch primary
  knot auth status --all
  ```
- **Zero Network Credential Leakage**: Invariant strictly enforced: OAuth tokens and refresh credentials **never** traverse the network. Remote operations execute exclusively via node-local subshells.
- **Account Tier Support**: Dynamic quota resolution tracks 5-hour rolling and weekly limits across frontier Gemini 4 model tiers (`Gemini Neon`, `Gemini Helium`, `gemini-4-neon-high`, `gemini-helium-high`).
- **Zero-Token Live Viewers**:
  - `knot quota live [--compact|--wide]`: Live visualizer for model quota headroom across all nodes.
  - `knot council board [--compact|--wide]`: Real-time streaming mission and peer message board.

---

## Fleet Operations & Maintenance

### 1. Coordinated Binary & Module Updates
When changes are pulled on the Anchor, deploy them to all active Strands with zero downtime:

```bash
knot update --all
```

- Synchronizes `bin/` and `core/` via streaming `rsync`.
- Reloads `knot-agent.service` and `knot-stripd.service`.
- Preserves active Deskflow KVM cursor control during rollout.

### 2. Declarative Topology Synchronization
To distribute updated node manifests or display layouts:

```bash
knot sync --all
```

### 3. Fleet Command Execution
Execute commands concurrently across all active nodes:

```bash
# Check kernel versions across the entire fleet
knot exec --all "uname -r"

# Check GPU temperatures without error swallowing
knot exec --all "if command -v nvidia-smi >/dev/null; then nvidia-smi --query-gpu=temperature.gpu --format=csv,noheader; elif command -v sensors >/dev/null; then sensors | grep -i edge; fi"
```

### 4. Full-Mesh KDE Connect & Wayland Clipboard Synchronization
Knot Mesh enforces complete separation between Deskflow KVM pointer multiplexing and KDE Connect payload transport:
- **Tier 1 D2D Continuous Self-Healing Fabric**:
  - Dropped pairings, device key refreshes, and network transitions are continuously reconciled without user intervention.
  - **Supervision**: `knot-kdeconnect-reconcile.timer` fires every 3 minutes in active Wayland user sessions (`graphical-session.target`).
  - **Roaming**: `knot-guard` immediately triggers background reconciliation (`systemctl --user start --no-block knot-kdeconnect-reconcile.service`) upon connecting to the swarm network fence.
  - **Manual Trigger**:
    ```bash
    knot kdeconnect reconcile
    ```
- **Inspect Self-Healing Timers & Fleet State**:
  ```bash
  systemctl --user list-timers knot-kdeconnect-reconcile.timer
  knot kdeconnect status --all
  ```
- **Targeted & Fleet-Wide Clipping**:
  ```bash
  # Push text/URL directly to a specific strand's clipboard via stdin pipe:
  echo "secret_token_or_url" | knot kdeconnect share --target <node_id>

  # Broadcast local clipboard contents across all paired strands:
  knot kdeconnect sync-clipboard --all
  ```
- **Automated Verification**:
  ```bash
  knot kdeconnect test-clipboard --all
  ```

---

## Power & Sleep Coordination

### 1. Advisory Autologin & DPMS Session Resumption
Knot Mesh enforces an **advisory, non-destructive autologin architecture**:
- When the Anchor workstation is unlocked, `knot-autounlock.service` notifies Strand nodes.
- If a docked Strand is sitting at the login manager greeter with zero active user sessions, it advisory resumes the user desktop session via `plasma-login-manager` or configured display manager.
- If a Strand session is already active but screens are asleep, DPMS autounlock sends user activity simulations via DBus (`qdbus6 org.freedesktop.ScreenSaver /ScreenSaver SimulateUserActivity`) and unlocks via `loginctl unlock-session`.
- Running applications and processes are **never killed or forcefully restarted**.

### 2. Fleet Power Management
Schedule coordinated reboots or power-offs:

```bash
# Schedule full mesh shutdown in 15 minutes with a broadcast wall message
knot shutdown --all poweroff --delay +15 --wall "System maintenance in 15m"

# Cancel pending scheduled shutdown
knot shutdown cancel
```

