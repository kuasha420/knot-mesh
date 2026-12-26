#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Wayland Virtual Monitor (VMON) & knot-stripd Mute-Aware Suite
# Hermetic: mocks systemctl, qdbus6, kdeconnect-cli, gdbus, sudo, ssh, getent, avahi-resolve.

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
export KNOT_ROOT

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

export HOME="$TMP_DIR/home"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_DATA_HOME="$HOME/.local/share"
export XDG_STATE_HOME="$HOME/.local/state"
export XDG_CACHE_HOME="$HOME/.cache"
export KNOT_RUNTIME_DIR="$TMP_DIR/run"
unset KNOT_NODE_ID KNOT_ACTIVE_SWARM KNOT_HUB_URL KNOT_RUN_ID

MOCK_BIN="$TMP_DIR/mock_bin"
mkdir -p "$HOME/.config/knot/swarms/testswarm/nodes" "$HOME/.config/Deskflow" \
         "$HOME/.local/state/knot" "$HOME/.local/share/krdpserver" \
         "$HOME/.cache/knot" "$KNOT_RUNTIME_DIR" "$MOCK_BIN"

cat << 'EOF' > "$MOCK_BIN/systemctl"
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
  case "$arg" in is-active|is-enabled) exit 1 ;; esac
done
exit 0
EOF

cat << 'EOF' > "$MOCK_BIN/qdbus6"
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "org.kde.kdeconnect" ] && [ "${2:-}" = "/modules/kdeconnect" ]; then
  [ "${3:-}" = "org.kde.kdeconnect.daemon.devices" ] && echo "mock-laptop-device-id"
  exit 0
fi
if [ "${1:-}" = "org.kde.kdeconnect" ] && [ "${2:-}" = "/modules/kdeconnect/devices/mock-laptop-device-id" ]; then
  case "${3:-}" in
    org.kde.kdeconnect.device.name) echo "laptop" ;;
    org.kde.kdeconnect.device.isPaired|org.kde.kdeconnect.device.isReachable) echo "true" ;;
  esac
  exit 0
fi
[ "${1:-}" = "org.kde.plasmashell" ] && echo "OK"
exit 0
EOF

printf '#!/usr/bin/env bash\nset -euo pipefail\n[ "${1:-}" = "--my-id" ] && echo "mock-anchor-id"\n' > "$MOCK_BIN/kdeconnect-cli"
printf '#!/usr/bin/env bash\nset -euo pipefail\necho "  interface org.freedesktop.portal.RemoteDesktop {"\n' > "$MOCK_BIN/gdbus"
for stub in sudo avahi-resolve getent socat; do printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 1\n' > "$MOCK_BIN/$stub"; done
printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MOCK_BIN/ssh"

if ! command -v kwriteconfig6 >/dev/null || ! command -v kreadconfig6 >/dev/null; then
  cat << 'EOF' > "$MOCK_BIN/kwriteconfig6"
#!/usr/bin/env bash
set -euo pipefail
file="" group="" key="" val=""
while [ $# -gt 0 ]; do
  case "$1" in --file) file="$2"; shift 2 ;; --group) group="$2"; shift 2 ;; --key) key="$2"; shift 2 ;; --type) shift 2 ;; *) val="$1"; shift ;; esac
done
python3 - "$XDG_CONFIG_HOME/$file" "$group" "$key" "$val" << 'PY'
import configparser, os, sys
p, g, k, v = sys.argv[1:5]
os.makedirs(os.path.dirname(p), exist_ok=True)
c = configparser.RawConfigParser(); c.optionxform = str
if os.path.isfile(p): c.read(p, encoding="utf-8")
if not c.has_section(g): c.add_section(g)
c.set(g, k, v)
with open(p, "w", encoding="utf-8") as f: c.write(f, space_around_delimiters=False)
PY
EOF
  cat << 'EOF' > "$MOCK_BIN/kreadconfig6"
#!/usr/bin/env bash
set -euo pipefail
file="" group="" key=""
while [ $# -gt 0 ]; do
  case "$1" in --file) file="$2"; shift 2 ;; --group) group="$2"; shift 2 ;; --key) key="$2"; shift 2 ;; *) shift ;; esac
done
python3 - "$XDG_CONFIG_HOME/$file" "$group" "$key" << 'PY'
import configparser, os, sys
p, g, k = sys.argv[1:4]
c = configparser.RawConfigParser(); c.optionxform = str
if os.path.isfile(p): c.read(p, encoding="utf-8")
if c.has_option(g, k): print(c.get(g, k))
PY
EOF
fi

chmod +x "$MOCK_BIN"/*
ln -sf "$MOCK_BIN/qdbus6" "$MOCK_BIN/qdbus"
export PATH="$MOCK_BIN:$KNOT_ROOT/bin:$PATH"

LOCAL_HOST="$(bash -c "source '$KNOT_ROOT/core/lib.sh' && knot_detect_hostname")"
echo "testswarm" > "$HOME/.local/state/knot/active_swarm"
echo "testswarm" > "$HOME/.config/knot/active_swarm"
echo "desktop" > "$HOME/.config/knot/node_id"
printf 'SWARM_ID="testswarm"\nANCHOR_ID="desktop"\nANCHOR_HOST="%s"\nHUB_PORT=4242\n' "$LOCAL_HOST" > "$HOME/.config/knot/swarms/testswarm/swarm.conf"
printf '{"id":"desktop","hostname":"%s","role":"anchor","user":"testuser","port":22,"ip_hint":"127.0.0.1"}\n' "$LOCAL_HOST" > "$HOME/.config/knot/swarms/testswarm/nodes/desktop.json"
printf '{"id":"laptop","hostname":"laptop","role":"strand","user":"testuser","port":22,"ip_hint":"192.0.2.11"}\n' > "$HOME/.config/knot/swarms/testswarm/nodes/laptop.json"
printf '{"anchor":"desktop","screens":["desktop","laptop"],"layout":{"desktop":{"left":{"node":"laptop","span":[0,100]}}}}\n' > "$HOME/.config/knot/swarms/testswarm/topology.json"

echo "=== [1/6] Firewall Verification & CLI Status Aliases ==="
fw_out="$(bash -c "source '$KNOT_ROOT/core/modules/firewall.sh' && firewall_verify_vmon" 2>&1)"
echo "$fw_out" | grep -q "Virtual Monitor"
v1_out="$("$KNOT_ROOT/bin/knot" kdeconnect vmon status 2>&1)"
echo "$v1_out" | grep -q "Host Engine (krdp / krdpserver) :"
v2_out="$("$KNOT_ROOT/bin/knot" display status 2>&1)"
echo "$v2_out" | grep -q "Host Engine (krdp / krdpserver) :"
v3_out="$("$KNOT_ROOT/bin/knot" display vmon status 2>&1)"
echo "$v3_out" | grep -q "Host Engine (krdp / krdpserver) :"
echo "  -> Firewall verify & vmon/display status aliases: OK"

echo "=== [2/6] DBus Device Resolution, Host TLS Certs & Client krdcrc Trust ==="
source "$KNOT_ROOT/core/lib.sh"
source "$KNOT_ROOT/core/modules/kdeconnect.sh"

[ "$(kdeconnect_resolve_device_id laptop)" = "mock-laptop-device-id" ]
kdeconnect_vmon_ensure_host_certs >/dev/null
test -f "$HOME/.local/share/krdpserver/krdp.crt" && test -f "$HOME/.local/share/krdpserver/krdp.key"

kdeconnect_vmon_seed_client_trust >/dev/null
if command -v kreadconfig6 >/dev/null; then
  [ "$(kreadconfig6 --file krdcrc --group General --key ShowPreferencesForNewConnections)" = "false" ]
fi
echo "  -> Device resolution, krdp TLS cert & krdcrc zero-prompt config: OK"

echo "=== [3/6] Plasma Panel Reconcile DBus Evaluation ==="
kdeconnect_vmon_reconcile_plasma_panel >/dev/null
echo "  -> Plasma panel reconciliation: OK"

echo "=== [4/6] knot display toggle-kvm State Transitions ==="
FLAG="$HOME/.local/state/knot/vmon_muted_deskflow_vmon-peer"
rm -f "$FLAG"
"$KNOT_ROOT/bin/knot" display toggle-kvm vmon-peer >/dev/null && test -f "$FLAG"
"$KNOT_ROOT/bin/knot" display toggle-kvm vmon-peer >/dev/null && test ! -f "$FLAG"
echo "  -> toggle-kvm MUTED <-> UNMUTED cycle: OK"

echo "=== [5/6] knot-stripd KnotEdgeController Mute-State Contract ==="
python3 - "$KNOT_ROOT" << 'PYEOF'
import ast, importlib.machinery, importlib.util, sys
knot_root = sys.argv[1]
sys.path.insert(0, knot_root)
stripd_path = f"{knot_root}/bin/knot-stripd"
try:
    from PyQt6.QtCore import QCoreApplication
    app = QCoreApplication([])
    loader = importlib.machinery.SourceFileLoader("knot_stripd", stripd_path)
    spec = importlib.util.spec_from_loader("knot_stripd", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    ctrl = mod.KnotEdgeController("laptop", "left", "#00f0ff", [0, 100], {"laptop"}, {"192.0.2.102"})
    ctrl.set_connected(True); ctrl.set_locked(False)
    assert not ctrl.muted
    ctrl.set_muted(True); assert ctrl.muted
    ctrl.set_muted(False); assert not ctrl.muted
except ImportError:
    tree = ast.parse(open(stripd_path, encoding="utf-8").read(), filename=stripd_path)
    cls = {n.name: n for n in ast.walk(tree) if isinstance(n, ast.ClassDef)}
    assert "set_muted" in {n.name for n in ast.walk(cls["KnotEdgeController"]) if isinstance(n, ast.FunctionDef)}
PYEOF
echo "  -> knot-stripd KnotEdgeController mute state: OK"

echo "=== [6/6] kdeconnect_vmon_is_active Guard & Reconciliation Bypass ==="
GUARD_FLAG="$HOME/.local/state/knot/vmon_muted_deskflow_testnode"
touch "$GUARD_FLAG"
kdeconnect_vmon_is_active
sync_out="$(kdeconnect_sync_mesh 2>&1)"
echo "$sync_out" | grep -q "Virtual Monitor stream is active; skipping forceOnNetworkChange"
rm -f "$GUARD_FLAG"
echo "  -> Active vmon stream bypass guard: OK"
