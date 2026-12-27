<!-- SPDX-License-Identifier: MIT -->
<!-- Copyright (c) 2026 Arafat Zahan (@kuasha420) -->
<!-- Corporate Stewardship & Infrastructure: Purrfect Software Limited (PSL) -->
<!-- Governed by: ICARO-42/b Ordinance (Company-Supported Personal IP Framework) -->

# Knot Mesh — System Architecture & Engineering Specification

### **How your desktop, laptops, and handhelds stay fast, synced, and fenced — without a bloated control plane.**

**Target Audience**: Contributors, Security Auditors, and Agyis Ecosystem Architects  
**Ecosystem**: Part of the **Agyis** ecosystem — Layer 1/2 physical hardware fabric for **[Agyis Harness](https://github.com/kuasha420/agyis-harness)** `/fleet`.  
**Platform**: Arch Linux / EndeavourOS / SteamOS · KDE Plasma 6 Wayland · Release version tracked in [`VERSION`](VERSION)

---

## 1. Core Architectural Tenets

1. **Single-Responsibility Layering**: Knot Mesh owns physical machines, displays, Wayland input routing, clipboard/session sync, power, and LAN connectivity. Multi-host AI agent orchestration belongs exclusively to `agyis-harness` (`/fleet`, `/fleet-ops`).
2. **Hardware-Anchored Network Fencing**: Swarm membership is pinned strictly to physical network hardware identifiers (Default Gateway MAC and Wi-Fi BSSID), preventing spoofing via arbitrary IP reassignment or DHCP churn.
3. **Mutually Exclusive Active Swarms**: A roaming node belongs to at most one active swarm at any moment (`home`, `office`, `campus`). On unrecognized or public networks, nodes transition immediately to **Graceful Standalone Mode**.
4. **Defense-in-Depth Dynamic PAM Gating**: Passwordless `sudo` permissions and KVM cursor crossovers are verified dynamically at execution time against the active swarm CIDR rather than permanently opened in `/etc/sudoers`.
5. **Pure-SSH Trust & Deskflow Fingerprint Verification**: Node administration, manifest sync, and Deskflow TLS certificate distribution run exclusively over key-authenticated OpenSSH (`ControlMaster`). Zero custom HTTP daemons or duplicated control planes are required.
6. **Zero Error Swallowing (PSL Gold Standard)**: Scripts strictly forbid `2>/dev/null`, `&>/dev/null`, `> /dev/null 2>&1`, `|| true`, and `|| :`. Every exit code is checked, errors log transparently to `stderr`, and fallbacks are explicit.

---

## 2. Two-Layer Ecosystem Architecture

The stack is cleanly partitioned into two independent layers linked only by `~/.config/agyis/fleet.json`:

```text
┌──────────────────────────────────────────────────────────────────────────────┐
│                 Layer 3/4: agyis-harness (/fleet, /fleet-ops)                │
│  Multi-host AI agents  ·  Fleet Board  ·  fleet_* MCP tools  ·  Quota gates  │
│  LAN worktrees & sync-git  ·  Gate 2 landing                                 │
└───────────────────────────────────────▲──────────────────────────────────────┘
                                        │  knot sync --fleet (atomic 0600)
                                        │  ~/.config/agyis/fleet.json
┌───────────────────────────────────────┴──────────────────────────────────────┐
│                       Layer 1/2: Knot Mesh (this repo)                       │
│  - 3-tier LAN resolver (core/resolver.sh)                                    │
│  - OpenSSH ControlMaster mesh (~/.cache/knot/ssh/cm_%C)                      │
│  - Wayland Deskflow KVM (:24800) + libinputcapture-persist.so + SSH PEM sync │
│  - Virtual Monitor Fabric (krdpserver / KRDC :5900-5950)                     │
│  - LayerShell edge strips (knot-stripd) & advisory autologin/autounlock      │
│  - KDE Connect clipboard & continuous reconciliation (:1714-1764)            │
│  - NetworkManager roaming shield (knot-guard) & PAM CIDR sudo gate           │
│  - Coordinated fleet power (knot shutdown)                                   │
└──────────────────────────────────────────────────────────────────────────────┘
```

### Physical Node Roles

- **Anchor Workstation**: Primary stationary machine (e.g. multi-monitor desktop). Hosts the Deskflow KVM server (`:24800/tcp`), compiles `deskflow-server.conf`, pushes swarm manifests and Deskflow TLS certificates over SSH, and optionally hosts Wayland virtual monitors.
- **Strand (Client)**: Portable or auxiliary interactive machine (laptop, handheld PC). Runs the Deskflow KVM client and `knot-guard.service`, receives keyboard/mouse/clipboard, and can serve as an auxiliary virtual display via KRDC.
- **Headless Compute Node**: Server or compute box without physical monitors. Participates in 3-tier resolution, SSH `ControlMaster` routing, dynamic PAM gating, and `fleet.json` export while being excluded from KVM screen graphs.

### Strict Domain Separation Contract

| Aspect | Layer 1/2: Knot Mesh | Layer 3/4: `agyis-harness` `/fleet` |
| :--- | :--- | :--- |
| **Primary Domain** | Display compositors, Wayland input, LAN resolution, SSH transport, PAM sudo, clipboard, power. | Autonomous multi-agent execution, Fleet Board, MCP tools, quota gating, worktree landing. |
| **Authority Level** | User desktop session & system privileges (`systemd`, `loginctl`, `pam`, NetworkManager). | Application-level agent processes (`agy`, `agyis`, `python3`). |
| **State Storage** | `/etc/knot/swarms.d/`, `~/.config/knot/swarms/`, `/run/knot/`, `~/.cache/knot/`. | `~/.config/agyis/fleet.json`, Fleet Board WAL state. |
| **Failure Domain** | Network disruption, DPMS sleep, Wayland portal restarts. | LLM rate limits, agent crashes, reasoning loops. |
| **Bridge Contract** | Exports node topology via `knot sync --fleet` (`0600`). | Reads `~/.config/agyis/fleet.json`; invokes zero-token SSH directly. |

**Failure Containment Guarantees**:
1. **AI Fault Isolation**: An LLM quota exhaustion or agent crash never disrupts cursor routing, virtual displays, clipboard sync, or network fencing.
2. **Physical Lockdown Isolation**: When `knot-guard` drops a roaming node into Standalone Mode on untrusted Wi-Fi, KVM stops and passwordless `sudo` revokes immediately without corrupting `agyis-harness` state.
3. **Zero Privilege Escalation**: Layer 3/4 orchestration never mutates PAM configurations, disables `knot-guard`, or bypasses CIDR gates.

---

## 3. Pure-SSH Mesh Trust & Deskflow TLS Fingerprint Sync

Knot Mesh eliminates persistent HTTP control servers in favor of standard OpenSSH trust:

1. **Key-Authenticated SSH Mesh**: Nodes exchange Ed25519 public keys during onboarding/sync and reuse persistent OpenSSH `ControlMaster` sockets stored at `~/.cache/knot/ssh/cm_%C` (respecting the 108-byte `sockaddr_un` path limit).
2. **Authoritative Deskflow TLS Certificate**: The Anchor maintains its Deskflow TLS certificate at `~/.config/Deskflow/tls/deskflow.pem` (`chmod 0600`).
3. **Direct SSH Distribution & Fingerprint Verification (`core/modules/deskflow.sh`, `core/modules/swarm_sync.sh`)**:
   - Strands fetch or receive `~/.config/Deskflow/tls/deskflow.pem` directly over mesh SSH.
   - Both sides compute and verify the X.509 SHA-256 fingerprint via `openssl x509 -noout -fingerprint -sha256`.
   - If a Strand's cached certificate has drifted, the old certificate is backed up (`deskflow.pem.drifted-<ts>.bak`), atomically replaced via `mktemp` + `mv`, and permissions are locked to `0600`.
4. **Zero Extra Ports**: Because certificate distribution rides on existing SSH, no separate TLS distribution daemon or CA port is exposed on the LAN.

---

## 4. Multi-Swarm Roaming Network Guard (`knot-guard`)

### Hardware Network Fencing
Roaming devices identify networks strictly using the default gateway MAC address and Wi-Fi BSSID:
- Default gateway MAC is read from the kernel neighbor table (`ip neigh show`).
- If the ARP entry is absent, a single bounded ping probe triggers resolution.

### Ethernet-over-Wi-Fi Priority Arbitration
When both wired Ethernet and Wi-Fi are connected simultaneously, Ethernet takes priority over Wi-Fi default routes to prevent split-brain swarm switching.

### 4-Second Debounce Protection
NetworkManager dispatcher events (`up`, `down`, `dhcp4-change`) pass through a persistent debounce guard (`/run/knot/guard_debounce.pid`) enforcing a 4-second stabilization window before switching active swarm profiles.

### Idle Battery Hygiene & Strand Unit Discipline
`knot-guard` minimizes wakeups and journal churn on battery-powered laptops and handhelds:
- Tracks an immutable per-session key (`stat -c '%d:%i:%W' "/run/user/$uid"`) alongside active swarm and role state so unchanged cycles do not spawn repeated root `sudo` PAM sessions every minute.
- Normalizes `~/.local/state/knot/active_swarm` ownership to `${user}:${group}` so non-root user tools always maintain clean ownership.
- Guards optional unit stops (`knot-autologin-reconcile.{timer,service}`) against unloaded units and disables `knot-stripd.service` on Strands so it never starts and gets killed on login.

### Graceful Standalone Mode
When connected to untrusted networks (public Wi-Fi, hotels, airports):
- Active swarm is set to `none`.
- `knot-deskflow` client stops cleanly.
- Dynamic PAM `sudo` refuses passwordless authentication.
- OpenSSH remains active with strict key-only authentication.

---

## 5. Wayland-Native Spatial KVM, Shim & Edge Strips

### Dynamic Topology Compiler (`core/modules/compile_deskflow.py`)
Deskflow server configuration (`deskflow-server.conf`) is compiled declaratively from `topology.json` and node manifests:
- **Direction Normalization**: Translates `above` -> `up`, `below` -> `down`.
- **Fractional Boundary Mapping**: Supports sub-edge crossover windows (e.g. `0..25%`, `25..75%`, `75..100%`) across mismatched resolutions and DPI scales.
- **Reciprocal Link Generation**: Automatically emits return links when only one direction is specified.
- **Headless Isolation**: Nodes with `role == "headless"` or missing display outputs are excluded from the screen graph.
- **Cursor Confinement SSOT (Locked Mode)**: `deskflow_set_lock` atomically updates `"locked": true|false` inside `topology.json` alongside local `~/.local/state/knot/kvm_lock`. Outbound links from the Anchor are omitted while locked, and Strands derive authoritative lock state from synced `topology.json["locked"]` so sleeping handhelds never drift.

### C InputCapture Persistence Shim (`core/shim/input_capture_shim.c`) & Portal Self-Heal
Stock KDE Plasma 6 Wayland drops pointer barriers when displays enter DPMS sleep or portal sessions cycle, and native (non-Flatpak) binaries appear as `"An unidentifiable application"` unless they register a desktop ID on `org.freedesktop.host.portal.Registry`. The preload shim (`libinputcapture-persist.so`) and `knot-deskflow` runner fix both at the portal boundary:
1. Before launching `deskflow-core`, the runner's `portal_ready()` preflight verifies `org.freedesktop.portal.RemoteDesktop` is exposed and checks `org.freedesktop.portal.InputCapture` frontend vs. KDE backend (`org.freedesktop.impl.portal.desktop.kde`) `version` parity — restarting `xdg-desktop-portal.service` if a boot race left the frontend stuck at `version = 1` while the KDE backend exposes `version >= 2`.
2. Before opening an InputCapture session, the shim calls `org.freedesktop.host.portal.Registry.Register("org.deskflow.deskflow", {})` (or `XDG_DESKTOP_PORTAL_APP_ID`) on the session bus so KDE identifies the app as **Deskflow** and binds restore tokens cleanly.
3. Intercepts `xdp_portal_create_input_capture_session`, upgrades to `CreateSession2` with persistence, and saves/replays `~/.local/share/Deskflow/input_capture_restore_token`.
4. Records active barrier definitions from `xdp_input_capture_session_set_pointer_barriers` and syncs inclusive pixel coordinates directly into KWin across DPMS wake and portal restarts without interactive prompts.

### Wayland LayerShell Edge Strips (`bin/knot-stripd`)
PyQt6 Wayland LayerShell strips sit along active crossover monitor edges with WCAG-compliant per-node accent colors (`core/palette.py` / `knot color`), giving instant visual feedback during cursor transitions.

---

## 6. Wayland Virtual Monitor Fabric & Zero-Touch Trust (`knot display`)

The Virtual Monitor Fabric expands an Anchor's desktop onto docked handhelds or secondary laptops using KWin Wayland headless outputs, `krdpserver`, and KRDC (`core/modules/vmon.sh`):

```text
┌────────────────────────────────────────────────────────┐
│                   Anchor Workstation                   │
│  1. Ensure host TLS cert (~/.local/share/krdpserver/)  │
│     & krdpserverrc (ListeningPort=5900)                │
│  2. Push krdp.crt over SSH to client FreeRDP store     │
│     & symlink ports 5900..5950 (<host>_<port>.pem)     │
│  3. DBus requestVirtualMonitor -> KWin headless output │
│     + krdpserver hardware-accelerated RDP stream       │
└──────────────────────────┬─────────────────────────────┘
                           │ Authenticated TLS RDP
                           │ (5900-5910/tcp; headroom 5900-5950/tcp)
                           ▼
┌────────────────────────────────────────────────────────┐
│                      Client Strand                     │
│  - Receives rdp:// URI over encrypted KDE Connect DBus │
│  - Launches KRDC fullscreen (no preference/trust modal)│
│  - On stop: DBus stop + SSH cleanup of remote krdc     │
└────────────────────────────────────────────────────────┘
```

### Zero-Touch Trust Pipeline
1. **Host TLS Certificate**: Ensures `~/.local/share/krdpserver/krdp.crt` exists (10-year self-signed RSA 2048) and writes `krdpserverrc` via `kwriteconfig6`.
2. **Embedded Cursor Patch**: Checks/applies `bin/knot-vmon-patch-krdp` for crisp Wayland virtual display cursor rendering.
3. **FreeRDP Dynamic Port Pre-Trust**: Because KDE Connect increments the RDP listening port per session and FreeRDP 3 keys trust by `<host>_<port>.pem`, Knot pushes the host cert over SSH and symlinks ports `5900..5950` in `~/.config/freerdp/server/`.
4. **Silent Fullscreen KRDC**: Sets `ShowPreferencesForNewConnections=false` and `FullscreenOnConnect=true` in `~/.config/krdcrc`.
5. **Clean Teardown**: `knot display stop` sends `org.kde.kdeconnect.device.virtualmonitor.stop` over DBus and closes the remote viewer window over authenticated SSH.

---

## 7. 3-Tier Dynamic Network Resolution Hierarchy (`core/resolver.sh`)

```text
[node_id] -> [Tier 0: Lease Cache / Localhost] --(Alive?)--> RESOLVED
                        | No
                        v
             [Tier 1: mDNS (.local)]           --(Alive?)--> RESOLVED
                        | No
                        v
             [Tier 2: Manifest IP Hint]        --(Alive?)--> RESOLVED
                        | No
                        v
             [Tier 3: Hardware MAC ARP Scan]   --(Alive?)--> RESOLVED
                        | No
                        v
                  FAILED (Exit 1)
```

1. **Tier 0 (Lease Cache & Loopback)**: Reads `~/.cache/knot/leases/${SWARM}_${NODE}`; returns `127.0.0.1` for the local node.
2. **Tier 1 (mDNS / Zeroconf)**: Resolves `<hostname>.local` via `getent ahostsv4` or `avahi-resolve -n`.
3. **Tier 2 (Declarative IP Hint)**: Reads `ip_hint` from `~/.config/knot/swarms/<swarm>/nodes/<node>.json`.
4. **Tier 3 (MAC ARP Scan)**: Extracts MAC addresses from the manifest, inspects `ip neigh`, and falls back to a bounded parallel subnet ping sweep.

`is_host_alive` probes the requested target port (strictly SSH port `22` or custom configured SSH port in `--proxy` mode), Deskflow (`24800`), or ICMP echo.

---

## 8. Ephemeral Advisory Autologin, DPMS Autounlock & KDE Connect

### Non-Destructive Advisory Autologin (`core/modules/autologin.sh`)
- Active graphical sessions are **never killed or restarted**.
- Display manager migration (`knot autologin migrate-dm`) is strictly opt-in with automatic `.bak` backups.
- On boot, autologin triggers only if the Anchor is online and `UNLOCKED`; `knot-autologin-reconcile.timer` keeps strands reconciled.

### DPMS Auto-Unlock (`core/modules/autounlock.sh`, `bin/knot-autounlock`)
- Locates active `seat0` sessions via `loginctl list-sessions`.
- Calls `loginctl unlock-session <id>` and wakes displays via `org.freedesktop.ScreenSaver.SimulateUserActivity`.

### Continuous KDE Connect Reconciliation (`core/modules/kdeconnect.sh`)
- Supervised by `knot-kdeconnect-reconcile.timer` and `knot-guard` roaming triggers.
- Authoritatively reconciles `customDevices` in `~/.config/kdeconnect/config` to the current resolved mesh peer IPs (pruning stale historical DHCP addresses rather than appending forever).
- Uses existing Ed25519 SSH credentials as out-of-band trust to prune stale device IDs, auto-accept verified pairings, and keep cross-node Wayland/Klipper clipboard sharing (`knot clip`) online.

---

## 9. Dynamic PAM Sudo Gate (`knot-auth-check`)

1. Confirms the host belongs to an authorized active swarm with `ALLOW_NOPASSWD_SUDO="true"`.
2. For SSH sessions, reads client IP from `SSH_CLIENT` / `SSH_CONNECTION`.
3. Validates membership inside the swarm CIDR using Python's `ipaddress.ip_network`.
4. Denies passwordless `sudo` for out-of-subnet or unrecognized networks.

---

## 10. `agyis-harness` `/fleet` Manifest Bridge (`knot sync --fleet`)

`swarm_sync_export_agyis_fleet()` in `core/modules/swarm_sync.sh` maintains a one-way, non-destructive bridge from Knot Mesh into `agyis-harness` Ring 3:

- **Inputs**: Active Knot node manifests in `~/.config/knot/swarms/<active>/nodes/*.json`.
- **Output**: `${AGYIS_FLEET_MANIFEST:-$HOME/.config/agyis/fleet.json}` written atomically via temp file and locked to `0600`.
- **Mapped Fields**: `alias`, `ssh_host`, `role` (`anchor`, `compute`, `handheld`, `worker`), `hardware_tags` (supporting both dict-typed and list-typed manifest `capabilities`), `is_local`, `enabled`, `repo_roots`.
- **Preservation Invariant**: Existing `virtual_targets`, custom `hardware_tags`, `repo_roots`, and `enabled` flags in `fleet.json` are strictly preserved across merges (empty `[]` tags backfill automatically from manifest capabilities).
- **Trigger Behavior**: Runs standalone on `knot sync --fleet` / `knot fleet-sync`, composes cleanly with `knot sync --all --dev --fleet`, and refreshes automatically on `knot sync`, `knot node rename`, and `knot offboard` whenever `fleet.json` already exists.

---

## 11. Runtime Skills Architecture (`runtime/skills/`)

The single-source operational skill [`runtime/skills/knot-mesh/SKILL.md`](runtime/skills/knot-mesh/SKILL.md) is symlinked globally to `~/.gemini/config/skills/knot-mesh` by `knot sync --dev` / `knot update --dev`:

- Documents zero-token Layer 1/2 physical mesh operations (`status`, `resolve`, `exec -P`, `socket`, `sync --fleet`, `display`, `topology`, `kdeconnect`, `clip`, `doctor`, `shutdown`).
- Routes multi-host AI reasoning, Fleet Board coordination, quota gating, and Gate 2 landing cleanly to `agyis-harness` `/fleet` (`agyis fleet`).
- Do not duplicate `runtime/skills/*` into workspace `.agents/skills/*`; `knot sync --dev` prunes dangling symlinks automatically.

---

## 12. PSL Gold Standard Error Transparency & CI Verification

- **Zero Error Swallowing**: `2>/dev/null`, `&>/dev/null`, `> /dev/null 2>&1`, `|| true`, and `|| :` are banned across production scripts, libraries, and tests.
- **Python Exception Hygiene**: Bare `except:` and swallowed `except ...: pass` blocks are forbidden.
- **Shell Hygiene**: All shell scripts enforce `set -euo pipefail`.
- **POSIX Probing & Systemd Checks**: Use `command -v <cmd> >/dev/null` (no stderr redirection) and `systemctl --user is-active --quiet <unit>`.
- **Unified Hermetic Runner (`tests/run_all.sh`)**: Runs **15 isolated suites** (`test_psl_integrity.sh` zero-error-swallowing/AST gate, `21` `pytest` tests, and `13` hermetic bash contract suites with live D-Bus/Flatpak/sudo isolation).
- **Agyis Harness Compliance**: Passes `agyis audit aff --tests` (`100.0/100`), `agyis verify --anti-synthetic` (`0` warnings), `agyis rules --lint` (`0` echoes), and ships Ring 4A Cloud Remote Agent config in [`.agents/environment.json`](.agents/environment.json).
