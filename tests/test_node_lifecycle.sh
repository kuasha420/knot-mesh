#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Consolidated Node Lifecycle Suite (Offboard, Remove, Rename, List)
# Hermetic: mocks ssh, qdbus6, kdeconnect-cli, systemctl, sudo, curl, avahi-resolve, getent, nmap, nc, ping.

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
KNOT_BIN="$KNOT_ROOT/bin/knot"

TMP_DIR="$(mktemp -d)"
export TMP_DIR
trap 'rm -rf "$TMP_DIR"' EXIT

export HOME="$TMP_DIR/home"
export KNOT_RUNTIME_DIR="$TMP_DIR/run"
MOCK_BIN="$TMP_DIR/mock_bin"
LOG_DIR="$TMP_DIR/logs"
SWARM_DIR="$HOME/.config/knot/swarms/testswarm"
NODES_DIR="$SWARM_DIR/nodes"
TOPO_FILE="$SWARM_DIR/topology.json"

mkdir -p "$MOCK_BIN" "$LOG_DIR" "$NODES_DIR" \
         "$HOME/.local/state/knot" "$HOME/.config/knot" \
         "$HOME/.ssh" "$HOME/.config/Deskflow" "$HOME/.config/kdeconnect" \
         "$KNOT_RUNTIME_DIR"

export PATH="$MOCK_BIN:$PATH"
unset KNOT_NODE_ID KNOT_ACTIVE_SWARM KNOT_HUB_URL KNOT_RUN_ID WAYLAND_DISPLAY

# Fast hermetic mocks (including getent to eliminate 1.5s resolver DNS stalls)
cat << 'EOF' > "$MOCK_BIN/ssh"
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "${TMP_DIR}/logs/ssh.log"
if [ "${MOCK_SSH_FAIL:-0}" -eq 1 ]; then
  exit 1
fi
target="" cmd=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o|-e|-p|-i) shift 2 ;;
    -*) shift ;;
    *) if [ -z "$target" ]; then target="$1"; shift; else cmd="$*"; break; fi ;;
  esac
done
if [ -z "$cmd" ] || [ "$cmd" = "true" ] || [ "$cmd" = "echo ok" ] || [ "$cmd" = "echo ping" ]; then
  echo "ok"
  exit 0
fi
if [[ "$cmd" =~ systemctl ]]; then
  echo "remote-systemctl $target" >> "${TMP_DIR}/logs/remote_actions.log"
fi
exit 0
EOF

cat << 'EOF' > "$MOCK_BIN/qdbus6"
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "org.kde.kdeconnect" ] && [ "${2:-}" = "/modules/kdeconnect" ]; then
  if [ "${3:-}" = "org.kde.kdeconnect.daemon.devices" ] || [ -z "${3:-}" ]; then
    printf '%s\n' kde-device-steamdeck kde-device-rogally kde-device-laptop
  fi
  exit 0
fi
if [ "${1:-}" = "org.kde.kdeconnect" ] && [[ "${2:-}" =~ ^/modules/kdeconnect/devices/([^/]+)$ ]]; then
  dev="${BASH_REMATCH[1]}"
  case "${3:-}" in
    org.kde.kdeconnect.device.name)
      case "$dev" in
        kde-device-steamdeck) echo "steamdeck-jupiter" ;;
        kde-device-rogally) echo "rog-ally-handheld" ;;
        kde-device-laptop) echo "laptop" ;;
        *) echo "$dev" ;;
      esac ;;
    org.kde.kdeconnect.device.isPaired) echo "true" ;;
    org.kde.kdeconnect.device.unpair) echo "$dev" >> "${TMP_DIR}/logs/kdeconnect_unpaired.log" ;;
  esac
fi
EOF

cat << 'EOF' > "$MOCK_BIN/kdeconnect-cli"
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "--my-id" ]; then echo "local-mock-anchor-id"; exit 0; fi
while [ $# -gt 0 ]; do
  case "$1" in
    --unpair) [ -n "${2:-}" ] && echo "$2" >> "${TMP_DIR}/logs/kdeconnect_unpaired.log"; shift ;;
    *) shift ;;
  esac
done
EOF

cat << 'EOF' > "$MOCK_BIN/systemctl"
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF

cat << 'EOF' > "$MOCK_BIN/sudo"
#!/usr/bin/env bash
set -euo pipefail
exit 1
EOF

cat << 'EOF' > "$MOCK_BIN/curl"
#!/usr/bin/env bash
set -euo pipefail
exit 7
EOF

cat << 'EOF' > "$MOCK_BIN/avahi-resolve"
#!/usr/bin/env bash
set -euo pipefail
exit 1
EOF

cat << 'EOF' > "$MOCK_BIN/getent"
#!/usr/bin/env bash
set -euo pipefail
exit 1
EOF

cat << 'EOF' > "$MOCK_BIN/nmap"
#!/usr/bin/env bash
set -euo pipefail
exit 0
EOF

cat << 'EOF' > "$MOCK_BIN/nc"
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
  case "$arg" in 127.0.0.1|192.168.1.*) exit 0 ;; esac
done
exit 1
EOF

cat << 'EOF' > "$MOCK_BIN/socat"
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
  case "$arg" in *127.0.0.1*|*192.168.1.*) exit 0 ;; esac
done
exit 1
EOF

cat << 'EOF' > "$MOCK_BIN/ping"
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
  case "$arg" in
    127.0.0.1|192.168.1.*) echo "64 bytes from $arg: icmp_seq=1 ttl=64 time=0.200 ms"; exit 0 ;;
  esac
done
exit 1
EOF

chmod +x "$MOCK_BIN"/*
ln -sf "$MOCK_BIN/qdbus6" "$MOCK_BIN/qdbus"

assert_fail() {
  local substr="$1" desc="$2"
  shift 2
  local out="" rc=0
  out="$("$@" 2>&1)" || rc=$?
  if [ "$rc" -eq 0 ] || ! echo "$out" | grep -qF "$substr"; then
    echo "FAIL [$desc]: rc=$rc, expected '$substr' in: $out" >&2
    exit 1
  fi
  echo "  [PASS] $desc"
}

seed_cluster() {
  rm -rf "$NODES_DIR"/* "$LOG_DIR"/* "$HOME/.local/state/knot"/vmon_muted_deskflow_*
  cat << 'EOF' > "$SWARM_DIR/swarm.conf"
SWARM_ID="testswarm"
SWARM_NAME="Test Swarm"
ANCHOR_ID="desktop"
ANCHOR_HOST="desktop-anchor"
HUB_PORT=4242
EOF
  cp "$SWARM_DIR/swarm.conf" "$HOME/.config/knot/swarms/testswarm.conf"
  echo "testswarm" > "$HOME/.local/state/knot/active_swarm"
  echo "testswarm" > "$HOME/.config/knot/active_swarm"
  echo "desktop" > "$HOME/.config/knot/node_id"
  printf '[General]\ncustomDevices=192.168.1.10,192.168.1.20,192.168.1.30\n' > "$HOME/.config/kdeconnect/config"

  cat << 'EOF' > "$NODES_DIR/desktop.json"
{
  "id": "desktop",
  "hostname": "desktop-anchor",
  "role": "anchor",
  "port": 22,
  "user": "anchoruser",
  "ip_hint": "192.168.1.10",
  "pubkey": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI_DESKTOP_KEY desktop@mesh",
  "display": {"resolution": "2560x1440"}
}
EOF
  cat << 'EOF' > "$NODES_DIR/laptop.json"
{
  "id": "laptop",
  "hostname": "laptop-thinkpad",
  "role": "strand",
  "port": 22,
  "user": "laptopuser",
  "ip_hint": "192.168.1.11",
  "pubkey": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI_LAPTOP_KEY laptop@mesh",
  "display": {"resolution": "1920x1080"}
}
EOF
  cat << 'EOF' > "$NODES_DIR/steamdeck.json"
{
  "id": "steamdeck",
  "hostname": "steamdeck-jupiter",
  "role": "strand",
  "port": 22,
  "user": "deck",
  "ip_hint": "192.168.1.20",
  "pubkey": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI_STEAMDECK_KEY deck@steamdeck",
  "display": {"resolution": "1280x800"}
}
EOF
  cat << 'EOF' > "$NODES_DIR/rog-ally.json"
{
  "id": "rog-ally",
  "hostname": "rog-ally-handheld",
  "role": "strand",
  "port": 22,
  "user": "ally",
  "ip_hint": "192.168.1.30",
  "pubkey": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI_ROGALLY_KEY ally@rogally",
  "display": {"resolution": "1920x1080"}
}
EOF
  cat << 'EOF' > "$TOPO_FILE"
{
  "anchor": "desktop",
  "screens": ["desktop", "laptop", "steamdeck", "rog-ally"],
  "layout": {
    "desktop": {
      "left": {"node": "laptop", "span": [0, 100], "target_span": [0, 100]},
      "right": [
        {"node": "steamdeck", "span": [0, 50], "target_span": [0, 100]},
        {"node": "rog-ally", "span": [50, 100], "target_span": [0, 100]}
      ]
    },
    "laptop": {"right": {"node": "desktop", "span": [0, 100], "target_span": [0, 100]}},
    "steamdeck": {"left": {"node": "desktop", "span": [0, 100], "target_span": [0, 50]}},
    "rog-ally": {"left": {"node": "desktop", "span": [0, 100], "target_span": [50, 100]}}
  },
  "links": [{"from": "desktop", "to": "steamdeck"}, {"from": "desktop", "to": "laptop"}],
  "locked": false
}
EOF
  touch "$HOME/.local/state/knot/vmon_muted_deskflow_steamdeck"
  bash -c "source '$KNOT_ROOT/core/lib.sh' && source '$KNOT_ROOT/core/modules/ssh.sh' && source '$KNOT_ROOT/core/modules/deskflow.sh' && ssh_sync_authorized_keys && ssh_sync_client_config && deskflow_compile_server_config unlocked"
}

echo "=== [1/4] Node Offboard Guards & Pre-Flight Rejections ==="
seed_cluster
assert_fail "Cannot remove active Anchor node 'desktop'" "Reject removing active anchor" "$KNOT_BIN" node remove desktop
assert_fail "Cannot remove active Anchor node 'desktop'" "Reject offboard alias on anchor" "$KNOT_BIN" offboard desktop
assert_fail "not found in active swarm" "Reject phantom node removal" "$KNOT_BIN" node remove phantom-node
assert_fail "Invalid node identifier" "Reject path traversal node id" "$KNOT_BIN" node remove ../phantom

echo "=== [2/4] Strand Offboard, Alias Parity, Remote Purge & Compact Listing ==="
"$KNOT_BIN" node remove steamdeck >/dev/null
[ ! -e "$NODES_DIR/steamdeck.json" ]
[ ! -e "$HOME/.local/state/knot/vmon_muted_deskflow_steamdeck" ]
! grep -qF "AAAAC3NzaC1lZDI1NTE5AAAAI_STEAMDECK_KEY" "$HOME/.ssh/authorized_keys"
grep -qF "AAAAC3NzaC1lZDI1NTE5AAAAI_LAPTOP_KEY" "$HOME/.ssh/authorized_keys"
! grep -qE "(^|[[:space:]])steamdeck(-jupiter)?:" "$HOME/.config/Deskflow/deskflow-server.conf"
grep -q "kde-device-steamdeck" "$LOG_DIR/kdeconnect_unpaired.log"
grep -qF "customDevices=192.168.1.10,192.168.1.30" "$HOME/.config/kdeconnect/config"

python3 - "$TOPO_FILE" << 'PYEOF'
import json, sys
topo = json.load(open(sys.argv[1], encoding="utf-8"))
assert topo["screens"] == ["desktop", "laptop", "rog-ally"]
assert "steamdeck" not in topo["layout"]
right = topo["layout"]["desktop"]["right"]
entry = right[0] if isinstance(right, list) else right
assert entry["node"] == "rog-ally" and entry["span"] == [50, 100]
assert all(l["to"] != "steamdeck" for l in topo["links"])
PYEOF

# Compact manifest listing + offboard alias + --purge-remote reachable & offline fallback
node_list_out="$("$KNOT_BIN" node list 2>&1)"
echo "$node_list_out" | grep -qE "rog-ally[[:space:]]+strand[[:space:]]+rog-ally-handheld"
"$KNOT_BIN" offboard rog-ally --purge-remote >/dev/null
[ ! -e "$NODES_DIR/rog-ally.json" ]
grep -q "remote-systemctl rog-ally" "$LOG_DIR/remote_actions.log"

echo '{"version":1,"id":"offline-node","hostname":"offline-host","role":"strand","port":22,"user":"off","ip_hint":"192.168.1.98"}' > "$NODES_DIR/offline-node.json"
MOCK_SSH_FAIL=1 "$KNOT_BIN" node remove offline-node --purge-remote >/dev/null
[ ! -e "$NODES_DIR/offline-node.json" ]

status_after_offboard="$("$KNOT_BIN" status 2>&1)"
! echo "$status_after_offboard" | grep -qE "steamdeck|rog-ally|offline-node"
echo "  [PASS] Offboard, topology/SSH/Deskflow/KDE Connect purge & remote fallback: OK"

echo "=== [3/4] Node Rename Pre-Flight Rejections ==="
seed_cluster
assert_fail "requires exactly two arguments" "Rename missing arg" "$KNOT_BIN" node rename steamdeck
assert_fail "Source node 'ghost-node' not found" "Rename missing source" "$KNOT_BIN" node rename ghost-node deck-prime
assert_fail "Target node identifier 'laptop' already exists" "Rename collision" "$KNOT_BIN" node rename steamdeck laptop
assert_fail "Cannot rename node 'steamdeck' to itself" "Self-rename" "$KNOT_BIN" node rename steamdeck steamdeck
assert_fail "Invalid target node identifier" "Invalid target syntax" "$KNOT_BIN" node rename steamdeck "deck/prime"
[ -f "$NODES_DIR/steamdeck.json" ] && [ ! -e "$NODES_DIR/deck-prime.json" ]

echo "=== [4/4] Atomic Strand Rename & Anchor Rename ==="
"$KNOT_BIN" node rename steamdeck deck-prime >/dev/null
[ ! -e "$NODES_DIR/steamdeck.json" ] && [ -f "$NODES_DIR/deck-prime.json" ]
[ ! -e "$HOME/.local/state/knot/vmon_muted_deskflow_steamdeck" ]
[ -f "$HOME/.local/state/knot/vmon_muted_deskflow_deck-prime" ]
grep -qE '^[[:space:]]*Host[[:space:]]+deck-prime' "$HOME/.ssh/config"
! grep -qE '^[[:space:]]*Host[[:space:]]+steamdeck([[:space:]]|\.|$)' "$HOME/.ssh/config"
grep -qE '^[[:space:]]+deck-prime[[:space:]]*$' "$HOME/.config/Deskflow/deskflow-server.conf"

"$KNOT_BIN" node rename desktop desktop-alpha >/dev/null
[ ! -e "$NODES_DIR/desktop.json" ] && [ -f "$NODES_DIR/desktop-alpha.json" ]
grep -qE '^ANCHOR_ID="desktop-alpha"' "$SWARM_DIR/swarm.conf"
[ "$(tr -d '[:space:]' < "$HOME/.config/knot/node_id")" = "desktop-alpha" ]

python3 - "$TOPO_FILE" "$NODES_DIR/deck-prime.json" "$NODES_DIR/desktop-alpha.json" << 'PYEOF'
import json, sys
topo = json.load(open(sys.argv[1], encoding="utf-8"))
assert topo["anchor"] == "desktop-alpha"
assert topo["screens"] == ["desktop-alpha", "laptop", "deck-prime", "rog-ally"]
assert "desktop" not in topo["layout"] and "steamdeck" not in topo["layout"]
right = topo["layout"]["desktop-alpha"]["right"]
assert {e["node"]: e["span"] for e in right} == {"deck-prime": [0, 50], "rog-ally": [50, 100]}
assert json.load(open(sys.argv[2], encoding="utf-8"))["id"] == "deck-prime"
assert json.load(open(sys.argv[3], encoding="utf-8"))["id"] == "desktop-alpha"
PYEOF

status_after_rename="$("$KNOT_BIN" status 2>&1)"
echo "$status_after_rename" | grep -q "desktop-alpha"
echo "$status_after_rename" | grep -q "deck-prime"
! echo "$status_after_rename" | grep -qE "(^|[[:space:]])(steamdeck|desktop)([[:space:]]|$)"
echo "  [PASS] Strand & Anchor atomic rename with zero ghost entries: OK"
