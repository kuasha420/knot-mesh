#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - OpenSSH ControlMaster Multiplexing, Socket Hygiene & Parallel Exec Suite

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
BIN_KNOT="$KNOT_ROOT/bin/knot"
SSH_MODULE="$KNOT_ROOT/core/modules/ssh.sh"

TEST_TMP="$(mktemp -d)"
trap 'rm -rf "$TEST_TMP"' EXIT

export HOME="$TEST_TMP"
mkdir -p "$HOME/.ssh" "$HOME/.config/knot/swarms/test_swarm/nodes" "$HOME/.local/state/knot"

cat << 'EOF' > "$HOME/.config/knot/swarms/test_swarm/nodes/desktop.json"
{"id":"desktop","hostname":"desktop","user":"psl","port":22,"role":"anchor","pubkey":"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest1 test@desktop"}
EOF
cat << 'EOF' > "$HOME/.config/knot/swarms/test_swarm/nodes/laptop.json"
{"id":"laptop","hostname":"laptop","user":"psl","port":22,"role":"worker","pubkey":"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest2 test@laptop"}
EOF
printf 'SWARM_ID=test_swarm\nANCHOR_ID=desktop\nANCHOR_HOST=desktop\n' > "$HOME/.config/knot/swarms/test_swarm/swarm.conf"
echo "test_swarm" > "$HOME/.config/knot/active_swarm"
echo "test_swarm" > "$HOME/.local/state/knot/active_swarm"
export KNOT_ACTIVE_SWARM="test_swarm"

echo "=== [1/4] OpenSSH ControlMaster Profile & 0700 Socket Dir ==="
bash "$SSH_MODULE" client-config >/dev/null
CONFIG_FILE="$HOME/.ssh/config"
grep -q "ControlMaster auto" "$CONFIG_FILE"
grep -q "ControlPath ~/.cache/knot/ssh/cm_%C" "$CONFIG_FILE"
grep -q "ControlPersist 10m" "$CONFIG_FILE"
SOCK_DIR="$HOME/.cache/knot/ssh"
[ "$(stat -c %a "$SOCK_DIR")" = "700" ]
echo "  -> ControlMaster config & 0700 socket dir: OK"

echo "=== [2/4] Socket Status & Stale Pruning ==="
bash "$BIN_KNOT" socket status | grep -q "No active OpenSSH ControlMaster multiplexing sockets"
touch "$SOCK_DIR/cm_synthetic_stale_socket"
bash "$BIN_KNOT" socket status | grep -q "cm_synthetic_stale_socket"
bash "$BIN_KNOT" socket cleanup | grep -q "Pruned 1 OpenSSH ControlMaster socket"
[ ! -e "$SOCK_DIR/cm_synthetic_stale_socket" ]
echo "  -> Socket status & stale pruning: OK"

echo "=== [3/4] knot exec -P Local Prefix Streaming & Exit Aggregation ==="
export KNOT_ROOT KNOT_HUB_URL="https://127.0.0.1:4242" KNOT_NODE_ID="desktop"
exec_out="$(bash "$BIN_KNOT" exec -P desktop "echo 'stream_line_1'; echo 'stream_line_2'")"
echo "$exec_out" | grep -q "\[desktop\] stream_line_1"
echo "$exec_out" | grep -q "\[desktop\] stream_line_2"

fail_rc=0; fail_out="$(bash "$BIN_KNOT" exec -P desktop "exit 42" 2>&1)" || fail_rc=$?
[ "$fail_rc" -ne 0 ]
echo "  -> Local streaming & exit propagation ($fail_rc): OK"

echo "=== [4/4] knot exec -P --all Multi-Node Concurrent Fan-Out & Exit 42 Summary ==="
MOCK_BIN="$TEST_TMP/mock_bin"
mkdir -p "$MOCK_BIN"
cat << 'EOF' > "$MOCK_BIN/ssh"
#!/usr/bin/env bash
for arg in "$@"; do
  [ "$arg" = "laptop" ] && { echo "remote_stream_line_1"; exit 0; }
done
exit 1
EOF
chmod +x "$MOCK_BIN/ssh"

all_out="$(PATH="$MOCK_BIN:$PATH" bash "$BIN_KNOT" exec -P --all "echo local_stream_line")"
echo "$all_out" | grep -q "\[desktop\] local_stream_line"
echo "$all_out" | grep -q "\[laptop\] remote_stream_line_1"

printf '#!/usr/bin/env bash\necho "remote_failure_diagnostic"\nexit 42\n' > "$MOCK_BIN/ssh"
chmod +x "$MOCK_BIN/ssh"
all_fail_rc=0
all_fail_out="$(PATH="$MOCK_BIN:$PATH" bash "$BIN_KNOT" exec -P --all "echo ok" 2>&1)" || all_fail_rc=$?
[ "$all_fail_rc" -eq 42 ]
echo "$all_fail_out" | grep -q "laptop (exit 42)"
echo "  -> Multi-node fan-out & exit 42 aggregation: OK"
