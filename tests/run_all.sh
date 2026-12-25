#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Unified Hermetic Test & Integrity Runner
# Executes syntax audits, pytest, and all bash test suites in isolated temporary $HOME sandboxes.
# PSL Gold Standard: strict set -euo pipefail, zero error swallowing, zero host $HOME mutations.

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
export KNOT_ROOT

RUN_KAFE=1
FAST_MODE=0
SUITE_TIMEOUT="${KNOT_TEST_TIMEOUT:-90}"
MAX_JOBS="${KNOT_TEST_JOBS:-4}"

while [ $# -gt 0 ]; do
  case "$1" in
    --all)
      RUN_KAFE=1
      FAST_MODE=0
      shift
      ;;
    --fast)
      RUN_KAFE=0
      FAST_MODE=1
      shift
      ;;
    --no-kafe)
      RUN_KAFE=0
      shift
      ;;
    --serial)
      MAX_JOBS=1
      shift
      ;;
    -h|--help)
      echo "Usage: bash tests/run_all.sh [--all | --fast | --no-kafe] [--serial]"
      echo ""
      echo "Options:"
      echo "  --all      Run all syntax checks, pytest, and all bash suites (including test_tauri_kafe.sh if pnpm exists)"
      echo "  --no-kafe  Run all syntax checks, pytest, and all bash suites except test_tauri_kafe.sh"
      echo "  --fast     Fast hermetic verification mode (skips test_tauri_kafe.sh)"
      echo "  --serial   Run bash test suites sequentially instead of bounded parallel workers"
      echo "  -h, --help Show this help message"
      exit 0
      ;;
    *)
      echo "Error: Unknown option '$1'. Run with --help for usage." >&2
      exit 1
      ;;
  esac
done

SANDBOX_ROOT="$(mktemp -d)"
cleanup() {
  rm -rf "$SANDBOX_ROOT"
}
trap cleanup EXIT

export PYTHONDONTWRITEBYTECODE=1

TOTAL_PASS=0
TOTAL_FAIL=0
TOTAL_SKIP=0
SUMMARY_ROWS=()

now_ms() {
  python3 -c 'import time; print(int(time.monotonic() * 1000))'
}

format_ms() {
  local ms="$1"
  python3 -c "print(f'{int($ms)/1000:.2f}s')"
}

record_row() {
  local name="$1"
  local status="$2"
  local dur="$3"
  local detail="$4"
  SUMMARY_ROWS+=("${name}|${status}|${dur}|${detail}")
  case "$status" in
    PASS) TOTAL_PASS=$((TOTAL_PASS + 1)) ;;
    FAIL) TOTAL_FAIL=$((TOTAL_FAIL + 1)) ;;
    SKIP) TOTAL_SKIP=$((TOTAL_SKIP + 1)) ;;
  esac
}

echo -e "\033[1;34m================================================================================\033[0m"
echo -e "\033[1;34m  KNOT MESH: UNIFIED HERMETIC TEST RUNNER                                       \033[0m"
echo -e "\033[1;34m================================================================================\033[0m"
echo "Workspace : $KNOT_ROOT"
echo "Sandbox   : $SANDBOX_ROOT"
echo "Mode      : fast=$FAST_MODE, kafe=$RUN_KAFE, timeout=${SUITE_TIMEOUT}s"

# ------------------------------------------------------------------------------
# Phase 1: Shell Syntax Audit (bash -n) on all .sh, bin/* bash, install.sh, PKGBUILD
# ------------------------------------------------------------------------------
echo -e "\n\033[1m[Phase 1/4] Shell Syntax Check (bash -n)...\033[0m"
p1_start="$(now_ms)"
bash_checked=0
bash_failed=0
bash_fail_log="$SANDBOX_ROOT/bash_syntax.log"
: > "$bash_fail_log"

check_bash_file() {
  local f="$1"
  [ -f "$f" ] || return 0
  local head_line=""
  if [ -r "$f" ]; then
    head_line="$(head -n1 "$f")"
  fi
  if [[ "$f" == *.sh ]] || [[ "$(basename "$f")" == "PKGBUILD" ]] || [[ "$head_line" =~ ^#!.*(bash|/sh) ]]; then
    bash_checked=$((bash_checked + 1))
    local out="" rc=0
    out="$(bash -n "$f" 2>&1)" || rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "FAIL: $f (rc=$rc): $out" >> "$bash_fail_log"
      bash_failed=$((bash_failed + 1))
    fi
  fi
}

for top_f in "$KNOT_ROOT/install.sh" "$KNOT_ROOT/PKGBUILD" "$KNOT_ROOT/bin"/*; do
  check_bash_file "$top_f"
done

while IFS= read -r sf; do
  check_bash_file "$sf"
done < <(find "$KNOT_ROOT/core" "$KNOT_ROOT/runtime" "$KNOT_ROOT/tests" -type f -name "*.sh" | sort)

p1_dur="$(format_ms $(( $(now_ms) - p1_start )))"
if [ "$bash_failed" -eq 0 ]; then
  echo -e "  \033[1;32m[PASS]\033[0m bash -n: $bash_checked files passed ($p1_dur)"
  record_row "syntax:bash-n" "PASS" "$p1_dur" "${bash_checked} files"
else
  echo -e "  \033[1;31m[FAIL]\033[0m bash -n: $bash_failed/$bash_checked failed ($p1_dur)"
  cat "$bash_fail_log" >&2
  record_row "syntax:bash-n" "FAIL" "$p1_dur" "${bash_failed}/${bash_checked} failed"
fi

# ------------------------------------------------------------------------------
# Phase 2: Python Compilation Audit (py_compile) on all .py & Python bin/*
# ------------------------------------------------------------------------------
echo -e "\n\033[1m[Phase 2/4] Python Syntax Check (py_compile)...\033[0m"
p2_start="$(now_ms)"
py_log="$SANDBOX_ROOT/py_compile.log"
py_rc=0
python3 - "$KNOT_ROOT" "$SANDBOX_ROOT/pyc" > "$py_log" 2>&1 << 'PYEOF' || py_rc=$?
import os, py_compile, sys

root = sys.argv[1]
pyc_dir = sys.argv[2]
os.makedirs(pyc_dir, exist_ok=True)

checked = 0
failures = 0

for subdir in ("bin", "core", "runtime", "tests"):
    base = os.path.join(root, subdir)
    if not os.path.isdir(base):
        continue
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = sorted(d for d in dirnames if d not in ("__pycache__", ".git", "node_modules"))
        for fname in sorted(filenames):
            fpath = os.path.join(dirpath, fname)
            is_py = fname.endswith(".py")
            if not is_py and subdir == "bin" and os.path.isfile(fpath):
                with open(fpath, "rb") as f:
                    if b"python" in f.readline(128):
                        is_py = True
            if not is_py:
                continue
            checked += 1
            cfile = os.path.join(pyc_dir, f"mod_{checked}.pyc")
            try:
                py_compile.compile(fpath, cfile=cfile, doraise=True)
            except py_compile.PyCompileError as e:
                print(f"FAIL: {fpath}: {e}", file=sys.stderr)
                failures += 1

print(f"CHECKED={checked} FAILURES={failures}")
sys.exit(1 if failures else 0)
PYEOF

p2_dur="$(format_ms $(( $(now_ms) - p2_start )))"
py_summary="$(tail -n1 "$py_log")"
if [ "$py_rc" -eq 0 ]; then
  echo -e "  \033[1;32m[PASS]\033[0m py_compile: $py_summary ($p2_dur)"
  record_row "syntax:py_compile" "PASS" "$p2_dur" "$py_summary"
else
  echo -e "  \033[1;31m[FAIL]\033[0m py_compile failed ($p2_dur):"
  cat "$py_log" >&2
  record_row "syntax:py_compile" "FAIL" "$p2_dur" "$py_summary"
fi

# ------------------------------------------------------------------------------
# Phase 3: Pytest Suite (hermetic isolated HOME, PYTHONDONTWRITEBYTECODE=1)
# ------------------------------------------------------------------------------
echo -e "\n\033[1m[Phase 3/4] Running Pytest Suite...\033[0m"
p3_start="$(now_ms)"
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

p3_dur="$(format_ms $(( $(now_ms) - p3_start )))"
pytest_tail="$(grep -E "passed|failed|error" "$pytest_log" | tail -n1 || echo "rc=$pytest_rc")"
if [ "$pytest_rc" -eq 0 ]; then
  echo -e "  \033[1;32m[PASS]\033[0m pytest ($p3_dur): $pytest_tail"
  record_row "pytest" "PASS" "$p3_dur" "$pytest_tail"
else
  echo -e "  \033[1;31m[FAIL]\033[0m pytest failed (rc=$pytest_rc, $p3_dur):"
  cat "$pytest_log" >&2
  record_row "pytest" "FAIL" "$p3_dur" "rc=$pytest_rc"
fi

# ------------------------------------------------------------------------------
# Phase 4: All Hermetic Bash Test Suites (tests/test_*.sh) in Isolated TMP_HOME
# ------------------------------------------------------------------------------
echo -e "\n\033[1m[Phase 4/4] Running Hermetic Bash Test Suites (jobs=$MAX_JOBS)...\033[0m"

SUITE_LIST=()
for suite_path in "$KNOT_ROOT"/tests/test_*.sh; do
  [ -f "$suite_path" ] || continue
  SUITE_LIST+=("$suite_path")
done

run_single_suite() {
  local suite_path="$1"
  local suite_name
  suite_name="$(basename "$suite_path")"
  local res_file="$SANDBOX_ROOT/res_${suite_name%.sh}.txt"
  local suite_log="$SANDBOX_ROOT/log_${suite_name%.sh}.txt"

  if [ "$suite_name" = "test_tauri_kafe.sh" ]; then
    if [ "$RUN_KAFE" -eq 0 ]; then
      echo "${suite_name}|SKIP|0.00s|disabled by flag" > "$res_file"
      return 0
    fi
    if ! command -v pnpm >/dev/null; then
      echo "${suite_name}|SKIP|0.00s|pnpm missing" > "$res_file"
      return 0
    fi
  fi

  local suite_home="$SANDBOX_ROOT/home_${suite_name%.sh}"
  local suite_run="$SANDBOX_ROOT/run_${suite_name%.sh}"
  mkdir -p "$suite_home/.config" "$suite_home/.cache" "$suite_home/.local/state" "$suite_run"

  local s_start s_rc=0 s_dur
  s_start="$(now_ms)"
  (
    cd "$KNOT_ROOT"
    unset KNOT_NODE_ID KNOT_ACTIVE_SWARM KNOT_HUB_URL KNOT_RUN_ID KNOT_COUNCIL_RUN_ID KNOT_AUTH_PROFILE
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
    local next_pids=()
    local reaped=0
    for pid in "${ACTIVE_PIDS[@]}"; do
      local k_out=""
      if k_out="$(kill -0 "$pid" 2>&1)"; then
        next_pids+=("$pid")
      else
        if ! wait "$pid"; then
          : # Failure status recorded in res_<suite>.txt
        fi
        reaped=1
      fi
    done
    ACTIVE_PIDS=("${next_pids[@]}")
    if [ "$reaped" -eq 0 ]; then
      sleep 0.1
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
  if ! wait "$pid"; then
    : # Failure status recorded in res_<suite>.txt
  fi
done

for suite_path in "${SUITE_LIST[@]}"; do
  suite_name="$(basename "$suite_path")"
  res_file="$SANDBOX_ROOT/res_${suite_name%.sh}.txt"
  suite_log="$SANDBOX_ROOT/log_${suite_name%.sh}.txt"
  IFS='|' read -r r_name r_status r_dur r_detail < "$res_file"
  record_row "$r_name" "$r_status" "$r_dur" "$r_detail"
  if [ "$r_status" = "PASS" ]; then
    echo -e "  \033[1;32m[PASS]\033[0m $r_name ($r_dur)"
  elif [ "$r_status" = "SKIP" ]; then
    echo -e "  \033[1;33m[SKIP]\033[0m $r_name ($r_detail)"
  else
    echo -e "  \033[1;31m[FAIL]\033[0m $r_name ($r_detail, $r_dur)"
    if [ -f "$suite_log" ]; then
      tail -n 30 "$suite_log" >&2
    fi
  fi
done

# ------------------------------------------------------------------------------
# Final Summary Table
# ------------------------------------------------------------------------------
echo -e "\n\033[1;34m================================================================================\033[0m"
echo -e "\033[1;34m  TEST EXECUTION SUMMARY                                                        \033[0m"
echo -e "\033[1;34m================================================================================\033[0m"
printf "%-36s %-8s %-10s %s\n" "SUITE" "STATUS" "DURATION" "DETAIL"
printf "%-36s %-8s %-10s %s\n" "------------------------------------" "--------" "----------" "------------------------------"
for row in "${SUMMARY_ROWS[@]}"; do
  IFS='|' read -r r_name r_status r_dur r_detail <<< "$row"
  printf "%-36s %-8s %-10s %s\n" "$r_name" "$r_status" "$r_dur" "$r_detail"
done
echo -e "\033[1;34m================================================================================\033[0m"
echo -e "Passed: \033[1;32m$TOTAL_PASS\033[0m | Failed: \033[1;31m$TOTAL_FAIL\033[0m | Skipped: \033[1;33m$TOTAL_SKIP\033[0m"

if [ "$TOTAL_FAIL" -eq 0 ]; then
  echo -e "\033[1;32m✔ ALL HERMETIC TEST SUITES PASSED (0 failures)\033[0m"
  exit 0
else
  echo -e "\033[1;31m✖ TEST RUNNER FAILED ($TOTAL_FAIL failures)\033[0m"
  exit 1
fi
