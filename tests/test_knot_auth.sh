#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Auth Profile Sandboxing, Permission Hardening & Mission Stickiness Suite

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export KNOT_ROOT="$REPO_ROOT"

TEST_SANDBOX="$(mktemp -d)"
trap 'rm -rf "$TEST_SANDBOX"' EXIT

export HOME="$TEST_SANDBOX/home"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_CACHE_HOME="$HOME/.cache"
export XDG_STATE_HOME="$HOME/.local/state"
export KNOT_RUNTIME_DIR="$TEST_SANDBOX/run"
export KNOT_TEST_AUTH_DIR="$TEST_SANDBOX/auth"
export KNOT_TEST_UPSTREAM_TOKEN="$TEST_SANDBOX/upstream/antigravity-oauth-token"
export KNOT_TEST_IDE_TOKEN="$TEST_SANDBOX/upstream_ide/oauth-token.json"
unset KNOT_NODE_ID KNOT_ACTIVE_SWARM KNOT_RUN_ID
export KNOT_HUB_URL="http://127.0.0.1:1"

MOCK_BIN="$TEST_SANDBOX/mock_bin"
mkdir -p "$HOME/.config/knot/swarms/testswarm/nodes" "$HOME/.local/state/knot" \
         "$HOME/.cache/knot" "$KNOT_RUNTIME_DIR" "$TEST_SANDBOX/upstream" "$TEST_SANDBOX/upstream_ide" "$MOCK_BIN"

cat << 'EOF' > "$MOCK_BIN/agy"
#!/usr/bin/env bash
set -euo pipefail
[ "${1:-}" = "--version" ] && echo "antigravity 1.0.0-mock" || echo '{"window":"5h","status":"SUCCESS","total_tokens":0}'
EOF
for stub in curl avahi-resolve getent; do printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 1\n' > "$MOCK_BIN/$stub"; done
printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 255\n' > "$MOCK_BIN/ssh"
printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MOCK_BIN/nmap"
for stub in nc ping socat; do
  printf '#!/usr/bin/env bash\nset -euo pipefail\nfor a in "$@"; do case "$a" in *127.0.0.1*) exit 0 ;; esac; done\nexit 1\n' > "$MOCK_BIN/$stub"
done
chmod +x "$MOCK_BIN"/*
export PATH="$MOCK_BIN:$REPO_ROOT/bin:$PATH"

LOCAL_HOST="$(bash -c "source '$REPO_ROOT/core/lib.sh' && knot_detect_hostname")"
echo "testswarm" > "$HOME/.local/state/knot/active_swarm"
echo "testswarm" > "$HOME/.config/knot/active_swarm"
echo "desktop" > "$HOME/.config/knot/node_id"
printf 'SWARM_ID="testswarm"\nANCHOR_ID="desktop"\nANCHOR_HOST="%s"\nHUB_PORT=4242\n' "$LOCAL_HOST" > "$HOME/.config/knot/swarms/testswarm/swarm.conf"
printf '{"id":"desktop","hostname":"%s","role":"anchor","user":"testuser","port":22,"ip_hint":"127.0.0.1"}\n' "$LOCAL_HOST" > "$HOME/.config/knot/swarms/testswarm/nodes/desktop.json"

create_token() {
  local target="$1" email="$2" tok="$3"
  mkdir -p "$(dirname "$target")"
  cat << JSON > "$target"
{"auth_method":"oauth","email":"$email","token":{"access_token":"$tok","refresh_token":"ref_$tok","expiry":"2026-09-26T12:00:00Z","token_type":"Bearer"}}
JSON
  chmod 0600 "$target"
}

echo "=== [1/6] Headless env -i Initialization & Empty Sandbox Schema ==="
env -i KNOT_ROOT="$REPO_ROOT" KNOT_TEST_AUTH_DIR="$TEST_SANDBOX/headless_auth" bash -euo pipefail -c 'source "$KNOT_ROOT/core/modules/auth.sh" && [ -n "${HOME:-}" ] && auth_ensure_dirs && [ -d "$KNOT_AUTH_DIR" ]'
status_json="$(knot auth status --json)"
echo "$status_json" | jq -e '.active_profile == null and .profiles_count == 0 and .token_valid == false' >/dev/null
[ "$(stat -c "%a" "$KNOT_TEST_AUTH_DIR")" = "700" ]
echo "  -> Headless init & 0700 empty sandbox: OK"

echo "=== [2/6] Profile Ingestion, 0700/0600 Hardening & Upstream Symlink ==="
create_token "$TEST_SANDBOX/t1.json" "alpha@work.com" "tok_alpha_123"
knot auth import alpha "$TEST_SANDBOX/t1.json" >/dev/null
pdir="$KNOT_TEST_AUTH_DIR/profiles/alpha"
[ "$(stat -c "%a" "$pdir")" = "700" ] && [ "$(stat -c "%a" "$pdir/oauth-token.json")" = "600" ]
[ -L "$KNOT_TEST_UPSTREAM_TOKEN" ]
[ "$(readlink -f "$KNOT_TEST_UPSTREAM_TOKEN")" = "$(readlink -f "$pdir/oauth-token.json")" ]
echo "  -> Permission hardening & upstream symlink: OK"

echo "=== [3/6] Multi-Profile Atomic Switching, Table Format & Non-Blocking Lock Probe ==="
create_token "$TEST_SANDBOX/t2.json" "beta@personal.com" "tok_beta_456"
knot auth import beta "$TEST_SANDBOX/t2.json" >/dev/null
knot auth status --json | jq -e '.active_profile == "beta" and .profiles_count == 2 and .token_valid == true' >/dev/null

knot auth switch alpha >/dev/null
knot auth status --json | jq -e '.active_profile == "alpha" and .email == "alpha@work.com"' >/dev/null
[ "$(readlink "$KNOT_TEST_AUTH_DIR/active_profile")" = "profiles/alpha" ]

list_out="$(knot auth list)"
echo "$list_out" | grep -q "alpha@work.com" && echo "$list_out" | grep -q "beta@personal.com"

probe_rc=0; probe_out="$(knot auth test-lock 2>&1)" || probe_rc=$?
[ "$probe_rc" -eq 0 ] || [ "$probe_rc" -eq 1 ] || [ "$probe_rc" -eq 2 ]
echo "  -> Atomic switch, list table & lock probe ($probe_rc): OK"

echo "=== [4/6] Protected Active-Profile Guard & Zero Network Leakage ==="
del_rc=0; del_out="$(knot auth remove alpha 2>&1)" || del_rc=$?
[ "$del_rc" -ne 0 ] && [ -n "$del_out" ]
sw_rc=0; sw_out="$(knot auth switch non_existent 2>&1)" || sw_rc=$?
[ "$sw_rc" -ne 0 ] && [ -n "$sw_out" ]

knot auth remove beta >/dev/null
[ ! -d "$KNOT_TEST_AUTH_DIR/profiles/beta" ]

leak_rc=0; leak_out="$(grep -r "tok_alpha_123" "$HOME/.config/knot/swarms" 2>&1)" || leak_rc=$?
[ "$leak_rc" -ne 0 ]
echo "  -> Active guard, inactive removal & zero swarm leakage: OK"

echo "=== [5/6] Node Targeting (--node/-n) & Fleet Sweep (--all) ==="
knot auth --node local status --json | jq -e '.active_profile == "alpha"' >/dev/null
knot auth -n localhost status --json | jq -e '.active_profile == "alpha"' >/dev/null
knot auth status --all --json | jq -e '.nodes' >/dev/null
all_st_tbl="$(knot auth status --all)"
echo "$all_st_tbl" | grep -q "ACTIVE PROFILE"
all_ls_out="$(knot auth list --all)"
echo "$all_ls_out" | grep -q "alpha"
echo "  -> Node targeting & fleet sweep: OK"

echo "=== [6/6] Scoped Profile Stickiness (KNOT_AUTH_PROFILE) ==="
create_token "$TEST_SANDBOX/t3.json" "gamma@mission.org" "tok_gamma_999"
knot auth import gamma "$TEST_SANDBOX/t3.json" >/dev/null
knot auth switch alpha >/dev/null

KNOT_AUTH_PROFILE=gamma knot auth status --json | jq -e '.active_profile == "gamma" and .email == "gamma@mission.org"' >/dev/null
[ "$(readlink "$KNOT_TEST_AUTH_DIR/active_profile")" = "profiles/alpha" ]
[ "$(KNOT_AUTH_PROFILE=gamma knot auth token)" = "$KNOT_TEST_AUTH_DIR/profiles/gamma/oauth-token.json" ]

del_g_rc=0; del_g_out="$(KNOT_AUTH_PROFILE=gamma knot auth remove gamma 2>&1)" || del_g_rc=$?
[ "$del_g_rc" -ne 0 ] && [ -n "$del_g_out" ]
echo "  -> KNOT_AUTH_PROFILE stickiness & isolation: OK"
