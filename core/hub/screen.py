"""Node manifest lookup, Wayland/SSH screen capture, and D2D host adapters."""

import contextlib
import io
import json
import logging
import os
import re
import shlex
import socket
import sqlite3
import stat
import subprocess
import sys
import threading
import time
from collections import OrderedDict
from typing import Any, Optional

from core.hub.onboarding import REPO_ROOT, get_active_swarm_info

logger = logging.getLogger("knot-hub")

KNOT_ROOT = REPO_ROOT
DEFAULT_DB_PATH = os.path.expanduser("~/.config/knot/hub.db")
REGISTRY_NODES_DIR = os.path.join(KNOT_ROOT, "registry", "nodes")
SCREEN_CACHE_DIR = "/tmp/knot_screens"
SCREEN_CACHE_TTL = 8.0
SCREEN_CACHE_TTL_HI = 1.2
MAX_SCREEN_LOCKS = 64

_node_screen_locks: "OrderedDict[str, threading.Lock]" = OrderedDict()
_screen_locks_mutex = threading.Lock()


def resolve_hub_attr(name: str, default: Any) -> Any:
    """Resolve an attribute through core.hub.hub if loaded so monkeypatches take effect."""
    hub_mod = sys.modules.get("core.hub.hub")
    if hub_mod is not None and hasattr(hub_mod, name):
        return getattr(hub_mod, name)
    return default


def get_node_manifest(node_id: str) -> dict[str, Any]:
    """Load node manifest JSON and enrich missing IP from DB or lease cache."""
    if not re.match(r"^[a-zA-Z0-9_-]+$", str(node_id)):
        return {}
    active_swarm, _ = get_active_swarm_info()
    paths = [
        os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}/nodes/{node_id}.json"),
        os.path.join(REGISTRY_NODES_DIR, f"{node_id}.json"),
    ]
    manifest: dict[str, Any] = {}
    for path in paths:
        if os.path.isfile(path):
            try:
                with open(path, "r", encoding="utf-8") as handle:
                    manifest = json.load(handle)
                    break
            except (OSError, json.JSONDecodeError) as exc:
                sys.stderr.write(f"[knot-hub] Error reading node manifest {path}: {exc}\n")

    if not manifest.get("ip_hint") and not manifest.get("ip"):
        _fill_ip_from_db(node_id, manifest)
    if not manifest.get("ip_hint") and not manifest.get("ip"):
        _fill_ip_from_lease_cache(active_swarm, node_id, manifest)
    return manifest


def _fill_ip_from_db(node_id: str, manifest: dict[str, Any]) -> None:
    try:
        if os.path.isfile(DEFAULT_DB_PATH):
            with contextlib.closing(sqlite3.connect(DEFAULT_DB_PATH)) as conn:
                conn.row_factory = sqlite3.Row
                row = conn.execute(
                    "SELECT ip FROM nodes WHERE id = ? OR hostname = ?",
                    (node_id, node_id),
                ).fetchone()
                if row and row["ip"]:
                    manifest["ip_hint"] = row["ip"]
    except sqlite3.Error as exc:
        sys.stderr.write(f"[knot-hub] Error querying db for node {node_id} IP: {exc}\n")


def _fill_ip_from_lease_cache(active_swarm: str, node_id: str, manifest: dict[str, Any]) -> None:
    cache_dir = os.path.expanduser("~/.cache/knot/leases")
    if not os.path.isdir(cache_dir):
        return
    for lfile in (f"{active_swarm}_{node_id}", node_id):
        lpath = os.path.join(cache_dir, lfile)
        if os.path.isfile(lpath):
            try:
                with open(lpath, "r", encoding="utf-8") as handle:
                    lip = handle.read().strip()
                    if lip:
                        manifest["ip_hint"] = lip
                        return
            except OSError as exc:
                sys.stderr.write(f"[knot-hub] Error reading lease {lpath}: {exc}\n")


def get_canonical_node_id(node_id: str) -> str:
    """Resolve an alias or hostname to its canonical active-swarm manifest node ID."""
    if not node_id:
        return "unknown"
    nid_lower = str(node_id).lower().strip()
    active_swarm, _ = get_active_swarm_info()
    nodes_dir = os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}/nodes")
    if not os.path.isdir(nodes_dir):
        return node_id
    for fname in os.listdir(nodes_dir):
        if not fname.endswith(".json"):
            continue
        fpath = os.path.join(nodes_dir, fname)
        try:
            with open(fpath, "r", encoding="utf-8") as handle:
                manifest = json.load(handle)
            can_id = manifest.get("id", fname[:-5])
            m_host = (manifest.get("hostname") or "").lower()
            aliases = [str(a).lower() for a in manifest.get("aliases", [])]
            if nid_lower in (str(can_id).lower(), m_host, *aliases):
                return str(can_id)
        except (OSError, json.JSONDecodeError, TypeError) as exc:
            sys.stderr.write(f"Notice: [hub] Failed to parse node manifest {fpath}: {exc}\n")
    return node_id


def get_registered_swarm_node_ids() -> set[str]:
    """Return canonical node IDs registered in the active swarm's manifest directories."""
    active_swarm, _ = get_active_swarm_info()
    registered: set[str] = set()
    for nodes_dir in (
        os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}/nodes"),
        f"/etc/knot/swarms.d/{active_swarm}/nodes",
    ):
        if not os.path.isdir(nodes_dir):
            continue
        for fname in os.listdir(nodes_dir):
            if not fname.endswith(".json"):
                continue
            fpath = os.path.join(nodes_dir, fname)
            try:
                with open(fpath, "r", encoding="utf-8") as handle:
                    manifest = json.load(handle)
                can_id = manifest.get("id") or fname[:-5]
                if can_id:
                    registered.add(str(can_id))
            except (OSError, json.JSONDecodeError) as exc:
                sys.stderr.write(f"Notice: [hub] Failed to parse node manifest {fpath}: {exc}\n")
    return registered


def get_swarm_node_order() -> list[str]:
    """Derive deterministic node display order from the active swarm topology and manifests."""
    active_swarm, _ = get_active_swarm_info()
    swarm_dir = os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}")
    ordered: list[str] = []
    seen: set[str] = set()

    def _add(nid: str) -> None:
        if nid and nid not in seen:
            seen.add(nid)
            ordered.append(nid)

    topo_path = os.path.join(swarm_dir, "topology.json")
    if os.path.isfile(topo_path):
        try:
            with open(topo_path, "r", encoding="utf-8") as handle:
                topo = json.load(handle)
            anchor = topo.get("anchor")
            if isinstance(anchor, str):
                _add(anchor)
            for screen_id in topo.get("screens", []):
                if isinstance(screen_id, str):
                    _add(screen_id)
        except (OSError, json.JSONDecodeError) as exc:
            sys.stderr.write(f"[knot-hub] Error reading topology order {topo_path}: {exc}\n")

    anchors: list[str] = []
    strands: list[str] = []
    for nodes_dir in (
        os.path.join(swarm_dir, "nodes"),
        f"/etc/knot/swarms.d/{active_swarm}/nodes",
    ):
        if not os.path.isdir(nodes_dir):
            continue
        for fname in sorted(os.listdir(nodes_dir)):
            if not fname.endswith(".json"):
                continue
            fpath = os.path.join(nodes_dir, fname)
            try:
                with open(fpath, "r", encoding="utf-8") as handle:
                    manifest = json.load(handle)
                can_id = str(manifest.get("id") or fname[:-5])
                if manifest.get("role") == "anchor":
                    anchors.append(can_id)
                else:
                    strands.append(can_id)
            except (OSError, json.JSONDecodeError) as exc:
                sys.stderr.write(f"[knot-hub] Error reading manifest order {fpath}: {exc}\n")

    for nid in anchors + strands:
        _add(nid)
    return ordered


def _detect_local_wayland_display(uid: int) -> str:
    """Detect the active local Wayland socket (e.g. wayland-1 or wayland-0)."""
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{uid}"
    env_disp = os.environ.get("WAYLAND_DISPLAY")
    if env_disp:
        env_sock = os.path.join(runtime_dir, env_disp)
        try:
            if stat.S_ISSOCK(os.stat(env_sock).st_mode):
                return env_disp
        except OSError as exc:
            logger.debug("WAYLAND_DISPLAY socket %s unavailable: %s", env_sock, exc)

    if os.path.isdir(runtime_dir):
        candidates = sorted(
            (name for name in os.listdir(runtime_dir) if re.match(r"^wayland-\d+$", name)),
            key=lambda n: int(n.split("-")[1]),
        )
        for cand in candidates:
            sock_path = os.path.join(runtime_dir, cand)
            try:
                if stat.S_ISSOCK(os.stat(sock_path).st_mode):
                    return cand
            except OSError:
                continue
    return env_disp or "wayland-0"


def _get_screen_lock(node_id: str) -> threading.Lock:
    """Return a per-node capture lock from a bounded LRU OrderedDict."""
    with _screen_locks_mutex:
        if node_id in _node_screen_locks:
            _node_screen_locks.move_to_end(node_id)
            return _node_screen_locks[node_id]
        while len(_node_screen_locks) >= MAX_SCREEN_LOCKS:
            _node_screen_locks.popitem(last=False)
        lock = threading.Lock()
        _node_screen_locks[node_id] = lock
        return lock


def _generate_screen_placeholder_svg(
    node_id: str,
    message: str = "Display Offline / Sleeping",
) -> bytes:
    lines = [
        '<svg xmlns="http://www.w3.org/2000/svg" width="480" height="270" viewBox="0 0 480 270">',
        '  <rect width="480" height="270" fill="#16161e"/>',
        '  <rect x="2" y="2" width="476" height="266" rx="8" fill="#1a1b26" stroke="#24283b" stroke-width="2"/>',
        '  <circle cx="240" cy="100" r="28" fill="#24283b" stroke="#7aa2f7" stroke-width="1.5" stroke-dasharray="4 2"/>',
        '  <path d="M228 92h24v16h-24z" fill="none" stroke="#7aa2f7" stroke-width="2" rx="2"/>',
        '  <path d="M236 108v4h8v-4" fill="none" stroke="#7aa2f7" stroke-width="2"/>',
        f'  <text x="240" y="150" fill="#c0caf5" font-family="monospace" font-size="14" font-weight="bold" text-anchor="middle">@{node_id}</text>',
        f'  <text x="240" y="175" fill="#565f89" font-family="monospace" font-size="11" text-anchor="middle">{message}</text>',
        '  <text x="240" y="240" fill="#414868" font-family="monospace" font-size="9" text-anchor="middle">KNOT SWARM TELEMETRY DISPLAY</text>',
        "</svg>",
    ]
    return "\n".join(lines).encode("utf-8")


def _read_cached_screen(cache_file: str, ttl: float, force: bool) -> Optional[bytes]:
    if force or not os.path.isfile(cache_file):
        return None
    try:
        if (time.time() - os.path.getmtime(cache_file)) < ttl and os.path.getsize(cache_file) > 500:
            with open(cache_file, "rb") as handle:
                return handle.read()
    except OSError as exc:
        sys.stderr.write(f"Notice: [hub] Failed to read cached screen {cache_file}: {exc}\n")
    return None


def _read_stale_cache(cache_file: str) -> Optional[bytes]:
    try:
        if os.path.isfile(cache_file) and os.path.getsize(cache_file) > 500:
            with open(cache_file, "rb") as handle:
                return handle.read()
    except OSError as exc:
        sys.stderr.write(f"Notice: [hub] Failed to read fallback screen {cache_file}: {exc}\n")
    return None


def _get_local_node_id() -> str:
    env_id = os.environ.get("KNOT_NODE_ID", "").strip()
    if env_id:
        return env_id.lower()
    node_id_path = os.path.expanduser("~/.config/knot/node_id")
    if os.path.isfile(node_id_path):
        try:
            with open(node_id_path, "r", encoding="utf-8") as handle:
                val = handle.read().strip()
                if val:
                    return val.lower()
        except OSError as exc:
            sys.stderr.write(f"[knot-hub] Error reading {node_id_path}: {exc}\n")
    return ""


def _is_local_node(node_id: str, manifest: dict[str, Any]) -> bool:
    local_hostname = socket.gethostname().lower()
    local_ids = {local_hostname, "localhost"}
    local_node_id = _get_local_node_id()
    if local_node_id:
        local_ids.add(local_node_id)
    canonical_local = get_canonical_node_id(local_hostname).lower()
    if canonical_local and canonical_local != "unknown":
        local_ids.add(canonical_local)
    return (
        node_id.lower() in local_ids
        or manifest.get("role") == "anchor"
        or manifest.get("ip_hint") in ("127.0.0.1", "::1")
    )


def _resolve_remote_ip(node_id: str, manifest: dict[str, Any], db_path: Optional[str]) -> str:
    resolved_db = db_path or os.environ.get("KNOT_HUB_DB", DEFAULT_DB_PATH)
    ip = ""
    if resolved_db and os.path.isfile(resolved_db):
        try:
            with contextlib.closing(sqlite3.connect(resolved_db, timeout=2.0)) as conn:
                row = conn.execute(
                    "SELECT ip FROM nodes WHERE id = ? OR hostname = ? "
                    "ORDER BY CASE WHEN id = ? THEN 0 ELSE 1 END, last_heartbeat DESC LIMIT 1",
                    (node_id, manifest.get("hostname") or node_id, node_id),
                ).fetchone()
                if row and row[0] and row[0] not in ("127.0.0.1", "::1"):
                    ip = str(row[0])
        except sqlite3.Error as exc:
            sys.stderr.write(f"[knot-hub] Error querying live DB IP for {node_id}: {exc}\n")

    if not ip:
        ip = str(manifest.get("ip_hint") or "")
    if not ip and isinstance(manifest.get("interfaces"), dict):
        for iface in manifest["interfaces"].values():
            if isinstance(iface, dict) and iface.get("ip"):
                ip = str(iface["ip"])
                break
    return ip


def _capture_local_screen(raw_png: str, subproc_mod: Any) -> Optional[bytes]:
    env = os.environ.copy()
    uid = os.getuid()
    runtime_dir = env.get("XDG_RUNTIME_DIR") or f"/run/user/{uid}"
    env["XDG_RUNTIME_DIR"] = runtime_dir
    wayland_fn = resolve_hub_attr("_detect_local_wayland_display", _detect_local_wayland_display)
    env["WAYLAND_DISPLAY"] = wayland_fn(uid)
    if not env.get("DBUS_SESSION_BUS_ADDRESS"):
        env["DBUS_SESSION_BUS_ADDRESS"] = f"unix:path={runtime_dir}/bus"

    res = subproc_mod.run(
        ["spectacle", "-b", "-n", "-o", raw_png],
        env=env,
        capture_output=True,
        text=True,
        timeout=4,
    )
    if res.returncode == 0 and os.path.isfile(raw_png):
        with open(raw_png, "rb") as handle:
            return handle.read()
    if res.returncode != 0:
        sys.stderr.write(
            f"[knot-hub] Local spectacle capture failed (rc={res.returncode}): {res.stderr.strip()}\n"
        )
    return None


def _capture_remote_screen(
    node_id: str,
    manifest: dict[str, Any],
    db_path: Optional[str],
    subproc_mod: Any,
) -> Optional[bytes]:
    ip = _resolve_remote_ip(node_id, manifest, db_path)
    if not ip:
        return None
    user = manifest.get("user") or os.environ.get("USER") or "user"
    port = str(manifest.get("port") or 22)
    remote_script = (
        f'uid=$(id -u); xdg="/run/user/$uid"; '
        f'wl=""; for s in "$xdg"/wayland-[0-9]*; do [ -S "$s" ] && wl=$(basename "$s") && break; done; '
        f'WAYLAND_DISPLAY="${{wl:-wayland-0}}" XDG_RUNTIME_DIR="$xdg" '
        f'DBUS_SESSION_BUS_ADDRESS="unix:path=$xdg/bus" '
        f"spectacle -b -n -o /tmp/knot_screen_{node_id}.png >&2 && "
        f"cat /tmp/knot_screen_{node_id}.png && rm -f /tmp/knot_screen_{node_id}.png"
    )
    ssh_cmd = [
        "ssh",
        "-o",
        "ConnectTimeout=3",
        "-o",
        "StrictHostKeyChecking=accept-new",
        "-p",
        port,
        f"{user}@{ip}",
        f"sh -c {shlex.quote(remote_script)}",
    ]
    res = subproc_mod.run(ssh_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=6)
    if res.returncode == 0 and len(res.stdout) > 500:
        return res.stdout
    if res.returncode != 0:
        err_msg = res.stderr.decode("utf-8", errors="replace").strip()
        sys.stderr.write(
            f"[knot-hub] Remote spectacle capture failed on {node_id} (rc={res.returncode}): {err_msg}\n"
        )
    return None


def _encode_screen_image(raw_bytes: bytes, cache_file: str, is_high: bool) -> tuple[bytes, str]:
    res_geom = (1280, 720) if is_high else (480, 270)
    res_qual = 82 if is_high else 60
    try:
        from PIL import Image

        with Image.open(io.BytesIO(raw_bytes)) as img:
            img.thumbnail(res_geom)
            img.convert("RGB").save(cache_file, "JPEG", quality=res_qual)
        with open(cache_file, "rb") as handle:
            return handle.read(), "image/jpeg"
    except (ImportError, OSError, ValueError) as exc:
        sys.stderr.write(f"[knot-hub] Failed to process screenshot with PIL: {exc}\n")
        with open(cache_file, "wb") as handle:
            handle.write(raw_bytes)
        return raw_bytes, "image/png"


def capture_node_screen(
    node_id: str,
    force: bool = False,
    quality: str = "low",
    db_path: Optional[str] = None,
) -> tuple[Optional[bytes], str]:
    """Capture or return a cached thumbnail/HD screen snapshot for a local or remote node."""
    if not re.match(r"^[a-zA-Z0-9_-]+$", str(node_id)):
        return None, "image/jpeg"

    is_high = quality in ("high", "hi", "hd", "1")
    cache_dir = resolve_hub_attr("SCREEN_CACHE_DIR", SCREEN_CACHE_DIR)
    os.makedirs(cache_dir, exist_ok=True)
    cache_file = os.path.join(cache_dir, f"{node_id}_hi.jpg" if is_high else f"{node_id}.jpg")
    ttl = SCREEN_CACHE_TTL_HI if is_high else SCREEN_CACHE_TTL

    cached = _read_cached_screen(cache_file, ttl, force)
    if cached is not None:
        return cached, "image/jpeg"

    lock = _get_screen_lock(node_id)
    if not lock.acquire(timeout=2.0 if is_high else 5.0):
        stale = _read_stale_cache(cache_file)
        if stale is not None:
            return stale, "image/jpeg"
        return _generate_screen_placeholder_svg(node_id, "Capture In Progress..."), "image/svg+xml"

    try:
        cached = _read_cached_screen(cache_file, ttl, force)
        if cached is not None:
            return cached, "image/jpeg"

        manifest_fn = resolve_hub_attr("get_node_manifest", get_node_manifest)
        subproc_mod = resolve_hub_attr("subprocess", subprocess)
        manifest = manifest_fn(node_id)

        if _is_local_node(node_id, manifest):
            raw_png = os.path.join(cache_dir, f"{node_id}_raw.png")
            raw_bytes = _capture_local_screen(raw_png, subproc_mod)
        else:
            raw_bytes = _capture_remote_screen(node_id, manifest, db_path, subproc_mod)

        if raw_bytes and len(raw_bytes) > 500:
            return _encode_screen_image(raw_bytes, cache_file, is_high)

        stale = _read_stale_cache(cache_file)
        if stale is not None:
            return stale, "image/jpeg"
        return _generate_screen_placeholder_svg(node_id, "Display Unavailable"), "image/svg+xml"
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        sys.stderr.write(f"[knot-hub] Screen capture failed for {node_id}: {exc}\n")
        stale = _read_stale_cache(cache_file)
        if stale is not None:
            return stale, "image/jpeg"
        return _generate_screen_placeholder_svg(node_id, f"Display Offline ({type(exc).__name__})"), "image/svg+xml"
    finally:
        lock.release()


def install_authorized_key(pubkey: str) -> None:
    """Append an enrolled strand SSH public key to ~/.ssh/authorized_keys."""
    if not pubkey or not pubkey.strip():
        return
    ssh_dir = os.path.expanduser("~/.ssh")
    os.makedirs(ssh_dir, mode=0o700, exist_ok=True)
    auth_file = os.path.join(ssh_dir, "authorized_keys")
    existing = ""
    if os.path.exists(auth_file):
        try:
            with open(auth_file, "r", encoding="utf-8") as handle:
                existing = handle.read()
        except OSError as exc:
            sys.stderr.write(f"[knot-hub] Error reading authorized_keys: {exc}\n")
    if pubkey.strip() not in existing:
        try:
            with open(auth_file, "a", encoding="utf-8") as handle:
                if existing and not existing.endswith("\n"):
                    handle.write("\n")
                handle.write(f"{pubkey.strip()}\n")
            os.chmod(auth_file, 0o600)
        except OSError as exc:
            sys.stderr.write(f"[knot-hub] Failed to append to authorized_keys: {exc}\n")


def sync_ssh_config(repo_root: str = REPO_ROOT) -> bool:
    """Synchronize Anchor ~/.ssh/config so enrolled nodes are immediately reachable."""
    ssh_script = os.path.join(repo_root, "core/modules/ssh.sh")
    if not os.path.isfile(ssh_script):
        sys.stderr.write(f"[knot-hub] SSH sync script not found: {ssh_script}\n")
        return False
    try:
        proc = subprocess.run(
            ["bash", ssh_script, "sync-config"],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            sys.stderr.write(
                f"[knot-hub] SSH config sync exited with code {proc.returncode}: {proc.stderr.strip()}\n"
            )
            return False
        return True
    except (OSError, subprocess.SubprocessError) as exc:
        sys.stderr.write(f"[knot-hub] Error executing SSH config sync: {exc}\n")
        return False


def recompile_and_restart_deskflow(
    topo_path: str,
    nodes_dir: str,
    mode: str = "unlocked",
    restart_stripd: bool = False,
    repo_root: str = REPO_ROOT,
) -> bool:
    """Compile Deskflow server config from topology & node manifests, then restart service."""
    compile_script = os.path.join(repo_root, "core/modules/compile_deskflow.py")
    if not os.path.isfile(compile_script):
        sys.stderr.write(f"[knot-hub] Deskflow compile script not found: {compile_script}\n")
        return False

    cfg_dir = os.path.expanduser("~/.config/Deskflow")
    os.makedirs(cfg_dir, exist_ok=True)
    conf_out = os.path.join(cfg_dir, "deskflow-server.conf")

    try:
        cmd = [
            sys.executable,
            compile_script,
            "--topology",
            topo_path,
            "--nodes-dir",
            nodes_dir,
            "--mode",
            mode,
            "--output",
            conf_out,
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if proc.returncode != 0:
            sys.stderr.write(
                f"[knot-hub] Deskflow compilation failed (code {proc.returncode}): {proc.stderr.strip()}\n"
            )
            return False

        restart_proc = subprocess.run(
            ["systemctl", "--user", "restart", "knot-deskflow.service"],
            capture_output=True,
            text=True,
            check=False,
        )
        if restart_proc.returncode != 0:
            sys.stderr.write(
                f"[knot-hub] Restarting knot-deskflow.service failed (code {restart_proc.returncode}): "
                f"{restart_proc.stderr.strip()}\n"
            )

        if restart_stripd:
            stripd_proc = subprocess.run(
                ["systemctl", "--user", "restart", "knot-stripd.service"],
                capture_output=True,
                text=True,
                check=False,
            )
            if stripd_proc.returncode != 0:
                sys.stderr.write(
                    f"[knot-hub] Restarting knot-stripd.service failed (code {stripd_proc.returncode}): "
                    f"{stripd_proc.stderr.strip()}\n"
                )
        return True
    except (OSError, subprocess.SubprocessError) as exc:
        sys.stderr.write(f"[knot-hub] Error updating Deskflow configuration: {exc}\n")
        return False
