#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - CLI Help Normalization & Invalid Command Rejection Suite

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KNOT_BIN="$REPO_ROOT/bin/knot"

RESULTS_DIR="$(mktemp -d)"
trap 'rm -rf "$RESULTS_DIR"' EXIT

MAX_JOBS="${KNOT_CLI_HELP_JOBS:-8}"
test_total=0
active_jobs=0
PIDS=()

wait_batch() {
  for pid in "${PIDS[@]}"; do
    if ! wait "$pid"; then : ; fi
  done
  PIDS=()
  active_jobs=0
}

run_check() {
  local idx="$1" expected="$2" desc="$3"
  shift 3
  local actual=0 out=""
  out="$("$@" 2>&1)" || actual=$?
  if [ "$actual" -eq "$expected" ]; then
    echo "0" > "$RESULTS_DIR/${idx}.rc"
  else
    echo "1" > "$RESULTS_DIR/${idx}.rc"
    printf '  [FAIL] %s (got %d, want %d)\n         %s\n' "$desc" "$actual" "$expected" "$out" > "$RESULTS_DIR/${idx}.msg"
  fi
}

assert_rc() {
  test_total=$((test_total + 1))
  run_check "$test_total" "$@" &
  PIDS+=($!)
  active_jobs=$((active_jobs + 1))
  if [ "$active_jobs" -ge "$MAX_JOBS" ]; then
    wait_batch
  fi
}

# 1. Root help & version (exit 0)
for arg in "" "-h" "--help" "help" "-v" "--version" "version"; do
  if [ -z "$arg" ]; then
    assert_rc 0 "knot (bare)" "$KNOT_BIN"
  else
    assert_rc 0 "knot $arg" "$KNOT_BIN" "$arg"
  fi
done

# 2. Active top-level subcommands (-h, --help, and root help coverage)
SUBCOMMANDS=(
  onboard update sync fleet-sync resolve status exec kvm screen autologin kdeconnect
  display swarm color clip doctor shutdown topology socket node offboard
)

HELP_OUT="$("$KNOT_BIN" --help)"
for sub in "${SUBCOMMANDS[@]}"; do
  assert_rc 0 "knot $sub -h" "$KNOT_BIN" "$sub" -h
  assert_rc 0 "knot $sub --help" "$KNOT_BIN" "$sub" --help
  test_total=$((test_total + 1))
  if grep -qE "knot $sub([ \[]|$)" <<< "$HELP_OUT"; then
    echo "0" > "$RESULTS_DIR/${test_total}.rc"
  else
    echo "1" > "$RESULTS_DIR/${test_total}.rc"
    echo "  [FAIL] knot --help missing 'knot $sub'" > "$RESULTS_DIR/${test_total}.msg"
  fi
done

# Verify sync --help documents --fleet
test_total=$((test_total + 1))
sync_help_out="$("$KNOT_BIN" sync --help)"
if grep -qF -- "--fleet" <<< "$sync_help_out"; then
  echo "0" > "$RESULTS_DIR/${test_total}.rc"
else
  echo "1" > "$RESULTS_DIR/${test_total}.rc"
  echo "  [FAIL] knot sync --help missing '--fleet'" > "$RESULTS_DIR/${test_total}.msg"
fi

# 3. Active nested subcommand help (exit 0)
NESTED=(
  "swarm switch" "display extend" "display stop" "display vmon"
  "topology show" "topology align-internal" "topology guide" "topology link" "topology unlink" "topology remove" "topology set-anchor"
  "screen unlock" "screen lock" "screen login" "screen status"
  "node remove" "node rename" "node list"
)
for nested in "${NESTED[@]}"; do
  # shellcheck disable=SC2086
  assert_rc 0 "knot $nested -h" "$KNOT_BIN" $nested -h
done

# 4. Purged / unknown commands & unknown flags (exit 1)
for purged in unknown-root-cmd council kafe ledger project chat artifact memory repair \
              auth hub agent task quota mcp worktree sleep wake enroll; do
  assert_rc 1 "knot $purged (rejected)" "$KNOT_BIN" "$purged"
done
for bad_sub in "swarm wave" "swarm status" "swarm onboard" "swarm unknown" \
               "display launch" "display unknown" "display vmon unknown" \
               "kdeconnect unknown" "screen unknown" \
               "clip unknown" "topology unknown" "node unknown"; do
  # shellcheck disable=SC2086
  assert_rc 1 "knot $bad_sub (rejected)" "$KNOT_BIN" $bad_sub
done
for bad_flag in "--unknown-flag" \
                "swarm --unknown-flag" "display --unknown-flag" "kdeconnect --unknown-flag" \
                "clip --unknown-flag" "topology --unknown-flag" "node --unknown-flag" "offboard --unknown-flag"; do
  # shellcheck disable=SC2086
  assert_rc 1 "knot $bad_flag (rejected)" "$KNOT_BIN" $bad_flag
done

wait_batch

passed=0
for idx in $(seq 1 "$test_total"); do
  if [ "$(cat "$RESULTS_DIR/${idx}.rc")" -eq 0 ]; then
    passed=$((passed + 1))
  else
    cat "$RESULTS_DIR/${idx}.msg" >&2
  fi
done

echo ">>> CLI Help & Dispatch Contract: $passed / $test_total passed."
[ "$passed" -eq "$test_total" ]
