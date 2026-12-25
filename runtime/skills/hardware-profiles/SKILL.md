---
name: hardware-profiles
description: Hardware node-role system prompt profiles for Knot Swarm strands (Anchor Architect, Compute Worker, Handheld Controller). Use to adopt or inspect role-specific constraints, hardware acceleration instructions, and operational invariants.
---

# Hardware Node-Role System Prompt Profiles

Generic, hardware-agnostic role profiles defining capabilities, operational boundaries, and swarm coordination responsibilities across dynamic Knot mesh nodes.

## 1. Profiles Roster
- **Anchor Architect** (`anchor`): Primary stationary workstation, high RAM/storage, GPG commit signer (`<CONFIGURED_GPG_KEY_ID>`), Knot Hub TLS authority (`:4242`), swarm coordination.
- **Compute Worker** (`compute-node`): Secondary workstation or laptop strand, parallel build/test execution, optional GPU acceleration (detected dynamically at runtime), Python daemons (`knot-agent`, `knot-hub`), stateless MCP Gateway.
- **Handheld Controller** (`handheld-node`): Portable APU handheld or compact strand, touch/gamepad UX validation, Wayland compositor testing, low-power battery/thermal awareness, user-space confinement (`%h/.local/bin`).

## 2. Inspecting Role Profiles
Agents and operators inspect the profile markdown and JSON definitions directly within this skill directory:

- Markdown specifications: `runtime/skills/hardware-profiles/<role>.md`
  - `anchor_architect.md`
  - `compute_worker.md`
  - `handheld_controller.md`
- JSON specifications: `runtime/skills/hardware-profiles/<role>.json`
