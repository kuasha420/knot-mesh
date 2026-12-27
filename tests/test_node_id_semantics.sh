#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Node ID Semantics, Multi-Swarm Role Switching, Exec Contract & Path Normalization

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
unset KNOT_NODE_ID KNOT_RUN_ID KNOT_ACTIVE_SWARM

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# PATH without 'hostname' binary to prove pure fallback hostname detection
FAKE_BIN="$TMP_DIR/fake_bin"
MOCK_NET_BIN="$TMP_DIR/mock_net_bin"
mkdir -p "$FAKE_BIN" "$MOCK_NET_BIN"
python3 - "$FAKE_BIN" << 'PYEOF'
import os, sys
fake_bin = sys.argv[1]
for src_dir in ("/bin", "/usr/bin"):
    if not os.path.isdir(src_dir):
        continue
    for name in os.listdir(src_dir):
        if name == "hostname":
            continue
        dst = os.path.join(fake_bin, name)
        if not os.path.lexists(dst):
            os.symlink(os.path.join(src_dir, name), dst)
PYEOF

for stub in nc ping; do
  cat << 'EOF' > "$MOCK_NET_BIN/$stub"
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do [ "$arg" = "127.0.0.1" ] && exit 0; done
exit 1
EOF
done
for stub in avahi-resolve getent; do printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 1\n' > "$MOCK_NET_BIN/$stub"; done
printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MOCK_NET_BIN/nmap"
chmod +x "$MOCK_NET_BIN"/*
export PATH="$MOCK_NET_BIN:$PATH"

export HOME="$TMP_DIR/home"
mkdir -p "$HOME/.config/knot/swarms/audit-swarm/nodes" "$HOME/.config/knot/swarms/alt-swarm/nodes"
source "$KNOT_ROOT/core/lib.sh"

echo "=== [1/4] Node ID & Hostname Resolution Without 'hostname' Binary ==="
! PATH="$FAKE_BIN" command -v hostname >/dev/null
detected_h="$(PATH="$FAKE_BIN" knot_detect_hostname)"
[ -n "$detected_h" ]

[ "$(KNOT_NODE_ID="test-anchor" PATH="$FAKE_BIN" knot_detect_node_id)" = "test-anchor" ]
echo "test-worker" > "$HOME/.config/knot/node_id"
[ "$(KNOT_NODE_ID="" PATH="$FAKE_BIN" knot_detect_node_id)" = "test-worker" ]
rm -f "$HOME/.config/knot/node_id"

printf 'SWARM_ID="audit-swarm"\nANCHOR_ID="desktop"\nANCHOR_HOST="mock-anchor-box"\n' > "$HOME/.config/knot/swarms/audit-swarm/swarm.conf"
printf '{"id":"handheld-1","hostname":"%s","aliases":["worker-beta"],"user":"user_b","role":"strand"}\n' "$detected_h" > "$HOME/.config/knot/swarms/audit-swarm/nodes/handheld-1.json"
printf '{"id":"desktop","hostname":"mock-anchor-box","user":"user_a","role":"anchor","port":42069,"ip_hint":"192.168.1.10"}\n' > "$HOME/.config/knot/swarms/audit-swarm/nodes/desktop.json"
export KNOT_ACTIVE_SWARM="audit-swarm"

[ "$(KNOT_NODE_ID="" PATH="$FAKE_BIN" knot_detect_node_id)" = "handheld-1" ]
echo "  -> Hostname & manifest node_id detection without hostname cmd: OK"

echo "=== [2/4] Multi-Swarm Anchor vs Strand Role Switching ==="
printf 'SWARM_ID="alt-swarm"\nANCHOR_ID="handheld-1"\nANCHOR_HOST="%s"\n' "$detected_h" > "$HOME/.config/knot/swarms/alt-swarm/swarm.conf"
printf '{"id":"handheld-1","hostname":"%s","role":"anchor","user":"user_b"}\n' "$detected_h" > "$HOME/.config/knot/swarms/alt-swarm/nodes/handheld-1.json"

knot_load_swarm_profile "audit-swarm"
! knot_is_anchor
export KNOT_ACTIVE_SWARM="alt-swarm"
knot_load_swarm_profile "alt-swarm"
knot_is_anchor
export KNOT_ACTIVE_SWARM="audit-swarm"
knot_load_swarm_profile "audit-swarm"
echo "  -> Multi-swarm anchor/strand role flipping: OK"

echo "=== [3/4] Resolver Local Tier & knot exec Subshell Export Contract ==="
[ "$(bash "$KNOT_ROOT/core/resolver.sh" "handheld-1")" = "127.0.0.1" ]
[ "$(bash "$KNOT_ROOT/core/resolver.sh" "$detected_h")" = "127.0.0.1" ]

exec_out="$("$KNOT_ROOT/bin/knot" exec local 'echo "NID=$KNOT_NODE_ID;ANC=$KNOT_MESH_ANCHOR;P=$PATH"')"
echo "$exec_out" | grep -q "NID=handheld-1"
echo "$exec_out" | grep -q "ANC=desktop"
echo "$exec_out" | grep -q "P=.*/.local/bin"

exec_h="$("$KNOT_ROOT/bin/knot" exec "$detected_h" 'echo "NID=$KNOT_NODE_ID"')"
echo "$exec_h" | grep -q "NID=handheld-1"
echo "  -> Local resolver & knot exec env exports: OK"

echo "=== [4/5] Cross-Node Home Path Normalization ==="
[ "$(knot_path_normalize "/home/user_a/Dev/app" "/home/user_b")" = "/home/user_b/Dev/app" ]
[ "$(knot_path_normalize "file:///home/user_a/Dev/app" "/home/user_b")" = "file:///home/user_b/Dev/app" ]
[ "$(knot_path_normalize "~/Dev/app" "/home/user_c")" = "/home/user_c/Dev/app" ]
[ "$(knot_path_to_portable "/home/user_a/Dev/app")" = "~/Dev/app" ]
[ "$(knot_path_from_portable "file://~/Dev/app" "/home/user_c")" = "file:///home/user_c/Dev/app" ]
echo "  -> Cross-node home path normalization: OK"

echo "=== [5/5] Local Strand KVM Status Matching in knot status ==="
KVM_BIN="$TMP_DIR/kvm_bin"
mkdir -p "$KVM_BIN"
cat << 'EOF' > "$KVM_BIN/ssh"
#!/usr/bin/env bash
set -euo pipefail
if [ -n "${MOCK_ANCHOR_SS_OUTPUT:-}" ]; then
  printf '%s\n' "$MOCK_ANCHOR_SS_OUTPUT"
fi
exit 0
EOF
cat << 'EOF' > "$KVM_BIN/ip"
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "-4" ]; then
  printf '2: wlan0    inet 192.0.2.42/24 brd 192.0.2.255 scope global dynamic wlan0\n'
fi
exit 0
EOF
cat << 'EOF' > "$KVM_BIN/ss"
#!/usr/bin/env bash
set -euo pipefail
if [ -n "${MOCK_LOCAL_SS_OUTPUT:-}" ]; then
  printf '%s\n' "$MOCK_LOCAL_SS_OUTPUT"
fi
exit 0
EOF
chmod +x "$KVM_BIN"/*

# 5a. Anchor reports local Strand's non-loopback IPv4 -> CONNECTED (not false DISCONNECTED against 127.0.0.1)
# Note: `ss -H -tn state established` omits the state column and outputs 4 fields: Recv-Q Send-Q Local Peer
st_match="$(PATH="$KVM_BIN:$PATH" MOCK_ANCHOR_SS_OUTPUT="0 0 192.0.2.10:24800 192.0.2.42:54321" MOCK_LOCAL_SS_OUTPUT="" "$KNOT_ROOT/bin/knot" status 2>&1)"
st_match_line="$(printf '%s\n' "$st_match" | sed -E 's/\x1b\[[0-9;]*m//g' | grep -E '^handheld-1[[:space:]]')"
printf '%s\n' "$st_match_line" | grep -qw "CONNECTED"
if printf '%s\n' "$st_match_line" | grep -qw "DISCONNECTED"; then
  echo "FAIL: subtest 5a reported DISCONNECTED: $st_match_line" >&2
  exit 1
fi

# 5b. Anchor reports only a different IP and no local :24800 socket -> DISCONNECTED
st_miss="$(PATH="$KVM_BIN:$PATH" MOCK_ANCHOR_SS_OUTPUT="0 0 192.0.2.10:24800 192.0.2.99:54321" MOCK_LOCAL_SS_OUTPUT="" "$KNOT_ROOT/bin/knot" status 2>&1)"
st_miss_line="$(printf '%s\n' "$st_miss" | sed -E 's/\x1b\[[0-9;]*m//g' | grep -E '^handheld-1[[:space:]]')"
printf '%s\n' "$st_miss_line" | grep -qw "DISCONNECTED"

# 5c. Local ss shows established client socket to :24800 -> CONNECTED
st_local="$(PATH="$KVM_BIN:$PATH" MOCK_ANCHOR_SS_OUTPUT="" MOCK_LOCAL_SS_OUTPUT="0 0 192.0.2.42:54322 192.0.2.10:24800" "$KNOT_ROOT/bin/knot" status 2>&1)"
st_local_line="$(printf '%s\n' "$st_local" | sed -E 's/\x1b\[[0-9;]*m//g' | grep -E '^handheld-1[[:space:]]')"
printf '%s\n' "$st_local_line" | grep -qw "CONNECTED"
if printf '%s\n' "$st_local_line" | grep -qw "DISCONNECTED"; then
  echo "FAIL: subtest 5c reported DISCONNECTED: $st_local_line" >&2
  exit 1
fi
echo "  -> Local Strand KVM CONNECTED vs DISCONNECTED matching: OK"
