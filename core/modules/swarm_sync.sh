#!/usr/bin/env bash
set -euo pipefail

# Knot Swarm Sync Module - Multi-Node Config, Manifest, and Topology Distribution
# Zero secret leakage: only synchronizes public metadata, topology, and swarm configs.

KNOT_ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.." && pwd)"
source "$KNOT_ROOT/core/lib.sh"
source "$KNOT_ROOT/core/modules/ssh.sh"
source "$KNOT_ROOT/core/modules/deskflow.sh"
source "$KNOT_ROOT/core/modules/kdeconnect.sh"

swarm_sync_push_tls_cert() {
  local target="$1"
  local tls_cert="$2"

  if [ ! -f "$tls_cert" ] || [ ! -r "$tls_cert" ]; then
    knot_log_warn "Notice: Authoritative Deskflow TLS cert not found at '$tls_cert'; skipping TLS sync to '$target'."
    return 0
  fi

  local auth_fp=""
  if ! auth_fp="$(deskflow_cert_sha256 "$tls_cert")"; then
    knot_log_err "Failed to compute SHA-256 fingerprint for authoritative Deskflow cert '$tls_cert'"
    return 1
  fi

  local remote_script
  remote_script="$(cat << 'TLS_REMOTE_EOF'
set -euo pipefail
auth_fp="$1"
tls_dir="$HOME/.config/Deskflow/tls"
bak_dir="$HOME/.local/state/knot"
mkdir -p "$tls_dir" "$bak_dir"
chmod 700 "$tls_dir"

tmp_pem="$(mktemp "$tls_dir/.deskflow.pem.XXXXXX")"
trap 'rm -f "$tmp_pem"' EXIT
cat > "$tmp_pem"
chmod 600 "$tmp_pem"

fetched_fp="$(openssl x509 -in "$tmp_pem" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':' | tr '[:upper:]' '[:lower:]')"
if [ "$fetched_fp" != "$auth_fp" ]; then
  echo "ERROR: transferred cert fingerprint ($fetched_fp) does not match expected Anchor fingerprint ($auth_fp)" >&2
  exit 1
fi

need_cert_update=1
if [ -f "$tls_dir/deskflow.pem" ]; then
  local_fp="INVALID"
  if probe_out="$(openssl x509 -in "$tls_dir/deskflow.pem" -noout -fingerprint -sha256 2>&1)"; then
    local_fp="$(echo "$probe_out" | cut -d= -f2 | tr -d ':' | tr '[:upper:]' '[:lower:]')"
  fi
  if [ "$local_fp" = "$auth_fp" ]; then
    need_cert_update=0
  else
    ts="$(date -u +%Y%m%dT%H%M%SZ)"
    bak_path="$bak_dir/deskflow.pem.drifted-${ts}.bak"
    if [ -e "$bak_path" ]; then
      bak_path="$(mktemp "$bak_dir/deskflow.pem.drifted-${ts}.XXXXXX.bak")"
    fi
    cp -f "$tls_dir/deskflow.pem" "$bak_path"
    chmod 600 "$bak_path"
    echo "DRIFT_REPAIRED: backed up drifted cert ($local_fp) to $bak_path"
  fi
fi

if [ "$need_cert_update" -eq 1 ]; then
  mv -f "$tmp_pem" "$tls_dir/deskflow.pem"
  chmod 600 "$tls_dir/deskflow.pem"
else
  chmod 600 "$tls_dir/deskflow.pem"
  rm -f "$tmp_pem"
fi

expected_pin="v2:sha256:${auth_fp}"
for tf in trusted-servers trusted-clients; do
  current_pin=""
  if [ -f "$tls_dir/$tf" ]; then
    current_pin="$(tr -d '[:space:]' < "$tls_dir/$tf")"
  fi
  if [ "$current_pin" != "$expected_pin" ]; then
    tmp_pin="$(mktemp "$tls_dir/.${tf}.XXXXXX")"
    printf '%s\n' "$expected_pin" > "$tmp_pin"
    chmod 600 "$tmp_pin"
    mv -f "$tmp_pin" "$tls_dir/$tf"
  else
    chmod 600 "$tls_dir/$tf"
  fi
done
echo "TLS_OK: $auth_fp"
TLS_REMOTE_EOF
)"

  local sync_out=""
  if ! sync_out="$(ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$target" "bash -c $(printf %q "$remote_script") -- $(printf %q "$auth_fp")" < "$tls_cert" 2>&1)"; then
    knot_log_warn "Notice: Failed to sync Deskflow TLS trust to '$target': $sync_out"
    return 1
  fi
  if echo "$sync_out" | grep -q "DRIFT_REPAIRED:"; then
    knot_log_warn "$target: $(echo "$sync_out" | grep 'DRIFT_REPAIRED:')"
  else
    knot_log_ok "Verified Deskflow TLS cert and trust pins on '$target' (${auth_fp:0:12}...)."
  fi
  return 0
}

swarm_sync_anchor_push() {
  local target="$1"
  local active_swarm="$2"
  local nodes_dir="$3"
  local topo_file="$4"
  local swarm_conf="$5"
  local dev_mode="${6:-0}"
  local force_prod="${7:-0}"

  knot_log_info "Pushing swarm configuration to Strand '$target'..."

  # Check for remote install type if running in production mode
  if [ "$dev_mode" -eq 0 ]; then
    local is_remote_dev=0
    local probe_dev=""
    if probe_dev="$(ssh -o BatchMode=yes -o ConnectTimeout=4 "$target" '
      if [ -f "$HOME/.config/knot/install_type" ]; then
        grep -q "^dev$" "$HOME/.config/knot/install_type"
      elif [ -d "$HOME/Dev/knot-mesh/.git" ] || [ -d "$HOME/knot-mesh/.git" ]; then
        exit 0
      else
        exit 1
      fi
    ' 2>&1)"; then
      is_remote_dev=1
    fi

    if [ "$is_remote_dev" -eq 1 ] && [ "$force_prod" -eq 0 ]; then
      knot_log_warn "Strand '$target' is running a DEVELOPMENT installation. Skipping production code/config push to protect dev worktree."
      local dev_home
      dev_home="$(knot_detect_user_home)"
      local dev_tls_cert="$dev_home/.config/Deskflow/tls/deskflow.pem"
      if ! swarm_sync_push_tls_cert "$target" "$dev_tls_cert"; then
        knot_log_warn "Deskflow TLS trust sync failed for dev Strand '$target'."
        echo -e "  (Use 'knot sync --dev $target' or pass --force-prod to override)"
        return 1
      fi
      echo -e "  (Synced Deskflow TLS trust only; use 'knot sync --dev $target' for dev sync or pass --force-prod to override)"
      return 0
    fi
  fi

  # 1. Connectivity probe
  local probe_out=""
  if ! probe_out="$(ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$target" "echo ok" 2>&1)"; then
    knot_log_err "Target Strand '$target' is unreachable over SSH: $probe_out"
    return 1
  fi

  # 2. Ensure remote directories exist
  local mkdir_out=""
  if ! mkdir_out="$(ssh -o BatchMode=yes -o ConnectTimeout=5 "$target" "mkdir -p \$HOME/.config/knot/swarms/${active_swarm}/nodes \$HOME/.local/state/knot \$HOME/.config/Deskflow/tls" 2>&1)"; then
    knot_log_err "Failed to create remote swarm directories on '$target': $mkdir_out"
    return 1
  fi

  # 3. Check for remote rsync support
  local has_rsync=0
  if ssh -o BatchMode=yes -o ConnectTimeout=5 "$target" "command -v rsync >/dev/null" 2>&1; then
    has_rsync=1
  fi

  # 4. Transfer swarm profile, node manifests, topology.json, and Deskflow TLS cert
  local home
  home="$(knot_detect_user_home)"
  local tls_cert="$home/.config/Deskflow/tls/deskflow.pem"

  if [ "$has_rsync" -eq 1 ]; then
    local rsync_err=""
    if ! rsync_err="$(rsync -az --delete -e "ssh -o BatchMode=yes -o ConnectTimeout=5" "$nodes_dir/" "${target}:.config/knot/swarms/${active_swarm}/nodes/" 2>&1)"; then
      knot_log_err "Failed to rsync node manifests to '$target': $rsync_err"
      return 1
    fi

    if [ -n "$topo_file" ] && [ -r "$topo_file" ]; then
      if ! rsync_err="$(rsync -az -e "ssh -o BatchMode=yes -o ConnectTimeout=5" "$topo_file" "${target}:.config/knot/swarms/${active_swarm}/topology.json" 2>&1)"; then
        knot_log_err "Failed to rsync topology.json to '$target': $rsync_err"
        return 1
      fi
    fi

    if [ -n "$swarm_conf" ] && [ -r "$swarm_conf" ]; then
      if ! rsync_err="$(rsync -az -e "ssh -o BatchMode=yes -o ConnectTimeout=5" "$swarm_conf" "${target}:.config/knot/swarms/${active_swarm}/swarm.conf" 2>&1)"; then
        knot_log_err "Failed to rsync swarm.conf to '$target': $rsync_err"
        return 1
      fi
      if ! rsync_err="$(rsync -az -e "ssh -o BatchMode=yes -o ConnectTimeout=5" "$swarm_conf" "${target}:.config/knot/swarms/${active_swarm}.conf" 2>&1)"; then
        knot_log_err "Failed to rsync ${active_swarm}.conf to '$target': $rsync_err"
        return 1
      fi
    fi

    if ! swarm_sync_push_tls_cert "$target" "$tls_cert"; then
      knot_log_warn "Notice: Failed to synchronize Deskflow TLS cert/pins to '$target'."
    fi
  else
    # Streaming tar fallback for systems without rsync (e.g. rog-ally)
    local staging_dir
    staging_dir="$(mktemp -d)"
    mkdir -p "$staging_dir/nodes"
    if [ -d "$nodes_dir" ]; then
      for f in "$nodes_dir"/*; do
        if [ -e "$f" ]; then
          cp -r "$f" "$staging_dir/nodes/"
        fi
      done
    fi
    if [ -n "$topo_file" ] && [ -r "$topo_file" ]; then
      cp "$topo_file" "$staging_dir/topology.json"
    fi
    if [ -n "$swarm_conf" ] && [ -r "$swarm_conf" ]; then
      cp "$swarm_conf" "$staging_dir/swarm.conf"
      cp "$swarm_conf" "$staging_dir/${active_swarm}.conf"
    fi

    local remote_unpack_cmd="
      set -euo pipefail
      target_dir=\"\$HOME/.config/knot/swarms/${active_swarm}\"
      mkdir -p \"\$target_dir\"
      stage_dir=\"\$(mktemp -d \"\$target_dir/.stage.XXXXXX\")\"
      if tar -xzf - -C \"\$stage_dir\"; then
        if [ -d \"\$stage_dir/nodes\" ]; then
          rm -rf \"\$target_dir/nodes.stale\"
          if [ -d \"\$target_dir/nodes\" ]; then
            mv \"\$target_dir/nodes\" \"\$target_dir/nodes.stale\"
          fi
          mv \"\$stage_dir/nodes\" \"\$target_dir/nodes\"
          rm -rf \"\$target_dir/nodes.stale\"
        fi
        for f in \"\$stage_dir\"/*; do
          if [ -e \"\$f\" ]; then
            cp -f \"\$f\" \"\$target_dir/\"
          fi
        done
        rm -rf \"\$stage_dir\"
      else
        rm -rf \"\$stage_dir\"
        exit 1
      fi"

    local tar_err=""
    if ! tar_err="$(tar -czf - -C "$staging_dir" . | ssh -o BatchMode=yes -o ConnectTimeout=5 "$target" "$remote_unpack_cmd" 2>&1)"; then
      rm -rf "$staging_dir"
      knot_log_err "Failed to stream swarm archive to '$target': $tar_err"
      return 1
    fi
    rm -rf "$staging_dir"

    if ! swarm_sync_push_tls_cert "$target" "$tls_cert"; then
      knot_log_warn "Notice: Failed to synchronize Deskflow TLS cert/pins to '$target'."
    fi
  fi

  # 5. Remote system-wide profile and active swarm state configuration
  local state_err=""
  if ! state_err="$(ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$target" "
    if sudo -n true 2>&1; then
      sudo mkdir -p /etc/knot/swarms.d /run/knot
      sudo cp -f \$HOME/.config/knot/swarms/${active_swarm}/swarm.conf /etc/knot/swarms.d/${active_swarm}.conf
      echo '${active_swarm}' | sudo tee /run/knot/active_swarm >/dev/null
    fi
    echo '${active_swarm}' > \$HOME/.local/state/knot/active_swarm
  " 2>&1)"; then
    knot_log_warn "Notice: Remote system state update on $target: $state_err"
  fi

  # 6. Synchronize updated Knot CLI scripts to remote installation if found (production only)
  if [ "$dev_mode" -eq 0 ]; then
    local remote_bin=""
    if remote_bin="$(ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$target" "readlink -f \$(which knot 2>&1) 2>&1")"; then
      if [ -n "$remote_bin" ] && [[ "$remote_bin" =~ ^/ ]] && [[ "$remote_bin" =~ /knot$ ]]; then
        local remote_knot_root
        remote_knot_root="$(dirname "$(dirname "$remote_bin")")"
        if [ -d "$KNOT_ROOT/bin" ] && [ -d "$KNOT_ROOT/core" ]; then
          ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$target" "mkdir -p \"\$HOME/.local/share/knot-mesh\" \"$remote_knot_root/bin\" \"$remote_knot_root/core\"" 2>&1
          if [ "$has_rsync" -eq 1 ]; then
            rsync -az -e "ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new" "$KNOT_ROOT/bin/" "${target}:${remote_knot_root}/bin/" 2>&1
            rsync -az -e "ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new" "$KNOT_ROOT/core/" "${target}:${remote_knot_root}/core/" 2>&1
          else
            tar -czf - -C "$KNOT_ROOT" bin core | ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$target" "tar -xzf - -C \"$remote_knot_root\"" 2>&1
          fi
        fi
      fi
    fi
  fi

  # 7. Dispatch remote knot sync on the Strand to recompile client Deskflow config
  knot_log_info "Executing remote knot sync on '$target'..."
  local remote_sync_cmd="export PATH=\"\$HOME/.local/bin:/usr/local/bin:\$PATH\"; knot sync"
  if [ "$dev_mode" -eq 1 ]; then
    remote_sync_cmd="$remote_sync_cmd --dev"
  elif [ "$force_prod" -eq 1 ]; then
    remote_sync_cmd="$remote_sync_cmd --force-prod"
  fi

  local remote_sync_out=""
  if ! remote_sync_out="$(ssh -o BatchMode=yes -o ConnectTimeout=20 -o StrictHostKeyChecking=accept-new "$target" "bash -lc $(printf %q "$remote_sync_cmd")" 2>&1)"; then
    knot_log_err "Remote knot sync failed on '$target': $remote_sync_out"
    return 1
  fi
  echo "$remote_sync_out"

  # 8. Synchronize terminfo definitions if missing
  swarm_sync_terminfo "$target"

  # 9. Reload auxiliary daemons if currently active
  local reload_err=""
  if ! reload_err="$(ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$target" "
    if systemctl --user is-active knot-stripd.service 2>&1 | grep -q '^active'; then
      systemctl --user try-restart knot-stripd.service 2>&1
    fi
    if sudo -n systemctl is-active knot-guard.service 2>&1 | grep -q '^active'; then
      sudo -n systemctl try-restart knot-guard.service 2>&1
    fi
  " 2>&1)"; then
    knot_log_warn "Notice: Daemon reload on $target: $reload_err"
  fi

  knot_log_ok "Swarm synchronization complete for Strand '$target'."
  return 0
}

swarm_sync_strand_pull() {
  local user_home
  user_home="$(knot_detect_user_home)"
  local active_swarm
  active_swarm="$(knot_get_active_swarm)"

  knot_log_info "Synchronizing Strand configuration from active Anchor ($active_swarm)..."

  local anchor_id="desktop"
  local anchor_host="desktop"
  if knot_load_swarm_profile "$active_swarm"; then
    anchor_id="${ANCHOR_ID:-desktop}"
    anchor_host="${ANCHOR_HOST:-desktop}"
  fi

  local target_swarm_dir="$user_home/.config/knot/swarms/${active_swarm}"
  mkdir -p "$target_swarm_dir/nodes" "$user_home/.local/state/knot"

  local pulled=0

  # 1. Attempt to pull from Anchor via SSH
  for candidate in "$anchor_id" "$anchor_host"; do
    [ -n "$candidate" ] || continue
    local check_out=""
    if check_out="$(ssh -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=accept-new "$candidate" "echo ok" 2>&1)" && [ "$check_out" = "ok" ]; then
      local remote_home
      if remote_home="$(ssh -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=accept-new "$candidate" 'echo $HOME' 2>&1)" && [ -n "$remote_home" ]; then
        local remote_swarm_dir="$remote_home/.config/knot/swarms/${active_swarm}"
        local stage_dir
        stage_dir="$(mktemp -d "$target_swarm_dir/.stage.XXXXXX")"
        local stream_err=""
        if stream_err="$(ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$candidate" "tar -czf - -C \"$remote_swarm_dir\" topology.json swarm.conf nodes 2>&1" | tar -xzf - -C "$stage_dir" 2>&1)"; then
          pulled=1
          if [ -d "$stage_dir/nodes" ]; then
            rm -rf "$target_swarm_dir/nodes.stale"
            if [ -d "$target_swarm_dir/nodes" ]; then
              mv "$target_swarm_dir/nodes" "$target_swarm_dir/nodes.stale"
            fi
            mv "$stage_dir/nodes" "$target_swarm_dir/nodes"
            rm -rf "$target_swarm_dir/nodes.stale"
          fi
          for f in topology.json swarm.conf; do
            if [ -f "$stage_dir/$f" ]; then
              cp -f "$stage_dir/$f" "$target_swarm_dir/$f"
            fi
          done
          rm -rf "$stage_dir"
          knot_log_ok "Successfully pulled latest swarm topology and manifests from Anchor ($candidate) via SSH."
          break
        else
          rm -rf "$stage_dir"
          knot_log_warn "Notice: SSH archive pull from $candidate failed: $stream_err"
        fi
      fi
    fi
  done

  # 2. If SSH pull did not succeed, check if cached local configuration exists
  if [ "$pulled" -eq 0 ]; then
    if [ -f "$target_swarm_dir/topology.json" ] && [ -d "$target_swarm_dir/nodes" ]; then
      knot_log_warn "Notice: Anchor unreachable over SSH; utilizing existing local swarm profile and topology."
    else
      knot_log_err "Failed to synchronize swarm profile from Anchor ($anchor_host) over SSH and no local profile found."
      return 1
    fi
  fi

  # 4. Reconcile swarm.conf and system drop-in if sudo is permitted
  if [ -f "$target_swarm_dir/swarm.conf" ]; then
    cp -f "$target_swarm_dir/swarm.conf" "$user_home/.config/knot/swarms/${active_swarm}.conf"
    if sudo -n true 2>&1; then
      sudo mkdir -p /etc/knot/swarms.d
      sudo cp -f "$target_swarm_dir/swarm.conf" "/etc/knot/swarms.d/${active_swarm}.conf"
    fi
  fi

  # 5. Set active swarm state
  knot_set_active_swarm "$active_swarm"

  # 6. Apply local mesh and Deskflow client configurations
  knot_log_info "Synchronizing local Strand mesh and Deskflow client..."
  ssh_sync_authorized_keys
  ssh_sync_client_config
  deskflow_configure
  kdeconnect_sync_mesh
  swarm_sync_export_agyis_fleet --if-exists

  knot_log_ok "Strand mesh synchronization complete."
  return 0
}

# ------------------------------------------------------------------------------
# Ecosystem Bridge: Non-destructive export into ~/.config/agyis/fleet.json
# ------------------------------------------------------------------------------
swarm_sync_export_agyis_fleet() {
  local if_exists=0
  local prune_alias=""
  local rename_old=""
  local rename_new=""

  while [ $# -gt 0 ]; do
    case "$1" in
      --if-exists)
        if_exists=1
        shift
        ;;
      --prune)
        prune_alias="${2:-}"
        shift 2
        ;;
      --rename)
        rename_old="${2:-}"
        rename_new="${3:-}"
        shift 3
        ;;
      -h|--help)
        echo "Usage: knot fleet-sync [--if-exists]"
        echo "Export and merge active Knot swarm nodes into ~/.config/agyis/fleet.json."
        return 0
        ;;
      *)
        shift
        ;;
    esac
  done

  local user_home
  user_home="$(knot_detect_user_home)"
  local fleet_path="${AGYIS_FLEET_MANIFEST:-$user_home/.config/agyis/fleet.json}"

  if [ "$if_exists" -eq 1 ] && [ ! -f "$fleet_path" ]; then
    return 0
  fi

  local nodes_dir=""
  if ! nodes_dir="$(knot_get_nodes_dir)"; then
    if [ "$if_exists" -eq 1 ]; then
      return 0
    fi
    knot_log_err "No active Knot swarm nodes directory found for fleet export."
    return 1
  fi

  local active_swarm my_node_id my_host anchor_id=""
  active_swarm="$(knot_get_active_swarm)"
  my_node_id="$(knot_detect_node_id)"
  my_host="$(knot_detect_hostname)"
  if knot_load_swarm_profile "$active_swarm"; then
    anchor_id="${ANCHOR_ID:-}"
  fi

  python3 - "$nodes_dir" "$fleet_path" "$anchor_id" "$my_node_id" "$my_host" "$prune_alias" "$rename_old" "$rename_new" << 'PY_FLEET_EOF'
import datetime, glob, json, os, sys, tempfile

nodes_dir, fleet_path, anchor_id, my_node_id, my_host, prune_alias, rename_old, rename_new = sys.argv[1:9]
valid_roles = {"anchor", "compute", "handheld", "worker"}

existing = {}
if os.path.isfile(fleet_path):
    with open(fleet_path, "r", encoding="utf-8") as f:
        loaded = json.load(f)
    if not isinstance(loaded, dict):
        raise ValueError(f"Expected JSON object in {fleet_path}")
    existing = loaded

existing_nodes = {}
preserved_order = []
for entry in existing.get("nodes", []):
    if isinstance(entry, dict) and entry.get("alias"):
        a = str(entry["alias"])
        existing_nodes[a] = dict(entry)
        preserved_order.append(a)

if rename_old and rename_new and rename_old in existing_nodes and rename_new not in existing_nodes:
    migrated = dict(existing_nodes.pop(rename_old))
    migrated["alias"] = rename_new
    if migrated.get("ssh_host") == rename_old:
        migrated["ssh_host"] = rename_new
    existing_nodes[rename_new] = migrated
    preserved_order = [rename_new if a == rename_old else a for a in preserved_order]

if prune_alias and prune_alias in existing_nodes:
    existing_nodes.pop(prune_alias, None)
    preserved_order = [a for a in preserved_order if a != prune_alias]

knot_nodes = {}
manifest_anchor = ""
manifests = []
for mf in sorted(glob.glob(os.path.join(nodes_dir, "*.json"))):
    with open(mf, "r", encoding="utf-8") as f:
        m = json.load(f)
    if not isinstance(m, dict):
        continue
    alias = str(m.get("id") or os.path.splitext(os.path.basename(mf))[0])
    if str(m.get("role") or "").lower() == "anchor" and not manifest_anchor:
        manifest_anchor = alias
    manifests.append((alias, m))

manifest_aliases = {a for a, _ in manifests}
if manifest_anchor:
    detected_anchor = manifest_anchor
elif anchor_id and anchor_id in manifest_aliases:
    detected_anchor = anchor_id
else:
    detected_anchor = anchor_id

for alias, m in manifests:
    hostname = str(m.get("hostname") or alias)
    raw_role = str(m.get("role") or "").lower()
    prev = existing_nodes.get(alias, {})
    caps = m.get("capabilities") if isinstance(m.get("capabilities"), dict) else {}

    if raw_role == "anchor" or (detected_anchor and alias == detected_anchor):
        role = "anchor"
    elif prev.get("role") in valid_roles and prev.get("role") != "anchor":
        role = prev["role"]
    elif raw_role in valid_roles:
        role = raw_role
    elif any(k in f"{alias} {hostname}".lower() for k in ("handheld", "deck", "ally", "rog", "steam")):
        role = "handheld"
    elif caps.get("gpu") or caps.get("cuda"):
        role = "compute"
    else:
        role = "worker"

    if isinstance(prev.get("hardware_tags"), list):
        hw_tags = list(prev["hardware_tags"])
    else:
        hw_tags = []
        for t in (m.get("hardware_tags") or m.get("tags") or []):
            if isinstance(t, str) and t not in hw_tags:
                hw_tags.append(t)
        if m.get("arch") and str(m["arch"]) not in hw_tags:
            hw_tags.append(str(m["arch"]))
        for cap_k in ("gpu", "cuda", "battery"):
            if caps.get(cap_k) and cap_k not in hw_tags:
                hw_tags.append(cap_k)

    merged = dict(prev)
    merged["alias"] = alias
    merged["ssh_host"] = str(prev.get("ssh_host") or alias)
    merged["role"] = role
    merged["hardware_tags"] = hw_tags
    merged["repo_roots"] = list(prev["repo_roots"]) if isinstance(prev.get("repo_roots"), list) else []
    merged["enabled"] = bool(prev["enabled"]) if "enabled" in prev else True
    merged["is_local"] = bool(alias == my_node_id or hostname == my_host or alias == my_host)
    knot_nodes[alias] = merged

final_nodes = []
seen = set()
for a in preserved_order:
    if a in knot_nodes:
        final_nodes.append(knot_nodes[a])
        seen.add(a)
    elif a in existing_nodes:
        final_nodes.append(existing_nodes[a])
        seen.add(a)
for a, entry in knot_nodes.items():
    if a not in seen:
        final_nodes.append(entry)

out = dict(existing)
out["schema_version"] = existing.get("schema_version", 1)
out["anchor"] = detected_anchor or existing.get("anchor") or (final_nodes[0]["alias"] if final_nodes else "")
out["updated_at"] = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
out["nodes"] = final_nodes
out["virtual_targets"] = existing["virtual_targets"] if isinstance(existing.get("virtual_targets"), list) else []

parent_dir = os.path.dirname(os.path.abspath(fleet_path))
os.makedirs(parent_dir, exist_ok=True)
fd, tmp_path = tempfile.mkstemp(dir=parent_dir, prefix=".fleet.json.", suffix=".tmp")
try:
    with os.fdopen(fd, "w", encoding="utf-8") as tmp_f:
        json.dump(out, tmp_f, indent=2)
        tmp_f.write("\n")
        tmp_f.flush()
        os.fsync(tmp_f.fileno())
    os.chmod(tmp_path, 0o600)
    os.replace(tmp_path, fleet_path)
except Exception:
    if os.path.exists(tmp_path):
        os.remove(tmp_path)
    raise
PY_FLEET_EOF

  knot_log_ok "Synchronized agyis fleet manifest ($fleet_path)."
  return 0
}

# Prune symlinks in skills_dir pointing into runtime/skills/ that are dangling or lack SKILL.md
swarm_sync_prune_stale_skills() {
  local skills_dir="$1"
  local repo_root="${2:-$KNOT_ROOT}"

  [ -d "$skills_dir" ] || return 0
  local link=""
  for link in "$skills_dir"/*; do
    [ -L "$link" ] || continue
    if [ ! -f "$link/SKILL.md" ]; then
      local link_target=""
      link_target="$(readlink "$link")"
      case "$link_target" in
        "$repo_root/runtime/skills/"*|*"/runtime/skills/"*)
          rm -f "$link"
          knot_log_info "Pruned stale skill symlink: $(basename "$link")"
          ;;
      esac
    fi
  done
}

# Remove legacy council_hook.py entries from ~/.gemini/config/hooks.json (deleting the file if empty)
swarm_sync_cleanup_legacy_hooks() {
  local user_home="$1"
  local hooks_path="$user_home/.gemini/config/hooks.json"

  [ -f "$hooks_path" ] || return 0
  python3 - "$hooks_path" << 'PY_HOOKS_EOF'
import json, os, sys

hooks_path = sys.argv[1]
try:
    with open(hooks_path, "r", encoding="utf-8") as f:
        hdata = json.load(f)
    if isinstance(hdata, dict):
        legacy_keys = [k for k, v in hdata.items() if "council_hook.py" in json.dumps(v)]
        if legacy_keys:
            for k in legacy_keys:
                del hdata[k]
            if not hdata:
                os.remove(hooks_path)
            else:
                with open(hooks_path, "w", encoding="utf-8") as f:
                    json.dump(hdata, f, indent=2)
except (OSError, ValueError) as _err:
    sys.stderr.write(f"Notice: [swarm_sync] Failed inspecting {hooks_path}: {_err}\n")
PY_HOOKS_EOF
}

# Heals development configuration drift on the local node
swarm_sync_dev_heal_local() {
  local knot_root="$KNOT_ROOT"
  local home
  home="$(knot_detect_user_home)"

  knot_log_info "Healing development environment drift locally..."

  # 1. Set explicit installation type marker to dev
  mkdir -p "$home/.config/knot"
  echo "dev" > "$home/.config/knot/install_type"

  # 2. Binary symlinks: ensure ~/.local/bin/* point to active repo
  mkdir -p "$home/.local/bin"
  for b in "$knot_root/bin/"*; do
    [ -f "$b" ] || continue
    ln -sf "$b" "$home/.local/bin/$(basename "$b")"
    chmod +x "$b"
  done

  # 3. Global Antigravity skills symlinks and dangling link pruning
  mkdir -p "$home/.gemini/config/skills"
  if [ -d "$knot_root/runtime/skills" ]; then
    for s in "$knot_root/runtime/skills"/*; do
      [ -f "$s/SKILL.md" ] || continue
      s_name="$(basename "$s")"
      ln -sfn "$s" "$home/.gemini/config/skills/$s_name"
    done
  fi
  swarm_sync_prune_stale_skills "$home/.gemini/config/skills" "$knot_root"

  # 4. Clean up legacy council_hook.py entries in ~/.gemini/config/hooks.json
  swarm_sync_cleanup_legacy_hooks "$home"

  # 5. Antigravity settings auto-healing
  python3 - << 'PY_EOF'
import json, os, sys

home = os.path.expanduser("~")
p1 = os.path.join(home, ".gemini/config/config.json")
p2 = os.path.join(home, ".gemini/antigravity-cli/settings.json")

if os.path.exists(p1):
    try:
        with open(p1, "r") as f:
            d = json.load(f)
        u = d.setdefault("userSettings", {})
        u["useAiCredits"] = False
        u["useG1Credits"] = False
        u["themeMode"] = "THEME_MODE_DARK"
        with open(p1, "w") as f:
            json.dump(d, f, indent=2)
    except Exception as _err:
        sys.stderr.write(f"Notice: [swarm_sync] Failed updating {p1}: {_err}\n")

if os.path.exists(p2):
    try:
        with open(p2, "r") as f:
            d = json.load(f)
        d["useAiCredits"] = False
        d["useG1Credits"] = False
        d["accepted_latest_terms_of_service"] = True
        d["theme"] = "dark"
        d["theme_mode"] = "THEME_MODE_DARK"
        with open(p2, "w") as f:
            json.dump(d, f, indent=2)
    except Exception as _err:
        sys.stderr.write(f"Notice: [swarm_sync] Failed updating {p2}: {_err}\n")
PY_EOF

  knot_log_ok "Local development environment and Antigravity customizations healed."
  return 0
}

# Heals development configuration drift remotely on a specific strand
swarm_sync_dev_heal_remote() {
  local target="$1"
  knot_log_info "Healing development environment drift on Strand '$target'..."

  if ! ssh -o BatchMode=yes -o ConnectTimeout=4 "$target" "true" 2>&1; then
    knot_log_warn "Strand '$target' is unreachable over SSH. Skipping dev healing."
    return 1
  fi

  local remote_cmd='
    set -euo pipefail
    DEV_DIR=""
    for cand in "$HOME/Dev/knot-mesh" "$HOME/knot-mesh" "$HOME/.local/share/knot-mesh"; do
      if [ -d "$cand/.git" ]; then
        DEV_DIR="$cand"
        break
      fi
    done

    if [ -z "$DEV_DIR" ]; then
      echo "ERROR: No knot-mesh git repository found on target node."
      exit 1
    fi

    mkdir -p "$HOME/.config/knot" "$HOME/.local/bin" "$HOME/.gemini/config/skills"
    echo "dev" > "$HOME/.config/knot/install_type"

    for b in "$DEV_DIR/bin/"*; do
      [ -f "$b" ] || continue
      ln -sf "$b" "$HOME/.local/bin/$(basename "$b")"
      chmod +x "$b"
    done

    if [ -d "$DEV_DIR/runtime/skills" ]; then
      for s in "$DEV_DIR/runtime/skills"/*; do
        [ -f "$s/SKILL.md" ] || continue
        s_name="$(basename "$s")"
        ln -sfn "$s" "$HOME/.gemini/config/skills/$s_name"
      done
    fi

    for link in "$HOME/.gemini/config/skills"/*; do
      [ -L "$link" ] || continue
      if [ ! -f "$link/SKILL.md" ]; then
        link_target="$(readlink "$link")"
        case "$link_target" in
          "$DEV_DIR/runtime/skills/"*|*"/runtime/skills/"*)
            rm -f "$link"
            echo "  [✓] Pruned stale skill symlink: $(basename "$link")"
            ;;
        esac
      fi
    done

    python3 - << "PY_INNER"
import json, os, sys
home = os.path.expanduser("~")
hooks_path = os.path.join(home, ".gemini/config/hooks.json")
if os.path.isfile(hooks_path):
    try:
        with open(hooks_path, "r", encoding="utf-8") as f:
            hdata = json.load(f)
        if isinstance(hdata, dict):
            legacy_keys = [k for k, v in hdata.items() if "council_hook.py" in json.dumps(v)]
            if legacy_keys:
                for k in legacy_keys:
                    del hdata[k]
                if not hdata:
                    os.remove(hooks_path)
                else:
                    with open(hooks_path, "w", encoding="utf-8") as f:
                        json.dump(hdata, f, indent=2)
    except (OSError, ValueError) as _err:
        sys.stderr.write(f"Notice: [swarm_sync] Failed inspecting remote {hooks_path}: {_err}\n")
p1 = os.path.join(home, ".gemini/config/config.json")
p2 = os.path.join(home, ".gemini/antigravity-cli/settings.json")
for p in [p1, p2]:
    if os.path.exists(p):
        try:
            with open(p, "r") as f: d = json.load(f)
            if "userSettings" in d:
                d["userSettings"].update({"useAiCredits": False, "useG1Credits": False, "themeMode": "THEME_MODE_DARK"})
            else:
                d.update({"useAiCredits": False, "useG1Credits": False, "accepted_latest_terms_of_service": True, "theme": "dark", "theme_mode": "THEME_MODE_DARK"})
            with open(p, "w") as f: json.dump(d, f, indent=2)
        except Exception as _err:
            sys.stderr.write(f"Notice: [swarm_sync] Failed updating remote {p}: {_err}\n")
PY_INNER
    echo "OK: $DEV_DIR"
  '

  local heal_out=""
  if heal_out="$(ssh -o BatchMode=yes -o ConnectTimeout=5 "$target" "bash -lc $(printf %q "$remote_cmd")" 2>&1)"; then
    knot_log_ok "Strand '$target' dev environment healed ($heal_out)."
    return 0
  else
    knot_log_err "Failed to heal dev environment on '$target': $heal_out"
    return 1
  fi
}

# Master development synchronization entrypoint
swarm_sync_dev() {
  local target="${1:-}"
  local force="${2:-0}"

  knot_enforce_lockout "dev" "knot sync" "$force" || return 1

  swarm_sync_dev_heal_local

  local active_swarm
  active_swarm="$(knot_get_active_swarm)"
  local my_host
  my_host="$(knot_detect_hostname)"
  local is_anchor=0
  if knot_is_anchor; then
    is_anchor=1
  fi

  if [ "$is_anchor" -eq 1 ]; then
    if [ "$target" = "--all" ]; then
      knot_log_info "Synchronizing development mesh across all active Strands..."
      ssh_sync_authorized_keys
      ssh_sync_client_config
      deskflow_configure
      kdeconnect_sync_mesh

      local nodes_dir=""
      if ! nodes_dir="$(knot_get_nodes_dir)"; then
        knot_log_err "No nodes directory found for active swarm '$active_swarm'"
        return 1
      fi

      local topo_file=""
      local user_home
      user_home="$(knot_detect_user_home)"
      if [ -r "$user_home/.config/knot/swarms/${active_swarm}/topology.json" ]; then
        topo_file="$user_home/.config/knot/swarms/${active_swarm}/topology.json"
      fi

      local swarm_conf=""
      if [ -r "$user_home/.config/knot/swarms/${active_swarm}/swarm.conf" ]; then
        swarm_conf="$user_home/.config/knot/swarms/${active_swarm}/swarm.conf"
      fi

      local sync_count=0
      local sync_failures=0
      local strands_meta="" s_rc=0
      strands_meta="$(python3 -c "
import json, os, sys, glob
nodes_dir = sys.argv[1]
m_host = sys.argv[2]
res = []
for mf in sorted(glob.glob(os.path.join(nodes_dir, '*.json'))):
    try:
        with open(mf, 'r', encoding='utf-8') as f:
            d = json.load(f)
        if isinstance(d, dict):
            nid = d.get('id') or os.path.splitext(os.path.basename(mf))[0]
            role = d.get('role') or 'strand'
            if role != 'anchor' and nid != m_host:
                res.append(nid)
    except (OSError, ValueError):
        continue
print('\n'.join(res))
" "$nodes_dir" "$my_host" 2>&1)" || s_rc=$?
      if [ $s_rc -eq 0 ] && [ -n "$strands_meta" ]; then
        local -a strand_ids=()
        mapfile -t strand_ids <<< "$strands_meta"
        local id
        for id in "${strand_ids[@]}"; do
          [ -n "$id" ] || continue

          # Probe remote install type
          local r_type=""
          if ! r_type="$(ssh -n -o BatchMode=yes -o ConnectTimeout=4 "$id" '
            if [ -f "$HOME/.config/knot/install_type" ]; then
              tr -d "[:space:]" < "$HOME/.config/knot/install_type"
            elif [ -d "$HOME/Dev/knot-mesh/.git" ] || [ -d "$HOME/knot-mesh/.git" ]; then
              echo "dev"
            else
              echo "prod"
            fi
          ' 2>&1)"; then
            knot_log_warn "Notice: Unable to probe install type on '$id': $r_type"
            r_type="unknown"
          fi

          if [ "$r_type" = "prod" ] && [ "$force" -eq 0 ]; then
            knot_log_warn "Strand '$id' is a PRODUCTION installation. Skipping dev drift healing (use --force-dev to override)."
            if swarm_sync_anchor_push "$id" "$active_swarm" "$nodes_dir" "$topo_file" "$swarm_conf" 0 1; then
              sync_count=$((sync_count + 1))
            else
              knot_log_err "Failed to synchronize production Strand '$id' (continuing with remaining strands)."
              sync_failures=$((sync_failures + 1))
            fi
            continue
          fi

          if ! swarm_sync_dev_heal_remote "$id"; then
            knot_log_err "Failed to heal development repo on Strand '$id' (continuing with remaining strands)."
            sync_failures=$((sync_failures + 1))
            continue
          fi
          if swarm_sync_anchor_push "$id" "$active_swarm" "$nodes_dir" "$topo_file" "$swarm_conf" 1; then
            sync_count=$((sync_count + 1))
          else
            knot_log_err "Failed to synchronize development Strand '$id' (continuing with remaining strands)."
            sync_failures=$((sync_failures + 1))
          fi
        done
      fi
      if [ "$sync_failures" -gt 0 ]; then
        knot_log_warn "Mesh-wide development synchronization completed with $sync_failures failure(s) ($sync_count Strands updated and healed)."
        return 1
      fi
      knot_log_ok "Mesh-wide development synchronization complete ($sync_count Strands updated and healed)."
    elif [ -n "$target" ] && [ "$target" != "$my_host" ] && [ "$target" != "local" ] && [ "$target" != "localhost" ]; then
      local r_type=""
      if ! r_type="$(ssh -o BatchMode=yes -o ConnectTimeout=4 "$target" '
        if [ -f "$HOME/.config/knot/install_type" ]; then
          tr -d "[:space:]" < "$HOME/.config/knot/install_type"
        elif [ -d "$HOME/Dev/knot-mesh/.git" ] || [ -d "$HOME/knot-mesh/.git" ]; then
          echo "dev"
        else
          echo "prod"
        fi
      ' 2>&1)"; then
        knot_log_warn "Notice: Unable to probe install type on '$target': $r_type"
        r_type="unknown"
      fi

      if [ "$r_type" = "prod" ] && [ "$force" -eq 0 ]; then
        knot_log_err "Strand '$target' is a PRODUCTION installation. Skipping dev sync (use --force-dev to override)."
        return 1
      fi

      swarm_sync_dev_heal_remote "$target"
      local nodes_dir=""
      if nodes_dir="$(knot_get_nodes_dir)"; then
        local user_home
        user_home="$(knot_detect_user_home)"
        local topo_file="$user_home/.config/knot/swarms/${active_swarm}/topology.json"
        local swarm_conf="$user_home/.config/knot/swarms/${active_swarm}/swarm.conf"
        swarm_sync_anchor_push "$target" "$active_swarm" "$nodes_dir" "$topo_file" "$swarm_conf" 1
      fi
      knot_log_ok "Development synchronization to Strand '$target' complete."
    else
      ssh_sync_authorized_keys
      ssh_sync_client_config
      deskflow_configure
      kdeconnect_sync_mesh
      knot_log_ok "Local Anchor development configuration synchronized."
    fi
  else
    swarm_sync_strand_pull
  fi

  swarm_sync_export_agyis_fleet --if-exists
  return 0
}

# ------------------------------------------------------------------------------
# Pacman Mirrorlist Synchronization (Issue #79)
# ------------------------------------------------------------------------------
swarm_sync_mirrors() {
  local target="${1:-}"
  local mirrorlist_src="${KNOT_PACMAN_MIRRORLIST:-/etc/pacman.d/mirrorlist}"

  if [ ! -r "$mirrorlist_src" ]; then
    knot_log_err "Local mirrorlist source not found or not readable: $mirrorlist_src"
    return 1
  fi

  local active_swarm
  active_swarm="$(knot_get_active_swarm)"
  local my_host
  my_host="$(knot_detect_hostname)"
  local anchor_id="desktop"
  local anchor_host="desktop"

  if knot_load_swarm_profile "$active_swarm"; then
    anchor_id="${ANCHOR_ID:-desktop}"
    anchor_host="${ANCHOR_HOST:-desktop}"
  fi

  local nodes_to_sync=()
  if [ -n "$target" ] && [ "$target" != "--all" ] && [ "$target" != "all" ]; then
    nodes_to_sync=("$target")
  else
    local nodes_dir=""
    if nodes_dir="$(knot_get_nodes_dir)"; then
      local m_targets="" m_rc=0
      m_targets="$(python3 -c "
import json, os, sys, glob
nodes_dir = sys.argv[1]
a_id = sys.argv[2]
a_host = sys.argv[3]
m_host = sys.argv[4]
res = []
for mf in sorted(glob.glob(os.path.join(nodes_dir, '*.json'))):
    try:
        with open(mf, 'r', encoding='utf-8') as f:
            d = json.load(f)
        if isinstance(d, dict):
            nid = d.get('id') or os.path.splitext(os.path.basename(mf))[0]
            host = d.get('hostname') or ''
            role = d.get('role') or 'strand'
            if nid != a_id and host != a_host and nid != m_host and host != m_host and role != 'anchor':
                res.append(nid)
    except (OSError, ValueError):
        continue
print('\n'.join(res))
" "$nodes_dir" "$anchor_id" "$anchor_host" "$my_host" 2>&1)" || m_rc=$?
      if [ $m_rc -eq 0 ] && [ -n "$m_targets" ]; then
        while IFS= read -r nid; do
          [ -n "$nid" ] || continue
          nodes_to_sync+=("$nid")
        done <<< "$m_targets"
      fi
    fi
  fi

  if [ ${#nodes_to_sync[@]} -eq 0 ]; then
    knot_log_warn "No eligible remote Strands found to synchronize mirrorlist to."
    return 0
  fi

  local sync_success=0
  for node in "${nodes_to_sync[@]}"; do
    knot_log_info "Distributing optimized mirrorlist to Strand '$node'..."
    local ssh_err=""
    if ! ssh_err="$(ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$node" "sudo -n tee /etc/pacman.d/mirrorlist >/dev/null" < "$mirrorlist_src" 2>&1)"; then
      knot_log_err "Failed to push mirrorlist to '$node': $ssh_err"
    else
      knot_log_ok "Mirrorlist synchronized to Strand '$node'."
      sync_success=$((sync_success + 1))
    fi
  done

  if [ $sync_success -eq 0 ]; then
    knot_log_err "Pacman mirrorlist synchronization failed on all strands (0/${#nodes_to_sync[@]} updated)."
    return 1
  elif [ $sync_success -lt ${#nodes_to_sync[@]} ]; then
    knot_log_warn "Pacman mirrorlist synchronization partially completed ($sync_success/${#nodes_to_sync[@]} strands updated)."
    return 1
  else
    knot_log_ok "Pacman mirrorlist synchronization complete ($sync_success/${#nodes_to_sync[@]} strands updated)."
    return 0
  fi
}

# ------------------------------------------------------------------------------
# Automated Terminfo Synchronization (Issue #64)
# ------------------------------------------------------------------------------
swarm_sync_terminfo() {
  local target="${1:-}"
  local cur_term="${TERM:-xterm-256color}"

  # Verify local infocmp availability
  if ! command -v infocmp >/dev/null; then
    knot_log_warn "Notice: infocmp not found on local system. Skipping terminfo sync."
    return 0
  fi

  # Query local terminfo definition
  local terminfo_dump=""
  if ! terminfo_dump="$(infocmp -x "$cur_term" 2>&1)"; then
    knot_log_warn "Notice: Unable to extract local terminfo definition for '$cur_term': $terminfo_dump"
    return 0
  fi

  local active_swarm
  active_swarm="$(knot_get_active_swarm)"
  local my_host
  my_host="$(knot_detect_hostname)"
  local anchor_id="desktop"
  local anchor_host="desktop"

  if knot_load_swarm_profile "$active_swarm"; then
    anchor_id="${ANCHOR_ID:-desktop}"
    anchor_host="${ANCHOR_HOST:-desktop}"
  fi

  local nodes_to_sync=()
  if [ -n "$target" ] && [ "$target" != "--all" ] && [ "$target" != "all" ]; then
    if [ "$target" != "$anchor_id" ] && [ "$target" != "$anchor_host" ] && [ "$target" != "$my_host" ]; then
      nodes_to_sync=("$target")
    fi
  else
    local nodes_dir=""
    if nodes_dir="$(knot_get_nodes_dir)"; then
      local m_targets="" m_rc=0
      m_targets="$(python3 -c "
import json, os, sys, glob
nodes_dir = sys.argv[1]
a_id = sys.argv[2]
a_host = sys.argv[3]
m_host = sys.argv[4]
res = []
for mf in sorted(glob.glob(os.path.join(nodes_dir, '*.json'))):
    try:
        with open(mf, 'r', encoding='utf-8') as f:
            d = json.load(f)
        if isinstance(d, dict):
            nid = d.get('id') or os.path.splitext(os.path.basename(mf))[0]
            host = d.get('hostname') or ''
            role = d.get('role') or 'strand'
            if nid != a_id and host != a_host and nid != m_host and host != m_host and role != 'anchor':
                res.append(nid)
    except (OSError, ValueError):
        continue
print('\n'.join(res))
" "$nodes_dir" "$anchor_id" "$anchor_host" "$my_host" 2>&1)" || m_rc=$?
      if [ $m_rc -eq 0 ] && [ -n "$m_targets" ]; then
        while IFS= read -r nid; do
          [ -n "$nid" ] || continue
          nodes_to_sync+=("$nid")
        done <<< "$m_targets"
      fi
    fi
  fi

  for node in "${nodes_to_sync[@]}"; do
    local probe_out=""
    if ! probe_out="$(ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$node" "infocmp -x '$cur_term' >/dev/null" 2>&1)"; then
      knot_log_info "Terminfo '$cur_term' missing on Strand '$node'; compiling to remote ~/.terminfo..."
      local tic_err=""
      if ! tic_err="$(printf '%s' "$terminfo_dump" | ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "$node" "mkdir -p \$HOME/.terminfo && tic -x -" 2>&1)"; then
        knot_log_warn "Notice: Failed to compile terminfo on '$node': $tic_err"
      else
        knot_log_ok "Terminfo '$cur_term' successfully compiled on Strand '$node'."
      fi
    fi
  done

  return 0
}
