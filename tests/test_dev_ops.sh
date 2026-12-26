#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Dev Operations, Bidirectional Lockout, Skill Symlink Pruning & Legacy Hooks Cleanup

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

export HOME="$TMP_DIR/home"
mkdir -p "$HOME/.config/knot" "$HOME/.local/bin"

source "$KNOT_ROOT/core/lib.sh"
source "$KNOT_ROOT/core/modules/swarm_sync.sh"

echo "=== [1/4] Install Type Detection & Bidirectional Safety Lockout ==="
echo "dev" > "$HOME/.config/knot/install_type"
[ "$(knot_detect_install_type "$TMP_DIR/dummy")" = "dev" ]
! knot_enforce_lockout "prod" "knot sync" 0
knot_enforce_lockout "prod" "knot sync" 1
knot_enforce_lockout "dev" "knot sync" 0

echo "prod" > "$HOME/.config/knot/install_type"
[ "$(knot_detect_install_type "$TMP_DIR/dummy")" = "prod" ]
! knot_enforce_lockout "dev" "knot sync" 0
knot_enforce_lockout "dev" "knot sync" 1
knot_enforce_lockout "prod" "knot sync" 0
rm -f "$HOME/.config/knot/install_type"

mkdir -p "$TMP_DIR/fake_repo/.git" "$TMP_DIR/fake_rel/bin"
[ "$(knot_detect_install_type "$TMP_DIR/fake_repo")" = "dev" ]
[ "$(knot_detect_install_type "$TMP_DIR/fake_rel")" = "prod" ]
echo "  -> Install type detection & bidirectional lockout: OK"

echo "=== [2/4] Dev Drift Healing, Single knot-mesh Skill & Stale Symlink Pruning ==="
MOCK_ROOT="$TMP_DIR/mock_root"
mkdir -p "$MOCK_ROOT/bin" "$MOCK_ROOT/runtime/skills/knot-mesh"
touch "$MOCK_ROOT/bin/knot" "$MOCK_ROOT/bin/knot-installer"
chmod +x "$MOCK_ROOT/bin/knot" "$MOCK_ROOT/bin/knot-installer"
echo "# knot-mesh" > "$MOCK_ROOT/runtime/skills/knot-mesh/SKILL.md"

# Seed dangling legacy skill symlinks & unrelated custom skill symlink
SKILLS_DIR="$HOME/.gemini/config/skills"
mkdir -p "$SKILLS_DIR" "$TMP_DIR/external_skill" "$HOME/.gemini/antigravity-cli"
ln -s "$MOCK_ROOT/runtime/skills/swarm-council" "$SKILLS_DIR/swarm-council"
ln -s "$MOCK_ROOT/runtime/skills/core-mesh" "$SKILLS_DIR/core-mesh"
ln -s "$TMP_DIR/external_skill" "$SKILLS_DIR/user-custom-skill"

# Seed legacy council_hook-only hooks.json + unhealed config.json
cat << 'EOF' > "$HOME/.gemini/config/hooks.json"
{"swarm-council-coordinator":{"PreInvocation":[{"command":"python3 /repo/runtime/skills/swarm-council/scripts/council_hook.py"}]}}
EOF
cat << 'EOF' > "$HOME/.gemini/config/config.json"
{"userSettings":{"useAiCredits":true,"themeMode":"THEME_MODE_LIGHT"}}
EOF

KNOT_ROOT="$MOCK_ROOT" swarm_sync_dev_heal_local >/dev/null

[ "$(tr -d '[:space:]' < "$HOME/.config/knot/install_type")" = "dev" ]
[ -L "$HOME/.local/bin/knot" ] && [ -L "$HOME/.local/bin/knot-installer" ]
[ -L "$SKILLS_DIR/knot-mesh" ]
[ ! -L "$SKILLS_DIR/swarm-council" ] && [ ! -L "$SKILLS_DIR/core-mesh" ]
[ -L "$SKILLS_DIR/user-custom-skill" ]
[ ! -f "$HOME/.gemini/config/hooks.json" ]
grep -q '"useAiCredits": false' "$HOME/.gemini/config/config.json"
grep -q '"themeMode": "THEME_MODE_DARK"' "$HOME/.gemini/config/config.json"
echo "  -> Dev heal, knot-mesh symlink, stale symlink pruning & council-only hooks removal: OK"

echo "=== [3/4] Ghost __pycache__-Only Skill Directories Are Ignored & Pruned ==="
mkdir -p "$MOCK_ROOT/runtime/skills/ghost-skill/scripts/__pycache__"
touch "$MOCK_ROOT/runtime/skills/ghost-skill/scripts/__pycache__/stale.cpython-314.pyc"
mkdir -p "$MOCK_ROOT/runtime/skills/ghost-prelinked/scripts/__pycache__"
touch "$MOCK_ROOT/runtime/skills/ghost-prelinked/scripts/__pycache__/stale.cpython-314.pyc"
ln -s "$MOCK_ROOT/runtime/skills/ghost-prelinked" "$SKILLS_DIR/ghost-prelinked"

KNOT_ROOT="$MOCK_ROOT" swarm_sync_dev_heal_local >/dev/null

[ -L "$SKILLS_DIR/knot-mesh" ]
[ ! -e "$SKILLS_DIR/ghost-skill" ] && [ ! -L "$SKILLS_DIR/ghost-skill" ]
[ ! -e "$SKILLS_DIR/ghost-prelinked" ] && [ ! -L "$SKILLS_DIR/ghost-prelinked" ]
[ -L "$SKILLS_DIR/user-custom-skill" ]
echo "  -> Ghost __pycache__-only skill dirs ignored & pre-existing symlinks pruned: OK"

echo "=== [4/4] Mixed hooks.json Preserves User Hooks While Stripping Legacy council_hook ==="
cat << 'EOF' > "$HOME/.gemini/config/hooks.json"
{
  "swarm-council-coordinator": {"PreInvocation": [{"command": "python3 council_hook.py"}]},
  "user-custom-hook": {"PreInvocation": [{"command": "echo hi"}]}
}
EOF
swarm_sync_cleanup_legacy_hooks "$HOME"
[ -f "$HOME/.gemini/config/hooks.json" ]
! grep -q "council_hook.py" "$HOME/.gemini/config/hooks.json"
grep -q "user-custom-hook" "$HOME/.gemini/config/hooks.json"
echo "  -> Mixed hooks.json preservation: OK"
