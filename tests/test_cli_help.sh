#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh: Automated Verification Suite for Issue #70
# Normalization of -h and --help exit codes to 0 across all subcommands
# Verification of exit code 1 on invalid subcommands
# PSL Gold Standard: Zero error swallowing, zero || true, strict type/shell hygiene

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KNOT_BIN="$REPO_ROOT/bin/knot"

echo "================================================================================"
echo ">>> Knot Mesh: Running Issue #70 CLI Help & Exit Code Verification Suite"
echo "================================================================================"

RESULTS_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$RESULTS_DIR"
}
trap cleanup EXIT

MAX_JOBS="${KNOT_CLI_HELP_JOBS:-8}"
if ! [[ "$MAX_JOBS" =~ ^[0-9]+$ ]] || [ "$MAX_JOBS" -lt 1 ]; then
  MAX_JOBS=8
fi

test_total=0
active_jobs=0
PIDS=()

wait_one_batch() {
  for pid in "${PIDS[@]}"; do
    if ! wait "$pid"; then
      : # Per-test status is recorded atomically in $RESULTS_DIR/<idx>.rc
    fi
  done
  PIDS=()
  active_jobs=0
}

run_assert_exit_code() {
  local idx="$1"
  local expected="$2"
  local description="$3"
  shift 3
  local cmd=("$@")

  local actual=0
  local output=""
  output="$("${cmd[@]}" 2>&1)" || actual=$?

  if [ "$actual" -eq "$expected" ]; then
    echo "0" > "$RESULTS_DIR/${idx}.rc"
    echo "  [PASS] $description (exit $actual, expected $expected)" > "$RESULTS_DIR/${idx}.msg"
  else
    echo "1" > "$RESULTS_DIR/${idx}.rc"
    {
      echo "  [FAIL] $description (exit $actual, expected $expected)"
      echo "         Command: ${cmd[*]}"
      echo "         Output : $output"
    } > "$RESULTS_DIR/${idx}.msg"
  fi
}

assert_exit_code() {
  test_total=$((test_total + 1))
  local idx="$test_total"
  run_assert_exit_code "$idx" "$@" &
  PIDS+=($!)
  active_jobs=$((active_jobs + 1))
  if [ "$active_jobs" -ge "$MAX_JOBS" ]; then
    wait_one_batch
  fi
}

# --- 1. Root Command Help & Default Invocation (Exit 0) ---
assert_exit_code 0 "knot (bare invocation)" "$KNOT_BIN"
assert_exit_code 0 "knot -h" "$KNOT_BIN" -h
assert_exit_code 0 "knot --help" "$KNOT_BIN" --help
assert_exit_code 0 "knot help" "$KNOT_BIN" help
assert_exit_code 0 "knot -v" "$KNOT_BIN" -v
assert_exit_code 0 "knot --version" "$KNOT_BIN" --version
assert_exit_code 0 "knot version" "$KNOT_BIN" version

# --- 2. Subcommands Help: -h and --help (Exit 0) ---
SUBCOMMANDS=(
  "onboard"
  "update"
  "sync"
  "resolve"
  "status"
  "exec"
  "kvm"
  "screen"
  "autologin"
  "kdeconnect"
  "display"
  "council"
  "swarm"
  "color"
  "quota"
  "auth"
  "hub"
  "agent"
  "task"
  "project"
  "worktree"
  "sleep"
  "clip"
  "kafe"
  "doctor"
  "shutdown"
  "topology"
  "mcp"
  "socket"
  "ledger"
  "node"
  "offboard"
)

for sub in "${SUBCOMMANDS[@]}"; do
  assert_exit_code 0 "knot $sub -h" "$KNOT_BIN" "$sub" -h
  assert_exit_code 0 "knot $sub --help" "$KNOT_BIN" "$sub" --help
done

# --- 3. Root Help Documentation Coverage (Exit 0) ---
HELP_OUTPUT="$("$KNOT_BIN" --help)"
for sub in "${SUBCOMMANDS[@]}"; do
  test_total=$((test_total + 1))
  if echo "$HELP_OUTPUT" | grep -qE "knot $sub[ \[]"; then
    echo "0" > "$RESULTS_DIR/${test_total}.rc"
    echo "  [PASS] knot --help documents 'knot $sub'" > "$RESULTS_DIR/${test_total}.msg"
  else
    echo "1" > "$RESULTS_DIR/${test_total}.rc"
    echo "  [FAIL] knot --help missing documentation for 'knot $sub'" > "$RESULTS_DIR/${test_total}.msg"
  fi
done

# --- 4. Nested Subcommand Help (Exit 0) ---
NESTED_COMMANDS=(
  "council start"
  "council steer"
  "council status"
  "council reply"
  "council db"
  "council list"
  "council resume"
  "council attach"
  "council reconcile"
  "council kill"
  "council heal"
  "council clean"
  "council copy"
  "council board"
  "swarm switch"
  "swarm wave"
  "display extend"
  "display stop"
  "display vmon"
  "auth login"
  "auth import"
  "auth switch"
  "auth remove"
  "auth status"
  "auth list"
  "worktree add"
  "worktree remove"
  "worktree list"
  "worktree normalize"
  "worktree provision"
  "topology show"
  "topology align-internal"
  "topology guide"
  "topology link"
  "topology unlink"
  "topology remove"
  "topology set-anchor"
  "screen unlock"
  "screen lock"
  "screen login"
  "screen status"
  "node remove"
  "node rename"
  "node list"
)

for nested in "${NESTED_COMMANDS[@]}"; do
  # shellcheck disable=SC2086
  assert_exit_code 0 "knot $nested -h" "$KNOT_BIN" $nested -h
  # shellcheck disable=SC2086
  assert_exit_code 0 "knot $nested --help" "$KNOT_BIN" $nested --help
done

# --- 5. Invalid Commands & Subcommands (Exit 1) ---
assert_exit_code 1 "knot unknown-root-cmd" "$KNOT_BIN" unknown-root-cmd
assert_exit_code 1 "knot council unknown-action" "$KNOT_BIN" council unknown-action
assert_exit_code 1 "knot swarm unknown-action" "$KNOT_BIN" swarm unknown-action
assert_exit_code 1 "knot kdeconnect unknown-action" "$KNOT_BIN" kdeconnect unknown-action
assert_exit_code 1 "knot display unknown-action" "$KNOT_BIN" display unknown-action
assert_exit_code 1 "knot display vmon unknown-action" "$KNOT_BIN" display vmon unknown-action
assert_exit_code 1 "knot screen unknown-action" "$KNOT_BIN" screen unknown-action
assert_exit_code 1 "knot worktree unknown-action" "$KNOT_BIN" worktree unknown-action
assert_exit_code 1 "knot hub unknown-action" "$KNOT_BIN" hub unknown-action
assert_exit_code 1 "knot agent unknown-action" "$KNOT_BIN" agent unknown-action
assert_exit_code 1 "knot task unknown-action" "$KNOT_BIN" task unknown-action
assert_exit_code 1 "knot project unknown-action" "$KNOT_BIN" project unknown-action
assert_exit_code 1 "knot chat (purged command)" "$KNOT_BIN" chat
assert_exit_code 1 "knot artifact (purged command)" "$KNOT_BIN" artifact
assert_exit_code 1 "knot memory (purged command)" "$KNOT_BIN" memory
assert_exit_code 1 "knot repair (purged command)" "$KNOT_BIN" repair
assert_exit_code 1 "knot kafe unknown-action" "$KNOT_BIN" kafe unknown-action
assert_exit_code 1 "knot sleep unknown-action" "$KNOT_BIN" sleep unknown-action
assert_exit_code 1 "knot clip unknown-action" "$KNOT_BIN" clip unknown-action
assert_exit_code 1 "knot topology unknown-sub" "$KNOT_BIN" topology unknown-sub
assert_exit_code 1 "knot node unknown-action" "$KNOT_BIN" node unknown-action

# --- 6. Unknown Flags (Exit 1) ---
assert_exit_code 1 "knot --unknown-flag" "$KNOT_BIN" --unknown-flag
assert_exit_code 1 "knot council --unknown-flag" "$KNOT_BIN" council --unknown-flag
assert_exit_code 1 "knot worktree --unknown-flag" "$KNOT_BIN" worktree --unknown-flag
assert_exit_code 1 "knot auth --unknown-flag" "$KNOT_BIN" auth --unknown-flag
assert_exit_code 1 "knot mcp --unknown-flag" "$KNOT_BIN" mcp --unknown-flag
assert_exit_code 1 "knot swarm --unknown-flag" "$KNOT_BIN" swarm --unknown-flag
assert_exit_code 1 "knot display --unknown-flag" "$KNOT_BIN" display --unknown-flag
assert_exit_code 1 "knot kdeconnect --unknown-flag" "$KNOT_BIN" kdeconnect --unknown-flag
assert_exit_code 1 "knot clip --unknown-flag" "$KNOT_BIN" clip --unknown-flag
assert_exit_code 1 "knot topology --unknown-flag" "$KNOT_BIN" topology --unknown-flag
assert_exit_code 1 "knot node --unknown-flag" "$KNOT_BIN" node --unknown-flag
assert_exit_code 1 "knot offboard --unknown-flag" "$KNOT_BIN" offboard --unknown-flag

wait_one_batch

test_passed=0
for idx in $(seq 1 "$test_total"); do
  cat "$RESULTS_DIR/${idx}.msg"
  rc="$(cat "$RESULTS_DIR/${idx}.rc")"
  if [ "$rc" -eq 0 ]; then
    test_passed=$((test_passed + 1))
  fi
done

echo ""
echo "================================================================================"
echo ">>> Results: $test_passed / $test_total tests passed."
echo "================================================================================"
[ "$test_passed" -eq "$test_total" ]
