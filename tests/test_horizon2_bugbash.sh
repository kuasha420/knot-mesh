#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Horizon 2 Bug Bash Regression Test Suite
# Validates fixes for BUG-014, BUG-015, BUG-016, and BUG-017 under PSL Gold Standard
# Hermetically isolated: zero real LLM calls, zero host D-Bus/systemd mutations, zero real $HOME writes.

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
export KNOT_ROOT

TMP_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

export HOME="$TMP_DIR/home"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_CACHE_HOME="$HOME/.cache"
export XDG_STATE_HOME="$HOME/.local/state"
export KNOT_RUNTIME_DIR="$TMP_DIR/run"
unset KNOT_NODE_ID KNOT_HUB_URL KNOT_RUN_ID KNOT_COUNCIL_RUN_ID KNOT_ACTIVE_SWARM

mkdir -p "$HOME/.config/knot/swarms/testswarm/nodes" \
         "$HOME/.config/systemd/user" \
         "$HOME/.local/state/knot" \
         "$HOME/.local/bin" \
         "$HOME/.cache/knot" \
         "$KNOT_RUNTIME_DIR"

MOCK_BIN="$TMP_DIR/mock_bin"
mkdir -p "$MOCK_BIN"

# Stub agy so doctor/swarm status NEVER invokes real LLM endpoints or burns tokens
cat << 'MOCK_AGY_EOF' > "$MOCK_BIN/agy"
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "--version" ]; then
  echo "antigravity 1.0.0-mock"
  exit 0
fi
echo '{"status":"SUCCESS","duration_seconds":0.01,"total_tokens":0}'
exit 0
MOCK_AGY_EOF
chmod +x "$MOCK_BIN/agy"

# Stub systemd-run so antigravity_run_local_systemd executes mock agy directly
cat << 'MOCK_SRUN_EOF' > "$MOCK_BIN/systemd-run"
#!/usr/bin/env bash
set -euo pipefail
while [ $# -gt 0 ]; do
  case "$1" in
    --user|--pipe|--quiet|--collect|--wait|--same-dir)
      shift ;;
    --setenv=*|--unit=*|--description=*|--working-directory=*)
      shift ;;
    --setenv|-E|-p|-u)
      shift 2 ;;
    --)
      shift; break ;;
    -*)
      shift ;;
    *)
      break ;;
  esac
done
if [ $# -gt 0 ]; then
  exec "$@"
fi
exit 0
MOCK_SRUN_EOF
chmod +x "$MOCK_BIN/systemd-run"

# Stub gdbus so D-Bus RemoteDesktop / InputCapture portal checks are deterministic & hermetic
cat << 'MOCK_GDBUS_EOF' > "$MOCK_BIN/gdbus"
#!/usr/bin/env bash
set -euo pipefail
echo "  interface org.freedesktop.portal.RemoteDesktop {"
echo "  interface org.freedesktop.portal.InputCapture {"
exit 0
MOCK_GDBUS_EOF
chmod +x "$MOCK_BIN/gdbus"

# Stub systemctl so doctor/repair never mutates host systemd user/system units
cat << 'MOCK_SYSCTL_EOF' > "$MOCK_BIN/systemctl"
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
  case "$arg" in
    is-active)
      echo "active"
      exit 0 ;;
    is-enabled)
      echo "enabled"
      exit 0 ;;
    list-units|list-timers)
      echo "knot-kdeconnect-reconcile.timer loaded active waiting"
      exit 0 ;;
  esac
done
exit 0
MOCK_SYSCTL_EOF
chmod +x "$MOCK_BIN/systemctl"

# Stub qdbus6 / qdbus / kdeconnect-cli for hermetic doctor/repair checks
cat << 'MOCK_QDBUS_EOF' > "$MOCK_BIN/qdbus6"
#!/usr/bin/env bash
set -euo pipefail
if [ "${3:-}" = "org.kde.kdeconnect.daemon.devices" ]; then
  echo "mock-dev-1"
  exit 0
fi
if [ "${3:-}" = "org.kde.kdeconnect.device.isPaired" ]; then
  echo "true"
  exit 0
fi
if [ "${3:-}" = "org.kde.kdeconnect.device.name" ]; then
  echo "mock-peer"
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
  echo "mock-local-id"
fi
exit 0
MOCK_KCLI_EOF
chmod +x "$MOCK_BIN/kdeconnect-cli"

# Stub ssh, sudo, curl, avahi-resolve, nmap, nc, ping to prevent host/network probes
cat << 'MOCK_SSH_EOF' > "$MOCK_BIN/ssh"
#!/usr/bin/env bash
set -euo pipefail
echo "ok"
exit 0
MOCK_SSH_EOF
chmod +x "$MOCK_BIN/ssh"

cat << 'MOCK_SUDO_EOF' > "$MOCK_BIN/sudo"
#!/usr/bin/env bash
set -euo pipefail
exit 1
MOCK_SUDO_EOF
chmod +x "$MOCK_BIN/sudo"

cat << 'MOCK_CURL_EOF' > "$MOCK_BIN/curl"
#!/usr/bin/env bash
set -euo pipefail
exit 7
MOCK_CURL_EOF
chmod +x "$MOCK_BIN/curl"

cat << 'MOCK_AVAHI_EOF' > "$MOCK_BIN/avahi-resolve"
#!/usr/bin/env bash
set -euo pipefail
exit 1
MOCK_AVAHI_EOF
chmod +x "$MOCK_BIN/avahi-resolve"

cat << 'MOCK_NMAP_EOF' > "$MOCK_BIN/nmap"
#!/usr/bin/env bash
set -euo pipefail
exit 0
MOCK_NMAP_EOF
chmod +x "$MOCK_BIN/nmap"

export PATH="$MOCK_BIN:$KNOT_ROOT/bin:$PATH"

# Seed isolated swarm fixture matching local hostname
LOCAL_HOST="$(bash -c "source '$KNOT_ROOT/core/lib.sh' && knot_detect_hostname")"
echo "testswarm" > "$HOME/.local/state/knot/active_swarm"
echo "testswarm" > "$HOME/.config/knot/active_swarm"
echo "desktop" > "$HOME/.config/knot/node_id"
cat << SWARM_EOF > "$HOME/.config/knot/swarms/testswarm/swarm.conf"
SWARM_ID="testswarm"
SWARM_NAME="Test Swarm"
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

PASS_COUNT=0
FAIL_COUNT=0

test_pass() {
  echo -e "  \033[1;32m[✓] PASS:\033[0m $*"
  PASS_COUNT=$((PASS_COUNT + 1))
}

test_fail() {
  echo -e "  \033[1;31m[✗] FAIL:\033[0m $*"
  FAIL_COUNT=$((FAIL_COUNT + 1))
}

echo -e "\033[1;34m============================================================\033[0m"
echo -e "\033[1;34m  KNOT MESH: HORIZON 2 BUG BASH REGRESSION TEST SUITE        \033[0m"
echo -e "\033[1;34m============================================================\033[0m"

# ------------------------------------------------------------------------------
# Test 1: BUG-016 - knot doctor --help and -h handling
# ------------------------------------------------------------------------------
echo -e "\n\033[1m[Test 1/7] Verifying 'knot doctor --help' and '-h' CLI routing...\033[0m"

doc_help_out=""
doc_help_rc=0
if doc_help_out="$(knot doctor --help 2>&1)"; then
  doc_help_rc=0
else
  doc_help_rc=$?
fi

if [ $doc_help_rc -eq 0 ] && echo "$doc_help_out" | grep -q "Usage: knot doctor"; then
  if echo "$doc_help_out" | grep -qiE "unknown option|ssh"; then
    test_fail "knot doctor --help printed usage but still triggered SSH warnings"
  else
    test_pass "knot doctor --help exited 0 with usage and no SSH dispatch"
  fi
else
  test_fail "knot doctor --help failed with exit $doc_help_rc: $doc_help_out"
fi

doc_h_out=""
doc_h_rc=0
if doc_h_out="$(knot doctor -h 2>&1)"; then
  doc_h_rc=0
else
  doc_h_rc=$?
fi

if [ $doc_h_rc -eq 0 ] && echo "$doc_h_out" | grep -q "Usage: knot doctor"; then
  test_pass "knot doctor -h exited 0 with usage"
else
  test_fail "knot doctor -h failed with exit $doc_h_rc: $doc_h_out"
fi

# ------------------------------------------------------------------------------
# Test 2: BUG-016 - knot doctor --repair usage and rejection of purged 'knot repair'
# ------------------------------------------------------------------------------
echo -e "\n\033[1m[Test 2/7] Verifying 'knot doctor --repair --help' and rejection of purged root 'knot repair'...\033[0m"

rep_help_out=""
rep_help_rc=0
if rep_help_out="$(knot doctor --repair --help 2>&1)"; then
  rep_help_rc=0
else
  rep_help_rc=$?
fi

if [ $rep_help_rc -eq 0 ] && echo "$rep_help_out" | grep -q "Usage: knot doctor"; then
  if echo "$rep_help_out" | grep -qiE "unknown option|ssh"; then
    test_fail "knot doctor --repair --help printed usage but still triggered SSH warnings"
  else
    test_pass "knot doctor --repair --help exited 0 with usage and no SSH dispatch"
  fi
else
  test_fail "knot doctor --repair --help failed with exit $rep_help_rc: $rep_help_out"
fi

rep_purged_out=""
rep_purged_rc=0
rep_purged_out="$(knot repair 2>&1)" || rep_purged_rc=$?

if [ $rep_purged_rc -eq 1 ] && echo "$rep_purged_out" | grep -q "Unknown command 'repair'"; then
  test_pass "knot repair correctly rejected as purged command (exit 1)"
else
  test_fail "knot repair was not rejected as purged command (exit $rep_purged_rc): $rep_purged_out"
fi

# ------------------------------------------------------------------------------
# Test 3: Argument parsing & local routing for doctor/repair
# ------------------------------------------------------------------------------
echo -e "\n\033[1m[Test 3/7] Verifying 'knot doctor --repair local' argument parsing...\033[0m"

doc_local_out=""
doc_local_rc=0
if doc_local_out="$(knot doctor --repair local 2>&1)"; then
  doc_local_rc=0
else
  doc_local_rc=$?
fi

if echo "$doc_local_out" | grep -q "Diagnostics for Node"; then
  if echo "$doc_local_out" | grep -qiE "unknown option|Querying node: --repair"; then
    test_fail "knot doctor --repair local misparsed target as --repair or failed SSH"
  elif echo "$doc_local_out" | grep -q "Local repair operations completed"; then
    test_pass "knot doctor --repair local parsed 'local' correctly and completed hermetic repair (zero LLM tokens)"
  else
    test_fail "knot doctor --repair local did not complete repair cleanly (rc=$doc_local_rc): $doc_local_out"
  fi
else
  test_fail "knot doctor --repair local failed with exit $doc_local_rc: $doc_local_out"
fi

# ------------------------------------------------------------------------------
# Test 4: BUG-014 - autologin_ensure_dm definition & non-fatal execution
# ------------------------------------------------------------------------------
echo -e "\n\033[1m[Test 4/7] Verifying autologin_ensure_dm implementation...\033[0m"

ensure_dm_out=""
ensure_dm_rc=0
if ensure_dm_out="$(bash -c "source '$KNOT_ROOT/core/modules/autologin.sh' && autologin_ensure_dm" 2>&1)"; then
  ensure_dm_rc=0
else
  ensure_dm_rc=$?
fi

if [ $ensure_dm_rc -eq 0 ]; then
  test_pass "autologin_ensure_dm executes cleanly with exit code 0"
else
  test_fail "autologin_ensure_dm failed with exit $ensure_dm_rc: $ensure_dm_out"
fi

# ------------------------------------------------------------------------------
# Test 5: BUG-017 - Hostname detection standardization
# ------------------------------------------------------------------------------
echo -e "\n\033[1m[Test 5/7] Verifying knot_detect_hostname fallback hierarchy...\033[0m"

detected_host=""
detected_host="$(bash -c "source '$KNOT_ROOT/core/lib.sh' && knot_detect_hostname")"

if [ -n "$detected_host" ] && [ "$detected_host" != "unknown" ]; then
  test_pass "knot_detect_hostname resolved valid host: '$detected_host'"
else
  test_fail "knot_detect_hostname returned empty or unknown"
fi

# ------------------------------------------------------------------------------
# Test 6: BUG-015 - knot swarm status eliminates false positive timeouts
# ------------------------------------------------------------------------------
echo -e "\n\033[1m[Test 6/7] Verifying 'knot swarm status' telemetry & versioning...\033[0m"

swarm_out=""
swarm_rc=0
if swarm_out="$(knot swarm status 2>&1)"; then
  swarm_rc=0
else
  swarm_rc=$?
fi

if [ $swarm_rc -ne 0 ]; then
  test_fail "knot swarm status failed with exit code $swarm_rc: $swarm_out"
else
  # Check for false-positive strings
  if echo "$swarm_out" | grep -q "KEYRING LOCKED / TIMED OUT"; then
    test_fail "knot swarm status contains false-positive 'KEYRING LOCKED / TIMED OUT'"
  elif echo "$swarm_out" | grep -q "missing"; then
    test_fail "knot swarm status contains 'missing' for CLI version"
  else
    test_pass "knot swarm status reported valid versions and zero false-positive timeouts"
  fi
fi

# ------------------------------------------------------------------------------
# Test 7: Standalone runner syntax validation (deskflow & guard heredocs)
# ------------------------------------------------------------------------------
echo -e "\n\033[1m[Test 7/7] Verifying standalone runner syntax (bash -n on heredocs)...\033[0m"

deskflow_runner_err=""
deskflow_runner_rc=0
if ! deskflow_runner_err="$(sed -n '/cat << .RUNNER_EOF. > "\$user_bin\/knot-deskflow"/,/RUNNER_EOF/p' "$KNOT_ROOT/core/modules/deskflow.sh" | sed '1d;$d' | bash -n 2>&1)"; then
  deskflow_runner_rc=1
fi

if [ $deskflow_runner_rc -eq 0 ]; then
  test_pass "knot-deskflow standalone runner passes 'bash -n' syntax verification"
else
  test_fail "knot-deskflow standalone runner syntax error: $deskflow_runner_err"
fi

guard_runner_err=""
guard_runner_rc=0
if ! guard_runner_err="$(sed -n '/cat << .SCRIPT_EOF. | sudo tee \/usr\/local\/bin\/knot-guard/,/SCRIPT_EOF/p' "$KNOT_ROOT/core/modules/guard.sh" | sed '1d;$d' | bash -n 2>&1)"; then
  guard_runner_rc=1
fi

if [ $guard_runner_rc -eq 0 ]; then
  test_pass "knot-guard standalone script passes 'bash -n' syntax verification"
else
  test_fail "knot-guard standalone script syntax error: $guard_runner_err"
fi

# ------------------------------------------------------------------------------
# Summary & Exit
# ------------------------------------------------------------------------------
echo -e "\n\033[1;34m============================================================\033[0m"
if [ $FAIL_COUNT -eq 0 ]; then
  echo -e "\033[1;32m✔ ALL $PASS_COUNT REGRESSION TESTS PASSED (0 failures)\033[0m"
  echo -e "\033[1;34m============================================================\033[0m"
  exit 0
else
  echo -e "\033[1;31m✖ REGRESSION SUITE FAILED ($FAIL_COUNT failures, $PASS_COUNT passes)\033[0m"
  echo -e "\033[1;34m============================================================\033[0m"
  exit 1
fi
