# Knot Swarm: Vision, Roadmap & Trajectory 🪢⚡

**Knot** is evolving from a local hardware mesh orchestrator into an **intelligent, heterogeneous multi-agent development swarm** powered by native Google Antigravity sessions (Agyis Harness v2, frontier Gemini 4 models) and optional decoupled cockpits quarantined under `labs/kafe/`.

---

## 🧭 The Core Thesis

Modern developer environments span multiple hardware planes with distinct specialties:
1. **Anchor Workstation (`anchor`)**: Primary stationary workstation, high RAM/storage, central origin, Swarm Lead.
2. **Compute Worker Strand (`compute-node`)**: Secondary workstation or roaming laptop with dedicated GPU acceleration and full toolchain.
3. **Handheld / Embedded Strand (`handheld-node`)**: APU-powered portable form-factor with gamepad/touch input and Wayland compositor display.

By leveraging **native Antigravity sessions** (frontier **Gemini 4** tiers: **Gemini Neon** & **Gemini Helium**, orchestrated via native `/swarm` + `specialist-roles`) and tying them together through a **Distributed Shared Memory & Event Hub**, we coordinate heterogeneous hardware-in-the-loop workflows across the desk without redundant setup.

---

## 🏛 The Decoupled Swarm Architecture

```mermaid
graph TD
    subgraph "Clients (Optional Cockpit Lab — labs/kafe/)"
        Tauri["Tauri v2 Desktop Cockpit<br>(Quarantined Experimental GUI)"]
        WebUI["Web Dashboard<br>(LAN Browser via Hub :4242)"]
        Mobile["Mobile Companion<br>(Planned Future Horizon)"]
        KDEWidget["KDE Plasma 6 Widget<br>(Planned Native QML / LayerShell HUD)"]
    end

    subgraph "Knot Hub Server (knot-hub on Anchor, :4242)"
        API["TLS REST / JSON-RPC / Unix Socket"]
        WSServer["SSE Telemetry Stream (/events)"]
        Blackboard["Distributed Shared Memory & Blackboard<br>(Working Memory • Task Claims • Leases)"]
        EventBus["Pub/Sub Event Bus (Sub-ms Wakeups)"]
        
        API --- Blackboard
        WSServer --- EventBus
    end

    Tauri <-->|SSE + HTTPS :4242| API
    WebUI <-->|SSE + HTTPS :4242| API
    Mobile <-->|SSE + HTTPS :4242| API
    KDEWidget <-->|Unix Socket| API

    subgraph "Native Antigravity Swarm Nodes (Gemini 4 / Agyis Harness v2)"
        AnchorAgent["Anchor Agent<br>(Native agy / Gemini Neon / Fleet Lead)"]
        ComputeAgent["Compute Worker Agent<br>(Native agy / Gemini Helium / Parallel Tests)"]
        HandheldAgent["Handheld Worker Agent<br>(Native agy / Gemini Helium / UI & Input Tests)"]
    end

    AnchorAgent <-->|Read / Write / Claim| Blackboard
    ComputeAgent <-->|Read / Write / Claim| Blackboard
    HandheldAgent <-->|Read / Write / Claim| Blackboard

    EventBus -->|Visual Pulse| Stripd["knot-stripd / LayerShell Borders"]
    EventBus <-->|Deskflow & KDE Connect| MeshHW["Physical Mesh (KVM, Clipboard, Network)"]
```

---

## ⚡ Pillar 1: Subscription-Native Multi-Agent Swarm

### 1. Native Antigravity Sessions (Agyis Harness v2)
Rather than requiring separate pay-per-token API keys, Knot utilizes **native Antigravity sessions** active on each device:
- Each host runs the authenticated Antigravity environment (`agy` CLI, IDE, or Desktop App) with Agyis Harness v2 governance.
- Multi-agent campaigns use native `/swarm` + `specialist-roles` delegation alongside single-source skills in `runtime/skills/`.

### 2. Distributed Shared Memory & Blackboard Hub (`knot-hub`)
Instead of shipping entire conversational contexts across the network, agents coordinate through a lightweight **Distributed Blackboard** hosted on the Anchor (`:4242`):
- **Shared Working Memory**:
  - `swarm.active_goal`: High-level user objective.
  - `swarm.task_pool`: Queue of decomposed subtasks tagged with hardware capabilities (e.g. `needs: [heavy_build]`, `needs: [web_browser]`, `needs: [gamepad, vulkan]`).
  - `swarm.claims`: Locks claimed by specific node agents to prevent duplicate work.
  - `swarm.artifacts`: Shared diffs, test summaries, and findings.
- **Reactive Pub/Sub Event Bus**:
  - Eliminates polling. When the Anchor deposits a task, an event fires over the SSE bus (`/events`, `/strand/events`).
  - An eligible strand claims the task, executes it via its native `agy` session, and posts completion back to the blackboard.

### 3. Capability-Based Task Routing Across Hardware Planes

| Hardware Plane | Role ID | Native Antigravity Model (Gemini 4) | Specialized Capabilities |
| :--- | :--- | :--- | :--- |
| **Fleet Coordinator (Anchor)** | `anchor` | **Gemini Neon (`gemini-4-neon-high`)** | Goal decomposition, architectural changes, multi-file refactoring, GitOps verification. |
| **Compute Worker (Secondary)** | `compute-node` | **Gemini Helium (`gemini-helium-high`)** | Parallel builds, automated test suites, GPU-accelerated jobs (when available), roaming checks. |
| **Handheld Testbed (Portable)** | `handheld-node` | **Gemini Helium (`gemini-helium-high`)** | Compact UI scaling, `evdev` gamepad automation, Wayland/Vulkan checks, battery/thermal tests. |

### 4. Living Desk Physical Feedback (`knot-stripd` Integration)
- The communication hub publishes agent lifecycle events (`AGENT_THINKING`, `TOOL_RUNNING`, `TASK_COMPLETE`).
- `knot-stripd` subscribes to these events to flash subtle Wayland LayerShell edge cues across active display boundaries.

---

## ☕ Pillar 2: Knot Kafe (`labs/kafe/` — Quarantined Experimental Cockpit)

### 1. The Server-Client Decoupling Strategy
Knot Kafe is quarantined under `labs/kafe/` so the core headless mesh stays lean while UI experimentation proceeds independently:
- **Phase 1: Tauri v2 + React 19 Desktop Cockpit** (`labs/kafe/`)
  - Modern web stack: **React 19 + TypeScript + Vite + Tailwind CSS** inside a Rust Tauri v2 wrapper.
  - Live SVG topology canvas, Blackboard Kanban, and SSE telemetry streaming from Knot Hub `:4242`.
- **Phase 2: Local LAN Web Dashboard**
  - Built to `labs/kafe/web/dist` (via `pnpm --dir labs/kafe/web build`) and reachable via Knot Hub (`https://<anchor-ip>:4242`).
- **Phase 3: Mobile Companion (Planned)**
  - Future mobile companion app for push notifications, quick steering prompts, and live swarm telemetry.
- **Phase 4: Native KDE Plasma 6 Widget / LayerShell HUD (Planned)**
  - Minimalist QML / Kirigami Plasma desktop widget communicating over local Unix domain socket.

### 2. Kafe Cockpit Layout

```text
+-----------------------------------------------------------------------------------------------+
|  ☕ KNOT KAFE (labs/kafe/)              [MESH: 3/3 ONLINE]  [SWARM: 2 RUNNING]  [LATENCY: 1ms] |
+-----------------------------------------------------------------------------------------------+
|                                                                                               |
|  +--------------------------------+  +------------------------------------------------------+ |
|  |    SPATIAL LIVING TOPOLOGY     |  |                 SWARM BLACKBOARD HUB                 | |
|  |                                |  |                                                      | |
|  |     [ COMPUTE NODE: 60Hz ]     |  |  Active Goal: Migrate input capture shim to v2       | |
|  |       192.168.1.102            |  |                                                      | |
|  |       Agent: [RUNNING]         |  |  [✓] Anchor: Compiled C shim & installed .so         | |
|  |       Task: Integration Test   |  |  [⚙] Compute: Running integration suite              | |
|  |              ^                 |  |  [⌛] Handheld: Waiting for KVM boundary verification | |
|  |              |                 |  |                                                      | |
|  |    [ ANCHOR WORKSTATION ]      |  +------------------------------------------------------+ |
|  |       anchor (Anchor)          |                                                           |
|  |       Agent: [PLANNING]        |  +------------------------------------------------------+ |
|  |       * Cursor Present *       |  |                 SYSTEM TELEMETRY RADAR               | |
|  |              |                 |  |  Anchor: CPU 14% | RAM 28GB | Tier 1 (mDNS)          | |
|  |              v                 |  |  Compute: CPU 6% | BAT 98%  | Tier 0 (Lease Cache)   | |
|  |       [ HANDHELD NODE ]        |  |  Handheld: CPU 24% | BAT 82% | Thermal OK            | |
|  |       192.168.1.103            |  +------------------------------------------------------+ |
|  |       Agent: [IDLE / STANDBY]  |                                                           |
|  +--------------------------------+  +------------------------------------------------------+ |
|                                      |                 QUICK ACTION DECK                    | |
|  +--------------------------------+  |  [⚡ Restart KVM]   [🔒 Lock Mesh]   [📋 Sync Clip]   | |
|  |  PROMPT BAR: Order a Swarm Run |  |  [🩺 Run Doctor]   [🩹 Auto-Repair] [🖥 Wake DPMS]   | |
|  |  > "Run full mesh audio sync"  |  +------------------------------------------------------+ |
+-----------------------------------------------------------------------------------------------+
```

---

## 🗺 Phased Evolutionary Roadmap

### Phase 0: Ground-Truth Investigation & Artifact Lock-in (Completed)
- [x] Lock in architecture vision in `docs/SWARM_VISION_AND_ROADMAP.md` and commit across mesh.
- [x] Audit `agy` CLI installation, versioning, pathing, and headless capabilities across nodes.
- [x] Audit authentication mechanisms, token storage, and subscription session verification.
- [x] Design onboarding workflow and health check probes for Antigravity on all nodes.

### Phase 1: `knot-hub` Core & Antigravity Blackboard (Completed)
- [x] Build `core/hub/hub.py` and `core/hub/agent.py`:
  - Lightweight server running on Anchor (`:4242`).
  - In-memory shared blackboard for task queues, node states, and heartbeat signals.
  - Pub/sub event bus with SSE streaming support for live cockpits.
- [x] Implement Lean MCP Gateway (`core/mcp/gateway.py`):
  - Model Context Protocol server over stdio connecting any `agy` session to `knot-hub`.
  - 4 canonical tools: `knot_node_status`, `knot_quota_matrix`, `knot_exec_command`, `knot_swarm_topology`.
- [x] Standardize single-source Antigravity Skills in `runtime/skills/`:
  - `core-mesh`, `knot-swarm`, `hardware-profiles`, `mesh-ops`, `swarm-council`, `swarm-orchestrator`, `goal-with-lease`.

### Phase 2: Knot Kafe Experimental Lab (`labs/kafe/`)
- [x] Scaffold `labs/kafe/` with Tauri v2 (Rust backend + React 19 + TypeScript + Tailwind CSS):
  - Real-time SSE connection to `knot-hub` (`:4242`).
  - Living Spatial Topology Canvas reflecting `~/.config/knot/swarms/<swarm_id>/topology.json` (see `templates/topology.example.json`).
  - Live Telemetry Radar and Blackboard Kanban views.
- [ ] Optional LAN Web Serving:
  - Serve locally built `labs/kafe/web/dist` directly from `knot-hub` (`https://<anchor-ip>:4242`).

### Phase 3: Swarm Autonomy & Distributed Workflows
- [ ] Automated Swarm Runbook:
  - Anchor accepts high-level prompt $\to$ decomposes tasks into blackboard or native `/swarm`.
  - Compute worker claims parallel build/test tasks.
  - Handheld worker claims UI/input validation tasks and reports results.
- [ ] Stripd Visual Pulse:
  - Link `knot-hub` agent events directly to `knot-stripd` for physical screen border lighting.

### Phase 4: Mobile & KDE Native Extensions
- [ ] Mobile Companion App:
  - Connect to `knot-hub` over local Wi-Fi / subnet-scoped TLS (`:4242`).
  - View live swarm progress, receive task completion alerts, remote screen lock.
- [ ] KDE Plasma 6 Native Panel Widget:
  - Minimalist QML Plasma panel applet for quick status glance and cursor lock toggles.
