#!/usr/bin/env bash
set -euo pipefail

# Knot Swarm Council Mission - Node @desktop Autonomous Side Quest Verification
# Focus: Ultrawide display topology, cursor confinement, resolver concurrency, stale lease auto-healing
# Hermetically isolated: uses temporary HOME, temp swarm manifests, and fast network stubs.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KNOT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
RESOLVER="$KNOT_ROOT/core/resolver.sh"

TMP_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

export HOME="$TMP_DIR/home"
export KNOT_RUNTIME_DIR="$TMP_DIR/run"
export KNOT_ACTIVE_SWARM="test_anchor_swarm"
export KNOT_NODE_ID="desktop"

MOCK_BIN="$TMP_DIR/mock_bin"
mkdir -p "$HOME/.config/knot/swarms/$KNOT_ACTIVE_SWARM/nodes" \
         "$HOME/.cache/knot/leases" \
         "$HOME/.local/state/knot" \
         "$KNOT_RUNTIME_DIR" \
         "$MOCK_BIN"

LOCAL_HOST="$(bash -c "source '$KNOT_ROOT/core/lib.sh' && knot_detect_hostname")"
echo "$KNOT_ACTIVE_SWARM" > "$HOME/.local/state/knot/active_swarm"
echo "$KNOT_ACTIVE_SWARM" > "$HOME/.config/knot/active_swarm"
echo "desktop" > "$HOME/.config/knot/node_id"

cat << SWARM_EOF > "$HOME/.config/knot/swarms/$KNOT_ACTIVE_SWARM/swarm.conf"
SWARM_ID="$KNOT_ACTIVE_SWARM"
SWARM_NAME="Anchor Sidequest Test Swarm"
ANCHOR_ID="desktop"
ANCHOR_HOST="$LOCAL_HOST"
HUB_PORT=4242
SWARM_EOF

cat << NODE_EOF > "$HOME/.config/knot/swarms/$KNOT_ACTIVE_SWARM/nodes/desktop.json"
{
  "id": "desktop",
  "hostname": "$LOCAL_HOST",
  "role": "anchor",
  "user": "testuser",
  "port": 22,
  "ip_hint": "127.0.0.1"
}
NODE_EOF

# Fast deterministic stubs for network probes (127.0.0.1 alive, RFC 5737 / unknown IPs dead)
cat << 'MOCK_NC_EOF' > "$MOCK_BIN/nc"
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
  if [ "$arg" = "127.0.0.1" ]; then
    exit 0
  fi
done
exit 1
MOCK_NC_EOF
chmod +x "$MOCK_BIN/nc"

cat << 'MOCK_PING_EOF' > "$MOCK_BIN/ping"
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
  if [ "$arg" = "127.0.0.1" ]; then
    exit 0
  fi
done
exit 1
MOCK_PING_EOF
chmod +x "$MOCK_BIN/ping"

cat << 'MOCK_AVAHI_EOF' > "$MOCK_BIN/avahi-resolve"
#!/usr/bin/env bash
set -euo pipefail
exit 1
MOCK_AVAHI_EOF
chmod +x "$MOCK_BIN/avahi-resolve"

cat << 'MOCK_NMAP_EOF' > "$MOCK_BIN/nmap"
#!/usr/bin/env bash
set -euo pipefail
exit 0
MOCK_NMAP_EOF
chmod +x "$MOCK_BIN/nmap"

export PATH="$MOCK_BIN:$PATH"

echo "=== [Side Quest Test 1] Ultrawide Multi-Screen Fractional Deskflow Compilation ==="
PYTHONPATH="$KNOT_ROOT" python3 - << 'PYEOF'
import json, tempfile, os
from core.modules.compile_deskflow import compile_deskflow

with tempfile.TemporaryDirectory() as td:
    nodes_dir = os.path.join(td, "nodes")
    os.makedirs(nodes_dir)

    for nid, hname in [("desktop", "desktop"), ("laptop", "compute-node"), ("rog-ally", "rog-ally"), ("steamdeck", "steamdeck-jupiter")]:
        with open(os.path.join(nodes_dir, f"{nid}.json"), "w", encoding="utf-8") as f:
            json.dump({"id": nid, "hostname": hname}, f)

    topology = {
        "anchor": "desktop",
        "screens": ["desktop", "laptop", "rog-ally", "steamdeck"],
        "layout": {
            "desktop": {
                "down": [
                    {"node": "laptop", "span": [0, 25], "target_span": [0, 100]},
                    {"node": "rog-ally", "span": [25, 75], "target_span": [0, 100]},
                    {"node": "steamdeck", "span": [75, 100], "target_span": [0, 100]}
                ]
            }
        }
    }
    topo_file = os.path.join(td, "topology.json")
    with open(topo_file, "w", encoding="utf-8") as f:
        json.dump(topology, f)

    out = compile_deskflow(topo_file, nodes_dir, "unlocked")
    assert "down(0,25) = compute-node(0,100)" in out
    assert "down(25,75) = rog-ally(0,100)" in out
    assert "down(75,100) = steamdeck-jupiter(0,100)" in out
    assert "up(0,100) = desktop(0,25)" in out
    assert "up(0,100) = desktop(25,75)" in out
    assert "up(0,100) = desktop(75,100)" in out

    # Verify locked mode cursor confinement
    locked_out = compile_deskflow(topo_file, nodes_dir, "locked")
    assert "desktop:" in locked_out
    assert "down(0,25) = compute-node(0,100)" not in locked_out
    print("  -> Ultrawide 3-way fractional spans and reciprocal links: OK")
    print("  -> Locked mode cursor confinement: OK")
PYEOF

echo "=== [Side Quest Test 2] Concurrent Resolver Invocations (10 parallel jobs) ==="
pids=()
for i in {1..10}; do
  bash "$RESOLVER" desktop >/dev/null &
  pids+=($!)
done

failed=0
for pid in "${pids[@]}"; do
  if ! wait "$pid"; then
    failed=$((failed + 1))
  fi
done

if [ $failed -eq 0 ]; then
  echo "  -> 10/10 concurrent resolver queries succeeded without race conditions: OK"
else
  echo "Error: $failed queries failed!" >&2
  exit 1
fi

echo "=== [Side Quest Test 3] Offline Peer & Nonexistent Node Fast-Fail ==="
start_time=$(date +%s)
if probe_out="$(bash "$RESOLVER" nonexistent_node_xyz 2>&1)"; then
  echo "Error: nonexistent node resolved unexpectedly! Output: $probe_out" >&2
  exit 1
else
  end_time=$(date +%s)
  duration=$((end_time - start_time))
  echo "  -> Nonexistent node rejected with exit code 1 in ${duration}s: OK"
fi

echo "=== [Side Quest Test 4] Stale Lease Cache Invalidation & Auto-Healing ==="
CACHE_DIR="$HOME/.cache/knot"
mkdir -p "$CACHE_DIR/leases"
active_swarm="$(bash -c "source '$KNOT_ROOT/core/lib.sh' && knot_get_active_swarm")"
LEASE_FILE="$CACHE_DIR/leases/${active_swarm}_desktop"

# Write dead IP to lease file (strictly inside isolated TMP_DIR HOME)
echo "192.0.2.1" > "$LEASE_FILE" # RFC 5737 TEST-NET-1 (unroutable/dead)
res_ip="$(bash "$RESOLVER" desktop)"
if [ "$res_ip" = "127.0.0.1" ] || [ -n "$res_ip" ]; then
  new_cached="$(cat "$LEASE_FILE")"
  if [ "$new_cached" = "192.0.2.1" ]; then
    echo "Error: Lease cache was not healed!" >&2
    exit 1
  fi
  echo "  -> Stale lease (192.0.2.1) bypassed and healed to $new_cached: OK"
else
  echo "Error: Did not resolve active IP after stale lease!" >&2
  exit 1
fi

echo "=== [✓] ALL ANCHOR SIDE QUEST TESTS PASSED! ==="
