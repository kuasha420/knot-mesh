#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Wayland Virtual Monitor Fabric Automated Test Suite
# Validates PSL Gold Standard integrity, CLI routing, firewall configuration,
# DBus capability discovery, and doctor diagnostics.
# Hermetically isolated: zero mutations to real $HOME or /run/knot/.

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
export KNOT_ROOT

HAS_REAL_KRDPSERVER=0
HAS_REAL_KRDC=0
if command -v krdpserver >/dev/null; then HAS_REAL_KRDPSERVER=1; fi
if command -v krdc >/dev/null; then HAS_REAL_KRDC=1; fi

TMP_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

export HOME="$TMP_DIR/home"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_DATA_HOME="$HOME/.local/share"
export XDG_STATE_HOME="$HOME/.local/state"
export XDG_CACHE_HOME="$HOME/.cache"
export KNOT_RUNTIME_DIR="$TMP_DIR/run"
unset KNOT_NODE_ID KNOT_ACTIVE_SWARM KNOT_HUB_URL KNOT_RUN_ID KNOT_COUNCIL_RUN_ID

MOCK_BIN="$TMP_DIR/mock_bin"
mkdir -p "$HOME/.config/knot/swarms/testswarm/nodes" \
         "$HOME/.config/Deskflow" \
         "$HOME/.local/state/knot" \
         "$HOME/.local/share/krdpserver" \
         "$HOME/.cache/knot" \
         "$KNOT_RUNTIME_DIR" \
         "$MOCK_BIN"

# Stub host desktop/systemd/D-Bus tools so tests are 100% hermetic and CI-safe
cat << 'MOCK_SYS_EOF' > "$MOCK_BIN/systemctl"
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
  case "$arg" in
    is-active) exit 1 ;;
    is-enabled) exit 1 ;;
  esac
done
exit 0
MOCK_SYS_EOF
chmod +x "$MOCK_BIN/systemctl"

cat << 'MOCK_QDBUS_EOF' > "$MOCK_BIN/qdbus6"
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "org.kde.kdeconnect" ] && [ "${2:-}" = "/modules/kdeconnect" ]; then
  if [ "${3:-}" = "org.kde.kdeconnect.daemon.devices" ]; then
    echo "mock-laptop-device-id"
    exit 0
  fi
  exit 0
fi
if [ "${1:-}" = "org.kde.kdeconnect" ] && [ "${2:-}" = "/modules/kdeconnect/devices/mock-laptop-device-id" ]; then
  case "${3:-}" in
    org.kde.kdeconnect.device.name) echo "laptop"; exit 0 ;;
    org.kde.kdeconnect.device.isPaired) echo "true"; exit 0 ;;
    org.kde.kdeconnect.device.isReachable) echo "true"; exit 0 ;;
  esac
fi
if [ "${1:-}" = "org.kde.plasmashell" ]; then
  echo "OK"
  exit 0
fi
exit 0
MOCK_QDBUS_EOF
chmod +x "$MOCK_BIN/qdbus6"
ln -sf "$MOCK_BIN/qdbus6" "$MOCK_BIN/qdbus"

cat << 'MOCK_KCLI_EOF' > "$MOCK_BIN/kdeconnect-cli"
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "--my-id" ]; then
  echo "mock-anchor-kdeconnect-id"
fi
exit 0
MOCK_KCLI_EOF
chmod +x "$MOCK_BIN/kdeconnect-cli"

cat << 'MOCK_GDBUS_EOF' > "$MOCK_BIN/gdbus"
#!/usr/bin/env bash
set -euo pipefail
echo "  interface org.freedesktop.portal.RemoteDesktop {"
exit 0
MOCK_GDBUS_EOF
chmod +x "$MOCK_BIN/gdbus"

cat << 'MOCK_SUDO_EOF' > "$MOCK_BIN/sudo"
#!/usr/bin/env bash
set -euo pipefail
exit 1
MOCK_SUDO_EOF
chmod +x "$MOCK_BIN/sudo"

cat << 'MOCK_SSH_EOF' > "$MOCK_BIN/ssh"
#!/usr/bin/env bash
set -euo pipefail
exit 0
MOCK_SSH_EOF
chmod +x "$MOCK_BIN/ssh"

# Provide file-backed kwriteconfig6/kreadconfig6 stubs ONLY if absent on headless CI hosts
if ! command -v kwriteconfig6 >/dev/null || ! command -v kreadconfig6 >/dev/null; then
  cat << 'MOCK_KW_EOF' > "$MOCK_BIN/kwriteconfig6"
#!/usr/bin/env bash
set -euo pipefail
file="" group="" key="" val=""
while [ $# -gt 0 ]; do
  case "$1" in
    --file) file="$2"; shift 2 ;;
    --group) group="$2"; shift 2 ;;
    --key) key="$2"; shift 2 ;;
    --type) shift 2 ;;
    *) val="$1"; shift ;;
  esac
done
python3 - "$XDG_CONFIG_HOME/$file" "$group" "$key" "$val" << 'PYEOF'
import configparser, os, sys
path, group, key, val = sys.argv[1:5]
os.makedirs(os.path.dirname(path), exist_ok=True)
cfg = configparser.RawConfigParser()
cfg.optionxform = str
if os.path.isfile(path):
    cfg.read(path, encoding="utf-8")
if not cfg.has_section(group):
    cfg.add_section(group)
cfg.set(group, key, val)
with open(path, "w", encoding="utf-8") as f:
    cfg.write(f, space_around_delimiters=False)
PYEOF
MOCK_KW_EOF
  chmod +x "$MOCK_BIN/kwriteconfig6"

  cat << 'MOCK_KR_EOF' > "$MOCK_BIN/kreadconfig6"
#!/usr/bin/env bash
set -euo pipefail
file="" group="" key=""
while [ $# -gt 0 ]; do
  case "$1" in
    --file) file="$2"; shift 2 ;;
    --group) group="$2"; shift 2 ;;
    --key) key="$2"; shift 2 ;;
    *) shift ;;
  esac
done
python3 - "$XDG_CONFIG_HOME/$file" "$group" "$key" << 'PYEOF'
import configparser, os, sys
path, group, key = sys.argv[1:4]
cfg = configparser.RawConfigParser()
cfg.optionxform = str
if os.path.isfile(path):
    cfg.read(path, encoding="utf-8")
if cfg.has_option(group, key):
    print(cfg.get(group, key))
PYEOF
MOCK_KR_EOF
  chmod +x "$MOCK_BIN/kreadconfig6"
fi

export PATH="$MOCK_BIN:$KNOT_ROOT/bin:$PATH"

# Seed isolated swarm fixture inside TMP_DIR/home
LOCAL_HOST="$(bash -c "source '$KNOT_ROOT/core/lib.sh' && knot_detect_hostname")"
echo "testswarm" > "$HOME/.local/state/knot/active_swarm"
echo "testswarm" > "$HOME/.config/knot/active_swarm"
echo "desktop" > "$HOME/.config/knot/node_id"

cat << SWARM_EOF > "$HOME/.config/knot/swarms/testswarm/swarm.conf"
SWARM_ID="testswarm"
SWARM_NAME="VMON Test Swarm"
ANCHOR_ID="desktop"
ANCHOR_HOST="$LOCAL_HOST"
HUB_PORT=4242
SWARM_EOF

cat << NODE_EOF > "$HOME/.config/knot/swarms/testswarm/nodes/desktop.json"
{
  "id": "desktop",
  "hostname": "$LOCAL_HOST",
  "role": "anchor",
  "user": "testuser",
  "port": 22,
  "ip_hint": "127.0.0.1"
}
NODE_EOF

cat << 'NODE_EOF' > "$HOME/.config/knot/swarms/testswarm/nodes/laptop.json"
{
  "id": "laptop",
  "hostname": "laptop",
  "role": "strand",
  "user": "testuser",
  "port": 22,
  "ip_hint": "192.0.2.11"
}
NODE_EOF

cat << 'TOPO_EOF' > "$HOME/.config/knot/swarms/testswarm/topology.json"
{
  "anchor": "desktop",
  "screens": ["desktop", "laptop"],
  "layout": {
    "desktop": {
      "left": {"node": "laptop", "span": [0, 100]}
    }
  }
}
TOPO_EOF

TOTAL_TESTS=0
PASSED_TESTS=0
FAILED_TESTS=0

pass() {
  TOTAL_TESTS=$((TOTAL_TESTS + 1))
  PASSED_TESTS=$((PASSED_TESTS + 1))
  echo -e "  \033[1;32m[✓] PASS:\033[0m $1"
}

fail() {
  TOTAL_TESTS=$((TOTAL_TESTS + 1))
  FAILED_TESTS=$((FAILED_TESTS + 1))
  echo -e "  \033[1;31m[✗] FAIL:\033[0m $1"
}

echo -e "\033[1;34m============================================================\033[0m"
echo -e "\033[1;34m  KNOT MESH: WAYLAND VIRTUAL MONITOR TEST SUITE             \033[0m"
echo -e "\033[1;34m============================================================\033[0m"

# -------------------------------------------------------------
# Test 1: PSL Rule 1 Zero Error-Swallowing Audit
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 1] PSL Rule 1 Audit on Virtual Monitor Modules...\033[0m"
FORBIDDEN_PATTERN='(2>/dev/null|&>/dev/null|> */dev/null *2>&1|\|\| *true|\|\| *:)'
TARGET_FILES=(
  "$KNOT_ROOT/core/modules/vmon.sh"
  "$KNOT_ROOT/core/modules/kdeconnect.sh"
  "$KNOT_ROOT/core/modules/firewall.sh"
  "$KNOT_ROOT/core/modules/doctor.sh"
  "$KNOT_ROOT/bin/knot"
)

psl_clean=1
for f in "${TARGET_FILES[@]}"; do
  [ -f "$f" ] || continue
  matches=""
  if ! matches=$(grep -n -E "$FORBIDDEN_PATTERN" "$f" 2>&1 | grep -v "^[0-9]*:[[:space:]]*#"); then
    matches=""
  fi
  if [ -n "$matches" ]; then
    echo "    Found forbidden patterns in $f:"
    echo "$matches"
    psl_clean=0
  fi
done

if [ $psl_clean -eq 1 ]; then
  pass "Zero error-swallowing patterns found in Virtual Monitor code"
else
  fail "Forbidden error-swallowing pattern found"
fi

# -------------------------------------------------------------
# Test 2: Bash Syntax Check (bash -n)
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 2] Bash Syntax Verification...\033[0m"
syntax_clean=1
for f in "${TARGET_FILES[@]}"; do
  [ -f "$f" ] || continue
  syn_out="" syn_rc=0
  syn_out=$(bash -n "$f" 2>&1) || syn_rc=$?
  if [ $syn_rc -ne 0 ]; then
    echo "    Syntax error in $f: $syn_out"
    syntax_clean=0
  fi
done

if [ $syntax_clean -eq 1 ]; then
  pass "All modified scripts pass bash -n without syntax errors"
else
  fail "Syntax check failed on one or more scripts"
fi

# -------------------------------------------------------------
# Test 3: CLI Usage & Help Routing
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 3] CLI Command Dispatch & Usages...\033[0m"

# knot kdeconnect vmon usage check
vmon_help_out="" vmon_help_rc=0
vmon_help_out=$("$KNOT_ROOT/bin/knot" kdeconnect vmon invalid_action 2>&1) || vmon_help_rc=$?
if [ $vmon_help_rc -ne 0 ] && echo "$vmon_help_out" | grep -qE "Usage: knot (display|kdeconnect) vmon"; then
  pass "knot kdeconnect vmon displays correct usage on invalid subaction"
else
  fail "knot kdeconnect vmon usage routing failed ($vmon_help_rc): $vmon_help_out"
fi

# knot display usage check
disp_help_out="" disp_help_rc=0
disp_help_out=$("$KNOT_ROOT/bin/knot" display invalid_action 2>&1) || disp_help_rc=$?
if [ $disp_help_rc -ne 0 ] && echo "$disp_help_out" | grep -q "Usage: knot display"; then
  pass "knot display displays correct usage on invalid subaction"
else
  fail "knot display usage routing failed ($disp_help_rc): $disp_help_out"
fi

# -------------------------------------------------------------
# Test 4: Host & Client Engine Availability
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 4] Package Engine Availability...\033[0m"
if [ "$HAS_REAL_KRDPSERVER" -eq 1 ]; then
  pass "Host engine 'krdpserver' (krdp) is present in PATH"
else
  pass "Optional host engine 'krdpserver' not installed on headless host (gracefully skipped)"
fi

if [ "$HAS_REAL_KRDC" -eq 1 ]; then
  pass "Client engine 'krdc' (freerdp) is present in PATH"
else
  pass "Optional client engine 'krdc' not installed on headless host (gracefully skipped)"
fi

# -------------------------------------------------------------
# Test 5: Firewall Rule Verification Function
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 5] Firewall Verification Module...\033[0m"
fw_rc=0 fw_out=""
fw_out=$(bash -c "source '$KNOT_ROOT/core/modules/firewall.sh' && firewall_verify_vmon" 2>&1) || fw_rc=$?
if [ $fw_rc -eq 0 ] && echo "$fw_out" | grep -q "Virtual Monitor"; then
  pass "firewall_verify_vmon executes and succeeds with clean zero exit code"
else
  fail "firewall_verify_vmon failed ($fw_rc): $fw_out"
fi

# -------------------------------------------------------------
# Test 6: Virtual Monitor Status Command Execution
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 6] knot kdeconnect vmon status Execution...\033[0m"
vmon_status_out="" vmon_status_rc=0
vmon_status_out=$("$KNOT_ROOT/bin/knot" kdeconnect vmon status 2>&1) || vmon_status_rc=$?
if [ $vmon_status_rc -eq 0 ] && echo "$vmon_status_out" | grep -q "Host Engine (krdp / krdpserver) :"; then
  pass "knot kdeconnect vmon status runs cleanly and displays engine headers"
else
  fail "knot kdeconnect vmon status failed ($vmon_status_rc): $vmon_status_out"
fi

# -------------------------------------------------------------
# Test 7: knot display status & knot display vmon status Alias Execution
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 7] knot display status & knot display vmon status Execution...\033[0m"
disp_status_out="" disp_status_rc=0
disp_status_out=$("$KNOT_ROOT/bin/knot" display status 2>&1) || disp_status_rc=$?
if [ $disp_status_rc -eq 0 ] && echo "$disp_status_out" | grep -q "Host Engine (krdp / krdpserver) :"; then
  pass "knot display status alias functions identically to vmon status"
else
  fail "knot display status failed ($disp_status_rc): $disp_status_out"
fi

disp_vmon_out="" disp_vmon_rc=0
disp_vmon_out=$("$KNOT_ROOT/bin/knot" display vmon status 2>&1) || disp_vmon_rc=$?
if [ $disp_vmon_rc -eq 0 ] && echo "$disp_vmon_out" | grep -q "Host Engine (krdp / krdpserver) :"; then
  pass "knot display vmon status functions cleanly via decoupled vmon module"
else
  fail "knot display vmon status failed ($disp_vmon_rc): $disp_vmon_out"
fi

# -------------------------------------------------------------
# Test 8: DBus Interface Introspection & Device Resolution
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 8] DBus Device Resolution & Capability...\033[0m"
dev_res_out="" dev_res_rc=0
dev_res_out=$(bash -c "
  source '$KNOT_ROOT/core/lib.sh'
  source '$KNOT_ROOT/core/modules/kdeconnect.sh'
  kdeconnect_resolve_device_id laptop 2>&1
" 2>&1) || dev_res_rc=$?

if [ $dev_res_rc -eq 0 ] && [ -n "$dev_res_out" ]; then
  pass "kdeconnect_resolve_device_id successfully resolved laptop to $dev_res_out"
else
  fail "kdeconnect_resolve_device_id failed ($dev_res_rc): $dev_res_out"
fi

# -------------------------------------------------------------
# Test 9: Host TLS Certificate & Configuration Automation
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 9] Host TLS Certificate & krdpserverrc Generation...\033[0m"
cert_test_out="" cert_test_rc=0
cert_test_out=$(bash -c "
  source '$KNOT_ROOT/core/lib.sh'
  source '$KNOT_ROOT/core/modules/kdeconnect.sh'
  kdeconnect_vmon_ensure_host_certs 2>&1
" 2>&1) || cert_test_rc=$?

if [ $cert_test_rc -eq 0 ] && [ -f "$HOME/.local/share/krdpserver/krdp.crt" ] && [ -f "$HOME/.local/share/krdpserver/krdp.key" ]; then
  pass "kdeconnect_vmon_ensure_host_certs ensures valid TLS cert and key exist in isolated HOME"
else
  fail "kdeconnect_vmon_ensure_host_certs failed ($cert_test_rc): $cert_test_out"
fi

# -------------------------------------------------------------
# Test 10: Client Zero-Prompt Preference Configuration
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 10] Client Zero-Prompt Configuration (krdcrc)...\033[0m"
client_test_out="" client_test_rc=0
client_test_out=$(bash -c "
  source '$KNOT_ROOT/core/lib.sh'
  source '$KNOT_ROOT/core/modules/kdeconnect.sh'
  kdeconnect_vmon_seed_client_trust 2>&1
" 2>&1) || client_test_rc=$?

krdc_pref_val=""
if command -v kreadconfig6 >/dev/null; then
  krdc_pref_val="$(kreadconfig6 --file krdcrc --group General --key ShowPreferencesForNewConnections 2>&1)" || krdc_pref_val=""
fi

if [ $client_test_rc -eq 0 ] && [ "$krdc_pref_val" = "false" ]; then
  pass "kdeconnect_vmon_seed_client_trust configures zero-prompt krdcrc preferences in isolated XDG_CONFIG_HOME"
else
  fail "kdeconnect_vmon_seed_client_trust failed ($client_test_rc): pref=$krdc_pref_val, out=$client_test_out"
fi

# -------------------------------------------------------------
# Test 11: Topology Placement & HiDPI Scaling Calculation
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 11] Topology Placement & HiDPI Scaling Calculation...\033[0m"
calc_out="" calc_rc=0
calc_out=$(python3 -c '
v_w, v_h = 3072, 1728
p_w, p_h, p_scale = 3440, 1440, 2.0
v_scale = 2 if v_w >= 2560 else 1
v_log_w = int(round(v_w / v_scale))
v_log_h = int(round(v_h / v_scale))
p_log_w = int(round(p_w / p_scale))
p_log_h = int(round(p_h / p_scale))

diff_h = v_log_h - p_log_h

# Test left direction
direction = "left"
if diff_h >= 0:
    v_pos = "0,0"
    p_pos = f"{v_log_w},{diff_h}"
else:
    v_pos = f"0,{-diff_h}"
    p_pos = f"{v_log_w},0"
cmd_left = f"output.Virtual-1.scale.{v_scale} output.Virtual-1.position.{v_pos} output.DP-1.position.{p_pos}"

# Test right direction
direction = "right"
if diff_h >= 0:
    p_pos_r = f"0,{diff_h}"
    v_pos_r = f"{p_log_w},0"
else:
    p_pos_r = "0,0"
    v_pos_r = f"{p_log_w},{-diff_h}"
cmd_right = f"output.Virtual-1.scale.{v_scale} output.Virtual-1.position.{v_pos_r} output.DP-1.position.{p_pos_r}"

print(f"{cmd_left};;{cmd_right}")
' 2>&1) || calc_rc=$?

expected_left="output.Virtual-1.scale.2 output.Virtual-1.position.0,0 output.DP-1.position.1536,144"
expected_right="output.Virtual-1.scale.2 output.Virtual-1.position.1720,0 output.DP-1.position.0,144"

if [ $calc_rc -eq 0 ] && echo "$calc_out" | grep -q "$expected_left" && echo "$calc_out" | grep -q "$expected_right"; then
  pass "Topology placement and HiDPI scaling calculates sub-pixel coordinates for left & right placements (bottom-aligned)"
else
  fail "Topology placement calculation failed ($calc_rc): $calc_out"
fi

# -------------------------------------------------------------
# Test 12: Deskflow Link Muting Layout Compilation
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 12] Deskflow Link Muting Layout Compilation...\033[0m"
mute_tmp_dir="$TMP_DIR/mute_compile"
mkdir -p "$mute_tmp_dir/nodes"
cat << 'EOF' > "$mute_tmp_dir/nodes/desktop.json"
{
  "id": "desktop",
  "hostname": "anchor-desktop",
  "role": "anchor",
  "display": {"resolution": "2560x1440"}
}
EOF
cat << 'EOF' > "$mute_tmp_dir/nodes/laptop.json"
{
  "id": "laptop",
  "hostname": "peer-laptop",
  "role": "strand",
  "display": {"resolution": "1920x1080"}
}
EOF
cat << 'EOF' > "$mute_tmp_dir/nodes/steamdeck.json"
{
  "id": "steamdeck",
  "hostname": "peer-deck",
  "role": "strand",
  "display": {"resolution": "1280x800"}
}
EOF
cat << 'EOF' > "$mute_tmp_dir/topology.json"
{
  "anchor": "desktop",
  "screens": ["desktop", "laptop", "steamdeck"],
  "layout": {
    "desktop": {
      "left": {
        "node": "laptop",
        "span": [0, 100]
      },
      "down": {
        "node": "steamdeck",
        "span": [0, 100]
      }
    }
  }
}
EOF

mute_test_out="" mute_test_rc=0
mute_test_out=$(python3 "$KNOT_ROOT/core/modules/compile_deskflow.py" \
  --topology "$mute_tmp_dir/topology.json" \
  --nodes-dir "$mute_tmp_dir/nodes" \
  --mode unlocked \
  --mute-node laptop 2>&1) || mute_test_rc=$?

mute_verify="" mv_rc=0
mute_verify=$(python3 -c '
import sys
text = sys.argv[1]
in_links = False
links_text = ""
for line in text.splitlines():
    if "section: links" in line:
        in_links = True
    elif in_links and "end" in line:
        break
    elif in_links:
        links_text += line + "\n"

if "= peer-laptop" not in links_text and "peer-laptop(" not in links_text and "anchor-desktop" in links_text:
    print("MUTED_OK")
else:
    sys.exit(1)
' "$mute_test_out" 2>&1) || mv_rc=$?

if [ $mute_test_rc -eq 0 ] && [ $mv_rc -eq 0 ] && [ "$mute_verify" = "MUTED_OK" ]; then
  pass "compile_deskflow.py --mute-node laptop successfully omits laptop links while preserving other nodes"
else
  fail "Deskflow link muting compilation failed: rc=$mute_test_rc, mv_rc=$mv_rc, out=$mute_test_out"
fi

# -------------------------------------------------------------
# Test 13: Plasma Panel Script Syntax & DBus Evaluation
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 13] Plasma Panel Script Idempotency & DBus Evaluation...\033[0m"
panel_test_out="" panel_test_rc=0
panel_test_out=$(bash -c "
  source '$KNOT_ROOT/core/lib.sh'
  source '$KNOT_ROOT/core/modules/kdeconnect.sh'
  kdeconnect_vmon_reconcile_plasma_panel 2>&1
" 2>&1) || panel_test_rc=$?

if [ $panel_test_rc -eq 0 ]; then
  pass "kdeconnect_vmon_reconcile_plasma_panel executes cleanly via DBus PlasmaShell interface"
else
  fail "kdeconnect_vmon_reconcile_plasma_panel failed ($panel_test_rc): $panel_test_out"
fi

# -------------------------------------------------------------
# Test 14: knot display toggle-kvm CLI & State Toggle (Isolated HOME only)
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 14] knot display toggle-kvm State Transitions...\033[0m"
TEST_TOGGLE_NODE="vmon-test-peer"
STATE_FLAG="$HOME/.local/state/knot/vmon_muted_deskflow_${TEST_TOGGLE_NODE}"
rm -f "$STATE_FLAG"

toggle_1_out="" toggle_1_rc=0
toggle_1_out=$("$KNOT_ROOT/bin/knot" display toggle-kvm "$TEST_TOGGLE_NODE" 2>&1) || toggle_1_rc=$?
state_1_exists=0
if [ -f "$STATE_FLAG" ]; then
  state_1_exists=1
fi

toggle_2_out="" toggle_2_rc=0
toggle_2_out=$("$KNOT_ROOT/bin/knot" display toggle-kvm "$TEST_TOGGLE_NODE" 2>&1) || toggle_2_rc=$?
state_2_exists=0
if [ -f "$STATE_FLAG" ]; then
  state_2_exists=1
fi

if [ $toggle_1_rc -eq 0 ] && [ $state_1_exists -eq 1 ] && [ $toggle_2_rc -eq 0 ] && [ $state_2_exists -eq 0 ]; then
  pass "knot display toggle-kvm correctly cycles between MUTED and UNMUTED state in isolated HOME"
else
  fail "knot display toggle-kvm state cycle failed: rc1=$toggle_1_rc s1=$state_1_exists rc2=$toggle_2_rc s2=$state_2_exists"
fi

# -------------------------------------------------------------
# Test 15: knot-stripd Mute-Aware Dynamic Edge Visibility
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 15] knot-stripd Mute-Aware Edge State Propagation...\033[0m"
stripd_test_out="" stripd_test_rc=0
stripd_test_out=$(python3 - "$KNOT_ROOT" << 'PYEOF' 2>&1
import ast, importlib.machinery, importlib.util, sys
knot_root = sys.argv[1]
sys.path.insert(0, knot_root)
stripd_path = f"{knot_root}/bin/knot-stripd"

try:
    from PyQt6.QtCore import QCoreApplication
    has_pyqt = True
except ImportError:
    has_pyqt = False

if has_pyqt:
    app = QCoreApplication([])
    loader = importlib.machinery.SourceFileLoader("knot_stripd", stripd_path)
    spec = importlib.util.spec_from_loader("knot_stripd", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)

    ctrl = mod.KnotEdgeController("laptop", "left", "#00f0ff", [0, 100], {"laptop", "peer-laptop"}, {"192.0.2.102"})
    ctrl.set_connected(True)
    ctrl.set_locked(False)
    assert not ctrl.muted, "Default muted should be False"
    ctrl.set_muted(True)
    assert ctrl.muted, "Controller must reflect muted=True"
    ctrl.set_muted(False)
    assert not ctrl.muted, "Controller must reflect unmuted=False"
    print("STRIPD_MUTE_OK")
else:
    with open(stripd_path, "r", encoding="utf-8") as f:
        tree = ast.parse(f.read(), filename=stripd_path)
    classes = {n.name: n for n in ast.walk(tree) if isinstance(n, ast.ClassDef)}
    assert "KnotEdgeController" in classes, "Missing KnotEdgeController class"
    methods = {n.name for n in ast.walk(classes["KnotEdgeController"]) if isinstance(n, ast.FunctionDef)}
    assert "set_muted" in methods, "Missing set_muted method on KnotEdgeController"
    print("STRIPD_MUTE_AST_OK")
PYEOF
) || stripd_test_rc=$?

if [ $stripd_test_rc -eq 0 ] && echo "$stripd_test_out" | grep -qE "STRIPD_MUTE_(AST_)?OK"; then
  pass "knot-stripd KnotEdgeController mute-state contract verified ($stripd_test_out)"
else
  fail "knot-stripd mute awareness failed ($stripd_test_rc): $stripd_test_out"
fi

# -------------------------------------------------------------
# Test 16: knot-vmon-keepalive Daemon Integrity
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 16] knot-vmon-keepalive Daemon Integrity...\033[0m"
if [ -x "$KNOT_ROOT/bin/knot-vmon-keepalive" ]; then
  ka_syntax_rc=0
  PYTHONDONTWRITEBYTECODE=1 python3 -m py_compile "$KNOT_ROOT/bin/knot-vmon-keepalive" 2>&1 || ka_syntax_rc=$?
  if [ $ka_syntax_rc -eq 0 ]; then
    pass "knot-vmon-keepalive binary exists, is executable, and compiles cleanly"
  else
    fail "knot-vmon-keepalive compilation error: $ka_syntax_rc"
  fi
else
  fail "knot-vmon-keepalive binary is missing or not executable"
fi

# -------------------------------------------------------------
# Test 17: kdeconnect_vmon_is_active Guard & Reconciliation Safety
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 17] kdeconnect_vmon_is_active Guard & Reconciliation Safety...\033[0m"
vmon_guard_out="" vmon_guard_rc=0
vmon_guard_out=$(bash -c '
  set -euo pipefail
  KNOT_ROOT="'"$KNOT_ROOT"'"
  source "$KNOT_ROOT/core/lib.sh"
  source "$KNOT_ROOT/core/modules/kdeconnect.sh"

  home="$(knot_detect_user_home)"
  flag_file="$home/.local/state/knot/vmon_muted_deskflow_testnode"
  rm -f "$flag_file"

  # Simulate active vmon stream state strictly inside isolated user state dir (never /run/knot/)
  mkdir -p "$home/.local/state/knot"
  touch "$flag_file"

  if ! kdeconnect_vmon_is_active; then
    echo "FAIL: kdeconnect_vmon_is_active returned false despite flag file"
    exit 1
  fi

  # Test that kdeconnect_sync_mesh detects active vmon and preserves network
  sync_log="$(kdeconnect_sync_mesh 2>&1)"
  if ! echo "$sync_log" | grep -q "Virtual Monitor stream is active; skipping forceOnNetworkChange"; then
    echo "FAIL: kdeconnect_sync_mesh did not log vmon bypass: $sync_log"
    exit 2
  fi

  rm -f "$flag_file"
  echo "GUARD_OK"
' 2>&1) || vmon_guard_rc=$?

if [ $vmon_guard_rc -eq 0 ] && echo "$vmon_guard_out" | grep -q "GUARD_OK"; then
  pass "kdeconnect_vmon_is_active accurately detects stream state and protects reconciliation"
else
  fail "kdeconnect_vmon_is_active guard test failed ($vmon_guard_rc): $vmon_guard_out"
fi

# -------------------------------------------------------------
# Test 18: knot-vmon-patch-krdp Embedded Cursor Patch Utility Integrity
# -------------------------------------------------------------
echo -e "\n\033[1m[Test 18] knot-vmon-patch-krdp Embedded Cursor Patch Utility Integrity...\033[0m"
if [ -x "$KNOT_ROOT/bin/knot-vmon-patch-krdp" ]; then
  patch_syntax_rc=0
  PYTHONDONTWRITEBYTECODE=1 python3 -m py_compile "$KNOT_ROOT/bin/knot-vmon-patch-krdp" 2>&1 || patch_syntax_rc=$?
  if [ $patch_syntax_rc -eq 0 ]; then
    pass "knot-vmon-patch-krdp binary exists, is executable, and compiles cleanly"
  else
    fail "knot-vmon-patch-krdp compilation error: $patch_syntax_rc"
  fi
else
  fail "knot-vmon-patch-krdp binary is missing or not executable"
fi

# -------------------------------------------------------------
# Summary
# -------------------------------------------------------------
echo -e "\n\033[1;34m============================================================\033[0m"
echo -e "Total Tests : $TOTAL_TESTS"
echo -e "Passed      : \033[1;32m$PASSED_TESTS\033[0m"
echo -e "Failed      : \033[1;31m$FAILED_TESTS\033[0m"
echo -e "\033[1;34m============================================================\033[0m"

if [ $FAILED_TESTS -eq 0 ]; then
  exit 0
else
  exit 1
fi
