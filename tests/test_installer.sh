#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Consolidated Packaging, Bootstrap Installer & knot-installer CLI Suite

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
INSTALLER="$KNOT_ROOT/bin/knot-installer"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "=== [1/4] PKGBUILD Metadata & Package Layout Verification ==="
if command -v makepkg >/dev/null; then
  SRCINFO="$(cd "$KNOT_ROOT" && makepkg --printsrcinfo)"
  echo "$SRCINFO" | grep -q "pkgname = knot-mesh"
  echo "$SRCINFO" | grep -q "depends = git"
  echo "$SRCINFO" | grep -q "depends = python"
  echo "$SRCINFO" | grep -q "depends = deskflow"
  echo "$SRCINFO" | grep -q "depends = jq>=1.6"
  if echo "$SRCINFO" | grep -E "webkit2gtk-4.1|cargo|pnpm|kitty"; then
    echo "FAIL: Forbidden GUI/council dependency found in PKGBUILD!" >&2
    exit 1
  fi
else
  (
    source "$KNOT_ROOT/PKGBUILD"
    [ "$pkgname" = "knot-mesh" ]
    printf '%s\n' "${depends[@]}" | grep -q "^deskflow$"
    printf '%s\n' "${depends[@]}" | grep -q "^jq>=1.6$"
  )
fi

PKG_DIR="$TMP_DIR/pkg"
mkdir -p "$PKG_DIR"
(
  export pkgdir="$PKG_DIR"
  export srcdir="$KNOT_ROOT"
  source "$KNOT_ROOT/PKGBUILD"
  package
)
test -f "$PKG_DIR/usr/lib/knot-mesh/runtime/skills/knot-mesh/SKILL.md"
test ! -d "$PKG_DIR/usr/lib/knot-mesh/labs"
for bin_name in knot knot-installer knot-autounlock knot-stripd knot-vmon-keepalive knot-vmon-patch-krdp; do
  test -L "$PKG_DIR/usr/bin/$bin_name"
done
test ! -e "$PKG_DIR/usr/lib/knot-mesh/bin/knot-vmon-missing"
echo "  -> PKGBUILD metadata & package() output: OK"

echo "=== [2/4] Bootstrap install.sh Isolated Symlink Verification ==="
TEST_INSTALL_DIR="$TMP_DIR/share/knot-mesh"
TEST_BIN_DIR="$TMP_DIR/bin"
mkdir -p "$TEST_INSTALL_DIR/bin"
cp "$KNOT_ROOT/bin/knot" "$KNOT_ROOT/bin/knot-installer" "$TEST_INSTALL_DIR/bin/"
chmod +x "$TEST_INSTALL_DIR/bin/"*

echo "3" | KNOT_INSTALL_DIR="$TEST_INSTALL_DIR" KNOT_BIN_DIR="$TEST_BIN_DIR" PATH="$TEST_BIN_DIR:$PATH" bash "$KNOT_ROOT/install.sh" >/dev/null
test -L "$TEST_BIN_DIR/knot" && test -x "$TEST_BIN_DIR/knot"
test -L "$TEST_BIN_DIR/knot-installer" && test -x "$TEST_BIN_DIR/knot-installer"
"$TEST_BIN_DIR/knot-installer" --version | grep -q "knot-mesh version"
echo "  -> install.sh symlinks & execution: OK"

echo "=== [3/4] knot-installer init (Anchor Profile, Manifest, Topology & Skill) ==="
export KNOT_TEST_MODE=1
export HOME="$TMP_DIR/init_home"
export KNOT_RUNTIME_DIR="$TMP_DIR/init_run"
MOCK_BIN="$TMP_DIR/mock_bin"
mkdir -p "$HOME" "$KNOT_RUNTIME_DIR" "$MOCK_BIN"
printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/systemctl"
chmod +x "$MOCK_BIN/systemctl"
export PATH="$MOCK_BIN:$PATH"

"$INSTALLER" init --name "Lab Workspace" --id "lab" --anchor-id "lab-anchor" --headless >/dev/null

SWARM_DIR="$HOME/.config/knot/swarms/lab"
grep -q 'SWARM_ID="lab"' "$SWARM_DIR/swarm.conf"
grep -q 'ANCHOR_ID="lab-anchor"' "$SWARM_DIR/swarm.conf"
grep -q '"id": "lab-anchor"' "$SWARM_DIR/nodes/lab-anchor.json"
grep -q '"role": "anchor"' "$SWARM_DIR/nodes/lab-anchor.json"
grep -q '"display": null' "$SWARM_DIR/nodes/lab-anchor.json"
grep -q '"anchor": "lab-anchor"' "$SWARM_DIR/topology.json"
[ "$(cat "$HOME/.local/state/knot/active_swarm")" = "lab" ]
test -d "$HOME/.gemini/config/skills/knot-mesh"
test -f "$HOME/.gemini/config/skills/knot-mesh/SKILL.md"
test ! -e "$HOME/.gemini/config/mcp_config.json"
echo "  -> knot-installer init artifacts & skill symlink: OK"

echo "=== [4/4] knot-installer uninstall (-y) ==="
"$INSTALLER" uninstall -y >/dev/null
echo "  -> Clean uninstall: OK"
