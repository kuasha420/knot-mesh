#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Deskflow KVM Runner, Flock Lock Guard & Pure-SSH TLS Cert-Drift Suite
# Hermetic: mocks ssh, getent, avahi-resolve, nmap, nc, ping, systemctl, qdbus6, gdbus, sudo.

export KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

export HOME="$TMP_DIR/home"
export KNOT_RUNTIME_DIR="$TMP_DIR/run"
MOCK_BIN="$TMP_DIR/mock_bin"
mkdir -p "$HOME/.config/Deskflow" "$HOME/.local/state/knot" \
         "$HOME/.config/knot/swarms/testswarm/nodes" "$KNOT_RUNTIME_DIR" "$MOCK_BIN"

cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/topology.json"
{"anchor":"desktop","screens":["desktop","laptop"],"layout":{"desktop":{"left":{"node":"laptop","span":[60,100]}}}}
EOF
cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/nodes/desktop.json"
{"id":"desktop","hostname":"test-anchor","role":"anchor","display":{"resolution":"2560x1440"}}
EOF
cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/nodes/laptop.json"
{"id":"laptop","hostname":"test-strand","role":"strand","display":{"resolution":"1920x1080"}}
EOF
echo "testswarm" > "$HOME/.local/state/knot/active_swarm"

# Fast hermetic mocks (prevents real DNS/network/systemd probes in doctor_check_local & resolver)
cat << 'EOF' > "$MOCK_BIN/ssh"
#!/usr/bin/env bash
set -euo pipefail
cmd=""
target=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o|-p|-i|-e) shift 2 ;;
    -*) shift ;;
    *) if [ -z "$target" ]; then target="$1"; shift; else cmd="$*"; break; fi ;;
  esac
done
if [[ "$cmd" == *"deskflow.pem"* ]]; then
  if [ "${MOCK_SSH_MODE:-fail}" = "fail" ]; then
    echo "ssh: connect to host ${target:-anchor}: Connection refused" >&2
    exit 255
  fi
  cat "$MOCK_SSH_SRC"
  exit 0
fi
echo "ok"
EOF
for stub in avahi-resolve getent sudo; do
  printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 1\n' > "$MOCK_BIN/$stub"
done
for stub in nmap nc socat; do
  printf '#!/usr/bin/env bash\nset -euo pipefail\necho "ok"\n' > "$MOCK_BIN/$stub"
done
printf '#!/usr/bin/env bash\nset -euo pipefail\necho "64 bytes from 127.0.0.1: icmp_seq=1 ttl=64 time=0.200 ms"\n' > "$MOCK_BIN/ping"
cat << 'EOF' > "$MOCK_BIN/systemctl"
#!/usr/bin/env bash
set -euo pipefail
if [ -n "${MOCK_SYSTEMCTL_LOG:-}" ]; then
  printf '%s\n' "$*" >> "$MOCK_SYSTEMCTL_LOG"
fi
for arg in "$@"; do
  case "$arg" in
    is-active) echo "active"; exit 0 ;;
    is-enabled) echo "enabled"; exit 0 ;;
    list-unit-files) echo "plasma-xdg-desktop-portal-kde.service enabled"; exit 0 ;;
    restart)
      if [ -n "${MOCK_PORTAL_HEALED_MARKER:-}" ] && [[ "$*" == *"xdg-desktop-portal.service"* ]]; then
        touch "$MOCK_PORTAL_HEALED_MARKER"
      fi
      exit 0
      ;;
  esac
done
exit 0
EOF
cat << 'EOF' > "$MOCK_BIN/pgrep"
#!/usr/bin/env bash
set -euo pipefail
if [ -n "${MOCK_PROC_LOG:-}" ]; then
  printf 'pgrep %s\n' "$*" >> "$MOCK_PROC_LOG"
fi
echo "999999"
exit 0
EOF
cat << 'EOF' > "$MOCK_BIN/pkill"
#!/usr/bin/env bash
set -euo pipefail
if [ -n "${MOCK_PROC_LOG:-}" ]; then
  printf 'pkill %s\n' "$*" >> "$MOCK_PROC_LOG"
fi
exit 0
EOF
cat << 'EOF' > "$MOCK_BIN/busctl"
#!/usr/bin/env bash
set -euo pipefail
if [[ "$*" == *"org.freedesktop.impl.portal.desktop.kde"* ]]; then
  echo "u ${MOCK_PORTAL_BE_VER:-2}"
  exit 0
fi
if [ -n "${MOCK_PORTAL_HEALED_MARKER:-}" ] && [ -f "$MOCK_PORTAL_HEALED_MARKER" ]; then
  echo "u 2"
  exit 0
fi
echo "u ${MOCK_PORTAL_FE_VER:-2}"
exit 0
EOF
cat << 'EOF' > "$MOCK_BIN/gdbus"
#!/usr/bin/env bash
set -euo pipefail
echo "  interface org.freedesktop.portal.RemoteDesktop {"
echo "  interface org.freedesktop.portal.InputCapture {"
EOF
printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MOCK_BIN/qdbus6"
printf '#!/usr/bin/env bash\nset -euo pipefail\necho "deskflow-core invoked with: $*"\n' > "$MOCK_BIN/deskflow-core"
chmod +x "$MOCK_BIN"/*
ln -sf "$MOCK_BIN/qdbus6" "$MOCK_BIN/qdbus"
export PATH="$MOCK_BIN:$PATH"

autounlock_configure() { return 0; }
source "$KNOT_ROOT/core/modules/deskflow.sh"

echo "=== [1/4] Deskflow Server Config Compilation (Unlocked & Locked) ==="
CONF_FILE="$HOME/.config/Deskflow/deskflow-server.conf"
deskflow_compile_server_config "unlocked"
grep -q "left(60,100) = test-strand(0,100)" "$CONF_FILE"
grep -q "right(0,100) = test-anchor(60,100)" "$CONF_FILE"

deskflow_compile_server_config "locked"
anchor_links="$(awk '/test-anchor:/{flag=1; next} /^[[:space:]]*[a-zA-Z0-9_-]+:/{flag=0} flag && /=/{print}' "$CONF_FILE")"
[ -z "$anchor_links" ]
deskflow_write_server_conf "unlocked"
grep -q "left(60,100) = test-strand(0,100)" "$CONF_FILE"
echo "  -> Unlocked, locked & legacy alias compilation: OK"

echo "=== [2/4] Client & Server Runner Lifecycle (Standalone, Lock, Mute, Unset KNOT_ROOT) ==="
RUNNER="$TMP_DIR/mock_bin/knot-deskflow-runner"
sed -n '/RUNNER_EOF'\''/,/RUNNER_EOF/p' "$KNOT_ROOT/core/modules/deskflow.sh" | sed '1d;$d' > "$RUNNER"
chmod +x "$RUNNER"
bash -n "$RUNNER"

cat << 'EOF' > "$MOCK_BIN/knot"
#!/usr/bin/env bash
[ "${1:-}" = "resolve" ] && { echo "10.0.0.42"; exit 0; }
exit 0
EOF
chmod +x "$MOCK_BIN/knot"

echo "none" > "$HOME/.local/state/knot/active_swarm"
standalone_out="$("$RUNNER")"
echo "$standalone_out" | grep -q "Active swarm is none"
PROC_LOG="$TMP_DIR/proc.log"
MOCK_PROC_LOG="$PROC_LOG" "$RUNNER" stop >/dev/null
grep -qF "pkill -f deskflow-core" "$PROC_LOG"

echo "testswarm" > "$HOME/.local/state/knot/active_swarm"
printf 'ANCHOR_ID="desktop"\nANCHOR_HOST="test-anchor"\nSWARM_NAME="Test Swarm"\n' > "$HOME/.config/knot/swarms/testswarm/swarm.conf"
PORTAL_SYS_LOG="$TMP_DIR/portal_sys.log"
PORTAL_HEALED="$TMP_DIR/portal_healed"
MOCK_PORTAL_FE_VER=1 MOCK_PORTAL_BE_VER=2 MOCK_SYSTEMCTL_LOG="$PORTAL_SYS_LOG" MOCK_PORTAL_HEALED_MARKER="$PORTAL_HEALED" "$RUNNER" >/dev/null
grep -qF "restart xdg-desktop-portal.service" "$PORTAL_SYS_LOG"
test -f "$PORTAL_HEALED"
grep -q "remoteHost=10.0.0.42" "$HOME/.config/Deskflow/Deskflow.conf"

# Server mode: unlocked -> locked -> muted -> KNOT_ROOT unset via symlink
CURRENT_HOST="$(tr -d '[:space:]' < /proc/sys/kernel/hostname)"
printf 'ANCHOR_ID="%s"\nANCHOR_HOST="%s"\nSWARM_NAME="Test Swarm"\n' "$CURRENT_HOST" "$CURRENT_HOST" > "$HOME/.config/knot/swarms/testswarm/swarm.conf"
printf '{"id":"%s","hostname":"%s","role":"anchor","display":{"resolution":"2560x1440"}}\n' "$CURRENT_HOST" "$CURRENT_HOST" > "$HOME/.config/knot/swarms/testswarm/nodes/${CURRENT_HOST}.json"
printf '{"anchor":"%s","screens":["%s","test-strand"],"layout":{"%s":{"left":{"node":"test-strand","span":[0,100]}}}}\n' "$CURRENT_HOST" "$CURRENT_HOST" "$CURRENT_HOST" > "$HOME/.config/knot/swarms/testswarm/topology.json"

echo "unlocked" > "$HOME/.local/state/knot/kvm_lock"
"$RUNNER" >/dev/null
grep -q "left(0,100) = test-strand(0,100)" "$CONF_FILE"

echo "locked" > "$HOME/.local/state/knot/kvm_lock"
"$RUNNER" >/dev/null
[ -z "$(awk -v host="${CURRENT_HOST}:" '$0 ~ host {flag=1; next} /^[[:space:]]*[a-zA-Z0-9_-]+:/{flag=0} flag && /=/{print}' "$CONF_FILE")" ]

echo "unlocked" > "$HOME/.local/state/knot/kvm_lock"
touch "$HOME/.local/state/knot/vmon_muted_deskflow_test-strand"
"$RUNNER" >/dev/null
[ -z "$(awk -v host="${CURRENT_HOST}:" '$0 ~ host {flag=1; next} /^[[:space:]]*[a-zA-Z0-9_-]+:/{flag=0} flag && /=/{print}' "$CONF_FILE")" ]
rm -f "$HOME/.local/state/knot/vmon_muted_deskflow_test-strand"

rm -f "$CONF_FILE"
SYMLINK_DIR="$TMP_DIR/sym_bin"
mkdir -p "$SYMLINK_DIR"
ln -sf "$KNOT_ROOT/bin/knot" "$SYMLINK_DIR/knot"
PATH="$SYMLINK_DIR:$PATH" env -u KNOT_ROOT "$RUNNER" >/dev/null
test -f "$CONF_FILE"
echo "  -> Client/server runner modes, mute & symlink KNOT_ROOT discovery: OK"

echo "=== [3/4] deskflow_set_lock State Transitions, topology.json SSOT & flock Debounce ==="
TOPO_FILE="$HOME/.config/knot/swarms/testswarm/topology.json"
echo "unlocked" > "$HOME/.local/state/knot/kvm_lock"
deskflow_set_lock "locked" && [ "$(deskflow_get_lock)" = "locked" ]
python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); assert d.get("locked") is True, f"expected True, got {d!r}"' "$TOPO_FILE"

deskflow_set_lock "toggle" && [ "$(deskflow_get_lock)" = "unlocked" ]
python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); assert d.get("locked") is False, f"expected False, got {d!r}"' "$TOPO_FILE"

# Strand SSOT: topology.json["locked"] overrides stale opposite local kvm_lock
echo "unlocked" > "$HOME/.local/state/knot/kvm_lock"
python3 -c 'import json, sys; p = sys.argv[1]; d = json.load(open(p)); d["locked"] = True; json.dump(d, open(p, "w"))' "$TOPO_FILE"
[ "$(deskflow_get_lock)" = "locked" ]

echo "locked" > "$HOME/.local/state/knot/kvm_lock"
python3 -c 'import json, sys; p = sys.argv[1]; d = json.load(open(p)); d["locked"] = False; json.dump(d, open(p, "w"))' "$TOPO_FILE"
[ "$(deskflow_get_lock)" = "unlocked" ]

# Fallback: missing "locked" key falls back to local kvm_lock
python3 -c 'import json, sys; p = sys.argv[1]; d = json.load(open(p)); d.pop("locked", None); json.dump(d, open(p, "w"))' "$TOPO_FILE"
echo "locked" > "$HOME/.local/state/knot/kvm_lock"
[ "$(deskflow_get_lock)" = "locked" ]
echo "unlocked" > "$HOME/.local/state/knot/kvm_lock"
[ "$(deskflow_get_lock)" = "unlocked" ]

inv_rc=0
inv_out="$(deskflow_set_lock "invalid_state_xyz" 2>&1)" || inv_rc=$?
[ "$inv_rc" -ne 0 ] && [ "$(deskflow_get_lock)" = "unlocked" ] && [ -n "$inv_out" ]

exec 9>"$HOME/.local/state/knot/kvm_lock.lock"
flock -n 9
deskflow_set_lock "locked"
[ "$(deskflow_get_lock)" = "unlocked" ]
flock -u 9
exec 9>&-
echo "  -> State transitions, topology.json SSOT, invalid rejection & flock debounce: OK"

echo "=== [4/4] Deskflow TLS Cert-Drift Backup, Repair & doctor_check_local ==="
TLS_ROOT="$TMP_DIR/tls"
AUTH_PEM="$TLS_ROOT/auth.pem"
DRIFT_PEM="$TLS_ROOT/drift.pem"
BAD_PAYLOAD="$TLS_ROOT/bad.txt"
mkdir -p "$TLS_ROOT/anchor/.config/Deskflow/tls" "$TLS_ROOT/strand/.config/Deskflow/tls" \
         "$TLS_ROOT/unreach/.config/Deskflow/tls" "$TLS_ROOT/missing/.config/Deskflow/tls" \
         "$TLS_ROOT/doc/.config/Deskflow/tls" "$TLS_ROOT/doc/.config/knot/swarms/testswarm/nodes" "$TLS_ROOT/doc/.local/state/knot"

# Fast EC P-256 certs (~20x faster than RSA 2048, identical X.509 SHA-256 verification path)
openssl req -x509 -nodes -days 30 -subj "/CN=Deskflow-Anchor" -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
  -keyout "$AUTH_PEM" -out "$AUTH_PEM" 2>"$TLS_ROOT/openssl1.log"
openssl req -x509 -nodes -days 30 -subj "/CN=Deskflow-Drift" -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
  -keyout "$DRIFT_PEM" -out "$DRIFT_PEM" 2>"$TLS_ROOT/openssl2.log"
printf '<html>502 Bad Gateway</html>\n' > "$BAD_PAYLOAD"

AUTH_FP="$(deskflow_cert_sha256 "$AUTH_PEM")"
DRIFT_FP="$(deskflow_cert_sha256 "$DRIFT_PEM")"
[ "$AUTH_FP" != "$DRIFT_FP" ]

# 4a. Anchor generates 0600 cert & pins
deskflow_sync_tls_trust 1 "$TLS_ROOT/anchor" "$TLS_ROOT/anchor/.config/Deskflow/tls" "test-anchor" "desktop"
ANC_FP="$(deskflow_cert_sha256 "$TLS_ROOT/anchor/.config/Deskflow/tls/deskflow.pem")"
[ "$(stat -c '%a' "$TLS_ROOT/anchor/.config/Deskflow/tls/deskflow.pem")" = "600" ]
[ "$(cat "$TLS_ROOT/anchor/.config/Deskflow/tls/trusted-servers")" = "v2:sha256:${ANC_FP}" ]

# 4b. Strand drift -> pure-SSH cert fetch, 0600 backup, authoritative replace, idempotent second run
cp "$DRIFT_PEM" "$TLS_ROOT/strand/.config/Deskflow/tls/deskflow.pem"
chmod 644 "$TLS_ROOT/strand/.config/Deskflow/tls/deskflow.pem"
MOCK_SSH_MODE=ok MOCK_SSH_SRC="$AUTH_PEM" deskflow_sync_tls_trust 0 "$TLS_ROOT/strand" "$TLS_ROOT/strand/.config/Deskflow/tls" "test-anchor" "desktop"
[ "$(deskflow_cert_sha256 "$TLS_ROOT/strand/.config/Deskflow/tls/deskflow.pem")" = "$AUTH_FP" ]
[ "$(stat -c '%a' "$TLS_ROOT/strand/.config/Deskflow/tls/deskflow.pem")" = "600" ]
[ "$(cat "$TLS_ROOT/strand/.config/Deskflow/tls/trusted-clients")" = "v2:sha256:${AUTH_FP}" ]
BAK_BEFORE="$(ls -1 "$TLS_ROOT/strand/.local/state/knot/deskflow.pem.drifted-"*.bak | wc -l)"
[ "$BAK_BEFORE" -eq 1 ]
MOCK_SSH_MODE=ok MOCK_SSH_SRC="$AUTH_PEM" deskflow_sync_tls_trust 0 "$TLS_ROOT/strand" "$TLS_ROOT/strand/.config/Deskflow/tls" "test-anchor" "desktop"
[ "$(ls -1 "$TLS_ROOT/strand/.local/state/knot/deskflow.pem.drifted-"*.bak | wc -l)" -eq "$BAK_BEFORE" ]

# 4c. Anchor SSH unreachable & invalid payload refuse blind pinning
cp "$DRIFT_PEM" "$TLS_ROOT/unreach/.config/Deskflow/tls/deskflow.pem"
printf 'v2:sha256:%s\n' "$AUTH_FP" > "$TLS_ROOT/unreach/.config/Deskflow/tls/trusted-servers"
unr_rc=0; unr_out="$(MOCK_SSH_MODE=fail deskflow_sync_tls_trust 0 "$TLS_ROOT/unreach" "$TLS_ROOT/unreach/.config/Deskflow/tls" "test-anchor" "desktop" 2>&1)" || unr_rc=$?
[ "$unr_rc" -ne 0 ] && [ "$(cat "$TLS_ROOT/unreach/.config/Deskflow/tls/trusted-servers")" = "v2:sha256:${AUTH_FP}" ]

miss_rc=0; miss_out="$(MOCK_SSH_MODE=fail deskflow_sync_tls_trust 0 "$TLS_ROOT/missing" "$TLS_ROOT/missing/.config/Deskflow/tls" "test-anchor" "desktop" 2>&1)" || miss_rc=$?
[ "$miss_rc" -ne 0 ] && [ ! -f "$TLS_ROOT/missing/.config/Deskflow/tls/deskflow.pem" ]

bad_rc=0; bad_out="$(MOCK_SSH_MODE=ok MOCK_SSH_SRC="$BAD_PAYLOAD" deskflow_sync_tls_trust 0 "$TLS_ROOT/unreach" "$TLS_ROOT/unreach/.config/Deskflow/tls" "test-anchor" "desktop" 2>&1)" || bad_rc=$?
[ "$bad_rc" -ne 0 ] && [ "$(cat "$TLS_ROOT/unreach/.config/Deskflow/tls/trusted-servers")" = "v2:sha256:${AUTH_FP}" ]

# 4d. doctor_check_local flags drift vs aligned cert over pure SSH
echo "testswarm" > "$TLS_ROOT/doc/.local/state/knot/active_swarm"
printf 'SWARM_ID="testswarm"\nANCHOR_ID="desktop"\nANCHOR_HOST="test-anchor"\n' > "$TLS_ROOT/doc/.config/knot/swarms/testswarm/swarm.conf"
cp "$DRIFT_PEM" "$TLS_ROOT/doc/.config/Deskflow/tls/deskflow.pem"
source "$KNOT_ROOT/core/modules/doctor.sh"
d1_rc=0; d1_out="$(HOME="$TLS_ROOT/doc" KNOT_NODE_ID="laptop" MOCK_SSH_MODE=ok MOCK_SSH_SRC="$AUTH_PEM" doctor_check_local 2>&1)" || d1_rc=$?
[ "$d1_rc" -ne 0 ] && echo "$d1_out" | grep -q "DRIFT detected"

cp "$AUTH_PEM" "$TLS_ROOT/doc/.config/Deskflow/tls/deskflow.pem"
d2_rc=0; d2_out="$(HOME="$TLS_ROOT/doc" KNOT_NODE_ID="laptop" MOCK_SSH_MODE=ok MOCK_SSH_SRC="$AUTH_PEM" doctor_check_local 2>&1)" || d2_rc=$?
echo "$d2_out" | grep -q "matches authoritative Anchor ("
echo "  -> Pure-SSH TLS drift detection, 0600 backup/pinning, unreachable refusal & doctor check: OK"
