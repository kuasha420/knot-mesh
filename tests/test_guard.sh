#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Network Guard Hygiene, Ownership & State-Diff Idempotency Suite

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

GUARD_MODULE="$KNOT_ROOT/core/modules/guard.sh"
RUNNER="$TMP_DIR/knot-guard"
sed -n '/SCRIPT_EOF'\''/,/SCRIPT_EOF/p' "$GUARD_MODULE" | sed '1d;$d' > "$RUNNER"
chmod 755 "$RUNNER"

echo "=== [1/4] Syntax & Purged Reference Hygiene ==="
bash -n "$GUARD_MODULE"
bash -n "$RUNNER"

if grep -nE 'knot-hub|knot-agent|4242' "$GUARD_MODULE"; then
  echo "FAIL: found purged knot-hub/knot-agent/4242 reference in guard.sh" >&2
  exit 1
fi
echo "  -> bash -n & zero purged refs: OK"

echo "=== [2/4] Explicit user:group chown Syntax ==="
grep -q 'chown "\${uname}:\${ugroup}"' "$RUNNER"
if grep -nE 'chown "\$uname"' "$RUNNER"; then
  echo "FAIL: found bare chown \"\$uname\" without group in knot-guard" >&2
  exit 1
fi
echo "  -> Explicit user:group chown verified: OK"

echo "=== [3/4] State-Diff Idempotency (Zero Idle sudo/systemctl Churn) ==="
STATE_DIR="$TMP_DIR/run"
MOCK_BIN="$TMP_DIR/mock_bin"
LOG_FILE="$TMP_DIR/systemctl.log"
mkdir -p "$STATE_DIR" "$MOCK_BIN"
: > "$LOG_FILE"

cat << 'EOF' > "$MOCK_BIN/systemctl"
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "$MOCK_SYSTEMCTL_LOG"
if [ "${1:-}" = "--user" ]; then
  shift
fi
case "${1:-}" in
  show)
    unit="${@: -1}"
    case "$unit" in
      knot-autologin-reconcile.*) echo "not-found" ;;
      *) echo "loaded" ;;
    esac
    exit 0
    ;;
  is-active)
    unit="${@: -1}"
    case "$unit" in
      knot-stripd.service) exit 0 ;;
      *) exit 3 ;;
    esac
    ;;
  is-enabled)
    unit="${@: -1}"
    case "$unit" in
      knot-stripd.service) exit 0 ;;
      *) exit 1 ;;
    esac
    ;;
  *)
    exit 0
    ;;
esac
EOF
chmod +x "$MOCK_BIN/systemctl"

# Extract only functions from runner (strip trailing debounce_and_reconcile execution)
RUNNER_LIB="$TMP_DIR/knot-guard-lib.sh"
sed '/^# Subcommands:/,$d' "$RUNNER" > "$RUNNER_LIB"

# Test idempotency across 2 identical Strand ticks and 1 Anchor transition
(
  export PATH="$MOCK_BIN:$PATH"
  export MOCK_SYSTEMCTL_LOG="$LOG_FILE"
  # shellcheck disable=SC1090
  source "$RUNNER_LIB"
  STATE_DIR="$TMP_DIR/run"

  # Tick 1: transition to strand (reconciles once)
  dispatch_user_services "strand" "testswarm"
  tick1_lines="$(wc -l < "$LOG_FILE")"
  [ "$tick1_lines" -gt 0 ]
  grep -q "disable --now knot-stripd.service" "$LOG_FILE"
  if grep -q "stop knot-autologin-reconcile" "$LOG_FILE"; then
    echo "FAIL: attempted to stop unloaded knot-autologin-reconcile unit" >&2
    exit 1
  fi

  # Tick 2: idle tick with identical swarm + role + session -> zero systemctl calls
  dispatch_user_services "strand" "testswarm"
  tick2_lines="$(wc -l < "$LOG_FILE")"
  if [ "$tick2_lines" -ne "$tick1_lines" ]; then
    echo "FAIL: idle Strand tick churned systemctl ($tick1_lines -> $tick2_lines calls)" >&2
    exit 1
  fi

  # Tick 3: role transition to anchor -> reconciles once
  dispatch_user_services "anchor" "testswarm"
  tick3_lines="$(wc -l < "$LOG_FILE")"
  [ "$tick3_lines" -gt "$tick2_lines" ]
)
echo "  -> Strand disable, unloaded-unit guard & zero idle churn: OK"

echo "=== [4/4] Batched Single-Invocation Dispatch & Immutable Session Key ==="
grep -q 'reconcile_user_services_batched()' "$RUNNER"
sudo_count="$(grep -c 'sudo -u "\$uname"' "$RUNNER")"
if [ "$sudo_count" -ne 1 ]; then
  echo "FAIL: expected exactly 1 batched sudo invocation in knot-guard, found $sudo_count" >&2
  exit 1
fi
grep -q "stat -c '%d:%i:%W' \"/run/user/\$u\"" "$RUNNER"
if grep -q "stat -c '%i:%Y'" "$RUNNER"; then
  echo "FAIL: found mutable mtime (%Y) in session_id; must use immutable birth time (%W)" >&2
  exit 1
fi
echo "  -> Single batched sudo dispatch & immutable %d:%i:%W session key verified: OK"
