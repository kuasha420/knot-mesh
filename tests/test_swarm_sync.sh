#!/usr/bin/env bash
set -euo pipefail

# Knot Mesh - Swarm Sync Suite (Push/Pull Deletion Parity, Mirrors, Terminfo, Multi-Strand, Dev TLS, Fleet Bridge)
# Hermetic: mocks ssh, rsync, systemctl, avahi-resolve, getent, nmap, nc, ping.

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

export HOME="$TMP_DIR/home"
export KNOT_RUNTIME_DIR="$TMP_DIR/run"
export MOCK_REMOTE_HOME="$TMP_DIR/remote_home"
MOCK_BIN="$TMP_DIR/mock_bin"

mkdir -p "$HOME/.config/knot/swarms/testswarm/nodes" "$HOME/.local/state/knot" \
         "$KNOT_RUNTIME_DIR" "$MOCK_REMOTE_HOME" "$MOCK_BIN"

cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/swarm.conf"
SWARM_ID="testswarm"
SWARM_NAME="Test Swarm"
ANCHOR_ID="desktop"
ANCHOR_HOST="test-anchor"
EOF
cp "$HOME/.config/knot/swarms/testswarm/swarm.conf" "$HOME/.config/knot/swarms/testswarm.conf"
cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/topology.json"
{"anchor":"desktop","screens":["desktop","laptop"],"layout":{"desktop":{"left":{"node":"laptop","span":[0,100]}}}}
EOF
cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/nodes/desktop.json"
{"id":"desktop","hostname":"test-anchor","role":"anchor","port":42069,"user":"anchoruser"}
EOF
cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/nodes/laptop.json"
{"id":"laptop","hostname":"test-strand","role":"strand","port":22,"user":"stranduser"}
EOF
echo "testswarm" > "$HOME/.local/state/knot/active_swarm"

# Fast hermetic stubs (including getent to eliminate resolver DNS timeouts)
cat << 'EOF' > "$MOCK_BIN/ssh"
#!/usr/bin/env bash
set -euo pipefail
if [ "${MOCK_SSH_FAIL:-0}" -eq 1 ]; then exit 1; fi
target="" cmd=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o|-e|-p|-i) shift 2 ;;
    -*) shift ;;
    *) if [ -z "$target" ]; then target="$1"; shift; else cmd="$*"; break; fi ;;
  esac
done
if [ -n "${MOCK_SSH_TARGETS_LOG:-}" ] && [ -n "$target" ]; then echo "$target" >> "$MOCK_SSH_TARGETS_LOG"; fi
if [ -n "${MOCK_SSH_FAIL_HOST:-}" ] && [ "$target" = "$MOCK_SSH_FAIL_HOST" ]; then
  echo "ssh: connect to host $target: Connection refused" >&2; exit 255
fi
case "$cmd" in
  ""|"echo ok"|"echo ping") echo "ok"; exit 0 ;;
  'echo $HOME') echo "$MOCK_REMOTE_HOME"; exit 0 ;;
esac
if [[ "$cmd" =~ which\ knot|readlink\ -f ]]; then echo "$MOCK_REMOTE_HOME/.local/share/knot-mesh/bin/knot"; exit 0; fi
if [[ "$cmd" =~ command\ -v\ rsync ]]; then
  if [ "${MOCK_ENABLE_RSYNC:-0}" -eq 1 ]; then echo "/usr/bin/rsync"; exit 0; else exit 1; fi
fi
if [[ "$cmd" =~ knot.*sync ]]; then echo "[✓] Mock remote knot sync on $target"; exit 0; fi
if [[ "$cmd" =~ mirrorlist ]]; then mkdir -p "$MOCK_REMOTE_HOME/etc/pacman.d"; cat > "$MOCK_REMOTE_HOME/etc/pacman.d/mirrorlist"; exit 0; fi
if [[ "$cmd" =~ infocmp ]]; then exit 1; fi
if [[ "$cmd" =~ tic ]]; then mkdir -p "$MOCK_REMOTE_HOME/.terminfo"; exit 0; fi
export HOME="$MOCK_REMOTE_HOME"
cd "$MOCK_REMOTE_HOME"
exec bash -c "$cmd"
EOF

cat << 'EOF' > "$MOCK_BIN/rsync"
#!/usr/bin/env bash
set -euo pipefail
[ -n "${RSYNC_LOG:-}" ] && echo "$*" >> "$RSYNC_LOG"
[ -x /usr/bin/rsync ] && exec /usr/bin/rsync "$@"
EOF

for stub in systemctl nmap nc socat deskflow-core; do printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MOCK_BIN/$stub"; done
cat << 'EOF' > "$MOCK_BIN/kdeconnect-cli"
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  --my-id) echo "mock-kde-id-001" ;;
  *) exit 0 ;;
esac
EOF
for stub in avahi-resolve getent sudo; do printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 1\n' > "$MOCK_BIN/$stub"; done
printf '#!/usr/bin/env bash\nset -euo pipefail\necho "64 bytes from 127.0.0.1: icmp_seq=1 ttl=64 time=0.200 ms"\n' > "$MOCK_BIN/ping"
chmod +x "$MOCK_BIN"/*
export PATH="$MOCK_BIN:$PATH"

source "$KNOT_ROOT/core/lib.sh"
source "$KNOT_ROOT/core/modules/swarm_sync.sh"
deskflow_configure() { return 0; }
kdeconnect_sync_mesh() { return 0; }
ssh_sync_authorized_keys() { return 0; }
ssh_sync_client_config() { return 0; }

SWARM_ARGS=("testswarm" "$HOME/.config/knot/swarms/testswarm/nodes" "$HOME/.config/knot/swarms/testswarm/topology.json" "$HOME/.config/knot/swarms/testswarm/swarm.conf")

echo "=== [1/6] Push Deletion Parity: Rsync (--delete) & Streaming Tar Fallback ==="
REMOTE_SWARM="$MOCK_REMOTE_HOME/.config/knot/swarms/testswarm"
mkdir -p "$REMOTE_SWARM/nodes"

# Transport A: Rsync --delete
echo '{"id":"stale_a","role":"strand"}' > "$REMOTE_SWARM/nodes/stale_a.json"
export MOCK_ENABLE_RSYNC=1 RSYNC_LOG="$TMP_DIR/rsync.log"
swarm_sync_anchor_push "laptop" "${SWARM_ARGS[@]}" >/dev/null
grep -q -- "--delete" "$RSYNC_LOG"
[ ! -f "$REMOTE_SWARM/nodes/stale_a.json" ] && [ -f "$REMOTE_SWARM/nodes/desktop.json" ] && [ -f "$REMOTE_SWARM/topology.json" ]

# Transport B: Streaming tar fallback
echo '{"id":"stale_b","role":"strand"}' > "$REMOTE_SWARM/nodes/stale_b.json"
export MOCK_ENABLE_RSYNC=0
swarm_sync_anchor_push "laptop" "${SWARM_ARGS[@]}" >/dev/null
[ ! -f "$REMOTE_SWARM/nodes/stale_b.json" ] && [ -f "$REMOTE_SWARM/nodes/laptop.json" ]
echo "  -> Rsync & tar push deletion parity: OK"

echo "=== [2/6] Pull Deletion Parity: Strand SSH Tar & Offline Local Cache Fallback ==="
export HOME="$TMP_DIR/strand_home" MOCK_REMOTE_HOME="$TMP_DIR/home"
STRAND_SWARM="$HOME/.config/knot/swarms/testswarm"
mkdir -p "$HOME/.local/state/knot" "$STRAND_SWARM/nodes"
echo "testswarm" > "$HOME/.local/state/knot/active_swarm"

# Transport C: SSH tar pull with deletion parity
echo '{"id":"stale_c","role":"strand"}' > "$STRAND_SWARM/nodes/stale_c.json"
MOCK_SSH_FAIL=0 swarm_sync_strand_pull >/dev/null
[ ! -f "$STRAND_SWARM/nodes/stale_c.json" ] && [ -f "$STRAND_SWARM/nodes/desktop.json" ]

# Offline SSH fallback: uses existing local swarm profile cleanly without failing
offline_out="$(MOCK_SSH_FAIL=1 swarm_sync_strand_pull 2>&1)"
echo "$offline_out" | grep -q "utilizing existing local swarm profile"
[ -f "$STRAND_SWARM/nodes/desktop.json" ]
status_out="$("$KNOT_ROOT/bin/knot" status 2>&1)"
! echo "$status_out" | grep -q "stale_c"

# Offline SSH with no cached local profile fails cleanly with non-zero exit
rm -f "$STRAND_SWARM/topology.json"
nolocal_rc=0
nolocal_out="$(MOCK_SSH_FAIL=1 swarm_sync_strand_pull 2>&1)" || nolocal_rc=$?
[ "$nolocal_rc" -ne 0 ] && [ -n "$nolocal_out" ]
echo "  -> SSH tar pull deletion parity & offline local cache fallback: OK"

echo "=== [3/6] Mirrors, Terminfo & Compact JSON Manifest Discovery ==="
export HOME="$TMP_DIR/home" MOCK_REMOTE_HOME="$TMP_DIR/remote_home"
echo "Server = https://mirror.rackspace.com/archlinux/\$repo/os/\$arch" > "$TMP_DIR/mirrorlist"
export KNOT_PACMAN_MIRRORLIST="$TMP_DIR/mirrorlist"
echo '{"version":1,"id":"compact-strand","hostname":"compact-host","role":"strand","port":2222,"user":"c"}' > "$HOME/.config/knot/swarms/testswarm/nodes/compact-strand.json"

mirrors_out="$(swarm_sync_mirrors --all 2>&1)"
echo "$mirrors_out" | grep -q "Strand 'compact-strand'"
grep -q "rackspace" "$MOCK_REMOTE_HOME/etc/pacman.d/mirrorlist"
miss_m_rc=0; miss_m_out="$(KNOT_PACMAN_MIRRORLIST="$TMP_DIR/missing" swarm_sync_mirrors "laptop" 2>&1)" || miss_m_rc=$?
[ "$miss_m_rc" -ne 0 ] && [ -n "$miss_m_out" ]

terminfo_out="$(swarm_sync_terminfo --all 2>&1)"
echo "$terminfo_out" | grep -q "Strand 'compact-strand'"
[ -d "$MOCK_REMOTE_HOME/.terminfo" ]
rm -f "$HOME/.config/knot/swarms/testswarm/nodes/compact-strand.json"
echo "  -> Mirrors, terminfo & compact manifest discovery: OK"

echo "=== [4/6] Multi-Strand knot sync --all Iteration & Partial Failure Resilience ==="
export KNOT_NODE_ID="desktop" MOCK_SSH_FAIL=0 MOCK_ENABLE_RSYNC=0
for s in strand-a strand-b strand-c; do
  printf '{"id":"%s","hostname":"%s-host","role":"strand","port":22,"user":"stranduser"}\n' "$s" "$s" > "$HOME/.config/knot/swarms/testswarm/nodes/${s}.json"
done

export MOCK_SSH_TARGETS_LOG="$TMP_DIR/targets_all.log"
"$KNOT_ROOT/bin/knot" sync --all --force-prod >/dev/null
for s in laptop strand-a strand-b strand-c; do grep -qxF "$s" "$MOCK_SSH_TARGETS_LOG"; done

export MOCK_SSH_TARGETS_LOG="$TMP_DIR/targets_partial.log" MOCK_SSH_FAIL_HOST="strand-b"
p_rc=0; p_out="$("$KNOT_ROOT/bin/knot" sync --all --force-prod 2>&1)" || p_rc=$?
unset MOCK_SSH_FAIL_HOST MOCK_SSH_TARGETS_LOG
[ "$p_rc" -ne 0 ] && [ -n "$p_out" ]
for s in laptop strand-a strand-b strand-c; do grep -qxF "$s" "$TMP_DIR/targets_partial.log"; done
rm -f "$HOME/.config/knot/swarms/testswarm/nodes"/strand-{a,b,c}.json
echo "  -> Multi-strand --all iteration & partial failure exit code: OK"

echo "=== [5/6] Dev-Strand Safe TLS Cert-Drift Repair (Worktree Untouched) ==="
export MOCK_REMOTE_HOME="$TMP_DIR/dev_remote"
DEV_WT="$MOCK_REMOTE_HOME/Dev/knot-mesh"
mkdir -p "$HOME/.config/Deskflow/tls" "$MOCK_REMOTE_HOME/.config/knot" "$MOCK_REMOTE_HOME/.config/Deskflow/tls" "$DEV_WT/.git"
echo "dev" > "$MOCK_REMOTE_HOME/.config/knot/install_type"
echo "dirty edit" > "$DEV_WT/dirty.txt"

AUTH_PEM="$TMP_DIR/auth.pem" DRIFT_PEM="$TMP_DIR/drift.pem"
openssl req -x509 -nodes -days 30 -subj "/CN=Deskflow-Anchor" -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -keyout "$AUTH_PEM" -out "$AUTH_PEM" 2>"$TMP_DIR/ssl1.log"
openssl req -x509 -nodes -days 30 -subj "/CN=Deskflow-Drift" -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -keyout "$DRIFT_PEM" -out "$DRIFT_PEM" 2>"$TMP_DIR/ssl2.log"
cp "$AUTH_PEM" "$HOME/.config/Deskflow/tls/deskflow.pem" && chmod 600 "$HOME/.config/Deskflow/tls/deskflow.pem"
cp "$DRIFT_PEM" "$MOCK_REMOTE_HOME/.config/Deskflow/tls/deskflow.pem" && chmod 644 "$MOCK_REMOTE_HOME/.config/Deskflow/tls/deskflow.pem"
AUTH_FP="$(deskflow_cert_sha256 "$AUTH_PEM")"
DRIFT_FP="$(deskflow_cert_sha256 "$DRIFT_PEM")"

dev_out="$(swarm_sync_anchor_push "dev-laptop" "${SWARM_ARGS[@]}" 0 0 2>&1)"
echo "$dev_out" | grep -q "protect dev worktree"
[ "$(cat "$DEV_WT/dirty.txt")" = "dirty edit" ]
[ ! -d "$MOCK_REMOTE_HOME/.config/knot/swarms/testswarm/nodes" ]
[ "$(deskflow_cert_sha256 "$MOCK_REMOTE_HOME/.config/Deskflow/tls/deskflow.pem")" = "$AUTH_FP" ]
[ "$(stat -c '%a' "$MOCK_REMOTE_HOME/.config/Deskflow/tls/deskflow.pem")" = "600" ]
[ "$(cat "$MOCK_REMOTE_HOME/.config/Deskflow/tls/trusted-servers")" = "v2:sha256:${AUTH_FP}" ]
BAK_COUNT="$(ls -1 "$MOCK_REMOTE_HOME/.local/state/knot/deskflow.pem.drifted-"*.bak | wc -l)"
[ "$BAK_COUNT" -eq 1 ]
[ "$(deskflow_cert_sha256 "$MOCK_REMOTE_HOME/.local/state/knot/deskflow.pem.drifted-"*.bak)" = "$DRIFT_FP" ]

# Idempotent second run creates no extra backup
swarm_sync_anchor_push "dev-laptop" "${SWARM_ARGS[@]}" 0 0 >/dev/null
[ "$(ls -1 "$MOCK_REMOTE_HOME/.local/state/knot/deskflow.pem.drifted-"*.bak | wc -l)" -eq 1 ]
echo "  -> Dev-strand TLS repair & worktree protection: OK"

echo "=== [6/6] Agyis Fleet Manifest Bridge (swarm_sync_export_agyis_fleet & knot sync --fleet) ==="
export HOME="$TMP_DIR/home"
export KNOT_NODE_ID="desktop"
FLEET_PATH="$HOME/.config/agyis/fleet.json"
rm -rf "$HOME/.config/agyis"

# 6a. --if-exists skips creation when fleet.json does not exist
swarm_sync_export_agyis_fleet --if-exists
[ ! -e "$FLEET_PATH" ]

# 6b. Add a handheld node manifest and export via CLI 'knot sync --fleet'
cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/nodes/steamdeck.json"
{"id":"steamdeck","hostname":"steamdeck-handheld","role":"strand","arch":"x86_64","port":22,"user":"deck"}
EOF
"$KNOT_ROOT/bin/knot" sync --fleet >/dev/null
[ -f "$FLEET_PATH" ]
[ "$(stat -c '%a' "$FLEET_PATH")" = "600" ]

python3 - "$FLEET_PATH" << 'PYEOF'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert data["schema_version"] == 1
assert data["anchor"] == "desktop"
assert data["virtual_targets"] == []
by_alias = {n["alias"]: n for n in data["nodes"]}
assert set(by_alias) == {"desktop", "laptop", "steamdeck"}
assert by_alias["desktop"]["role"] == "anchor" and by_alias["desktop"]["is_local"] is True
assert by_alias["laptop"]["role"] == "worker" and by_alias["laptop"]["is_local"] is False
assert by_alias["steamdeck"]["role"] == "handheld" and "x86_64" in by_alias["steamdeck"]["hardware_tags"]
PYEOF

# 6c. Non-destructive merge preserves virtual_targets, custom hardware_tags, repo_roots & enabled=false
python3 - "$FLEET_PATH" << 'PYEOF'
import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["virtual_targets"] = [
    {"alias": "colab-h100", "kind": "colab", "accelerator": "H100"},
    {"alias": "cloudrun-prod", "kind": "gcp", "region": "us-central1"},
]
for n in data["nodes"]:
    if n["alias"] == "laptop":
        n["hardware_tags"] = ["amd-ryzen", "rx-6600", "battery"]
        n["repo_roots"] = ["~/Dev/knot-mesh", "~/Dev/agyis-harness"]
        n["enabled"] = False
with open(p, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
PYEOF

"$KNOT_ROOT/bin/knot" fleet-sync >/dev/null
[ "$(stat -c '%a' "$FLEET_PATH")" = "600" ]
python3 - "$FLEET_PATH" << 'PYEOF'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
assert len(data["virtual_targets"]) == 2
assert [v["alias"] for v in data["virtual_targets"]] == ["colab-h100", "cloudrun-prod"]
by_alias = {n["alias"]: n for n in data["nodes"]}
assert by_alias["laptop"]["hardware_tags"] == ["amd-ryzen", "rx-6600", "battery"]
assert by_alias["laptop"]["repo_roots"] == ["~/Dev/knot-mesh", "~/Dev/agyis-harness"]
assert by_alias["laptop"]["enabled"] is False
PYEOF

# 6d. --rename migrates preserved node metadata & ssh_host; --prune removes offboarded node
mv "$HOME/.config/knot/swarms/testswarm/nodes/laptop.json" "$HOME/.config/knot/swarms/testswarm/nodes/laptop-v2.json"
sed -i 's/"id":"laptop"/"id":"laptop-v2"/' "$HOME/.config/knot/swarms/testswarm/nodes/laptop-v2.json"
swarm_sync_export_agyis_fleet --if-exists --rename laptop laptop-v2 >/dev/null
python3 - "$FLEET_PATH" << 'PYEOF'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
by_alias = {n["alias"]: n for n in data["nodes"]}
assert "laptop" not in by_alias and "laptop-v2" in by_alias
assert by_alias["laptop-v2"]["ssh_host"] == "laptop-v2"
assert by_alias["laptop-v2"]["hardware_tags"] == ["amd-ryzen", "rx-6600", "battery"]
assert by_alias["laptop-v2"]["repo_roots"] == ["~/Dev/knot-mesh", "~/Dev/agyis-harness"]
assert by_alias["laptop-v2"]["enabled"] is False
assert len(data["virtual_targets"]) == 2
PYEOF

rm -f "$HOME/.config/knot/swarms/testswarm/nodes/laptop-v2.json"
swarm_sync_export_agyis_fleet --if-exists --prune laptop-v2 >/dev/null
[ "$(stat -c '%a' "$FLEET_PATH")" = "600" ]
python3 - "$FLEET_PATH" << 'PYEOF'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
by_alias = {n["alias"]: n for n in data["nodes"]}
assert set(by_alias) == {"desktop", "steamdeck"}
assert len(data["virtual_targets"]) == 2
PYEOF

# 6e. List-typed & dict-typed capabilities, empty-list backfill, and non-destructive preservation
cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/nodes/steamdeck.json"
{"id":"steamdeck","hostname":"deck-node","role":"strand","capabilities":["strand","psl-0000","steamdeck","gpu","battery","handheld"],"port":22,"user":"deck"}
EOF
cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/nodes/compute-list.json"
{"id":"compute-list","hostname":"wk-list","role":"strand","capabilities":["strand","gpu","cuda","cpu_16c","ram_64g"],"port":22,"user":"wk"}
EOF
cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/nodes/compute-dict.json"
{"id":"compute-dict","hostname":"wk-dict","role":"strand","capabilities":{"gpu":true,"cuda":false,"rocm":true,"battery":true,"vulkan":true},"port":22,"user":"wk"}
EOF

# Force empty hardware_tags on steamdeck to verify empty-list backfill; keep custom tags on compute-dict
python3 - "$FLEET_PATH" << 'PYEOF'
import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
for n in data["nodes"]:
    if n["alias"] == "steamdeck":
        n["hardware_tags"] = []
        n["role"] = "worker"
data["nodes"].append({
    "alias": "compute-dict",
    "ssh_host": "compute-dict",
    "role": "compute",
    "hardware_tags": ["custom-card", "manual-tag"],
    "repo_roots": [],
    "enabled": True,
    "is_local": False,
})
with open(p, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
PYEOF

swarm_sync_export_agyis_fleet >/dev/null
python3 - "$FLEET_PATH" << 'PYEOF'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
by_alias = {n["alias"]: n for n in data["nodes"]}
assert by_alias["steamdeck"]["hardware_tags"] == ["gpu", "battery", "handheld"]
assert by_alias["compute-list"]["role"] == "compute"
assert by_alias["compute-list"]["hardware_tags"] == ["gpu", "cuda", "cpu_16c", "ram_64g"]
assert by_alias["compute-dict"]["role"] == "compute"
assert by_alias["compute-dict"]["hardware_tags"] == ["custom-card", "manual-tag"]
PYEOF

# Now reset compute-dict hardware_tags to [] and confirm dict-typed backfill (excludes falsy cuda)
python3 - "$FLEET_PATH" << 'PYEOF'
import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
for n in data["nodes"]:
    if n["alias"] == "compute-dict":
        n["hardware_tags"] = []
with open(p, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
PYEOF
swarm_sync_export_agyis_fleet >/dev/null
python3 - "$FLEET_PATH" << 'PYEOF'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
by_alias = {n["alias"]: n for n in data["nodes"]}
assert by_alias["compute-dict"]["hardware_tags"] == ["gpu", "rocm", "battery", "vulkan"]
PYEOF

# Also verify fresh export infers handheld role from capabilities when hostname has no handheld keyword
cat << 'EOF' > "$HOME/.config/knot/swarms/testswarm/nodes/pocket.json"
{"id":"pocket","hostname":"generic-node","role":"strand","capabilities":["strand","gpu","handheld"],"port":22,"user":"p"}
EOF
rm -f "$FLEET_PATH"
swarm_sync_export_agyis_fleet >/dev/null
python3 - "$FLEET_PATH" << 'PYEOF'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
by_alias = {n["alias"]: n for n in data["nodes"]}
assert by_alias["pocket"]["role"] == "handheld"
assert by_alias["pocket"]["hardware_tags"] == ["gpu", "handheld"]
PYEOF
rm -f "$HOME/.config/knot/swarms/testswarm/nodes/compute-list.json" \
      "$HOME/.config/knot/swarms/testswarm/nodes/compute-dict.json" \
      "$HOME/.config/knot/swarms/testswarm/nodes/pocket.json"

# 6f. Combined 'knot sync --all --dev --fleet' executes BOTH dev sync AND fleet export
rm -rf "$HOME/.config/agyis"
mkdir -p "$HOME/.gemini/config" "$HOME/.gemini/antigravity-cli"
echo '{"userSettings":{"useAiCredits":true,"useG1Credits":true,"themeMode":"THEME_MODE_LIGHT"}}' > "$HOME/.gemini/config/config.json"
echo '{"useAiCredits":true,"theme":"light"}' > "$HOME/.gemini/antigravity-cli/settings.json"
echo "dev" > "$HOME/.config/knot/install_type"
export MOCK_SSH_TARGETS_LOG="$TMP_DIR/targets_dev_fleet.log"
: > "$MOCK_SSH_TARGETS_LOG"
export MOCK_REMOTE_HOME="$TMP_DIR/dev_fleet_remote"
mkdir -p "$MOCK_REMOTE_HOME/Dev/knot-mesh/.git" "$MOCK_REMOTE_HOME/.config/knot"
echo "dev" > "$MOCK_REMOTE_HOME/.config/knot/install_type"
"$KNOT_ROOT/bin/knot" sync --all --dev --fleet >/dev/null
grep -qxF "steamdeck" "$MOCK_SSH_TARGETS_LOG"
[ -f "$FLEET_PATH" ]
# Verify Antigravity settings files were NOT mutated by swarm_sync_dev_heal_local
python3 - "$HOME/.gemini/config/config.json" "$HOME/.gemini/antigravity-cli/settings.json" << 'PYEOF'
import json, sys
c1 = json.load(open(sys.argv[1], encoding="utf-8"))
c2 = json.load(open(sys.argv[2], encoding="utf-8"))
assert c1["userSettings"]["useAiCredits"] is True
assert c1["userSettings"]["useG1Credits"] is True
assert c1["userSettings"]["themeMode"] == "THEME_MODE_LIGHT"
assert c2["useAiCredits"] is True
assert c2["theme"] == "light"
PYEOF
unset MOCK_SSH_TARGETS_LOG

# 6g. Strand 'knot sync --dev' calls swarm_sync_export_agyis_fleet only once (no duplicate export)
export HOME="$TMP_DIR/strand_home"
export KNOT_NODE_ID="laptop"
mkdir -p "$HOME/.config/knot" "$HOME/.local/state/knot" "$HOME/.config/knot/swarms/testswarm/nodes"
echo "dev" > "$HOME/.config/knot/install_type"
FLEET_CALL_COUNT=0
swarm_sync_strand_pull() { swarm_sync_export_agyis_fleet --if-exists; }
swarm_sync_export_agyis_fleet() { FLEET_CALL_COUNT=$((FLEET_CALL_COUNT + 1)); }
swarm_sync_dev "" 0 >/dev/null
[ "$FLEET_CALL_COUNT" -eq 1 ]
echo "  -> Agyis fleet.json bridge (--if-exists, 0600, merge, --rename, --prune, caps, --dev --fleet, dedup): OK"
