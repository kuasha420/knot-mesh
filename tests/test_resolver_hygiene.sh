#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Resolver Dynamic Priority, Lease Eviction, Concurrency & Doctor Exit Arithmetic Suite

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
RESOLVER="$KNOT_ROOT/core/resolver.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

export HOME="$TMP_DIR/home"
export KNOT_RUNTIME_DIR="$TMP_DIR/run"
MOCK_BIN="$TMP_DIR/bin"
mkdir -p "$HOME/.config/knot/swarms/testswarm/nodes" "$HOME/.cache/knot/leases" "$KNOT_RUNTIME_DIR" "$MOCK_BIN"

LOCAL_HOST="$(bash -c "source '$KNOT_ROOT/core/lib.sh' && knot_detect_hostname")"
echo "testswarm" > "$HOME/.config/knot/active_swarm"
cat << EOF > "$HOME/.config/knot/swarms/testswarm/nodes/desktop.json"
{
  "id": "desktop",
  "hostname": "$LOCAL_HOST",
  "user": "tester",
  "role": "anchor",
  "ip_hint": "127.0.0.1",
  "port": 22
}
EOF
cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/nodes/worker1.json"
{
  "id": "worker1",
  "hostname": "worker1-box",
  "user": "tester",
  "role": "strand",
  "ip_hint": "10.0.0.99",
  "port": 22
}
EOF

echo "=== [1/4] mDNS Priority Over Stale Lease & Cache Healing ==="
echo "10.0.0.50" > "$HOME/.cache/knot/leases/testswarm_worker1"
cat << 'EOF' > "$MOCK_BIN/avahi-resolve"
#!/usr/bin/env bash
[ "${2:-}" = "worker1-box.local" ] && { echo "worker1-box.local 10.0.0.77"; exit 0; }
exit 1
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/nc"
printf '#!/usr/bin/env bash\nexit 1\n' > "$MOCK_BIN/getent"
printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/nmap"
chmod +x "$MOCK_BIN"/*

res_ip="$(PATH="$MOCK_BIN:$PATH" "$RESOLVER" worker1 22 --swarm testswarm)"
[ "$res_ip" = "10.0.0.77" ]
[ "$(tr -d '[:space:]' < "$HOME/.cache/knot/leases/testswarm_worker1")" = "10.0.0.77" ]
echo "  -> mDNS priority & cache overwrite: OK"

echo "=== [2/4] Conflicting Reverse-DNS Lease Eviction & Fallback to ip_hint ==="
printf '#!/usr/bin/env bash\nexit 1\n' > "$MOCK_BIN/avahi-resolve"
cat << 'EOF' > "$MOCK_BIN/getent"
#!/usr/bin/env bash
[ "${1:-}" = "hosts" ] && [ "${2:-}" = "10.0.0.50" ] && { echo "10.0.0.50 otherbox.local"; exit 0; }
exit 1
EOF
chmod +x "$MOCK_BIN/avahi-resolve" "$MOCK_BIN/getent"

echo "10.0.0.50" > "$HOME/.cache/knot/leases/testswarm_worker1"
res_ip2="$(PATH="$MOCK_BIN:$PATH" "$RESOLVER" worker1 22 --swarm testswarm)"
[ "$res_ip2" = "10.0.0.99" ]
[ "$(tr -d '[:space:]' < "$HOME/.cache/knot/leases/testswarm_worker1")" = "10.0.0.99" ]
echo "  -> Conflict eviction & fallback to ip_hint: OK"

echo "=== [3/4] Concurrent Resolver Invocations (10 Parallel) & Nonexistent Fast-Fail ==="
printf '#!/usr/bin/env bash\nexit 1\n' > "$MOCK_BIN/getent"
cat << 'EOF' > "$MOCK_BIN/nc"
#!/usr/bin/env bash
for arg in "$@"; do [ "$arg" = "127.0.0.1" ] && exit 0; done
exit 1
EOF
cp "$MOCK_BIN/nc" "$MOCK_BIN/ping"
chmod +x "$MOCK_BIN/getent" "$MOCK_BIN/nc" "$MOCK_BIN/ping"

pids=()
for _ in {1..10}; do
  PATH="$MOCK_BIN:$PATH" "$RESOLVER" desktop 22 --swarm testswarm >/dev/null &
  pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid"; done

nf_rc=0; nf_out="$(PATH="$MOCK_BIN:$PATH" "$RESOLVER" nonexistent_node_xyz 22 --swarm testswarm 2>&1)" || nf_rc=$?
[ "$nf_rc" -ne 0 ] && [ -n "$nf_out" ]
echo "  -> 10/10 concurrent queries & nonexistent fast-fail: OK"

echo "=== [4/4] Doctor SSH Transport Exit 255 Arithmetic Capped to 1 Issue ==="
cat << 'EOF' > "$MOCK_BIN/ssh"
#!/usr/bin/env bash
echo "Host key verification failed." >&2
exit 255
EOF
chmod +x "$MOCK_BIN/ssh"

KNOT_NO_MAIN=1
source "$KNOT_ROOT/core/lib.sh"
source "$KNOT_ROOT/core/modules/doctor.sh"

doc_rc=0
doc_out="$(PATH="$MOCK_BIN:$PATH" doctor_diagnose "worker1" 2>&1)" || doc_rc=$?
[ "$doc_rc" -eq 1 ]
echo "$doc_out" | grep -q "Doctor detected 1 issue(s) across the mesh."
echo "  -> Doctor 255 transport cap: OK"
