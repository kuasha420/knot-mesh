#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Consolidated KDE Connect, Clipboard & Autologin Suite
# Exercises real product functions in core/modules/{kdeconnect,autologin,doctor}.sh.

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
unset KNOT_NODE_ID KNOT_RUN_ID KNOT_ACTIVE_SWARM

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

export HOME="$TMP_DIR/home"
export KNOT_RUNTIME_DIR="$TMP_DIR/run"
export XDG_RUNTIME_DIR="$TMP_DIR/xdg_runtime"
unset DBUS_SESSION_BUS_ADDRESS
MOCK_BIN="$TMP_DIR/mock_bin"
CLIP_BUF="$TMP_DIR/clipboard.buf"
FLATPAK_LOG="$TMP_DIR/flatpak.log"
export CLIP_BUF FLATPAK_LOG

mkdir -p "$HOME/.config/kdeconnect" \
         "$HOME/.config/knot/swarms/testswarm/nodes" \
         "$HOME/.config/systemd/user" \
         "$HOME/.local/state/knot" \
         "$HOME/.local/bin" \
         "$KNOT_RUNTIME_DIR" \
         "$XDG_RUNTIME_DIR" \
         "$MOCK_BIN"
: > "$CLIP_BUF"
: > "$FLATPAK_LOG"
ln -sf "$KNOT_ROOT/bin/knot" "$HOME/.local/bin/knot"

# Hermetic stubs (clipboard + D-Bus + systemd + fast network)
cat << 'EOF' > "$MOCK_BIN/qdbus6"
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "org.kde.klipper" ] && [ "${2:-}" = "/klipper" ]; then
  case "${3:-}" in
    setClipboardContents|org.kde.klipper.klipper.setClipboardContents)
      printf '%s' "${4:-}" > "$CLIP_BUF"; exit 0 ;;
    getClipboardContents|org.kde.klipper.klipper.getClipboardContents)
      cat "$CLIP_BUF"; exit 0 ;;
  esac
fi
if [ "${1:-}" = "org.kde.kdeconnect" ] && [ "${2:-}" = "/modules/kdeconnect" ]; then
  [ "${3:-}" = "org.kde.kdeconnect.daemon.devices" ] && echo "mock-device-001"
  exit 0
fi
if [ "${1:-}" = "org.kde.kdeconnect" ] && [[ "${2:-}" == /modules/kdeconnect/devices/* ]]; then
  case "${3:-}" in
    org.kde.kdeconnect.device.isPaired) echo "true" ;;
    org.kde.kdeconnect.device.isPairRequestedByPeer) echo "false" ;;
    org.kde.kdeconnect.device.name) echo "mock-peer" ;;
  esac
  exit 0
fi
exit 0
EOF

cat << 'EOF' > "$MOCK_BIN/wl-copy"
#!/usr/bin/env bash
set -euo pipefail
while [ $# -gt 0 ]; do
  case "$1" in
    --type|-t) shift 2 ;;
    -n|--trim-newline|--foreground|--primary) shift ;;
    --) shift; break ;;
    -*) shift ;;
    *) break ;;
  esac
done
if [ $# -gt 0 ]; then printf '%s' "$*" > "$CLIP_BUF"; else cat > "$CLIP_BUF"; fi
EOF

cat << 'EOF' > "$MOCK_BIN/wl-paste"
#!/usr/bin/env bash
set -euo pipefail
cat "$CLIP_BUF"
EOF

cat << 'EOF' > "$MOCK_BIN/kdeconnect-cli"
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  --my-id) echo "mock-device-id-999" ;;
  -a) echo "1 device found: - mock-device-001: mock-peer (paired and reachable)" ;;
  *) exit 0 ;;
esac
EOF

cat << 'EOF' > "$MOCK_BIN/systemctl"
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
  case "$arg" in
    is-active) echo "active"; exit 0 ;;
    is-enabled) echo "enabled"; exit 0 ;;
  esac
done
exit 0
EOF

cat << 'EOF' > "$MOCK_BIN/gdbus"
#!/usr/bin/env bash
set -euo pipefail
echo "  interface org.freedesktop.portal.RemoteDesktop {"
echo "  interface org.freedesktop.portal.InputCapture {"
EOF

cat << 'EOF' > "$MOCK_BIN/flatpak"
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "$FLATPAK_LOG"
case "${1:-}" in
  list)
    if [ -n "${MOCK_FLATPAK_LIST_OUT:-}" ]; then
      printf '%s\n' "$MOCK_FLATPAK_LIST_OUT"
    fi
    exit 0
    ;;
  permissions)
    if [ -n "${MOCK_FLATPAK_PERMS_FILE:-}" ] && [ -f "$MOCK_FLATPAK_PERMS_FILE" ]; then
      cat "$MOCK_FLATPAK_PERMS_FILE"
    elif [ -n "${MOCK_FLATPAK_PERMS_OUT:-}" ]; then
      printf '%s\n' "$MOCK_FLATPAK_PERMS_OUT"
    fi
    exit "${MOCK_FLATPAK_PERMS_RC:-0}"
    ;;
  permission-set)
    exit 0
    ;;
esac
exit 0
EOF

cat << 'EOF' > "$MOCK_BIN/systemd-run"
#!/usr/bin/env bash
set -euo pipefail
while [ $# -gt 0 ]; do
  case "$1" in
    --setenv|-E|-p|-u) shift 2 ;;
    --) shift; break ;;
    -*) shift ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] && exec "$@"
EOF

for stub in ssh nmap nc socat; do
  printf '#!/usr/bin/env bash\nset -euo pipefail\necho "ok"\n' > "$MOCK_BIN/$stub"
done
for stub in sudo avahi-resolve getent; do
  printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 1\n' > "$MOCK_BIN/$stub"
done
printf '#!/usr/bin/env bash\nset -euo pipefail\necho "64 bytes from 127.0.0.1: icmp_seq=1 ttl=64 time=0.200 ms"\n' > "$MOCK_BIN/ping"

chmod +x "$MOCK_BIN"/*
ln -sf "$MOCK_BIN/qdbus6" "$MOCK_BIN/qdbus"
export PATH="$MOCK_BIN:$PATH"

cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/nodes/peer1.json"
{"id":"peer1","hostname":"peer1-host","user":"testuser","port":22,"ip_hint":"192.168.1.101"}
EOF
echo "testswarm" > "$HOME/.config/knot/active_swarm"
echo "testswarm" > "$HOME/.local/state/knot/active_swarm"

echo "=== [1/4] Systemd Reconcile Unit Verification ==="
for u in knot-kdeconnect-reconcile.service knot-kdeconnect-reconcile.timer knot-autologin-reconcile.service knot-autologin-reconcile.timer; do
  test -f "$KNOT_ROOT/systemd/$u"
done
if command -v systemd-analyze >/dev/null; then
  sa_rc=0
  sa_out="$(systemd-analyze --user verify "$KNOT_ROOT/systemd/knot-kdeconnect-reconcile.service" "$KNOT_ROOT/systemd/knot-kdeconnect-reconcile.timer" 2>&1)" || sa_rc=$?
  if [ "$sa_rc" -ne 0 ] && ! echo "$sa_out" | grep -qiE "Failed to connect to bus|not been booted with systemd|No medium found"; then
    echo "FAIL: systemd-analyze verify failed ($sa_rc): $sa_out" >&2
    exit 1
  fi
fi
echo "  -> Systemd unit files verified: OK"

echo "=== [2/4] Real Clipboard Pipeline Round-Trips (Short, Multi-line, URL, >16KB) ==="
source "$KNOT_ROOT/core/lib.sh"
source "$KNOT_ROOT/core/modules/kdeconnect.sh"
source "$KNOT_ROOT/core/modules/autounlock.sh"
source "$KNOT_ROOT/core/modules/autologin.sh"

for payload in \
  "KnotMesh-Short-Test" \
  $'Line 1: Knot\nLine 2: Clipboard' \
  "https://example.org/oauth?scope=openid%20email&state=42" \
  "HDR_$(head -c 16384 < /dev/urandom | base64 | tr -d '\r\n')_END"; do
  kdeconnect_set_clipboard "$payload"
  got="$(kdeconnect_get_clipboard)"
  [ "${got%$'\n'}" = "${payload%$'\n'}" ] || { echo "FAIL: clipboard mismatch for len=${#payload}" >&2; exit 1; }
done
echo "  -> Short, multiline, URL, and >16KB clipboard round-trips: OK"

echo "=== [3/4] Autologin Check/Doctor & KDE Connect CLI Dispatch ==="
check_rc=0
check_state="$(autologin_check)" || check_rc=$?
case "$check_state" in
  IS_ANCHOR|SESSION_LOCKED|ALREADY_LOGGED_IN|DM_MIGRATION_RECOMMENDED|READY_FOR_AUTOLOGIN)
    [ "$check_rc" -eq 0 ] || { echo "FAIL: autologin_check '$check_state' returned rc=$check_rc (expected 0)" >&2; exit 1; }
    ;;
  OUTSIDE_FENCE|ANCHOR_LOCKED)
    [ "$check_rc" -eq 1 ] || { echo "FAIL: autologin_check '$check_state' returned rc=$check_rc (expected 1)" >&2; exit 1; }
    ;;
  ANCHOR_OFFLINE)
    [ "$check_rc" -eq 2 ] || { echo "FAIL: autologin_check '$check_state' returned rc=$check_rc (expected 2)" >&2; exit 1; }
    ;;
  *) echo "FAIL: unrecognized autologin_check state '$check_state' (rc=$check_rc)" >&2; exit 1 ;;
esac
autologin_doctor >/dev/null

status_out="$("$KNOT_ROOT/bin/knot" kdeconnect status)"
echo "$status_out" | grep -q "mock-device-id-999"

pair_rc=0
pair_out="$("$KNOT_ROOT/bin/knot" kdeconnect pair 2>&1)" || pair_rc=$?
[ "$pair_rc" -ne 0 ] && [ -n "$pair_out" ]

reconcile_out="$("$KNOT_ROOT/bin/knot" kdeconnect reconcile 2>&1)"
echo "$reconcile_out" | grep -q "KDE Connect mesh reconciliation completed"
echo "  -> Autologin & KDE Connect CLI dispatch: OK"

echo "=== [4/4] Doctor Local Diagnostics, Flatpak Isolation & customDevices Reconciliation ==="
source "$KNOT_ROOT/core/modules/doctor.sh"

# 4a. Default sandbox (no Flatpak Deskflow installed, DBUS unset): must NOT call permission-set
: > "$FLATPAK_LOG"
doc_rc=0
doc_out="$(doctor_check_local 2>&1)" || doc_rc=$?
echo "$doc_out" | grep -q "\[KDE Connect & Mesh Clipboard Sync\]"
if echo "$doc_out" | grep -q "Flatpak kde-authorized remote-desktop permission not set"; then
  echo "FAIL: unexpected Flatpak kde-authorized WARN when no Deskflow Flatpak is installed" >&2
  exit 1
fi

if _doctor_has_deskflow_flatpak; then
  echo "FAIL: _doctor_has_deskflow_flatpak returned true with empty flatpak list" >&2
  exit 1
fi

rep_rc=0
rep_out="$(doctor_repair_local 2>&1)" || rep_rc=$?
echo "$rep_out" | grep -q "Local repair operations completed"
test -f "$HOME/.config/systemd/user/knot-kdeconnect-reconcile.service"
test -f "$HOME/.config/systemd/user/knot-kdeconnect-reconcile.timer"
# Note: deskflow_configure (core/modules/deskflow.sh:728-736) is gated separately in its own slice;
# verify here that no live Flatpak DB was created under sandbox HOME and all calls hit our mock.
if [ -e "$HOME/.local/share/flatpak/db/kde-authorized" ]; then
  echo "FAIL: real Flatpak DB file created under sandbox HOME" >&2
  exit 1
fi

# 4b. Regression: Flatpak Deskflow installed + >128 KB permissions output must NOT hit SIGPIPE (rc=141)
BIG_PERMS="$TMP_DIR/big_flatpak_perms.txt"
python3 - << PY_BIG > "$BIG_PERMS"
print("kde-authorized\tremote-desktop\torg.deskflow.deskflow\tyes\t0x00")
line = "kde-authorized\tremote-desktop\tstale-token-0123456789abcdef\tyes\t0x00\n"
print(line * 2600, end="")
PY_BIG
big_size="$(wc -c < "$BIG_PERMS")"
[ "$big_size" -gt 131072 ] || { echo "FAIL: big perms fixture too small ($big_size)" >&2; exit 1; }

: > "$FLATPAK_LOG"
fp_doc_rc=0
fp_doc_out="$(DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus" \
  MOCK_FLATPAK_LIST_OUT="Deskflow	org.deskflow.deskflow	1.0	stable" \
  MOCK_FLATPAK_PERMS_FILE="$BIG_PERMS" \
  doctor_check_local 2>&1)" || fp_doc_rc=$?
[ "$fp_doc_rc" -ne 141 ] || { echo "FAIL: doctor_check_local hit SIGPIPE (rc=141) on >128KB flatpak permissions" >&2; exit 1; }
echo "$fp_doc_out" | grep -q "Flatpak kde-authorized remote-desktop permission is granted"
grep -q "permissions kde-authorized" "$FLATPAK_LOG"

# 4c. Regression: Authoritative customDevices pruning removes stale DHCP IPs and logs exact value
expected_peer_ip="$("$KNOT_ROOT/bin/knot" resolve peer1 22)"
cat << 'EOF' > "$HOME/.config/kdeconnect/config"
[General]
customDevices=192.0.2.10,192.0.2.11,192.0.2.12,192.168.1.101
keyAlgorithm=EC
EOF
cfg_out="$(kdeconnect_configure_custom_devices 2>&1)"
echo "$cfg_out" | grep -qF "atomically reconciled ($expected_peer_ip)"
actual_custom="$(awk -F= '/^customDevices=/ {print $2}' "$HOME/.config/kdeconnect/config")"
[ "$actual_custom" = "$expected_peer_ip" ] || { echo "FAIL: stale customDevices retained: '$actual_custom' (expected '$expected_peer_ip')" >&2; exit 1; }

# 4d. Regression: Native Deskflow reports clean status without Flatpak WARN
printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MOCK_BIN/deskflow-core"
chmod +x "$MOCK_BIN/deskflow-core"
: > "$FLATPAK_LOG"
nat_doc_rc=0
nat_doc_out="$(MOCK_FLATPAK_LIST_OUT="" doctor_check_local 2>&1)" || nat_doc_rc=$?
echo "$nat_doc_out" | grep -q "Native Deskflow detected; Flatpak kde-authorized remote-desktop permission not required"
if grep -q "permissions" "$FLATPAK_LOG"; then
  echo "FAIL: doctor_check_local queried flatpak permissions for native Deskflow" >&2
  exit 1
fi
rm -f "$MOCK_BIN/deskflow-core"

# 4e. Regression: Flatpak Deskflow repair path calls permission-set when DBUS_SESSION_BUS_ADDRESS is set
: > "$FLATPAK_LOG"
fp_rep_rc=0
fp_rep_out="$(DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus" \
  MOCK_FLATPAK_LIST_OUT="Deskflow	org.deskflow.deskflow	1.0	stable" \
  doctor_repair_local 2>&1)" || fp_rep_rc=$?
grep -q "permission-set kde-authorized remote-desktop org.deskflow.deskflow yes" "$FLATPAK_LOG"
echo "  -> Doctor check, Flatpak isolation (>128KB SIGPIPE-safe), & customDevices reconciliation: OK"
