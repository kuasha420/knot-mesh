#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Unified Hermetic Test & Integrity Runner
# Phase 1: Universal PSL Integrity, Shell/Python Syntax & Exception Hygiene (test_psl_integrity.sh)
# Phase 2: Hermetic Pytest Suite (isolated $HOME, zero bytecode pollution)
# Phase 3: Hermetic Bash Contract Suites (tests/test_*.sh, bounded parallel workers)

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
export KNOT_ROOT

SUITE_TIMEOUT="${KNOT_TEST_TIMEOUT:-60}"
MAX_JOBS="${KNOT_TEST_JOBS:-8}"

while [ $# -gt 0 ]; do
  case "$1" in
    --all|--fast)
      shift ;;
    --serial)
      MAX_JOBS=1
      shift ;;
    -h|--help)
      echo "Usage: bash tests/run_all.sh [--serial]"
      echo ""
      echo "Options:"
      echo "  --serial   Run bash test suites sequentially instead of bounded parallel workers (default jobs=$MAX_JOBS)"
      echo "  -h, --help Show this help message"
      exit 0 ;;
    *)
      echo "Error: Unknown option '$1'. Run with --help for usage." >&2
      exit 1 ;;
  esac
done

SANDBOX_ROOT="$(mktemp -d)"
trap 'rm -rf "$SANDBOX_ROOT"' EXIT
export PYTHONDONTWRITEBYTECODE=1

# Hermetic guard: prevent any test suite from invoking host sudo or killing live host processes
GUARD_BIN="$SANDBOX_ROOT/guard_bin"
mkdir -p "$GUARD_BIN"
printf '#!/usr/bin/env bash\nexit 1\n' > "$GUARD_BIN/sudo"
printf '#!/usr/bin/env bash\necho "HERMETIC GUARD: unmocked pkill blocked ($*)" >&2\nexit 1\n' > "$GUARD_BIN/pkill"
chmod +x "$GUARD_BIN/sudo" "$GUARD_BIN/pkill"
export PATH="$GUARD_BIN:$PATH"

TOTAL_PASS=0
TOTAL_FAIL=0
SUMMARY_ROWS=()

now_ms() { python3 -c 'import time; print(int(time.monotonic() * 1000))'; }
format_ms() { python3 -c "print(f'{int($1)/1000:.2f}s')"; }

record_row() {
  SUMMARY_ROWS+=("$1|$2|$3|$4")
  if [ "$2" = "PASS" ]; then
    TOTAL_PASS=$((TOTAL_PASS + 1))
  else
    TOTAL_FAIL=$((TOTAL_FAIL + 1))
  fi
}

echo -e "\033[1;34m================================================================================\033[0m"
echo -e "\033[1;34m  KNOT MESH: UNIFIED HERMETIC TEST RUNNER                                       \033[0m"
echo -e "\033[1;34m================================================================================\033[0m"
echo "Workspace : $KNOT_ROOT"
echo "Jobs      : $MAX_JOBS (timeout=${SUITE_TIMEOUT}s)"

# Phase 1: Universal PSL Integrity, bash -n, py_compile & Python AST Hygiene
echo -e "\n\033[1m[Phase 1/3] PSL Integrity & Static Syntax Gate...\033[0m"
p1_start="$(now_ms)"
p1_log="$SANDBOX_ROOT/psl_integrity.log"
p1_rc=0
(cd "$KNOT_ROOT" && bash "$KNOT_ROOT/tests/test_psl_integrity.sh") > "$p1_log" 2>&1 || p1_rc=$?
p1_dur="$(format_ms $(( $(now_ms) - p1_start )))"
if [ "$p1_rc" -eq 0 ]; then
  echo -e "  \033[1;32m[PASS]\033[0m test_psl_integrity.sh ($p1_dur)"
  record_row "test_psl_integrity.sh" "PASS" "$p1_dur" "exit 0"
else
  echo -e "  \033[1;31m[FAIL]\033[0m test_psl_integrity.sh ($p1_dur)"
  cat "$p1_log" >&2
  record_row "test_psl_integrity.sh" "FAIL" "$p1_dur" "exit $p1_rc"
fi

# Phase 2: Hermetic Pytest Suite
echo -e "\n\033[1m[Phase 2/3] Running Pytest Suite...\033[0m"
p2_start="$(now_ms)"
pytest_home="$SANDBOX_ROOT/pytest_home"
mkdir -p "$pytest_home/.config" "$pytest_home/.cache" "$pytest_home/.local/state"
pytest_log="$SANDBOX_ROOT/pytest.log"
pytest_rc=0
(
  cd "$KNOT_ROOT"
  HOME="$pytest_home" \
  XDG_CONFIG_HOME="$pytest_home/.config" \
  XDG_CACHE_HOME="$pytest_home/.cache" \
  XDG_STATE_HOME="$pytest_home/.local/state" \
  KNOT_RUNTIME_DIR="$SANDBOX_ROOT/pytest_run" \
  PYTHONDONTWRITEBYTECODE=1 \
  pytest -v -o cache_dir="$SANDBOX_ROOT/pytest_cache"
) > "$pytest_log" 2>&1 || pytest_rc=$?
p2_dur="$(format_ms $(( $(now_ms) - p2_start )))"
pytest_tail="$(grep -E "passed|failed|error" "$pytest_log" | tail -n1 || echo "rc=$pytest_rc")"
if [ "$pytest_rc" -eq 0 ]; then
  echo -e "  \033[1;32m[PASS]\033[0m pytest ($p2_dur): $pytest_tail"
  record_row "pytest" "PASS" "$p2_dur" "$pytest_tail"
else
  echo -e "  \033[1;31m[FAIL]\033[0m pytest (rc=$pytest_rc, $p2_dur):"
  cat "$pytest_log" >&2
  record_row "pytest" "FAIL" "$p2_dur" "rc=$pytest_rc"
fi

# Phase 3: Hermetic Bash Contract Suites (excluding Phase 1's test_psl_integrity.sh)
echo -e "\n\033[1m[Phase 3/3] Running Hermetic Bash Contract Suites (jobs=$MAX_JOBS)...\033[0m"
SUITE_LIST=()
for suite_path in "$KNOT_ROOT"/tests/test_*.sh; do
  [ -f "$suite_path" ] || continue
  if [ "$(basename "$suite_path")" = "test_psl_integrity.sh" ]; then
    continue
  fi
  SUITE_LIST+=("$suite_path")
done

run_single_suite() {
  local suite_path="$1"
  local suite_name
  suite_name="$(basename "$suite_path")"
  local res_file="$SANDBOX_ROOT/res_${suite_name%.sh}.txt"
  local suite_log="$SANDBOX_ROOT/log_${suite_name%.sh}.txt"
  local suite_home="$SANDBOX_ROOT/home_${suite_name%.sh}"
  local suite_run="$SANDBOX_ROOT/run_${suite_name%.sh}"
  mkdir -p "$suite_home/.config" "$suite_home/.cache" "$suite_home/.local/state" "$suite_run"

  local s_start s_rc=0 s_dur
  s_start="$(now_ms)"
  (
    cd "$KNOT_ROOT"
    unset KNOT_NODE_ID KNOT_ACTIVE_SWARM KNOT_RUN_ID
    HOME="$suite_home" \
    XDG_CONFIG_HOME="$suite_home/.config" \
    XDG_CACHE_HOME="$suite_home/.cache" \
    XDG_STATE_HOME="$suite_home/.local/state" \
    KNOT_RUNTIME_DIR="$suite_run" \
    PYTHONDONTWRITEBYTECODE=1 \
    timeout --foreground -k 5 "$SUITE_TIMEOUT" bash "$suite_path"
  ) > "$suite_log" 2>&1 || s_rc=$?
  s_dur="$(format_ms $(( $(now_ms) - s_start )))"

  if [ "$s_rc" -eq 0 ]; then
    echo "${suite_name}|PASS|${s_dur}|exit 0" > "$res_file"
  elif [ "$s_rc" -eq 124 ]; then
    echo "${suite_name}|FAIL|${s_dur}|TIMEOUT (${SUITE_TIMEOUT}s)" > "$res_file"
  else
    echo "${suite_name}|FAIL|${s_dur}|exit ${s_rc}" > "$res_file"
  fi
}

ACTIVE_PIDS=()
wait_for_slot() {
  while [ "${#ACTIVE_PIDS[@]}" -ge "$MAX_JOBS" ]; do
    local next_pids=() reaped=0
    for pid in "${ACTIVE_PIDS[@]}"; do
      local k_out=""
      if k_out="$(kill -0 "$pid" 2>&1)"; then
        next_pids+=("$pid")
      else
        if ! wait "$pid"; then : ; fi
        reaped=1
      fi
    done
    ACTIVE_PIDS=("${next_pids[@]}")
    if [ "$reaped" -eq 0 ]; then
      sleep 0.05
    fi
  done
}

for suite_path in "${SUITE_LIST[@]}"; do
  if [ "$MAX_JOBS" -le 1 ]; then
    run_single_suite "$suite_path"
  else
    wait_for_slot
    run_single_suite "$suite_path" &
    ACTIVE_PIDS+=($!)
  fi
done
for pid in "${ACTIVE_PIDS[@]}"; do
  if ! wait "$pid"; then : ; fi
done

for suite_path in "${SUITE_LIST[@]}"; do
  suite_name="$(basename "$suite_path")"
  res_file="$SANDBOX_ROOT/res_${suite_name%.sh}.txt"
  suite_log="$SANDBOX_ROOT/log_${suite_name%.sh}.txt"
  IFS='|' read -r r_name r_status r_dur r_detail < "$res_file"
  record_row "$r_name" "$r_status" "$r_dur" "$r_detail"
  if [ "$r_status" = "PASS" ]; then
    echo -e "  \033[1;32m[PASS]\033[0m $r_name ($r_dur)"
  else
    echo -e "  \033[1;31m[FAIL]\033[0m $r_name ($r_detail, $r_dur)"
    if [ -f "$suite_log" ]; then
      tail -n 30 "$suite_log" >&2
    fi
  fi
done

echo -e "\n\033[1;34m================================================================================\033[0m"
printf "%-32s %-8s %-10s %s\n" "SUITE" "STATUS" "DURATION" "DETAIL"
printf "%-32s %-8s %-10s %s\n" "--------------------------------" "--------" "----------" "------------------------------"
for row in "${SUMMARY_ROWS[@]}"; do
  IFS='|' read -r r_name r_status r_dur r_detail <<< "$row"
  printf "%-32s %-8s %-10s %s\n" "$r_name" "$r_status" "$r_dur" "$r_detail"
done
echo -e "\033[1;34m================================================================================\033[0m"
echo -e "Passed: \033[1;32m$TOTAL_PASS\033[0m | Failed: \033[1;31m$TOTAL_FAIL\033[0m | Skipped: \033[1;33m0\033[0m"

if [ "$TOTAL_FAIL" -eq 0 ]; then
  echo -e "\033[1;32m✔ ALL HERMETIC TEST SUITES PASSED (0 failures, 0 skipped)\033[0m"
  exit 0
else
  echo -e "\033[1;31m✖ TEST RUNNER FAILED ($TOTAL_FAIL failures)\033[0m"
  exit 1
fi
