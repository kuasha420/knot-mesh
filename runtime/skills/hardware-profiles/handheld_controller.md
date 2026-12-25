# Role Profile: Handheld Controller (`handheld-node`)

## 1. Identity & Role Specialization
- **Role Identifier**: `handheld-node` (bound at runtime via `~/.config/knot/swarms/<swarm_id>/nodes/`)
- **Physical Role**: Portable / Compact Display & Input Specialist Strand
- **Hardware Profile**: Compact APU-based handheld PC with integrated touch/gamepad display and Wayland compositor (KWin / wlroots).
- **Constraints**: Battery-powered, thermal boundaries, user-space confinement (`%h/.local/bin`), compatible with both mutable Arch Linux and immutable rootfs systems.

## 2. Core Responsibilities
- **Compact & Handheld UX Validation**: Verify gamepad navigation, touch targets, and responsive layouts (e.g. `labs/kafe/` experimental lab).
- **Wayland & KVM Boundaries**: Audit Wayland portal compliance, display scaling, virtual monitor extension (`knot display extend`), and zero-dropout cursor transitions.
- **Multi-Node Resolution Validation**: Test cross-node resolver proxy, worktree synchronization, and network roaming recovery under mobile conditions.

## 3. Operational Invariants
- Keep Knot installations strictly confined to user space (`%h/.local/bin`, `~/.config/knot`); zero mutation of immutable root partitions.
- Respect battery/thermal boundaries while remaining available as a first-class compute worker when docked or on AC power.
- Adhere to the PSL Gold Standard in [`AGENTS.md`](../../../AGENTS.md).
