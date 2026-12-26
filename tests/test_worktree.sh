#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Consolidated GitOps Worktree Provisioning, PSL Linkage & Rebase-Mesh Suite

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
KNOT_BIN="$KNOT_ROOT/bin/knot"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

REPO_DIR="$TMP_DIR/repo_main"
mkdir -p "$REPO_DIR/.agents" "$REPO_DIR/.psl"
git -C "$REPO_DIR" init -b main >/dev/null
git -C "$REPO_DIR" config user.name "Knot Test"
git -C "$REPO_DIR" config user.email "test@knot.mesh"
echo "role: anchor" > "$REPO_DIR/.agents/role.yaml"
echo "harness: active" > "$REPO_DIR/.psl/config.yaml"
echo "initial base" > "$REPO_DIR/base.txt"
git -C "$REPO_DIR" add base.txt
git -C "$REPO_DIR" commit -m "feat(base): initial commit" >/dev/null

echo "=== [1/5] Worktree Add, PSL Symlinks, Exclude Hygiene & Zero Duplicate Clone ==="
WT_PSL="$TMP_DIR/wt_psl"
"$KNOT_BIN" worktree add "$REPO_DIR" "$WT_PSL" --branch feat-psl >/dev/null
[ -f "$WT_PSL/.git" ] && [ ! -d "$WT_PSL/.git" ]
[ -L "$WT_PSL/.agents" ] && [ "$(readlink -f "$WT_PSL/.agents")" = "$(readlink -f "$REPO_DIR/.agents")" ]
[ -L "$WT_PSL/.psl" ] && [ "$(readlink -f "$WT_PSL/.psl")" = "$(readlink -f "$REPO_DIR/.psl")" ]

COMMON_GITDIR="$(git -C "$WT_PSL" rev-parse --git-common-dir)"
[[ "$COMMON_GITDIR" != /* ]] && COMMON_GITDIR="$(cd "$WT_PSL" && cd "$COMMON_GITDIR" && pwd)"
for pat in ".agents/" ".psl/" ".gemini/" ".cache/" "scratch/"; do
  grep -qxF "$pat" "$COMMON_GITDIR/info/exclude"
done

mkdir -p "$WT_PSL/.gemini/antigravity" "$WT_PSL/.cache" "$WT_PSL/scratch"
echo "log" > "$WT_PSL/.gemini/antigravity/t.jsonl"
echo "tmp" > "$WT_PSL/scratch/x.py"
[ -z "$(git -C "$WT_PSL" status --porcelain)" ]

# Idempotent re-add, list, --no-psl-link, and clean removal
readd_out="$("$KNOT_BIN" worktree add "$REPO_DIR" "$WT_PSL" --branch feat-psl 2>&1)"
echo "$readd_out" | grep -q "already provisioned"
list_out="$("$KNOT_BIN" worktree list "$REPO_DIR" 2>&1)"
echo "$list_out" | grep -q "wt_psl"

WT_NOPSL="$TMP_DIR/wt_nopsl"
"$KNOT_BIN" worktree add "$REPO_DIR" "$WT_NOPSL" --branch feat-nopsl --no-psl-link >/dev/null
[ ! -e "$WT_NOPSL/.agents" ] && [ ! -L "$WT_NOPSL/.agents" ]

"$KNOT_BIN" worktree remove "$REPO_DIR" "$WT_PSL" >/dev/null
"$KNOT_BIN" worktree remove "$REPO_DIR" "$WT_NOPSL" >/dev/null
[ ! -d "$WT_PSL" ] && [ ! -d "$WT_NOPSL" ]
echo "  -> PSL linkage, exclude hygiene, --no-psl-link & clean removal: OK"

echo "=== [2/5] Multi-Worktree Upstream Rebase ==="
"$KNOT_BIN" worktree add "$REPO_DIR" "wt_alpha" --branch "alpha" --no-psl-link >/dev/null
"$KNOT_BIN" worktree add "$REPO_DIR" "wt_beta" --branch "beta" --no-psl-link >/dev/null
WT_ALPHA="$REPO_DIR/worktrees/wt_alpha"
WT_BETA="$REPO_DIR/worktrees/wt_beta"

echo "a" > "$WT_ALPHA/alpha.txt" && git -C "$WT_ALPHA" add alpha.txt && git -C "$WT_ALPHA" commit -m "feat: alpha" >/dev/null
echo "b" > "$WT_BETA/beta.txt" && git -C "$WT_BETA" add beta.txt && git -C "$WT_BETA" commit -m "feat: beta" >/dev/null
echo "main" > "$REPO_DIR/main_update.txt" && git -C "$REPO_DIR" add main_update.txt && git -C "$REPO_DIR" commit -m "feat: main" >/dev/null

"$KNOT_BIN" worktree rebase-mesh "$REPO_DIR" --upstream main >/dev/null
[ -f "$WT_ALPHA/main_update.txt" ] && [ -f "$WT_BETA/main_update.txt" ]
echo "  -> Parallel multi-worktree rebase: OK"

echo "=== [3/5] Additive TS & TSX Barrel Conflict Auto-Resolution ==="
"$KNOT_BIN" worktree add "$REPO_DIR" "wt_barrel" --branch "barrel" --no-psl-link >/dev/null
WT_BARREL="$REPO_DIR/worktrees/wt_barrel"
mkdir -p "$REPO_DIR/src" "$WT_BARREL/src" "$REPO_DIR/components" "$WT_BARREL/components"

echo "export * from './init';" > "$REPO_DIR/src/index.ts"
echo "export * from './Btn';" > "$REPO_DIR/components/index.tsx"
git -C "$REPO_DIR" add src/index.ts components/index.tsx && git -C "$REPO_DIR" commit -m "feat: base barrels" >/dev/null
git -C "$WT_BARREL" rebase main >/dev/null

echo "export * from './alpha';" >> "$WT_BARREL/src/index.ts"
echo "export * from './Card';" >> "$WT_BARREL/components/index.tsx"
git -C "$WT_BARREL" add src/index.ts components/index.tsx && git -C "$WT_BARREL" commit -m "feat: branch barrels" >/dev/null

echo "export * from './beta';" >> "$REPO_DIR/src/index.ts"
echo "export * from './Modal';" >> "$REPO_DIR/components/index.tsx"
git -C "$REPO_DIR" add src/index.ts components/index.tsx && git -C "$REPO_DIR" commit -m "feat: main barrels" >/dev/null

"$KNOT_BIN" worktree rebase-mesh "$REPO_DIR" --upstream main >/dev/null
grep -q "alpha" "$WT_BARREL/src/index.ts" && grep -q "beta" "$WT_BARREL/src/index.ts" && ! grep -q "<<<<<<<" "$WT_BARREL/src/index.ts"
grep -q "Card" "$WT_BARREL/components/index.tsx" && grep -q "Modal" "$WT_BARREL/components/index.tsx"
echo "  -> Additive .ts & .tsx barrel conflict auto-resolution: OK"

echo "=== [4/5] Ambiguous Conflict Quarantine & Clean Rebase Abort ==="
"$KNOT_BIN" worktree add "$REPO_DIR" "wt_q" --branch "quarantine" --no-psl-link >/dev/null
WT_Q="$REPO_DIR/worktrees/wt_q"
mkdir -p "$REPO_DIR/pkg" "$WT_Q/pkg"
printf 'def f():\n    return 1\n' > "$REPO_DIR/pkg/core.py"
git -C "$REPO_DIR" add pkg/core.py && git -C "$REPO_DIR" commit -m "feat: core" >/dev/null
git -C "$WT_Q" rebase main >/dev/null

printf 'def f():\n    return "branch"\n' > "$WT_Q/pkg/core.py"
git -C "$WT_Q" add pkg/core.py && git -C "$WT_Q" commit -m "feat: branch core" >/dev/null
printf 'def f():\n    return "main"\n' > "$REPO_DIR/pkg/core.py"
git -C "$REPO_DIR" add pkg/core.py && git -C "$REPO_DIR" commit -m "feat: main core" >/dev/null

q_rc=0
q_out="$("$KNOT_BIN" worktree rebase-mesh "$REPO_DIR" --upstream main 2>&1)" || q_rc=$?
[ "$q_rc" -ne 0 ]
[ -f "$WT_Q/.knot_quarantine" ]
echo "$q_out" | grep -q "QUARANTINE"
[ ! -d "$REPO_DIR/.git/worktrees/wt_q/rebase-merge" ]
echo "  -> Ambiguous conflict safely aborted & quarantined: OK"

echo "=== [5/5] Remote Rebase Failure Propagation ==="
MOCK_BIN="$TMP_DIR/mock_bin"
mkdir -p "$MOCK_BIN"
cat << 'EOF' > "$MOCK_BIN/knot"
#!/usr/bin/env bash
[ "${1:-}" = "exec" ] && { echo "Simulated remote failure" >&2; exit 1; }
exec "$KNOT_ROOT/bin/knot" "$@"
EOF
chmod +x "$MOCK_BIN/knot"
r_rc=0
r_out="$(KNOT_ROOT="$KNOT_ROOT" PATH="$MOCK_BIN:$PATH" "$KNOT_BIN" worktree rebase-mesh "$REPO_DIR" --upstream main --nodes remote_worker 2>&1)" || r_rc=$?
[ "$r_rc" -ne 0 ] && [ -n "$r_out" ]
echo "  -> Remote rebase failure propagation: OK"
