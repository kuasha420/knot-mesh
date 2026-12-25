# Knot Mesh Living Roadmap (Resolution Gradient)

> **Governing Standard**: PSL Gold Standard Engineering Guidelines ([AGENTS.md](../AGENTS.md))  
> **Topology**: Dynamic Multi-Node Mesh (Anchor + configured compute/handheld strands)  
> **Current Version**: v1.0.0-rc6  

---

## 1. The Resolution Gradient Paradigm

The roadmap is structured across three distinct horizons of fidelity:
* **Horizon 1 (Immediate: High Resolution)**: Discrete deliverables, rigorous type definitions, executable test suites, zero ambiguity, independent node-level verification.
* **Horizon 2 (Intermediate: Medium Resolution)**: Architectural enablers, macro milestones, domain boundaries without premature micro-specification.
* **Horizon 3 (Far Horizon: Low Resolution)**: Strategic capabilities, cross-ecosystem connectors, long-term research.

---

## 2. Horizon 1 (Immediate: High Resolution) — Pre-Release Hardening & Issue Elimination

| Issue | Workstream / Deliverable | Assignee Node | Status | Acceptance Verification |
| :--- | :--- | :--- | :---: | :--- |
| **#54** | **Node ID vs Hostname Semantics**<br>• Standardized canonical `node_id` across manifests, Hub DB, CLI.<br>• Dynamic user home resolution across multi-user environments.<br>• Preserved `KNOT_NODE_ID` in all remote subshells. | Anchor (Lead)<br>Strand (Peer) | **COMPLETED** | Verified across nodes via `tests/test_node_id_semantics.sh`. Zero exit-code masking. |
| **#43** | **Swarm Project Management & Worktrees**<br>• Cockpit project creation modal contract (`project_created` SSE).<br>• Automated `git worktree add` provisioning across mesh nodes.<br>• Cross-node spec sync with home path translation.<br>• LHAA SQLite WAL per-conversation logging. | Anchor (Lead)<br>Strand (Peer) | **COMPLETED** | Verified via `tests/test_swarm_sync.sh` and worktree isolation suites. |
| **#41** | **Lean MCP Gateway & Hardware Profiles**<br>• Pruned MCP gateway to 4 canonical mesh tools (`knot_node_status`, `knot_quota_matrix`, `knot_exec_command`, `knot_swarm_topology`).<br>• Generic dynamic hardware node-role profiles (`anchor`, `compute-node`, `handheld-node`). | Compute Strand (Lead)<br>Anchor (Peer) | **COMPLETED** | Verified via `bin/knot mcp test` and `tests/test_cli_help.sh`. |
| **#55** | **Swarm Council Harness Hardening**<br>• `knot council steer` remote socket injection.<br>• Out-of-band collaboration via GitHub Discussions and Mesh DB.<br>• Scale-aware Kitty Confluence cockpit with zero-token start (<1s).<br>• Antigravity `PreInvocation` hook (`council_hook.py`) with Turn 1 scoping. | Anchor (Lead)<br>Compute Strand (Peer) | **COMPLETED** | Verified via `tests/test_swarm_council.sh` and `tests/test_council_steer.sh`. |
| **PSL** | **PSL Rule 1 & Rule 2 Enforcement**<br>• Zero error swallowing across production code and test suites.<br>• Purged all `2>/dev/null`, `&>/dev/null`, `|| true`, and `|| :`.<br>• Universal PSL integrity suite with 5 automated audits. | Anchor (Lead)<br>Compute Strand (Peer) | **COMPLETED** | Verified via `tests/test_psl_integrity.sh` (0 defects found). |
| **#60** | **Multi-Tenant Local Profile Sandboxing**<br>• Headless multi-account sandboxing under `~/.config/knot/auth/`.<br>• Atomic symlink switching between profiles without intermediate read errors.<br>• Non-blocking Secret Service / KWallet lock probe.<br>• Zero network credential leakage invariant.<br>• Fleet-wide node targeting (`knot auth <node_id> <action>`, `--all`). | Anchor (Lead)<br>Handheld Strand (Peer) | **COMPLETED** | Verified via `tests/test_knot_auth.sh` and live fleet verification. |
| **Fleet** | **Dual-Profile Fleet Rollout & Live Viewers**<br>• Multi-account profile enrollment across connected strands.<br>• Dynamic weekly/5h quota telemetry for Gemini 4 models (`Gemini Neon`, `Gemini Helium`).<br>• Elimination of cross-account quota timestamp merging bugs.<br>• Zero-token live visualizers (`knot quota live`, `knot council board`). | Anchor (Lead)<br>Handheld Strand (Peer) | **COMPLETED** | Verified via `tests/test_live_viewers.py`. |
| **#62** | **Full E2E KDE Connect Fleet Audit & Wayland Clipboard Harmonization**<br>• Automated zero-interaction pairing via SSH/DBus (`knot kdeconnect pair [--all]`).<br>• KDE Plasma 6 Klipper DBus pipeline (`getClipboardContents`/`setClipboardContents`) with `wl-clipboard` fallback.<br>• Intentional CLI sharing & broadcast (`knot kdeconnect share`, `sync-clipboard`, `test-clipboard`).<br>• Zero-friction integration with `knot auth login` & `knot-installer invite`/`join`.<br>• Full-mesh pairing & large payload verification across connected nodes. | Anchor (Lead)<br>Compute Strand (Peer) | **COMPLETED** | Verified via `tests/test_kdeconnect_qa.sh`, `tests/test_kdeconnect_autologin.sh`, and live fleet audit. |
| **#63** | **Wayland Virtual Monitor Fabric (D2D Phase 2)**<br>• Native Wayland headless virtual display creation via KWin + `krdpserver` (`krdp`).<br>• Low-latency RDP display streaming to remote strands via KRDC (`krdc` + `freerdp`).<br>• Ephemeral DBus signaling and credential exchange via KDE Connect `virtualmonitor` plugin.<br>• Out-of-band zero-touch FreeRDP certificate pre-trust across dynamic port ranges `5900..5920` via SSH.<br>• Automated 10-year host TLS certificate generation (`krdp.crt`) and zero-prompt KRDC preference setup.<br>• Subnet-scoped firewall rules (`knot-vmon` ports 5900-5910/tcp).<br>• Remote viewer lifecycle and process cleanup (`pkill -f 'krdc.*rdp://'`).<br>• Turnkey CLI control (`knot display <status\|extend\|stop>`, `knot kdeconnect vmon`). | Anchor (Lead)<br>Handheld Strand (Peer) | **COMPLETED** | Verified via `tests/test_virtual_monitor.sh`, doctor diagnostics, and live fleet audit. |

---

## 3. Horizon 2 (Intermediate: Medium Resolution) — Platform Maturation & Contracts

* **[Epic #61: Handheld Ambient HUDs & Cockpit Workflow Consolidation](https://github.com/kuasha420/knot-mesh/issues/61)**:
  - Transition from working proof-of-concept to frictionless daily reality for multi-display ambient development.
  - Repurpose Kitty Remote Control as the dedicated interactive A2A direct steering protocol (`knot council steer`) in Confluence mode, workflow packs, `--interactive` sessions, and newly planned Hub integration.
  - Push-button fleet launch (`knot hud up / down / status`) and ambient systemd user supervision (`knot-hud@.service`).

* **Knot Kafe (`labs/kafe/`, Quarantined Experimental Lab)**:
  - Rust Tauri v2 desktop shell + React 19 web cockpit quarantined under `labs/kafe/`, decoupled from core headless mesh packaging.
  - Responsive gamepad-friendly and touch-optimized compact layout for handheld displays.
  - Interactive Blackboard Kanban board, live model quota telemetry, and real-time SSE event streaming from Hub `:4242`.
  - Native integration with Wayland LayerShell and KDE Plasma 6 desktop notifications.

* **Dynamic Multi-Monitor Wayland Layout Handling**:
  - Abstract display geometry management away from node-specific hardware quirks into a dynamic, capability-based Wayland layout engine (`knot topology link|unlink|remove|set-anchor|align-internal`).
  - Sub-pixel boundary alignment and auto-scaling across mixed DPI monitors (e.g. internal handheld displays with external high-refresh monitors).

* **Autonomous Execution with `/goal-with-lease` Engine**:
  - Standardized runtime skill (`runtime/skills/goal-with-lease/`) for autonomous multi-agent task execution.
  - Linda tuplespace artifact locking (`DRAFTING`, `LOCKED_SURGERY`, `VERIFIED_COMMITTED`).
  - Distributed heartbeat renewal, lease timeouts, and orphan task auto-recovery without deadlock.

* **Packaging, Distribution & Automated Verification**:
  - Upstream-ready Arch Linux `PKGBUILD` packaging without hardcoded paths.
  - Portable curl-pipe installer (`install.sh`) supporting Arch Linux, EndeavourOS, and SteamOS.
  - Full CI test harness with automated nightly multi-node regression matrix.

---

## 4. Horizon 3 (Far Horizon: Low Resolution) — Ecosystem & Grand Rematch

* **P2P Dynamic Anchor Elections & Consensus**:
  - Zero-anchor P2P gossip protocol and Raft consensus for dynamic anchor elections when primary desktop disconnects or roams.
  - Distributed split-brain prevention and quorum-fenced state reconciliation.

* **Cross-Ecosystem Connectors & Multi-Platform Clients**:
  - Universal MCP bridges to external multi-agent ecosystems (Claude Desktop, OpenHands, AutoGen).
  - Handheld and mobile companion extensions utilizing KDE Connect secure transport.
  - Heterogeneous GPU compute sharing for local quantized SLM inference.

* **Multi-Node Autonomous Verification Campaigns**:
  - Dynamic multi-node swarm verification and coordination using native `/swarm` + `specialist-roles` delegation (Agyis Harness v2).
  - Consolidated telemetry published to Mesh DB and Blackboard Hub.
