#!/usr/bin/env python3
"""
Knot Swarm Agent System & Hardware Discovery Helpers
Handles power/battery inspection, node identity, hardware/manifest capability
detection, network preflight checks, headless environment setup, and Hub URL resolution.
"""

from __future__ import annotations

import glob
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import threading
import time

DEFAULT_HUB_PORT = 4242

_LAPTOP_CHASSIS_TYPES = frozenset({"8", "9", "10", "14"})
_STEAMDECK_DMI_MARKERS = ("jupiter", "galileo", "steam deck")
_HANDHELD_DMI_MARKERS = ("rog ally", "legion go", "msi claw", "ayaneo")


def _read_text_file(path: str) -> str:
    """Reads and strips a small UTF-8 text file, logging OS errors to stderr."""
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read().strip()
    except OSError as err:
        sys.stderr.write(f"Notice: [agent_sys] Failed to read {path}: {err}\n")
        return ""


def get_active_swarm_id(default: str = "home") -> str:
    """Returns the active swarm identifier from env, runtime/state files, or sorted swarm manifests."""
    env_swarm = os.environ.get("KNOT_ACTIVE_SWARM", "").strip()
    if env_swarm and env_swarm != "none":
        return env_swarm

    user_home = os.environ.get("HOME", os.path.expanduser("~"))
    candidates = (
        "/run/knot/active_swarm",
        os.path.join(user_home, ".local/state/knot/active_swarm"),
    )
    for active_file in candidates:
        if os.path.exists(active_file):
            val = _read_text_file(active_file)
            if val and val != "none":
                return val

    swarms_dir = os.path.join(user_home, ".config/knot/swarms")
    if os.path.isdir(swarms_dir):
        try:
            for entry in sorted(os.listdir(swarms_dir)):
                swarm_path = os.path.join(swarms_dir, entry)
                if os.path.isfile(os.path.join(swarm_path, "topology.json")) or os.path.isfile(
                    os.path.join(swarm_path, "swarm.conf")
                ):
                    return entry
        except OSError as err:
            sys.stderr.write(f"Notice: [agent_sys] Failed to list {swarms_dir}: {err}\n")

    return default


def _load_node_manifest(node_id: str) -> dict | None:
    """Loads the active swarm JSON manifest matching node_id or local hostname, if any."""
    user_home = os.environ.get("HOME", os.path.expanduser("~"))
    active_id = get_active_swarm_id(default="home")
    nodes_dir = os.path.join(user_home, f".config/knot/swarms/{active_id}/nodes")
    if not os.path.isdir(nodes_dir):
        return None

    hostname = socket.gethostname().lower()
    target_id = node_id.lower()
    try:
        entries = sorted(os.listdir(nodes_dir))
    except OSError as err:
        sys.stderr.write(f"Notice: [agent_sys] Failed to list {nodes_dir}: {err}\n")
        return None

    for fname in entries:
        if not fname.endswith(".json"):
            continue
        fpath = os.path.join(nodes_dir, fname)
        try:
            with open(fpath, "r", encoding="utf-8") as jf:
                manifest = json.load(jf)
            if not isinstance(manifest, dict):
                continue
            nid = str(manifest.get("id", fname[:-5])).lower()
            m_host = str(manifest.get("hostname") or "").lower()
            aliases = [str(a).lower() for a in manifest.get("aliases", [])]
            if target_id == nid or hostname in (nid, m_host) or hostname in aliases:
                return manifest
        except (OSError, ValueError, json.JSONDecodeError) as err:
            sys.stderr.write(f"Notice: [agent_sys] Failed to load manifest {fpath}: {err}\n")
    return None


def is_on_ac_power() -> bool:
    """
    Detects whether the machine is running on AC / mains power.
    Desktops without internal batteries default to True.
    Laptops and handhelds inspect /sys/class/power_supply.
    """
    ps_dir = "/sys/class/power_supply"
    if not os.path.exists(ps_dir):
        return True
    try:
        supplies = os.listdir(ps_dir)
    except OSError as err:
        sys.stderr.write(f"Notice: [agent_sys] Failed to list {ps_dir}: {err}\n")
        return True

    has_system_battery = False
    for supply in supplies:
        scope_file = os.path.join(ps_dir, supply, "scope")
        scope = _read_text_file(scope_file) if os.path.exists(scope_file) else ""
        if scope == "Device":
            continue
        type_file = os.path.join(ps_dir, supply, "type")
        st_type = _read_text_file(type_file).lower() if os.path.exists(type_file) else ""
        if st_type == "battery" or supply.upper().startswith("BAT"):
            has_system_battery = True
            break
    if not has_system_battery:
        return True

    for supply in supplies:
        online_file = os.path.join(ps_dir, supply, "online")
        if os.path.exists(online_file) and _read_text_file(online_file) == "1":
            return True
    return False


def get_battery_capacity() -> int | None:
    """Returns current battery capacity percentage (0-100) if available."""
    ps_dir = "/sys/class/power_supply"
    if not os.path.exists(ps_dir):
        return None
    try:
        supplies = os.listdir(ps_dir)
    except OSError as err:
        sys.stderr.write(f"Notice: [agent_sys] Failed to list {ps_dir}: {err}\n")
        return None

    for supply in supplies:
        if supply.upper().startswith("BAT"):
            cap_file = os.path.join(ps_dir, supply, "capacity")
            if os.path.exists(cap_file):
                raw = _read_text_file(cap_file)
                if raw:
                    try:
                        return int(raw)
                    except ValueError as err:
                        sys.stderr.write(f"Notice: [agent_sys] Invalid battery capacity in {cap_file}: {err}\n")
    return None


def detect_node_id() -> str:
    """Resolves canonical node ID from env, local node_id file, active swarm manifests, or hostname."""
    env_id = os.environ.get("KNOT_NODE_ID")
    if env_id:
        return env_id.strip()

    user_home = os.environ.get("HOME", os.path.expanduser("~"))
    node_id_file = os.path.join(user_home, ".config/knot/node_id")
    if os.path.exists(node_id_file):
        val = _read_text_file(node_id_file)
        if val:
            return val

    hostname = socket.gethostname()
    manifest = _load_node_manifest(hostname)
    if manifest and manifest.get("id"):
        return str(manifest["id"]).strip()

    return hostname


def _detect_gpu_capabilities() -> list[str]:
    """Probes local GPU hardware via nvidia-smi and lspci using generic vendor/runtime tags."""
    gpu_caps: list[str] = []
    if shutil.which("nvidia-smi"):
        try:
            proc = subprocess.run(["nvidia-smi", "-L"], capture_output=True, text=True, timeout=3)
            if proc.returncode == 0 and proc.stdout.strip():
                gpu_caps.extend(["gpu", "gpu_cuda", "nvidia_cuda", "nvidia_gpu"])
        except (OSError, subprocess.SubprocessError) as err:
            sys.stderr.write(f"Notice: [agent_sys] nvidia-smi probe failed: {err}\n")

    if shutil.which("lspci"):
        try:
            proc = subprocess.run(["lspci"], capture_output=True, text=True, timeout=3)
            if proc.returncode == 0:
                gpu_lines = [
                    line.lower()
                    for line in proc.stdout.splitlines()
                    if any(k in line.lower() for k in ("vga", "3d", "display"))
                ]
                gpu_text = "\n".join(gpu_lines) if gpu_lines else proc.stdout.lower()
                if "radeon" in gpu_text or "amd" in gpu_text or "ati" in gpu_text:
                    gpu_caps.extend(["gpu", "amd_gpu"])
                    if shutil.which("rocminfo") or os.path.exists("/opt/rocm"):
                        gpu_caps.extend(["amd_rocm", "rocm"])
                if "intel" in gpu_text:
                    gpu_caps.extend(["gpu", "intel_gpu"])
        except (OSError, subprocess.SubprocessError) as err:
            sys.stderr.write(f"Notice: [agent_sys] lspci probe failed: {err}\n")

    return list(dict.fromkeys(gpu_caps))


def _detect_hardware_profile_caps(arch: str) -> list[str]:
    """Detects handheld, portable, and high-memory hardware traits via sysfs/procfs."""
    hw_caps: list[str] = []
    dmi_prod = "/sys/devices/virtual/dmi/id/product_name"
    if os.path.exists(dmi_prod):
        prod = _read_text_file(dmi_prod).lower()
        if any(m in prod for m in _STEAMDECK_DMI_MARKERS):
            hw_caps.extend(["handheld", "steamdeck", "embedded_gamepad", "handheld_display", "controller_input"])
        elif any(m in prod for m in _HANDHELD_DMI_MARKERS):
            hw_caps.extend(["handheld", "embedded_gamepad", "handheld_display", "controller_input"])

    chassis_file = "/sys/class/dmi/id/chassis_type"
    is_portable = os.path.exists(chassis_file) and _read_text_file(chassis_file) in _LAPTOP_CHASSIS_TYPES
    if is_portable or get_battery_capacity() is not None:
        if arch in ("x86_64", "amd64"):
            hw_caps.append("x86_compute")
        hw_caps.append("portable_testbed")

    meminfo = "/proc/meminfo"
    if os.path.exists(meminfo):
        for line in _read_text_file(meminfo).splitlines():
            if line.startswith("MemTotal:"):
                parts = line.split()
                if len(parts) >= 2:
                    try:
                        if int(parts[1]) >= 24 * 1024 * 1024:
                            hw_caps.append("high_memory")
                    except ValueError as err:
                        sys.stderr.write(f"Notice: [agent_sys] Failed to parse MemTotal: {err}\n")
                break

    return hw_caps


def detect_capabilities(node_id: str) -> list[str]:
    """Detects local hardware and swarm-manifest capabilities without hardcoded node names."""
    caps = ["any", "general", node_id]

    arch = ""
    try:
        arch = subprocess.run(["uname", "-m"], capture_output=True, text=True, timeout=3).stdout.strip()
        if arch:
            caps.append(arch)
    except (OSError, subprocess.SubprocessError) as err:
        sys.stderr.write(f"Notice: [agent_sys] uname -m probe failed: {err}\n")

    caps.extend(_detect_gpu_capabilities())
    caps.extend(_detect_hardware_profile_caps(arch))

    manifest = _load_node_manifest(node_id)
    if manifest:
        for field in ("capabilities", "tags"):
            extra = manifest.get(field)
            if isinstance(extra, list):
                caps.extend(str(item).strip() for item in extra if str(item).strip())
        role = str(manifest.get("role", "")).lower()
        if role in ("anchor", "coordinator"):
            caps.extend(["anchor", "master_planner"])
        elif role in ("handheld", "controller"):
            caps.extend(["handheld", "embedded_gamepad", "handheld_display", "controller_input"])
        elif role in ("compute", "worker", "strand"):
            if arch in ("x86_64", "amd64"):
                caps.append("x86_compute")
            caps.append("portable_testbed")

    return list(dict.fromkeys(caps))


def is_online(host: str = "oauth2.googleapis.com", port: int = 443, timeout: float = 1.5) -> bool:
    """
    Fast pre-flight network and DNS readiness probe. Prevents agy from attempting
    Google OAuth token refresh when network/DNS is temporarily resolving or offline.
    """
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError as err:
        sys.stderr.write(f"Notice: [agent_sys] Online probe to {host}:{port} failed: {err}\n")
        return False


def get_headless_systemd_env() -> list[str]:
    """Returns systemd-run --setenv arguments to enforce completely headless execution."""
    home = os.path.expanduser("~")
    return [
        f"--setenv=PATH={home}/.local/bin:/usr/local/bin:/usr/bin:/bin",
        "--setenv=BROWSER=/bin/true",
        "--setenv=DE=generic",
        "--setenv=XDG_CURRENT_DESKTOP=",
        "--setenv=KDE_FULL_SESSION=",
        "--setenv=KDE_SESSION_VERSION=",
    ]


def is_headless() -> bool:
    """Checks if current execution is in a non-interactive headless context."""
    if not sys.stdin.isatty():
        return True
    if os.environ.get("JOURNAL_STREAM") or os.environ.get("INVOCATION_ID"):
        return True
    if os.environ.get("DE") == "generic" or (
        not os.environ.get("DISPLAY") and not os.environ.get("WAYLAND_DISPLAY")
    ):
        return True
    return False


def resolve_hub_url() -> str:
    """Resolves the active Knot Hub HTTPS endpoint via env, swarm config, resolver.sh, or DNS."""
    if os.environ.get("KNOT_HUB_URL"):
        return os.environ["KNOT_HUB_URL"]

    my_host = socket.gethostname().lower()
    user_home = os.environ.get("HOME", os.path.expanduser("~"))
    knot_root = os.path.abspath(os.path.join(os.path.dirname(__file__), "../.."))
    active_id = get_active_swarm_id(default="home")

    conf_candidates = (
        f"/etc/knot/swarms.d/{active_id}.conf",
        os.path.join(user_home, f".config/knot/swarms/{active_id}.conf"),
        os.path.join(user_home, f".config/knot/swarms/{active_id}/swarm.conf"),
    )

    anchor_host = ""
    anchor_id = ""
    hub_port = DEFAULT_HUB_PORT

    for conf_path in conf_candidates:
        if not os.path.exists(conf_path):
            continue
        try:
            with open(conf_path, "r", encoding="utf-8") as f:
                for line in f:
                    if line.startswith("ANCHOR_HOST="):
                        anchor_host = line.split("=", 1)[1].strip().strip('"')
                    elif line.startswith("ANCHOR_ID="):
                        anchor_id = line.split("=", 1)[1].strip().strip('"')
                    elif line.startswith("HUB_PORT="):
                        hub_port = int(line.split("=", 1)[1].strip().strip('"'))
        except (OSError, ValueError) as err:
            sys.stderr.write(f"Notice: [agent_sys] Failed to parse swarm config {conf_path}: {err}\n")
        if anchor_host or anchor_id:
            break

    if not anchor_id:
        topo_path = os.path.join(user_home, f".config/knot/swarms/{active_id}/topology.json")
        if os.path.isfile(topo_path):
            try:
                with open(topo_path, "r", encoding="utf-8") as tf:
                    anchor_id = str(json.load(tf).get("anchor") or "").strip()
            except (OSError, ValueError, json.JSONDecodeError) as err:
                sys.stderr.write(f"Notice: [agent_sys] Failed to parse topology {topo_path}: {err}\n")

    if my_host in (anchor_host.lower(), anchor_id.lower()):
        return f"https://127.0.0.1:{hub_port}"

    manifest = _load_node_manifest(my_host)
    if manifest and str(manifest.get("role", "")).lower() in ("anchor", "coordinator"):
        return f"https://127.0.0.1:{hub_port}"

    resolver = os.path.join(knot_root, "core/resolver.sh")
    if anchor_id and os.path.exists(resolver):
        try:
            proc = subprocess.run([resolver, anchor_id, str(hub_port)], capture_output=True, text=True, timeout=3)
            ip = proc.stdout.strip()
            if proc.returncode == 0 and ip and ip != "127.0.0.1":
                return f"https://{ip}:{hub_port}"
        except (OSError, subprocess.SubprocessError) as err:
            sys.stderr.write(f"Notice: [agent_sys] Hub resolver.sh failed for {anchor_id}: {err}\n")

    if anchor_host:
        try:
            socket.gethostbyname(anchor_host)
            return f"https://{anchor_host}:{hub_port}"
        except OSError as err:
            sys.stderr.write(f"Notice: [agent_sys] DNS lookup failed for anchor_host {anchor_host}: {err}\n")

    return f"https://127.0.0.1:{hub_port}"


def acquire_power_inhibit(
    reasons: list[str], current_cookie: int | None
) -> tuple[int | None, subprocess.Popen | None]:
    """Acquires D-Bus PowerManagement and systemd-inhibit locks while swarm is active."""
    reason_str = f"Knot Swarm Active ({', '.join(reasons)})"
    cookie = current_cookie

    if shutil.which("gdbus") and cookie is None:
        try:
            res = subprocess.run(
                [
                    "gdbus", "call", "--session",
                    "--dest", "org.freedesktop.PowerManagement.Inhibit",
                    "--object-path", "/org/freedesktop/PowerManagement/Inhibit",
                    "--method", "org.freedesktop.PowerManagement.Inhibit.Inhibit",
                    "KnotSwarm", reason_str,
                ],
                capture_output=True, text=True, timeout=3,
            )
            if res.returncode == 0 and "uint32" in res.stdout:
                match = re.search(r"uint32\s+(\d+)", res.stdout)
                if match:
                    cookie = int(match.group(1))
                    print(f"[Power] ⚡ D-Bus PowerManagement inhibited (Cookie {cookie})")
        except (OSError, subprocess.SubprocessError, ValueError) as err:
            sys.stderr.write(f"Notice: [agent_sys] D-Bus power inhibit failed: {err}\n")

    inhibit_log = None
    try:
        inhibit_log = open("/tmp/knot-inhibit.log", "a", encoding="utf-8")
    except OSError as log_err:
        sys.stderr.write(f"Notice: [agent_sys] Failed to open /tmp/knot-inhibit.log: {log_err}\n")

    inhibit_attempts = (
        ("Sudo", ["sudo", "-n", "systemd-inhibit", "--what=sleep:idle", "--who=Knot Swarm", f"--why={reason_str}", "sleep", "infinity"]),
        ("Unprivileged", ["systemd-inhibit", "--what=sleep:idle", "--who=Knot Swarm", f"--why={reason_str}", "sleep", "infinity"]),
        ("Idle", ["systemd-inhibit", "--what=idle", "--who=Knot Swarm", f"--why={reason_str}", "sleep", "infinity"]),
    )
    proc = None
    try:
        for label, cmd in inhibit_attempts:
            proc = subprocess.Popen(cmd, stdout=inhibit_log or subprocess.PIPE, stderr=subprocess.PIPE)
            time.sleep(0.2)
            if proc.poll() is None:
                break
            err_diag = proc.stderr.read().decode(errors="replace").strip() if proc.stderr else ""
            sys.stderr.write(f"Notice: [agent_sys] {label} systemd-inhibit failed: {err_diag}\n")
    except (OSError, subprocess.SubprocessError) as err:
        sys.stderr.write(f"Notice: [agent_sys] systemd-inhibit launch failed: {err}\n")
    finally:
        if inhibit_log is not None:
            inhibit_log.close()

    if proc and proc.poll() is None:
        print(f"[Power] ⚡ Systemd sleep & idle inhibited (PID {proc.pid})")
    return cookie, proc


def release_power_inhibit(
    cookie: int | None, proc: subprocess.Popen | None, reason: str
) -> None:
    """Releases active D-Bus PowerManagement and systemd-inhibit locks."""
    if cookie is not None and shutil.which("gdbus"):
        try:
            subprocess.run(
                [
                    "gdbus", "call", "--session",
                    "--dest", "org.freedesktop.PowerManagement.Inhibit",
                    "--object-path", "/org/freedesktop/PowerManagement/Inhibit",
                    "--method", "org.freedesktop.PowerManagement.Inhibit.UnInhibit",
                    str(cookie),
                ],
                capture_output=True, text=True, timeout=3,
            )
        except (OSError, subprocess.SubprocessError) as err:
            sys.stderr.write(f"Notice: [agent_sys] D-Bus power uninhibit failed: {err}\n")

    if proc:
        try:
            proc.terminate()
            proc.wait(timeout=2)
        except (OSError, subprocess.SubprocessError) as term_err:
            sys.stderr.write(f"Notice: [agent_sys] Inhibitor termination failed, attempting kill: {term_err}\n")
            try:
                proc.kill()
            except OSError as kill_err:
                sys.stderr.write(f"Notice: [agent_sys] Inhibitor kill failed: {kill_err}\n")
    print(f"[Power] 💤 Sleep inhibitor released: {reason}")


def discover_transcript_path(
    conversation_id: str | None, start_ts: float, stop_tail: threading.Event
) -> str | None:
    """Polls Antigravity brain directories to locate the active session transcript.jsonl."""
    bases = ("~/.gemini/antigravity-cli/brain", "~/.gemini/antigravity/brain")
    for _ in range(30):
        if stop_tail.is_set():
            return None
        if conversation_id:
            for base in bases:
                cand = os.path.expanduser(f"{base}/{conversation_id}/.system_generated/logs/transcript.jsonl")
                if os.path.exists(cand):
                    return cand
        for base in bases:
            try:
                dirs = [
                    d for d in glob.glob(os.path.expanduser(f"{base}/*"))
                    if os.path.isdir(d) and os.path.basename(d) != "scratch"
                ]
                if not dirs:
                    continue
                dirs.sort(key=os.path.getmtime, reverse=True)
                newest = dirs[0]
                if os.path.getmtime(newest) >= start_ts - 5.0:
                    cand = os.path.join(newest, ".system_generated", "logs", "transcript.jsonl")
                    if os.path.exists(cand):
                        return cand
            except OSError as err:
                sys.stderr.write(f"Notice: [agent_sys] Transcript discovery failed in {base}: {err}\n")
        time.sleep(0.3)
    return None


def apply_transcript_event(activity: dict, obj: dict, start_ts: float) -> bool:
    """Updates an in-flight activity dictionary from a single transcript JSONL record."""
    step_idx = obj.get("step_index", activity.get("step_index", 0))
    tool_calls = obj.get("tool_calls")
    thinking = obj.get("thinking")
    did_update = False

    if isinstance(thinking, str) and thinking.strip():
        activity["thinking_snippet"] = thinking.strip()[:140]
        did_update = True

    if isinstance(tool_calls, list) and tool_calls:
        t0 = tool_calls[0]
        t_name = str(t0.get("name", "tool"))
        t_args = t0.get("args", {}) if isinstance(t0.get("args"), dict) else {}
        t_action = str(t_args.get("toolAction") or t_name)
        t_summary = str(t_args.get("toolSummary") or t_name)
        if t_name == "run_command":
            status_val = "COMMAND"
        elif "wait" in t_action.lower() or "wait" in t_name.lower():
            status_val = "WAITING"
        elif "fanout" in t_name or "post" in t_name:
            status_val = "DISPATCHING"
        else:
            status_val = "TOOL_USE"

        activity.update({
            "step_index": step_idx,
            "status": status_val,
            "tool_name": t_name,
            "tool_action": t_action,
            "tool_summary": t_summary,
            "command": t_args.get("CommandLine") if t_name == "run_command" else None,
            "args_summary": str(t_args)[:120] if t_name != "run_command" else None,
            "elapsed_sec": round(time.time() - start_ts, 1),
            "last_updated": time.time(),
        })
        return True

    if obj.get("type") == "GENERIC":
        activity.update({
            "step_index": step_idx,
            "status": "THINKING",
            "tool_action": "Evaluating output & deciding next action...",
            "tool_summary": "Synthesizing",
            "command": None,
            "elapsed_sec": round(time.time() - start_ts, 1),
            "last_updated": time.time(),
        })
        return True

    return did_update
