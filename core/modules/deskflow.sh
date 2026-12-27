#!/usr/bin/env bash
set -euo pipefail

# Knot Deskflow (KVM) Layout & Dynamic Client Service Module

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.." && pwd)"
source "$KNOT_ROOT/core/lib.sh"
source "$KNOT_ROOT/core/modules/autounlock.sh"

deskflow_compile_server_config() {
  local mode="${1:-unlocked}"
  local home
  home="$(knot_detect_user_home)"
  local cfg_dir="$home/.config/Deskflow"
  mkdir -p "$cfg_dir"

  local active_swarm
  active_swarm="$(knot_get_active_swarm)"

  local topo_file=""
  if [ -r "$home/.config/knot/swarms/${active_swarm}/topology.json" ]; then
    topo_file="$home/.config/knot/swarms/${active_swarm}/topology.json"
  elif [ -r "/etc/knot/swarms.d/${active_swarm}/topology.json" ]; then
    topo_file="/etc/knot/swarms.d/${active_swarm}/topology.json"
  elif [ -r "$KNOT_ROOT/templates/topology.example.json" ]; then
    topo_file="$KNOT_ROOT/templates/topology.example.json"
  elif [ -r "$KNOT_ROOT/registry/topology.json" ]; then
    topo_file="$KNOT_ROOT/registry/topology.json"
  fi

  local nodes_dir=""
  if [ -d "$home/.config/knot/swarms/${active_swarm}/nodes" ]; then
    nodes_dir="$home/.config/knot/swarms/${active_swarm}/nodes"
  elif [ -d "/etc/knot/swarms.d/${active_swarm}/nodes" ]; then
    nodes_dir="/etc/knot/swarms.d/${active_swarm}/nodes"
  elif [ -d "$KNOT_ROOT/templates/nodes" ]; then
    nodes_dir="$KNOT_ROOT/templates/nodes"
  fi

  local mute_args=()
  for mf in "/run/knot/vmon_muted_deskflow_"* "$home/.local/state/knot/vmon_muted_deskflow_"*; do
    [ -e "$mf" ] || continue
    local m_node
    m_node="$(basename "$mf" | sed 's/^vmon_muted_deskflow_//')"
    if [ -n "$m_node" ]; then
      mute_args+=(--mute-node "$m_node")
    fi
  done
  if [ -n "${2:-}" ]; then
    mute_args+=(--mute-node "$2")
  fi

  if [ -n "$topo_file" ] && [ -n "$nodes_dir" ] && { [ -x "$KNOT_ROOT/core/modules/compile_deskflow.py" ] || [ -r "$KNOT_ROOT/core/modules/compile_deskflow.py" ]; }; then
    python3 "$KNOT_ROOT/core/modules/compile_deskflow.py" \
      --topology "$topo_file" \
      --nodes-dir "$nodes_dir" \
      --mode "$mode" \
      "${mute_args[@]}" \
      --output "$cfg_dir/deskflow-server.conf" \
      --deskflow-conf "$cfg_dir/Deskflow.conf"
    return 0
  fi

  knot_log_err "Could not find topology.json or nodes directory to compile Deskflow layout"
  return 1
}

deskflow_mute_node() {
  local node_id="${1:-}"
  [ -z "$node_id" ] && return 0
  local home
  home="$(knot_detect_user_home)"
  mkdir -p "$home/.local/state/knot"
  touch "$home/.local/state/knot/vmon_muted_deskflow_${node_id}"
  if [ -w /run/knot ]; then
    touch "/run/knot/vmon_muted_deskflow_${node_id}"
  elif [ ! -d /run/knot ]; then
    local mk_rc=0
    mkdir -p /run/knot 2>&1 || mk_rc=$?
    if [ $mk_rc -eq 0 ] && [ -w /run/knot ]; then
      touch "/run/knot/vmon_muted_deskflow_${node_id}"
    fi
  fi
  deskflow_compile_server_config "$(deskflow_get_lock)"
  if command -v systemctl >/dev/null; then
    if systemctl --user is-active --quiet knot-deskflow.service; then
      systemctl --user restart knot-deskflow
    fi
  fi
  return 0
}

deskflow_unmute_node() {
  local node_id="${1:-}"
  [ -z "$node_id" ] && return 0
  local home
  home="$(knot_detect_user_home)"
  rm -f "/run/knot/vmon_muted_deskflow_${node_id}" "$home/.local/state/knot/vmon_muted_deskflow_${node_id}"
  deskflow_compile_server_config "$(deskflow_get_lock)"
  if command -v systemctl >/dev/null; then
    if systemctl --user is-active --quiet knot-deskflow.service; then
      systemctl --user restart knot-deskflow
    fi
  fi
  return 0
}

deskflow_toggle_mute_node() {
  local node_id="${1:-}"
  if [ -z "$node_id" ]; then
    knot_log_err "Usage: knot display toggle-kvm <node_id>"
    return 1
  fi
  local home
  home="$(knot_detect_user_home)"
  if [ -f "/run/knot/vmon_muted_deskflow_${node_id}" ] || [ -f "$home/.local/state/knot/vmon_muted_deskflow_${node_id}" ]; then
    deskflow_unmute_node "$node_id"
    knot_log_ok "Deskflow KVM crossover to '$node_id' UNMUTED (cursor can now cross into strand local session)"
  else
    deskflow_mute_node "$node_id"
    knot_log_ok "Deskflow KVM crossover to '$node_id' MUTED (cursor handled natively by KWin virtual display)"
  fi
  return 0
}

deskflow_write_server_conf() {
  local mode="${1:-$(deskflow_get_lock)}"
  deskflow_compile_server_config "$mode"
  return 0
}

deskflow_write_client_conf() {
  local home
  home="$(knot_detect_user_home)"
  local cfg_dir="$home/.config/Deskflow"
  mkdir -p "$cfg_dir"

  local active_swarm
  active_swarm="$(knot_get_active_swarm)"
  local my_host
  my_host="$(knot_detect_hostname)"

  local anchor_target="desktop"
  local anchor_host="desktop.local"
  local swarm_cfg=""
  if [ -r "/etc/knot/swarms.d/${active_swarm}.conf" ]; then
    swarm_cfg="/etc/knot/swarms.d/${active_swarm}.conf"
  elif [ -r "$home/.config/knot/swarms/${active_swarm}.conf" ]; then
    swarm_cfg="$home/.config/knot/swarms/${active_swarm}.conf"
  elif [ -r "$home/.config/knot/swarms/${active_swarm}/swarm.conf" ]; then
    swarm_cfg="$home/.config/knot/swarms/${active_swarm}/swarm.conf"
  fi

  if [ -n "$swarm_cfg" ] && [ -r "$swarm_cfg" ]; then
    local a_id_cfg a_host_cfg
    a_id_cfg="$(awk -F= '/^ANCHOR_ID=/ {print $2}' "$swarm_cfg" | tr -d '"'\'' ')"
    a_host_cfg="$(awk -F= '/^ANCHOR_HOST=/ {print $2}' "$swarm_cfg" | tr -d '"'\'' ')"
    [ -n "$a_id_cfg" ] && anchor_target="$a_id_cfg"
    [ -n "$a_host_cfg" ] && anchor_host="$a_host_cfg"
  fi

  local resolved_ip=""
  local knot_cli=""
  if command -v knot >/dev/null; then
    knot_cli="$(command -v knot)"
  elif [ -x "$home/.local/bin/knot" ]; then
    knot_cli="$home/.local/bin/knot"
  fi

  if [ -n "$knot_cli" ]; then
    local r_cand=""
    if r_cand="$("$knot_cli" resolve "$anchor_target" 24800 2>&1)"; then
      resolved_ip="$r_cand"
    elif [ "$anchor_host" != "$anchor_target" ]; then
      if r_cand="$("$knot_cli" resolve "$anchor_host" 24800 2>&1)"; then
        resolved_ip="$r_cand"
      fi
    fi
  fi

  if [ -z "$resolved_ip" ] && [ -n "$anchor_host" ]; then
    resolved_ip="$anchor_host"
  fi

  local client_name="$my_host"
  local nodes_dir=""
  if [ -d "$home/.config/knot/swarms/${active_swarm}/nodes" ]; then
    nodes_dir="$home/.config/knot/swarms/${active_swarm}/nodes"
  elif [ -d "/etc/knot/swarms.d/${active_swarm}/nodes" ]; then
    nodes_dir="/etc/knot/swarms.d/${active_swarm}/nodes"
  fi

  if [ -n "$nodes_dir" ]; then
    for mf in "$nodes_dir/"*.json; do
      [ -r "$mf" ] || continue
      local m_host m_id m_user
      m_host="$(awk -F'"' '/"hostname":/ {print $4}' "$mf")"
      m_id="$(awk -F'"' '/"id":/ {print $4}' "$mf")"
      m_user="$(awk -F'"' '/"user":/ {print $4}' "$mf")"
      if [ "$m_host" = "$my_host" ] || [ "$m_id" = "$my_host" ]; then
        client_name="${m_host:-$my_host}"
        break
      fi
      if [ "$m_user" = "${USER:-}" ] && [ "$m_id" != "$anchor_target" ]; then
        client_name="${m_host:-$m_id}"
      fi
    done
  fi

  cat << CONF_EOF > "$cfg_dir/Deskflow.conf"
[core]
computerName=${client_name:-localhost}

[client]
remoteHost=${resolved_ip:-$anchor_host}
CONF_EOF

  return 0
}

deskflow_sync_display_layout() {
  local home
  home="$(knot_detect_user_home)"
  local active_swarm
  active_swarm="$(knot_get_active_swarm)"
  local my_host
  my_host="$(knot_detect_hostname)"
  local anchor_manifest="$home/.config/knot/swarms/${active_swarm}/nodes/${my_host}.json"

  if [ -f "$anchor_manifest" ] && command -v kscreen-doctor >/dev/null; then
    local display_sh="$KNOT_ROOT/core/installer/display.sh"
    if [ -x "$display_sh" ]; then
      local fresh_display
      if fresh_display="$("$display_sh" --json 2>&1)"; then
        if [ -n "$fresh_display" ]; then
          python3 -c '
import json, sys
m_path = sys.argv[1]
try:
    fresh = json.loads(sys.argv[2])
    with open(m_path, "r") as f:
        data = json.load(f)
    if data.get("display") != fresh:
        data["display"] = fresh
        with open(m_path, "w") as f:
            json.dump(data, f, indent=2)
except Exception as e:
    sys.stderr.write(f"Notice: manifest display sync skipped: {e}\n")
' "$anchor_manifest" "$fresh_display"
        fi
      fi
    fi
  fi
  deskflow_compile_server_config "$(deskflow_get_lock)"
}

_deskflow_find_topology_file() {
  local home="${1:-}"
  if [ -z "$home" ]; then
    home="$(knot_detect_user_home)"
  fi
  local active_swarm=""
  active_swarm="$(knot_get_active_swarm)"
  if [ -n "$active_swarm" ] && [ "$active_swarm" != "none" ]; then
    if [ -e "$home/.config/knot/swarms/${active_swarm}/topology.json" ]; then
      echo "$home/.config/knot/swarms/${active_swarm}/topology.json"
      return 0
    elif [ -e "/etc/knot/swarms.d/${active_swarm}/topology.json" ]; then
      echo "/etc/knot/swarms.d/${active_swarm}/topology.json"
      return 0
    fi
  fi
  return 1
}

_deskflow_read_topology_lock() {
  local topo_file="$1"
  if [ ! -r "$topo_file" ]; then
    return 1
  fi
  local topo_locked=""
  if topo_locked="$(python3 -c '
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        data = json.load(f)
    if isinstance(data, dict) and isinstance(data.get("locked"), bool):
        print("locked" if data["locked"] else "unlocked")
except Exception as e:
    sys.stderr.write(f"Notice: unable to read locked state from {sys.argv[1]}: {e}\n")
' "$topo_file")"; then
    if [ "$topo_locked" = "locked" ] || [ "$topo_locked" = "unlocked" ]; then
      echo "$topo_locked"
      return 0
    fi
  fi
  return 1
}

_deskflow_write_topology_lock() {
  local target_state="$1"
  local home="${2:-}"
  if [ -z "$home" ]; then
    home="$(knot_detect_user_home)"
  fi
  local topo_file=""
  if ! topo_file="$(_deskflow_find_topology_file "$home")"; then
    return 0
  fi
  if [ ! -f "$topo_file" ] || [ ! -w "$topo_file" ]; then
    return 0
  fi
  local topo_dir=""
  topo_dir="$(dirname "$topo_file")"
  if [ ! -w "$topo_dir" ]; then
    return 0
  fi
  local locked_bool="false"
  if [ "$target_state" = "locked" ]; then
    locked_bool="true"
  fi
  local py_err=""
  if ! py_err="$(python3 -c '
import json, os, stat, sys, tempfile
path = sys.argv[1]
locked = sys.argv[2] == "true"
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)
if not isinstance(data, dict):
    raise ValueError(f"Expected JSON object in {path}")
if data.get("locked") is locked:
    sys.exit(0)
data["locked"] = locked
mode = stat.S_IMODE(os.stat(path).st_mode)
parent = os.path.dirname(os.path.abspath(path))
fd, tmp_path = tempfile.mkstemp(prefix=".topology.", suffix=".tmp", dir=parent)
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp_path, mode)
    os.replace(tmp_path, path)
except Exception:
    if os.path.exists(tmp_path):
        os.unlink(tmp_path)
    raise
' "$topo_file" "$locked_bool" 2>&1)"; then
    knot_log_warn "Failed to persist KVM lock state to $topo_file: $py_err"
    return 1
  fi
  return 0
}

deskflow_get_lock() {
  local home
  home="$(knot_detect_user_home)"
  local state_file="$home/.local/state/knot/kvm_lock"
  local topo_file=""
  if topo_file="$(_deskflow_find_topology_file "$home")"; then
    local topo_locked=""
    if topo_locked="$(_deskflow_read_topology_lock "$topo_file")"; then
      echo "$topo_locked"
      return 0
    fi
  fi
  if [ -f "$state_file" ] && [ "$(cat "$state_file")" = "locked" ]; then
    echo "locked"
  else
    echo "unlocked"
  fi
}

deskflow_set_lock() {
  local target_state="${1:-toggle}"
  local home
  home="$(knot_detect_user_home)"
  local state_dir="$home/.local/state/knot"
  mkdir -p "$state_dir"
  local state_file="$state_dir/kvm_lock"
  local lock_file="$state_dir/kvm_lock.lock"

  local lock_fd
  if command -v flock >/dev/null; then
    exec {lock_fd}>"$lock_file"
    if ! flock -n "$lock_fd"; then
      knot_log_warn "KVM lock operation already in progress, skipping concurrent trigger."
      exec {lock_fd}>&-
      return 0
    fi
  fi

  case "$target_state" in
    locked|unlocked) ;;
    toggle)
      local current
      current="$(deskflow_get_lock)"
      if [ "$current" = "locked" ]; then
        target_state="unlocked"
      else
        target_state="locked"
      fi
      ;;
    *)
      knot_log_err "Invalid KVM lock target state: '$target_state' (valid: locked, unlocked, toggle)"
      if [ -n "${lock_fd:-}" ]; then
        exec {lock_fd}>&-
      fi
      return 1
      ;;
  esac

  local tmp_state_file=""
  tmp_state_file="$(mktemp "$state_dir/.kvm_lock.XXXXXX")"
  echo "$target_state" > "$tmp_state_file"
  mv -f "$tmp_state_file" "$state_file"
  _deskflow_write_topology_lock "$target_state" "$home"

  if [ "$target_state" = "locked" ]; then
    deskflow_write_server_conf "locked"
    if command -v systemctl >/dev/null; then
      if systemctl --user is-active --quiet knot-deskflow.service; then
        systemctl --user restart knot-deskflow.service
      fi
    fi
    if command -v notify-send >/dev/null; then
      if ! notify-send -a "Knot KVM" -i input-mouse "KVM Cursor Locked" "Host cursor confined to desktop screen"; then
        knot_log_warn "Failed to deliver desktop notification"
      fi
    fi
    knot_log_ok "KVM cursor locked to host desktop."
  else
    deskflow_write_server_conf "unlocked"
    if command -v systemctl >/dev/null; then
      if systemctl --user is-active --quiet knot-deskflow.service; then
        systemctl --user restart knot-deskflow.service
      fi
    fi
    if command -v notify-send >/dev/null; then
      if ! notify-send -a "Knot KVM" -i input-mouse "KVM Crossover Active" "Cursor can move to Laptop & Steam Deck"; then
        knot_log_warn "Failed to deliver desktop notification"
      fi
    fi
    knot_log_ok "KVM cursor unlocked (multi-screen crossover enabled)."
  fi

  if [ -n "${lock_fd:-}" ]; then
    exec {lock_fd}>&-
  fi
}

deskflow_cert_sha256() {
  local pem_path="$1"
  if [ ! -f "$pem_path" ] || [ ! -r "$pem_path" ]; then
    return 1
  fi
  local fp_out=""
  if ! fp_out="$(openssl x509 -in "$pem_path" -noout -fingerprint -sha256 2>&1)"; then
    return 1
  fi
  local fp=""
  fp="$(printf '%s\n' "$fp_out" | cut -d= -f2 | tr -d ':' | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
  if [[ ! "$fp" =~ ^[0-9a-f]{64}$ ]]; then
    return 1
  fi
  printf '%s\n' "$fp"
}

deskflow_pin_fingerprint() {
  local tls_dir="$1"
  local fp="$2"
  if [[ ! "$fp" =~ ^[0-9a-f]{64}$ ]]; then
    knot_log_err "Refusing to pin invalid Deskflow TLS fingerprint: '$fp'"
    return 1
  fi
  mkdir -p "$tls_dir"
  chmod 700 "$tls_dir"
  local pin_line="v2:sha256:${fp}"
  local tf=""
  for tf in trusted-servers trusted-clients; do
    local tmp_pin=""
    tmp_pin="$(mktemp "$tls_dir/.${tf}.XXXXXX")"
    printf '%s\n' "$pin_line" > "$tmp_pin"
    chmod 600 "$tmp_pin"
    mv -f "$tmp_pin" "$tls_dir/$tf"
  done
}

deskflow_backup_drifted_cert() {
  local pem_path="$1"
  local home="$2"
  local bak_dir="$home/.local/state/knot"
  mkdir -p "$bak_dir"
  local ts=""
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  local bak_path="$bak_dir/deskflow.pem.drifted-${ts}.bak"
  if [ -e "$bak_path" ]; then
    bak_path="$(mktemp "$bak_dir/deskflow.pem.drifted-${ts}.XXXXXX.bak")"
  fi
  cp -f "$pem_path" "$bak_path"
  chmod 600 "$bak_path"
  knot_log_warn "Backed up drifted Deskflow TLS certificate to $bak_path"
}

deskflow_fetch_anchor_cert() {
  local anchor_host="$1"
  local anchor_target="${2:-$anchor_host}"
  local out_path="${3:-}"
  if [ $# -ge 4 ]; then
    out_path="$4"
  fi
  if [ -z "$out_path" ]; then
    knot_log_err "deskflow_fetch_anchor_cert: output path is required."
    return 1
  fi

  local candidates=()
  if [ -n "$anchor_target" ]; then
    candidates+=("$anchor_target")
  fi
  if [ -n "$anchor_host" ] && [ "$anchor_host" != "$anchor_target" ]; then
    candidates+=("$anchor_host")
  fi

  local knot_cli="${KNOT_CLI:-}"
  if [ -z "$knot_cli" ] && command -v knot >/dev/null; then
    knot_cli="$(command -v knot)"
  fi

  local ssh_port=22
  local a_manifest=""
  if a_manifest="$(knot_get_manifest_path "$anchor_target" 2>&1)" && [ -r "$a_manifest" ]; then
    local parsed_port=""
    parsed_port="$(awk -F: '/"port":/ {gsub(/[^0-9]/, "", $2); print $2; exit}' "$a_manifest")"
    if [ -n "$parsed_port" ]; then
      ssh_port="$parsed_port"
    fi
  fi

  local candidate=""
  for candidate in "${candidates[@]}"; do
    local tmp_err=""
    tmp_err="$(mktemp)"
    if ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$candidate" \
      'cat "$HOME/.config/Deskflow/tls/deskflow.pem"' > "$out_path" 2>"$tmp_err"; then
      rm -f "$tmp_err"
      if deskflow_cert_sha256 "$out_path" >/dev/null; then
        chmod 600 "$out_path"
        return 0
      fi
      knot_log_warn "Fetched payload from Anchor '$candidate' (~/.config/Deskflow/tls/deskflow.pem) is not a valid X.509 certificate."
      rm -f "$out_path"
    else
      local ssh_err=""
      ssh_err="$(cat "$tmp_err")"
      rm -f "$tmp_err"
      knot_log_warn "Failed to fetch Deskflow TLS certificate from Anchor '$candidate' via SSH: $ssh_err"
      rm -f "$out_path"
    fi
  done

  if [ -n "$knot_cli" ]; then
    local resolved_ip=""
    if resolved_ip="$("$knot_cli" resolve "$anchor_target" "$ssh_port" 2>&1)" && [ -n "$resolved_ip" ]; then
      local already_tried=0
      for candidate in "${candidates[@]}"; do
        if [ "$candidate" = "$resolved_ip" ]; then
          already_tried=1
          break
        fi
      done
      if [ "$already_tried" -eq 0 ]; then
        local tmp_err=""
        tmp_err="$(mktemp)"
        if ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -p "$ssh_port" "$resolved_ip" \
          'cat "$HOME/.config/Deskflow/tls/deskflow.pem"' > "$out_path" 2>"$tmp_err"; then
          rm -f "$tmp_err"
          if deskflow_cert_sha256 "$out_path" >/dev/null; then
            chmod 600 "$out_path"
            return 0
          fi
          knot_log_warn "Fetched payload from Anchor '$resolved_ip' (~/.config/Deskflow/tls/deskflow.pem) is not a valid X.509 certificate."
          rm -f "$out_path"
        else
          local ssh_err=""
          ssh_err="$(cat "$tmp_err")"
          rm -f "$tmp_err"
          knot_log_warn "Failed to fetch Deskflow TLS certificate from Anchor '$resolved_ip' via SSH: $ssh_err"
          rm -f "$out_path"
        fi
      fi
    fi
  fi

  return 1
}

deskflow_sync_tls_trust() {
  local is_anchor="$1"
  local home="$2"
  local tls_dir="$3"
  local anchor_host="$4"
  local anchor_target="${5:-$anchor_host}"

  mkdir -p "$tls_dir"
  chmod 700 "$tls_dir"

  if [ "$is_anchor" -eq 1 ]; then
    if [ ! -f "$tls_dir/deskflow.pem" ]; then
      knot_log_info "Generating Anchor Deskflow TLS certificate..."
      openssl req -x509 -nodes -days 3650 -subj "/CN=Deskflow" -newkey rsa:2048 \
        -keyout "$tls_dir/deskflow.pem" -out "$tls_dir/deskflow.pem"
    fi
    chmod 600 "$tls_dir/deskflow.pem"
    local anchor_fp=""
    if ! anchor_fp="$(deskflow_cert_sha256 "$tls_dir/deskflow.pem")"; then
      knot_log_err "Anchor Deskflow TLS certificate at '$tls_dir/deskflow.pem' is unreadable or invalid X.509."
      return 1
    fi
    deskflow_pin_fingerprint "$tls_dir" "$anchor_fp"
    return 0
  fi

  local local_fp=""
  if [ -f "$tls_dir/deskflow.pem" ]; then
    if ! local_fp="$(deskflow_cert_sha256 "$tls_dir/deskflow.pem")"; then
      local_fp="INVALID"
    fi
  fi

  local tmp_pem=""
  tmp_pem="$(mktemp "$tls_dir/.deskflow.pem.XXXXXX")"
  if deskflow_fetch_anchor_cert "$anchor_host" "$anchor_target" "$tmp_pem"; then
    local auth_fp=""
    auth_fp="$(deskflow_cert_sha256 "$tmp_pem")"
    if [ ! -f "$tls_dir/deskflow.pem" ]; then
      mv -f "$tmp_pem" "$tls_dir/deskflow.pem"
      chmod 600 "$tls_dir/deskflow.pem"
      knot_log_ok "Synchronized Deskflow TLS certificate from Anchor via SSH (${auth_fp:0:12}...)."
    elif [ "$local_fp" != "$auth_fp" ]; then
      knot_log_warn "Deskflow TLS certificate drift detected (local: ${local_fp}, Anchor: ${auth_fp}). Repairing..."
      deskflow_backup_drifted_cert "$tls_dir/deskflow.pem" "$home"
      mv -f "$tmp_pem" "$tls_dir/deskflow.pem"
      chmod 600 "$tls_dir/deskflow.pem"
      knot_log_ok "Replaced drifted Deskflow TLS certificate with authoritative Anchor certificate (${auth_fp:0:12}...)."
    else
      rm -f "$tmp_pem"
      chmod 600 "$tls_dir/deskflow.pem"
    fi
    deskflow_pin_fingerprint "$tls_dir" "$auth_fp"
    return 0
  fi

  rm -f "$tmp_pem"
  if [ -f "$tls_dir/deskflow.pem" ]; then
    knot_log_warn "Anchor unreachable over SSH; could not verify local Deskflow TLS certificate (${local_fp}). Leaving existing certificate and trust pins untouched."
  else
    knot_log_warn "Anchor unreachable over SSH and no local Deskflow TLS certificate exists. Refusing to generate or pin an unverified certificate."
  fi
  return 1
}

deskflow_configure() {
  local home
  home="$(knot_detect_user_home)"
  local user
  user="$(knot_detect_user)"
  local my_host
  my_host="$(knot_detect_hostname)"
  local cfg_dir="$home/.config/Deskflow"

  local anchor_host=""
  local anchor_id=""
  local active_swarm
  active_swarm="$(knot_get_active_swarm)"
  if [ -n "$active_swarm" ] && [ "$active_swarm" != "none" ]; then
    local SWARM_ID="" ANCHOR_ID="" ANCHOR_HOST=""
    if [ -r "/etc/knot/swarms.d/${active_swarm}.conf" ]; then
      # shellcheck disable=SC1090
      source "/etc/knot/swarms.d/${active_swarm}.conf"
    elif [ -r "$home/.config/knot/swarms/${active_swarm}/swarm.conf" ]; then
      # shellcheck disable=SC1090
      source "$home/.config/knot/swarms/${active_swarm}/swarm.conf"
    fi
    anchor_id="${ANCHOR_ID:-}"
    anchor_host="${ANCHOR_HOST:-$anchor_id}"
  fi

  # 0. Ensure Deskflow package is installed
  if ! command -v deskflow-core >/dev/null; then
    knot_log_info "Installing deskflow package..."
    sudo pacman -S --needed --noconfirm deskflow
  fi

  # 1. Compile server configuration layout (Screens, Links, Aliases, Options)
  deskflow_write_server_conf "unlocked"
  mkdir -p "$home/.local/state/knot"
  echo "unlocked" > "$home/.local/state/knot/kvm_lock"

  # 3. Configure notifyrc and portal pre-authorization across all nodes
  cat << 'NOTIFY_EOF' > "$home/.config/xdg-desktop-portal-kde.notifyrc"
[Event/inputcapturestarted]
Action=None
Execute=
Logfile=
Sound=

[Event/inputcapturesessionrestored]
Action=None
Execute=
Logfile=
Sound=

[Event/inputcapturesrestored]
Action=None
Execute=
Logfile=
Sound=

[Event/remotedesktopstarted]
Action=None
Execute=
Logfile=
Sound=
NOTIFY_EOF

  if command -v flatpak >/dev/null && [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
    local fp_apps=""
    if fp_apps="$(flatpak list --app 2>&1)" && grep -qiE '(deskflow|input[_-]?leap)' <<< "$fp_apps"; then
      flatpak permission-set kde-authorized remote-desktop "" yes
      flatpak permission-set kde-authorized remote-desktop org.deskflow.deskflow yes
      flatpak permission-set kde-authorized remote-desktop deskflow yes
      flatpak permission-set kde-authorized remote-desktop deskflow-core yes
    fi
  fi

  # 4. Configure TLS certificates & mutual fingerprint trust across mesh
  local tls_dir="$cfg_dir/tls"
  local is_anchor=0
  if [ -n "$anchor_host" ] && [ "$my_host" = "$anchor_host" ]; then
    is_anchor=1
  elif [ -n "$anchor_id" ] && [ "$my_host" = "$anchor_id" ]; then
    is_anchor=1
  fi
  if ! deskflow_sync_tls_trust "$is_anchor" "$home" "$tls_dir" "${anchor_host:-desktop}" "${anchor_id:-${anchor_host:-desktop}}"; then
    knot_log_warn "Deskflow TLS trust synchronization incomplete; refusing to pin an unverified certificate."
  fi

  # 6. Configure systemd user service & runner
  local systemd_dir="$home/.config/systemd/user"
  mkdir -p "$systemd_dir"

  # Ensure persistent KDE portal startup under graphical-session
  local kde_portal_unit="/usr/lib/systemd/user/plasma-xdg-desktop-portal-kde.service"
  if [ -f "$kde_portal_unit" ]; then
    local wants_dir="$home/.config/systemd/user/graphical-session.target.wants"
    mkdir -p "$wants_dir"
    ln -sf "$kde_portal_unit" "$wants_dir/plasma-xdg-desktop-portal-kde.service"
    if ! systemctl --user is-active --quiet plasma-xdg-desktop-portal-kde.service; then
      systemctl --user start plasma-xdg-desktop-portal-kde.service
    fi
  fi

  if [ -f "$KNOT_ROOT/core/shim/input_capture_shim.c" ] && { [ ! -f /usr/local/lib/knot/libinputcapture-persist.so ] || [ "$KNOT_ROOT/core/shim/input_capture_shim.c" -nt /usr/local/lib/knot/libinputcapture-persist.so ]; }; then
    if ! sudo mkdir -p /usr/local/lib/knot; then
      knot_log_warn "Failed to create /usr/local/lib/knot for libinputcapture-persist.so"
    elif ! sudo gcc -Wall -Wextra -O2 -shared -fPIC \
      "$KNOT_ROOT/core/shim/input_capture_shim.c" \
      $(pkg-config --cflags --libs libportal) -ldl \
      -o /usr/local/lib/knot/libinputcapture-persist.so; then
      knot_log_warn "Failed to compile libinputcapture-persist.so"
    fi
  fi

  # 7. Configure KDE Plasma Global Shortcut for Host Cursor Lock
  local app_dir="$home/.local/share/applications"
  mkdir -p "$app_dir"
  cat << DESKTOP_EOF > "$app_dir/knot-kvm-lock.desktop"
[Desktop Entry]
Type=Application
Name=Knot KVM Lock Toggle
Comment=Toggle KVM cursor confinement to the desktop host
Exec=$KNOT_ROOT/bin/knot kvm lock-toggle
Icon=input-mouse
Terminal=false
Categories=Utility;
X-KDE-GlobalAccel-CommandShortcut=true
DESKTOP_EOF

  if command -v kwriteconfig6 >/dev/null; then
    local kw_err=""
    if ! kw_err="$(kwriteconfig6 --file kglobalshortcutsrc --group "services" --group "knot-kvm-lock.desktop" --key "_launch" "ScrollLock,none,Knot KVM Lock Toggle" 2>&1)"; then
      knot_log_warn "Notice: kwriteconfig6 failed to configure KVM lock shortcut: $kw_err"
    fi
  fi

  # 8. Deploy Unified Dual-Role Deskflow Runner (Anchor Server / Strand Client)
  knot_log_info "Deploying Unified Dual-Role Deskflow runner..."
  local user_bin="$home/.local/bin"
  mkdir -p "$user_bin"
  cat << 'RUNNER_EOF' > "$user_bin/knot-deskflow"
#!/usr/bin/env bash
set -euo pipefail

# Unified Knot Deskflow KVM Runner (Dual-Role: Anchor Server / Strand Client)
# Automatically adapts between Server and Client mode based on the active swarm.

ACTION="${1:-run}"

if [ "$ACTION" = "stop" ]; then
  if pgrep -f "deskflow-core" >/dev/null; then
    pkill -f "deskflow-core"
  fi
  if command -v systemctl >/dev/null && systemctl --user is-active --quiet knot-deskflow.service; then
    systemctl --user stop knot-deskflow.service
  fi
  exit 0
fi

if [ "$ACTION" = "reload" ] || [ "$ACTION" = "restart" ]; then
  if command -v systemctl >/dev/null; then
    systemctl --user restart knot-deskflow.service
  fi
  exit 0
fi

if [ -z "${WAYLAND_DISPLAY:-}" ]; then
  if [ -n "${XDG_RUNTIME_DIR:-}" ]; then
    for sock in "$XDG_RUNTIME_DIR"/wayland-[0-9]*; do
      if [ -S "$sock" ]; then
        export WAYLAND_DISPLAY="$(basename "$sock")"
        break
      fi
    done
  fi
  export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
fi

KNOT_CLI=""
if command -v knot >/dev/null; then
  KNOT_CLI="$(command -v knot)"
elif [ -x "/usr/local/bin/knot" ]; then
  KNOT_CLI="/usr/local/bin/knot"
elif [ -x "$HOME/.local/bin/knot" ]; then
  KNOT_CLI="$HOME/.local/bin/knot"
elif [ -x "$HOME/knot/bin/knot" ]; then
  KNOT_CLI="$HOME/knot/bin/knot"
fi

ACTIVE_SWARM="none"
RUN_DIR="${KNOT_RUNTIME_DIR:-/run/knot}"
if [ -r "$RUN_DIR/active_swarm" ]; then
  ACTIVE_SWARM="$(tr -d '[:space:]' < "$RUN_DIR/active_swarm")"
elif [ -r "$HOME/.local/state/knot/active_swarm" ]; then
  ACTIVE_SWARM="$(tr -d '[:space:]' < "$HOME/.local/state/knot/active_swarm")"
fi

if [ "$ACTIVE_SWARM" = "none" ] || [ -z "$ACTIVE_SWARM" ]; then
  echo "Active swarm is none (graceful standalone mode). Knot deskflow stopping."
  exit 0
fi

# Self-healing preflight: Ensure RemoteDesktop and InputCapture v2 (when KDE backend exposes v2) are active
portal_ready() {
  if command -v gdbus >/dev/null; then
    local out=""
    if ! out="$(gdbus introspect --session --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop 2>&1)"; then
      return 1
    fi
    if [[ "$out" != *"interface org.freedesktop.portal.RemoteDesktop"* ]]; then
      return 1
    fi
    if command -v busctl >/dev/null; then
      local be_ver="" fe_ver=""
      if be_ver="$(busctl --user get-property org.freedesktop.impl.portal.desktop.kde /org/freedesktop/portal/desktop org.freedesktop.impl.portal.InputCapture version 2>&1)" && [[ "$be_ver" =~ ^u[[:space:]]+([0-9]+)$ ]]; then
        if [ "${BASH_REMATCH[1]}" -ge 2 ]; then
          if ! fe_ver="$(busctl --user get-property org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop org.freedesktop.portal.InputCapture version 2>&1)" || ! [[ "$fe_ver" =~ ^u[[:space:]]+([0-9]+)$ ]] || [ "${BASH_REMATCH[1]}" -lt 2 ]; then
            return 1
          fi
        fi
      fi
    fi
    return 0
  else
    return 0
  fi
}

if ! portal_ready; then
  if systemctl --user list-unit-files plasma-xdg-desktop-portal-kde.service 2>&1 | grep -q plasma-xdg-desktop-portal-kde; then
    mkdir -p "$HOME/.config/systemd/user/graphical-session.target.wants"
    ln -sf /usr/lib/systemd/user/plasma-xdg-desktop-portal-kde.service "$HOME/.config/systemd/user/graphical-session.target.wants/"
    systemctl --user daemon-reload
    systemctl --user start plasma-xdg-desktop-portal-kde.service
    systemctl --user restart xdg-desktop-portal.service
    for _ in {1..15}; do
      if portal_ready; then break; fi
      sleep 0.2
    done
  fi
fi

MY_HOST="$(uname -n)"
if [ -r /proc/sys/kernel/hostname ]; then
  MY_HOST="$(tr -d '[:space:]' < /proc/sys/kernel/hostname)"
fi

CONF_DIR="$HOME/.config/Deskflow"
mkdir -p "$CONF_DIR"

DESKFLOW_BIN="/usr/bin/deskflow-core"
if command -v deskflow-core >/dev/null; then
  DESKFLOW_BIN="$(command -v deskflow-core)"
fi

if [ ! -x "$DESKFLOW_BIN" ]; then
  echo "deskflow-core executable not found at $DESKFLOW_BIN" >&2
  exit 1
fi

ANCHOR_TARGET="desktop"
ANCHOR_HOST="desktop.local"
SWARM_CFG=""
if [ -r "/etc/knot/swarms.d/${ACTIVE_SWARM}.conf" ]; then
  SWARM_CFG="/etc/knot/swarms.d/${ACTIVE_SWARM}.conf"
elif [ -r "$HOME/.config/knot/swarms/${ACTIVE_SWARM}.conf" ]; then
  SWARM_CFG="$HOME/.config/knot/swarms/${ACTIVE_SWARM}.conf"
elif [ -r "$HOME/.config/knot/swarms/${ACTIVE_SWARM}/swarm.conf" ]; then
  SWARM_CFG="$HOME/.config/knot/swarms/${ACTIVE_SWARM}/swarm.conf"
fi

if [ -n "$SWARM_CFG" ] && [ -r "$SWARM_CFG" ]; then
  ANCHOR_ID_CFG="$(awk -F= '/^ANCHOR_ID=/ {print $2}' "$SWARM_CFG" | tr -d '"'\'' ')"
  ANCHOR_HOST_CFG="$(awk -F= '/^ANCHOR_HOST=/ {print $2}' "$SWARM_CFG" | tr -d '"'\'' ')"
  [ -n "$ANCHOR_ID_CFG" ] && ANCHOR_TARGET="$ANCHOR_ID_CFG"
  [ -n "$ANCHOR_HOST_CFG" ] && ANCHOR_HOST="$ANCHOR_HOST_CFG"
fi

IS_ANCHOR=0
if [ "$MY_HOST" = "$ANCHOR_HOST" ] || [ "$MY_HOST" = "$ANCHOR_TARGET" ]; then
  IS_ANCHOR=1
fi

NODES_DIR=""
if [ -d "$HOME/.config/knot/swarms/${ACTIVE_SWARM}/nodes" ]; then
  NODES_DIR="$HOME/.config/knot/swarms/${ACTIVE_SWARM}/nodes"
elif [ -d "/etc/knot/swarms.d/${ACTIVE_SWARM}/nodes" ]; then
  NODES_DIR="/etc/knot/swarms.d/${ACTIVE_SWARM}/nodes"
fi

if [ "$IS_ANCHOR" -eq 1 ]; then
  # ==========================================
  # ANCHOR WORKSTATION (SERVER MODE)
  # ==========================================
  echo "Node $MY_HOST is ANCHOR in active swarm ($ACTIVE_SWARM). Launching Deskflow Server..."

  TOPO_FILE=""
  if [ -r "$HOME/.config/knot/swarms/${ACTIVE_SWARM}/topology.json" ]; then
    TOPO_FILE="$HOME/.config/knot/swarms/${ACTIVE_SWARM}/topology.json"
  elif [ -r "/etc/knot/swarms.d/${ACTIVE_SWARM}/topology.json" ]; then
    TOPO_FILE="/etc/knot/swarms.d/${ACTIVE_SWARM}/topology.json"
  fi

  REAL_CLI=""
  if [ -n "$KNOT_CLI" ] && command -v readlink >/dev/null; then
    REAL_CLI="$(readlink -f "$KNOT_CLI")"
  fi

  COMPILER=""
  for c_path in "${KNOT_ROOT:+$KNOT_ROOT/core/modules/compile_deskflow.py}" \
                "${REAL_CLI:+$(dirname "$REAL_CLI")/../core/modules/compile_deskflow.py}" \
                "${REAL_CLI:+$(dirname "$REAL_CLI")/../lib/knot-mesh/core/modules/compile_deskflow.py}" \
                "${KNOT_CLI:+$(dirname "$KNOT_CLI")/../lib/knot-mesh/core/modules/compile_deskflow.py}" \
                "${KNOT_CLI:+$(dirname "$KNOT_CLI")/../core/modules/compile_deskflow.py}" \
                "/usr/lib/knot-mesh/core/modules/compile_deskflow.py" \
                "/usr/local/lib/knot-mesh/core/modules/compile_deskflow.py" \
                "$HOME/.local/share/knot-mesh/core/modules/compile_deskflow.py" \
                "$HOME/knot/core/modules/compile_deskflow.py"; do
    if [ -r "$c_path" ]; then
      COMPILER="$c_path"
      break
    fi
  done

  LOCK_MODE="unlocked"
  if [ -n "$TOPO_FILE" ] && [ -r "$TOPO_FILE" ]; then
    topo_locked="$(python3 -c '
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        data = json.load(f)
    if isinstance(data, dict) and isinstance(data.get("locked"), bool):
        print("locked" if data["locked"] else "unlocked")
except Exception as e:
    sys.stderr.write(f"Notice: unable to read locked state from {sys.argv[1]}: {e}\n")
' "$TOPO_FILE")"
    if [ "$topo_locked" = "locked" ] || [ "$topo_locked" = "unlocked" ]; then
      LOCK_MODE="$topo_locked"
    elif [ -r "$HOME/.local/state/knot/kvm_lock" ] && [ "$(cat "$HOME/.local/state/knot/kvm_lock")" = "locked" ]; then
      LOCK_MODE="locked"
    fi
  elif [ -r "$HOME/.local/state/knot/kvm_lock" ] && [ "$(cat "$HOME/.local/state/knot/kvm_lock")" = "locked" ]; then
    LOCK_MODE="locked"
  fi
  MUTE_ARGS=()
  for mf in "/run/knot/vmon_muted_deskflow_"* "$HOME/.local/state/knot/vmon_muted_deskflow_"*; do
    [ -e "$mf" ] || continue
    m_node="$(basename "$mf" | sed 's/^vmon_muted_deskflow_//')"
    if [ -n "$m_node" ]; then
      MUTE_ARGS+=(--mute-node "$m_node")
    fi
  done

  if [ -n "$TOPO_FILE" ] && [ -n "$NODES_DIR" ] && [ -n "$COMPILER" ]; then
    python3 "$COMPILER" \
      --topology "$TOPO_FILE" \
      --nodes-dir "$NODES_DIR" \
      --mode "$LOCK_MODE" \
      "${MUTE_ARGS[@]}" \
      --output "$CONF_DIR/deskflow-server.conf" \
      --deskflow-conf "$CONF_DIR/Deskflow.conf"
  elif [ ! -f "$CONF_DIR/Deskflow.conf" ]; then
    cat << CONF_EOF > "$CONF_DIR/Deskflow.conf"
[core]
computerName=${MY_HOST:-localhost}

[server]
externalConfig=true
externalConfigFile=$CONF_DIR/deskflow-server.conf
CONF_EOF
  fi

  SHIM_SO="/usr/local/lib/knot/libinputcapture-persist.so"
  if [ -f "$SHIM_SO" ]; then
    export LD_PRELOAD="$SHIM_SO"
  fi

  exec "$DESKFLOW_BIN" server --new-instance -s "$CONF_DIR/Deskflow.conf"
else
  # ==========================================
  # STRAND WORKSTATION (CLIENT MODE)
  # ==========================================
  echo "Node $MY_HOST is STRAND in active swarm ($ACTIVE_SWARM). Launching Deskflow Client targeting $ANCHOR_TARGET ($ANCHOR_HOST)..."

  RESOLVED_IP=""
  if [ -n "$KNOT_CLI" ]; then
    if resolved_candidate="$("$KNOT_CLI" resolve "$ANCHOR_TARGET" 24800)"; then
      RESOLVED_IP="$resolved_candidate"
    elif [ "$ANCHOR_HOST" != "$ANCHOR_TARGET" ]; then
      if host_candidate="$("$KNOT_CLI" resolve "$ANCHOR_HOST" 24800)"; then
        RESOLVED_IP="$host_candidate"
      fi
    fi
  fi

  if [ -z "$RESOLVED_IP" ] && [ -n "$ANCHOR_HOST" ]; then
    RESOLVED_IP="$ANCHOR_HOST"
  fi

  if [ -z "$RESOLVED_IP" ]; then
    echo "Could not resolve active Anchor ($ANCHOR_TARGET / $ANCHOR_HOST) IP on port 24800" >&2
    exit 1
  fi

  CLIENT_NAME="$MY_HOST"
  if [ -n "$NODES_DIR" ]; then
    for mf in "$NODES_DIR/"*.json; do
      [ -r "$mf" ] || continue
      m_host="$(awk -F'"' '/"hostname":/ {print $4}' "$mf")"
      m_id="$(awk -F'"' '/"id":/ {print $4}' "$mf")"
      m_user="$(awk -F'"' '/"user":/ {print $4}' "$mf")"
      if [ "$m_host" = "$MY_HOST" ] || [ "$m_id" = "$MY_HOST" ]; then
        CLIENT_NAME="${m_host:-$MY_HOST}"
        break
      fi
      if [ "$m_user" = "${USER:-}" ] && [ "$m_id" != "$ANCHOR_TARGET" ]; then
        CLIENT_NAME="${m_host:-$m_id}"
      fi
    done
  fi

  cat << CONF_EOF > "$CONF_DIR/Deskflow.conf"
[core]
computerName=${CLIENT_NAME:-localhost}

[client]
remoteHost=$RESOLVED_IP
CONF_EOF

  exec "$DESKFLOW_BIN" client --new-instance -s "$CONF_DIR/Deskflow.conf"
fi
RUNNER_EOF
  chmod 755 "$user_bin/knot-deskflow"
  ln -sf "$user_bin/knot-deskflow" "$user_bin/knot-deskflow-client"
  if command -v sudo >/dev/null && sudo -n true 2>&1; then
    local cp_err="" ln_err=""
    if ! cp_err="$(sudo cp -f "$user_bin/knot-deskflow" /usr/local/bin/knot-deskflow 2>&1)"; then
      knot_log_warn "Notice: Failed to copy knot-deskflow to /usr/local/bin: $cp_err"
    fi
    if ! ln_err="$(sudo ln -sf /usr/local/bin/knot-deskflow /usr/local/bin/knot-deskflow-client 2>&1)"; then
      knot_log_warn "Notice: Failed to symlink knot-deskflow-client in /usr/local/bin: $ln_err"
    fi
  fi

  # Ensure xdg-desktop-portal waits for plasma-xdg-desktop-portal-kde on KDE environments
  # so that InputCapture API 2 is properly discovered on boot without prompting
  if [ -f "/usr/lib/xdg-desktop-portal-kde" ]; then
    local portal_dropin_dir="$systemd_dir/xdg-desktop-portal.service.d"
    mkdir -p "$portal_dropin_dir"
    cat << 'PORTAL_DROPIN_EOF' > "$portal_dropin_dir/kde-ordering.conf"
[Unit]
After=plasma-xdg-desktop-portal-kde.service
Wants=plasma-xdg-desktop-portal-kde.service
PORTAL_DROPIN_EOF
  fi

  knot_log_info "Deploying Unified Knot Deskflow systemd service..."
  cat << SERVICE_EOF > "$systemd_dir/knot-deskflow.service"
[Unit]
Description=Knot Dynamic Deskflow KVM Service (Anchor Server / Strand Client)
PartOf=graphical-session.target
After=graphical-session.target xdg-desktop-portal.service plasma-xdg-desktop-portal-kde.service
Wants=xdg-desktop-portal.service plasma-xdg-desktop-portal-kde.service
Requisite=graphical-session.target

[Service]
Type=simple
PassEnvironment=WAYLAND_DISPLAY
Environment=KNOT_ROOT=$KNOT_ROOT
Environment=XDG_CURRENT_DESKTOP=KDE
Environment=XDG_DESKTOP_PORTAL_APP_ID=org.deskflow.deskflow
ExecStart=%h/.local/bin/knot-deskflow
Restart=always
RestartSec=3

[Install]
WantedBy=graphical-session.target
SERVICE_EOF

  systemctl --user daemon-reload
  systemctl --user enable knot-deskflow.service
  systemctl --user restart knot-deskflow.service
  knot_log_ok "Knot Deskflow service deployed and active on $my_host."

  autounlock_configure
}
