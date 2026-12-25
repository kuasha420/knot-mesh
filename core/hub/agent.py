#!/usr/bin/env python3
"""
Knot Swarm Worker Agent Daemon (knot-agent)
Runs as a systemd user daemon on mesh nodes (Strands and Anchor).
Discovers local hardware capabilities, reports heartbeats, claims eligible tasks
from the Knot Hub blackboard, executes them autonomously via `agy`, and reports telemetry.
Zero external dependencies (uses standard library Python 3).
"""

from __future__ import annotations

import json
import os
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.error

_REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
if _REPO_ROOT not in sys.path:
    sys.path.insert(0, _REPO_ROOT)

from core.hub.agent_auth import (
    MAX_ACCOUNT_CACHE,
    fetch_account_info,
    fetch_model_quota,
    find_agy_binary,
    get_agy_info,
    has_oauth_token_file,
    is_kwallet_unlocked,
    sync_oauth_token_file,
)
from core.hub.agent_client import HubClient
from core.hub.agent_sys import (
    DEFAULT_HUB_PORT,
    acquire_power_inhibit,
    apply_transcript_event,
    detect_capabilities,
    detect_node_id,
    discover_transcript_path,
    get_battery_capacity,
    get_headless_systemd_env,
    is_headless,
    is_on_ac_power,
    is_online,
    release_power_inhibit,
    resolve_hub_url,
)

DEFAULT_POLL_INTERVAL = 3.0  # seconds between claim polls when idle
DEFAULT_MODEL = os.environ.get("KNOT_DEFAULT_MODEL", "gemini-4-neon-high")

__all__ = [
    "DEFAULT_HUB_PORT", "DEFAULT_MODEL", "DEFAULT_POLL_INTERVAL", "MAX_ACCOUNT_CACHE",
    "AgentWorker", "HubClient", "detect_capabilities", "detect_node_id",
    "fetch_account_info", "fetch_model_quota", "find_agy_binary", "get_agy_info",
    "get_battery_capacity", "get_headless_systemd_env", "has_oauth_token_file",
    "is_headless", "is_kwallet_unlocked", "is_on_ac_power", "is_online",
    "main", "resolve_hub_url", "sync_oauth_token_file",
]


class AgentWorker:
    """Autonomous Knot Swarm worker daemon coordinating heartbeats, power inhibition, and tasks."""

    def __init__(self, hub_url: str, node_id: str | None = None):
        self.node_id = node_id or detect_node_id()
        self.hostname = socket.gethostname()
        self.capabilities = detect_capabilities(self.node_id)
        self.hub = HubClient(hub_url)
        self.stop_event = threading.Event()
        self.current_task_id: str | None = None
        self.agy_ver, self.agy_auth = "loading", "loading"
        self.quota_info: dict | None = None
        self.account_info: dict = {}
        self.last_quota_fetch = 0.0
        self._quota_lock = threading.Lock()
        self._exec_lock = threading.Lock()
        self.is_executing_task = False
        self.current_activity: dict = {}
        self.power_inhibitor_proc: subprocess.Popen | None = None
        self.dbus_inhibit_cookie: int | None = None
        self._power_lock = threading.Lock()
        self.consecutive_hub_failures = 0
        self.selected_model = os.environ.get("KNOT_DEFAULT_MODEL", DEFAULT_MODEL)

    def _refresh_quota_bg(self) -> None:
        with self._quota_lock:
            if self.agy_auth != "AUTHENTICATED":
                return
            if not is_kwallet_unlocked() and not has_oauth_token_file():
                print("[knot-agent] KWallet is locked on autologin node and no token file found; skipping headless quota probe")
                self.last_quota_fetch = time.time()
                return
            self.last_quota_fetch = time.time()
            try:
                self.account_info = fetch_account_info()
                quota = fetch_model_quota()
                if quota:
                    if quota.get("account"):
                        self.account_info = quota["account"]
                    else:
                        quota["account"] = self.account_info
                    self.quota_info = quota
                    g5_val = quota.get("gemini_5h_fraction")
                    g5_str = f"{round(g5_val * 100)}%" if g5_val is not None else "N/A (Weekly Only)"
                    gw = round(quota.get("gemini_weekly_fraction", 1.0) * 100)
                    tier_str = (self.account_info or {}).get("subscription", "unknown")
                    print(f"[*] Quota telemetry updated: Gemini 5h={g5_str}, Weekly={gw}% (Account: {self.account_info.get('email', 'unknown')}, Tier: {tier_str})")
                elif self.account_info:
                    if not self.quota_info:
                        self.quota_info = {"account": self.account_info, "fetched_at": int(time.time())}
                    else:
                        self.quota_info["account"] = self.account_info
            except (OSError, subprocess.SubprocessError, urllib.error.URLError, ValueError, KeyError, TypeError) as err:
                sys.stderr.write(f"[!] Quota fetch error: {err}\n")

    def heartbeat_worker(self) -> None:
        last_auth_recheck = 0.0
        while not self.stop_event.is_set():
            now = time.time()
            if self.agy_auth != "AUTHENTICATED" and (now - last_auth_recheck > 30):
                last_auth_recheck = now
                self.agy_ver, self.agy_auth = get_agy_info()
                if self.agy_auth == "AUTHENTICATED":
                    print(f"[+] Antigravity CLI re-authenticated successfully! ({self.agy_ver})")

            if self.agy_auth == "AUTHENTICATED":
                acc = fetch_account_info()
                if acc and acc.get("email"):
                    old_email = (self.account_info or {}).get("email", "")
                    new_email = acc.get("email", "")
                    if old_email != new_email:
                        print(f"[*] Antigravity account updated on {self.node_id}: {old_email or 'none'} -> {new_email}")
                        self.account_info = acc
                        if not self.quota_info:
                            self.quota_info = {"account": acc, "fetched_at": int(time.time())}
                        else:
                            self.quota_info["account"] = acc
                        if old_email:
                            self.last_quota_fetch = 0.0
                            threading.Thread(target=self._refresh_quota_bg, daemon=True).start()

            if self.agy_auth == "AUTHENTICATED" and (now - self.last_quota_fetch > 300):
                threading.Thread(target=self._refresh_quota_bg, daemon=True).start()

            on_ac = is_on_ac_power()
            batt_cap = get_battery_capacity()
            power_status = {
                "on_ac": on_ac,
                "battery_percent": batt_cap,
                "power_source": "AC" if on_ac else "BATTERY",
                "sleep_inhibited": bool(
                    (self.power_inhibitor_proc and self.power_inhibitor_proc.poll() is None)
                    or self.dbus_inhibit_cookie is not None
                ),
                "is_executing_task": self.is_executing_task,
                "activity": self.current_activity,
            }
            hb_resp = self.hub.send_node_heartbeat(
                node_id=self.node_id, hostname=self.hostname, capabilities=self.capabilities,
                agy_ver=self.agy_ver, agy_auth=self.agy_auth, quota=self.quota_info, power=power_status,
            )
            if hb_resp is None:
                self.consecutive_hub_failures += 1
                if self.consecutive_hub_failures >= 3:
                    try:
                        new_url = resolve_hub_url()
                        if new_url and new_url != self.hub.hub_url:
                            print(f"[*] Hub unreachable ({self.consecutive_hub_failures} attempts); re-resolved Hub URL: {self.hub.hub_url} -> {new_url}")
                            self.hub = HubClient(new_url)
                            self.consecutive_hub_failures = 0
                    except (OSError, ValueError, subprocess.SubprocessError) as err:
                        sys.stderr.write(f"[!] Error re-resolving Hub URL: {err}\n")
            else:
                self.consecutive_hub_failures = 0
                if hb_resp.get("selected_model"):
                    self.selected_model = hb_resp["selected_model"]

            self.stop_event.wait(10.0)

    def power_inhibitor_worker(self) -> None:
        """Enforces dual systemd + D-Bus sleep inhibition while swarm is active and battery > 15%."""
        while not self.stop_event.is_set():
            try:
                on_ac = is_on_ac_power()
                batt_cap = get_battery_capacity()
                if not on_ac and batt_cap is not None and batt_cap <= 15:
                    with self._power_lock:
                        if self.power_inhibitor_proc or self.dbus_inhibit_cookie is not None:
                            self._release_power_inhibit("Battery critical (<=15%), preserving hardware charge")
                    self.stop_event.wait(10.0)
                    continue

                is_active = self.is_executing_task
                activity_reasons = ["local_task_executing"] if is_active else []
                if not is_active:
                    activity = self.hub.get_swarm_activity(timeout_sec=1800)
                    if activity.get("active"):
                        is_active = True
                        activity_reasons = activity.get("reasons", ["swarm_activity"])

                with self._power_lock:
                    if is_active:
                        proc_dead = not self.power_inhibitor_proc or self.power_inhibitor_proc.poll() is not None
                        if proc_dead and self.dbus_inhibit_cookie is None:
                            self._acquire_power_inhibit(activity_reasons)
                    elif self.power_inhibitor_proc or self.dbus_inhibit_cookie is not None:
                        self._release_power_inhibit("Swarm is dormant / idle (>30m)")
            except (OSError, subprocess.SubprocessError, ValueError, KeyError) as err:
                sys.stderr.write(f"Notice: [agent] Power inhibitor loop error: {err}\n")

            self.stop_event.wait(10.0)

    def _acquire_power_inhibit(self, reasons: list[str]) -> None:
        self.dbus_inhibit_cookie, self.power_inhibitor_proc = acquire_power_inhibit(
            reasons, self.dbus_inhibit_cookie
        )

    def _release_power_inhibit(self, reason: str) -> None:
        release_power_inhibit(self.dbus_inhibit_cookie, self.power_inhibitor_proc, reason)
        self.dbus_inhibit_cookie = None
        self.power_inhibitor_proc = None

    def task_heartbeat_loop(self, task_id: str, done_event: threading.Event) -> None:
        while not done_event.is_set() and not self.stop_event.is_set():
            done_event.wait(10.0)
            if not done_event.is_set():
                self.hub.send_task_heartbeat(task_id, self.node_id)

    def _prepare_task_workspace(self) -> tuple[str | None, str | None]:
        """Validates auth/network/keyring preflight gates and resolves the worker root directory."""
        if self.agy_auth != "AUTHENTICATED":
            return None, "Antigravity CLI is not authenticated on this node. Run 'knot auth' to log in."
        if not is_online():
            return None, "Network or DNS offline on this node. Task deferred."
        if not is_kwallet_unlocked() and not has_oauth_token_file():
            print("[knot-agent] KWallet is locked on autologin node and no token file found; skipping headless agy execution")
            return None, "KWallet is locked on autologin node. Please unlock KWallet to execute tasks."

        candidates = (
            os.environ.get("KNOT_ROOT"),
            os.path.expanduser("~/.local/share/knot-mesh"),
            os.path.expanduser("~/knot-mesh"),
            os.path.expanduser("~/knot"),
            _REPO_ROOT,
        )
        for path in candidates:
            if path and os.path.isdir(path):
                return path, None
        return _REPO_ROOT, None

    def _build_agy_command(
        self, prompt: str, knot_dir: str, project: str,
        conversation_id: str | None, model: str | None,
    ) -> tuple[list[str], str]:
        """Builds the headless systemd-run command line for executing an agy prompt."""
        cmd = ["systemd-run", "--user", "--pipe"] + get_headless_systemd_env()
        if os.path.isdir(knot_dir):
            cmd.append(f"--working-directory={knot_dir}")

        cmd.extend([
            find_agy_binary(), "-p", prompt, "--output-format", "json",
            "--dangerously-skip-permissions", "--print-timeout", "30m0s",
        ])
        if project:
            cmd.extend(["--project", project])
        if conversation_id:
            cmd.extend(["--conversation", conversation_id])

        model_to_use = model or self.selected_model
        if model_to_use:
            cmd.extend(["--model", model_to_use])
        return cmd, model_to_use

    def _stream_task_process(
        self, cmd: list[str], conversation_id: str | None, start_ts: float
    ) -> tuple[subprocess.CompletedProcess[str] | None, tuple[str, str, str, float, int] | None]:
        """Runs the agy subprocess while concurrently tailing its transcript to Hub."""
        stop_tail = threading.Event()

        def _tail_worker() -> None:
            transcript_path = discover_transcript_path(conversation_id, start_ts, stop_tail)
            if not transcript_path or not os.path.exists(transcript_path):
                while not stop_tail.is_set():
                    time.sleep(1.0)
                    self.current_activity["elapsed_sec"] = round(time.time() - start_ts, 1)
                    self.hub.post_node_activity(self.node_id, self.current_activity)
                return

            last_hb = time.time()
            try:
                with open(transcript_path, "r", encoding="utf-8", errors="replace") as tf:
                    if conversation_id:
                        tf.seek(0, os.SEEK_END)
                    while not stop_tail.is_set():
                        line = tf.readline()
                        if line and line.strip():
                            try:
                                if apply_transcript_event(self.current_activity, json.loads(line), start_ts):
                                    self.hub.post_node_activity(self.node_id, self.current_activity)
                                    last_hb = time.time()
                            except (ValueError, json.JSONDecodeError, TypeError) as err:
                                sys.stderr.write(f"Notice: [agent] Malformed transcript line skipped: {err}\n")
                        else:
                            now_t = time.time()
                            if now_t - last_hb >= 1.5:
                                self.current_activity["elapsed_sec"] = round(now_t - start_ts, 1)
                                self.hub.post_node_activity(self.node_id, self.current_activity)
                                last_hb = now_t
                            time.sleep(0.25)
            except OSError as err:
                sys.stderr.write(f"Notice: [agent] Transcript tail stopped ({transcript_path}): {err}\n")

        tail_thread = threading.Thread(target=_tail_worker, daemon=True)
        tail_thread.start()
        try:
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=1800)
            return proc, None
        except subprocess.TimeoutExpired:
            return None, ("TIMEOUT", "Task exceeded maximum allowed runtime (1800s)", conversation_id or "", 1800.0, 0)
        except (OSError, subprocess.SubprocessError) as err:
            sys.stderr.write(f"Notice: [agent] Subprocess execution error: {err}\n")
            return None, ("ERROR", f"Subprocess execution error: {err}", conversation_id or "", round(time.time() - start_ts, 2), 0)
        finally:
            stop_tail.set()
            tail_thread.join(timeout=0.5)

    def _parse_task_output(
        self, proc: subprocess.CompletedProcess[str], conversation_id: str | None, duration_sec: float
    ) -> tuple[str, str, str, float, int]:
        """Extracts structured status, response, session_id, duration, and token count from agy output."""
        raw_out = proc.stdout.strip()
        json_line = None
        for line in reversed(raw_out.splitlines()):
            stripped = line.strip()
            if stripped.startswith("{") and '"status"' in stripped:
                json_line = stripped
                break

        if json_line:
            try:
                data = json.loads(json_line)
                raw_status = data.get("status", "SUCCESS" if proc.returncode == 0 else "FAILED")
                status = "COMPLETED" if raw_status in ("SUCCESS", "COMPLETED") else raw_status
                response = data.get("response", "")
                session_id = data.get("conversation_id", "") or conversation_id or ""
                dur = float(data.get("duration_seconds", duration_sec))
                tokens = int(data.get("usage", {}).get("total_tokens", 0))
                return status, response, session_id, dur, tokens
            except (ValueError, json.JSONDecodeError, TypeError) as err:
                sys.stderr.write(f"Notice: [agent] Failed to parse agy JSON telemetry: {err}\n")

        status = "COMPLETED" if proc.returncode == 0 else "FAILED"
        err_msg = raw_out or proc.stderr.strip() or f"Process exited with code {proc.returncode}"
        return status, err_msg, conversation_id or "", duration_sec, 0

    def execute_agy_task(
        self, prompt: str, project: str = "knot", conversation_id: str | None = None,
        task_id: str | None = None, task_title: str | None = None, model: str | None = None,
    ) -> tuple[str, str, str, float, int]:
        """
        Executes a prompt via `agy` inside a user systemd slice with sequential locking
        and real-time transcript streaming to Knot Hub.
        Returns: (status, response, session_id, duration_sec, tokens_used)
        """
        knot_dir, preflight_err = self._prepare_task_workspace()
        if preflight_err or knot_dir is None:
            return "ERROR", preflight_err or "Failed to prepare task workspace.", "", 0.0, 0

        cmd, model_to_use = self._build_agy_command(prompt, knot_dir, project, conversation_id, model)

        with self._exec_lock:
            self.is_executing_task = True
            start_ts = time.time()
            self.current_activity = {
                "is_executing": True, "node_id": self.node_id, "task_id": task_id,
                "task_title": task_title or ("Swarm Turn" if not task_id else "Worker Task"),
                "conv_id": conversation_id or "knot", "model": model_to_use, "step_index": 0,
                "status": "THINKING", "tool_name": None,
                "tool_action": "Planning steps & analyzing context...", "tool_summary": "Planning",
                "command": None, "thinking_snippet": None, "started_at": start_ts,
                "elapsed_sec": 0.0, "last_updated": start_ts,
            }
            self.hub.post_node_activity(self.node_id, self.current_activity)
            try:
                proc, error_tuple = self._stream_task_process(cmd, conversation_id, start_ts)
                if error_tuple is not None or proc is None:
                    return error_tuple or ("ERROR", "Task execution failed.", conversation_id or "", 0.0, 0)
                return self._parse_task_output(proc, conversation_id, round(time.time() - start_ts, 2))
            finally:
                self.is_executing_task = False
                self.current_activity = {
                    "is_executing": False, "node_id": self.node_id, "status": "IDLE",
                    "tool_action": None, "elapsed_sec": round(time.time() - start_ts, 1),
                    "last_updated": time.time(),
                }
                self.hub.post_node_activity(self.node_id, self.current_activity)

    def run(self) -> None:
        print(f"[*] Knot Swarm Worker starting on node: {self.node_id} ({self.hostname})")
        print(f"[*] Capabilities: {', '.join(self.capabilities)}")
        print(f"[*] Hub URL: {self.hub.hub_url}")

        self.agy_ver, self.agy_auth = get_agy_info()
        print(f"[*] Antigravity CLI: {self.agy_ver} (Auth: {self.agy_auth})")

        threading.Thread(target=self.heartbeat_worker, daemon=True).start()
        threading.Thread(target=self._refresh_quota_bg, daemon=True).start()
        threading.Thread(target=self.power_inhibitor_worker, daemon=True).start()

        while not self.stop_event.is_set():
            task = self.hub.claim_task(self.node_id, self.capabilities)
            if not task:
                self.stop_event.wait(DEFAULT_POLL_INTERVAL)
                continue

            task_id = task["id"]
            title = task.get("title", "Untitled Task")
            prompt = task.get("prompt", "")
            raw_meta = task.get("meta")
            task_meta: dict = {}
            if isinstance(raw_meta, dict):
                task_meta = raw_meta
            elif isinstance(raw_meta, str) and raw_meta.strip():
                try:
                    parsed_meta = json.loads(raw_meta)
                    if isinstance(parsed_meta, dict):
                        task_meta = parsed_meta
                except (ValueError, json.JSONDecodeError) as err:
                    sys.stderr.write(f"Notice: [agent] Invalid task meta JSON for {task_id[:8]}: {err}\n")

            task_project = task_meta.get("project") or "knot"
            task_conv = task_meta.get("conversation_id") or None
            task_model = task_meta.get("model")

            print(f"\n[+] Claimed Task: [{task_id[:8]}] {title} (Project: {task_project})")
            print(f"    Prompt: \"{prompt[:80]}...\"")

            task_done = threading.Event()
            threading.Thread(target=self.task_heartbeat_loop, args=(task_id, task_done), daemon=True).start()
            try:
                status, response, session_id, dur, tokens = self.execute_agy_task(
                    prompt=prompt, project=task_project, conversation_id=task_conv,
                    task_id=task_id, task_title=title, model=task_model,
                )
            finally:
                task_done.set()

            print(f"[✓] Completed [{task_id[:8]}] in {dur}s ({tokens} tokens) | Status: {status}")
            self.hub.post_task_result(
                task_id=task_id, node_id=self.node_id, status=status, result=response,
                session_id=session_id, duration_sec=dur, tokens_used=tokens,
            )
            threading.Thread(target=self._refresh_quota_bg, daemon=True).start()


def main() -> None:
    hub_url = resolve_hub_url()
    worker = AgentWorker(hub_url=hub_url)

    def handle_sig(sig, frame):
        print("\n[*] Stopping Knot Swarm Worker...")
        worker.stop_event.set()
        with worker._power_lock:
            worker._release_power_inhibit("Daemon shutdown")
        sys.exit(0)

    signal.signal(signal.SIGINT, handle_sig)
    signal.signal(signal.SIGTERM, handle_sig)
    worker.run()


if __name__ == "__main__":
    main()
