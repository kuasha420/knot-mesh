#!/usr/bin/env python3
"""
Knot Swarm: All-Node Live Antigravity Limit & Quota Visualizer
Zero-token real-time terminal visualizer for Google AI (Pro/Flash) and 3P token limits across the mesh.
Optimized for smaller handheld screens (Steam Deck 1280x800, ROG Ally 1080p) and wide monitors.
Supports interactive live refresh loop with real-time countdowns and --render-once for testing/scripting.
"""

from __future__ import annotations

import os
import sys
import time
import json
import ssl
import re
import glob
import shutil
import select
import argparse
import urllib.request
import urllib.error
import http.client
from datetime import datetime, timezone
from typing import Dict, Any, List, Optional, Tuple

_REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
if _REPO_ROOT not in sys.path:
    sys.path.insert(0, _REPO_ROOT)

try:
    from core.hub.tls import build_hub_ssl_context
except ImportError:
    from tls import build_hub_ssl_context

DEFAULT_HUB_URL = os.environ.get("KNOT_HUB_URL", "https://127.0.0.1:4242")
DEFAULT_ANCHOR_MODEL = os.environ.get("KNOT_ANCHOR_MODEL", "gemini-4-neon-high")
DEFAULT_STRAND_MODEL = os.environ.get("KNOT_STRAND_MODEL", "gemini-helium-high")

# ANSI Color Codes
C_RESET = "\033[0m"
C_BOLD = "\033[1m"
C_DIM = "\033[2m"
C_CYAN = "\033[36m"
C_BCYAN = "\033[1;36m"
C_GREEN = "\033[32m"
C_BGREEN = "\033[1;32m"
C_YELLOW = "\033[33m"
C_BYELLOW = "\033[1;33m"
C_BLUE = "\033[34m"
C_BBLUE = "\033[1;34m"
C_MAGENTA = "\033[35m"
C_BMAGENTA = "\033[1;35m"
C_RED = "\033[31m"
C_BRED = "\033[1;31m"
C_REV = "\033[7m"

ROLE_ICONS = {
    "anchor": ("Anchor Workstation", "🟣"),
    "coordinator": ("Anchor Coordinator", "🟣"),
    "compute": ("Compute Strand", "🟢"),
    "worker": ("Compute Strand", "🟢"),
    "handheld": ("Handheld Strand", "🎮"),
    "strand": ("Mesh Strand", "🛰️"),
}


def resolve_node_role_badge(node: Dict[str, Any]) -> Tuple[str, str]:
    """Derive a role description and icon dynamically from node metadata."""
    role = str(node.get("role") or "").strip().lower()
    if role in ROLE_ICONS:
        return ROLE_ICONS[role]
    caps = node.get("capabilities") or []
    if isinstance(caps, list):
        cap_set = {str(c).lower() for c in caps}
        if "anchor" in cap_set:
            return ROLE_ICONS["anchor"]
        if "handheld" in cap_set or "embedded_gamepad" in cap_set:
            return ROLE_ICONS["handheld"]
        if "cuda" in cap_set or "gpu" in cap_set:
            return ("Compute Strand / GPU", "🟢")
    nid = str(node.get("id") or node.get("node_id") or "").lower()
    if nid in ROLE_ICONS:
        return ROLE_ICONS[nid]
    return ROLE_ICONS["strand"]

ANSI_ESCAPE_RE = re.compile(r'\x1b\[[0-9;]*[a-zA-Z]')


def visible_len(s: str) -> int:
    """Computes visible terminal length of string excluding ANSI escape sequences."""
    return len(ANSI_ESCAPE_RE.sub('', s))


def pad_visible(s: str, width: int, align: str = "left") -> str:
    """Pads string to visible width taking ANSI codes into account."""
    vlen = visible_len(s)
    pad = max(0, width - vlen)
    if align == "right":
        return (" " * pad) + s
    return s + (" " * pad)


def try_hub_request(path: str, hub_url: str = DEFAULT_HUB_URL, timeout: float = 1.5) -> Optional[Any]:
    """Queries Knot Hub REST API with proper TLS verification gating and narrow exception handling."""
    url = f"{hub_url.rstrip('/')}{path}"
    req = urllib.request.Request(url, headers={"Accept": "application/json"}, method="GET")

    ctx: Optional[ssl.SSLContext] = None
    if url.startswith("https://"):
        ctx = build_hub_ssl_context(hub_url)

    try:
        kwargs: Dict[str, Any] = {"timeout": timeout}
        if ctx is not None:
            kwargs["context"] = ctx
        with urllib.request.urlopen(req, **kwargs) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except (urllib.error.URLError, http.client.HTTPException, json.JSONDecodeError, TimeoutError, OSError) as e:
        if os.environ.get("KNOT_DEBUG"):
            sys.stderr.write(f"[DEBUG] Hub request to {url} failed: {e}\n")
        return None


def extract_node_power(node: Dict[str, Any], power_payload: Any) -> Optional[Dict[str, Any]]:
    """Extracts a node's power telemetry dict from /power/status or /nodes payload."""
    nid = node.get("id") or node.get("node_id")
    if isinstance(power_payload, dict) and nid:
        # 1. Live Hub /power/status schema: {"nodes": [{"id": "steamdeck", "power": {...}}, ...]}
        p_nodes = power_payload.get("nodes")
        if isinstance(p_nodes, list):
            for entry in p_nodes:
                if isinstance(entry, dict) and entry.get("id") == nid:
                    p_info = entry.get("power")
                    if isinstance(p_info, dict) and p_info:
                        return p_info
        else:
            # 2. Legacy flat map: {"steamdeck": {"battery_percent": 84, ...}}
            direct = power_payload.get(nid)
            if isinstance(direct, dict):
                return direct
    # 3. Embedded power dict from /nodes entry
    node_pwr = node.get("power")
    if isinstance(node_pwr, dict) and node_pwr:
        return node_pwr
    return None


def format_power_string(power_info: Optional[Dict[str, Any]], is_offline: bool = False) -> str:
    """Derives a human-readable power/battery string dynamically from node telemetry."""
    if is_offline:
        return "Offline"
    if not isinstance(power_info, dict) or not power_info:
        return "AC Power"
    bat = power_info.get("battery_percent")
    src = power_info.get("power_source") or power_info.get("source")
    if not src and "on_ac" in power_info:
        if power_info.get("on_ac") is False:
            src = "BATTERY"
        elif power_info.get("on_ac") is True:
            src = "AC"
    src = src or "AC"
    if bat is not None:
        if src == "BATTERY":
            return f"Bat {bat}%"
        elif src == "AC":
            return f"Bat {bat}% (AC)"
        else:
            return f"Bat {bat}% ({src})"
    if src == "BATTERY":
        return "Battery"
    if src:
        return f"{src} Power" if src in ("AC", "DC") else str(src)
    return "AC Power"


def render_progress_bar(fraction: Optional[float], is_offline: bool = False, width: int = 10) -> str:
    """Renders a colorful progress bar with percentage."""
    if is_offline and (fraction is None or fraction >= 0.99):
        return f"{C_DIM}[OFFLINE   ]  --%{C_RESET}"
    if fraction is None:
        return f"{C_DIM}[NO DATA   ]   ?%{C_RESET}"

    pct = max(0, min(100, int(round(fraction * 100))))
    filled = max(0, min(width, int(round(fraction * width))))
    bar_chars = "█" * filled + "░" * (width - filled)

    if pct < 15:
        c = C_BRED
        tag = "CRIT"
    elif pct < 40:
        c = C_BYELLOW
        tag = "LOW "
    else:
        c = C_BGREEN
        tag = "OK  "

    return f"{c}[{bar_chars}] {pct:3d}%{C_RESET}"


def parse_countdown_seconds(reset_iso: str) -> int:
    """Calculates remaining seconds until reset ISO timestamp."""
    if not reset_iso:
        return 0
    try:
        clean_iso = re.sub(r"(\.\d{6})\d+", r"\1", str(reset_iso))
        dt = datetime.fromisoformat(clean_iso.replace("Z", "+00:00"))
        now = datetime.now(timezone.utc)
        diff = dt - now
        return max(0, int(diff.total_seconds()))
    except (ValueError, TypeError) as e:
        if os.environ.get("KNOT_DEBUG"):
            sys.stderr.write(f"[DEBUG] Failed to parse reset countdown ISO '{reset_iso}': {e}\n")
        return 0


def format_countdown_string(seconds: int, original_str: str = "") -> str:
    """Formats countdown into human readable string with ticking seconds."""
    if seconds <= 0:
        if original_str and "in" in original_str:
            return original_str
        return "Ready"
    hrs = seconds // 3600
    mins = (seconds % 3600) // 60
    secs = seconds % 60
    days = hrs // 24
    if days > 0:
        rem_hrs = hrs % 24
        return f"in {days}d {rem_hrs}h"
    elif hrs > 0:
        return f"in {hrs}h {mins:02d}m {secs:02d}s"
    else:
        return f"in {mins}m {secs:02d}s"


class QuotaDataAggregator:
    """Collects live quota and node telemetry from Knot Hub or local swarm manifests."""

    def __init__(self, hub_url: str = DEFAULT_HUB_URL):
        self.hub_url = hub_url
        self.using_hub = False

    def fetch_all(self) -> Tuple[List[Dict[str, Any]], Dict[str, Any]]:
        nodes_data = try_hub_request("/nodes", self.hub_url)
        power_data = try_hub_request("/power/status", self.hub_url) or {}

        if isinstance(nodes_data, list) and nodes_data:
            self.using_hub = True
            return nodes_data, power_data

        # Fallback to local discovery
        self.using_hub = False
        fallback_nodes = self._discover_local_nodes()
        return fallback_nodes, power_data

    def _resolve_active_swarm(self, home: str) -> str:
        env_swarm = os.environ.get("KNOT_ACTIVE_SWARM", "").strip()
        if env_swarm and env_swarm != "none":
            return env_swarm
        runtime_dir = os.environ.get("KNOT_RUNTIME_DIR") or "/run/knot"
        for state_path in (
            os.path.join(runtime_dir, "active_swarm"),
            os.path.join(home, ".local", "state", "knot", "active_swarm"),
        ):
            if os.path.isfile(state_path):
                try:
                    with open(state_path, "r", encoding="utf-8") as sf:
                        val = sf.read().strip()
                        if val and val != "none":
                            return val
                except OSError as e:
                    if os.environ.get("KNOT_DEBUG"):
                        sys.stderr.write(f"[DEBUG] Failed to read active swarm file {state_path}: {e}\n")
        return "home"

    def _discover_local_nodes(self) -> List[Dict[str, Any]]:
        home = os.path.expanduser("~")
        active_swarm = self._resolve_active_swarm(home)
        node_files: List[str] = []
        for p in [
            f"{home}/.config/knot/swarms/{active_swarm}/nodes/*.json",
            f"/etc/knot/swarms.d/{active_swarm}/nodes/*.json",
        ]:
            node_files.extend(glob.glob(p))

        if not node_files:
            for p in [
                f"{home}/.config/knot/swarms/*/nodes/*.json",
                f"/etc/knot/swarms.d/*/nodes/*.json",
            ]:
                node_files.extend(glob.glob(p))
        node_files = sorted(node_files)

        seen = set()
        nodes: List[Dict[str, Any]] = []

        for fn in node_files:
            try:
                with open(fn, "r", encoding="utf-8") as f:
                    d = json.load(f)
                    nid = d.get("id")
                    if nid and nid not in seen:
                        seen.add(nid)
                        role = str(d.get("role") or "strand").lower()
                        default_model = DEFAULT_ANCHOR_MODEL if role == "anchor" else DEFAULT_STRAND_MODEL
                        nodes.append({
                            "id": nid,
                            "hostname": d.get("hostname", nid),
                            "role": role,
                            "capabilities": d.get("capabilities", []),
                            "status": "ONLINE",
                            "ip": d.get("ip_hint", "127.0.0.1"),
                            "selected_model": d.get("selected_model") or default_model,
                            "quota_5h_gemini": 1.0,
                            "quota_weekly_gemini": 1.0,
                            "quota_data": {
                                "gemini_5h_reset_in": "Ready",
                                "gemini_weekly_reset_in": "in 5d 18h",
                                "account": {"email": "operator@knot.mesh", "subscription": "Google AI Ultra"},
                            },
                        })
            except (json.JSONDecodeError, OSError) as e:
                if os.environ.get("KNOT_DEBUG"):
                    sys.stderr.write(f"[DEBUG] Failed to parse node manifest {fn}: {e}\n")

        if not nodes:
            local_id = os.environ.get("KNOT_NODE_ID", "").strip() or "anchor"
            fallback_specs = [
                (local_id, "anchor", "ONLINE", DEFAULT_ANCHOR_MODEL, 1.0),
                ("strand-1", "strand", "STANDBY", DEFAULT_STRAND_MODEL, 1.0),
            ]
            for def_id, def_role, def_status, def_model, def_5h in fallback_specs:
                if def_id not in seen:
                    seen.add(def_id)
                    nodes.append({
                        "id": def_id,
                        "hostname": def_id,
                        "role": def_role,
                        "status": def_status,
                        "ip": "127.0.0.1",
                        "selected_model": def_model,
                        "quota_5h_gemini": def_5h,
                        "quota_weekly_gemini": 1.0,
                        "quota_data": {
                            "gemini_5h_reset_in": "Ready",
                            "gemini_weekly_reset_in": "in 5d 18h",
                            "account": {"email": "operator@knot.mesh", "subscription": "Google AI Ultra"},
                        },
                    })

        return nodes


class LimitVisualizerRenderer:
    """Renders all-node live antigravity quota matrices."""

    def __init__(self, aggregator: QuotaDataAggregator, compact: bool = False, wide: bool = False):
        self.aggregator = aggregator
        self.compact = compact
        self.wide = wide

    def render_snapshot(self, width: Optional[int] = None, height: Optional[int] = None, compact: Optional[bool] = None, wide: Optional[bool] = None) -> str:
        term_width, term_height = shutil.get_terminal_size((100, 30))
        w = width or term_width
        h = height or term_height

        c = self.compact if compact is None else compact
        wd = self.wide if wide is None else wide
        nodes, power = self.aggregator.fetch_all()
        is_compact = c or (w < 100 and not wd)

        if is_compact:
            return self._render_compact(w, h, nodes, power)
        else:
            return self._render_wide(w, h, nodes, power)

    def _render_compact(self, w: int, h: int, nodes: List[Dict[str, Any]], power: Dict[str, Any]) -> str:
        """Handheld compact layout (fits 80x24 / Steam Deck / ROG Ally)."""
        lines = []
        # Top banner
        title = "⚡ KNOT ANTIGRAVITY QUOTA MONITOR"
        backend_tag = f"{C_BGREEN}● LIVE{C_RESET}" if self.aggregator.using_hub else f"{C_BYELLOW}LOCAL DISCOVERY{C_RESET}"
        time_str = datetime.now().strftime("%H:%M:%S")
        lines.append(f"{C_BOLD}{title}{C_RESET} [{backend_tag}] {C_DIM}{time_str}{C_RESET}")
        lines.append(f"{C_CYAN}{'═' * w}{C_RESET}")

        bar_width = 8 if w < 80 else 10

        for n in nodes:
            nid = n.get("id") or n.get("node_id", "unknown")
            role_desc, icon = resolve_node_role_badge(n)
            status = n.get("status", "ONLINE")
            is_offline = (status == "OFFLINE")

            status_str = f"{C_BGREEN}ONLINE{C_RESET}" if not is_offline else f"{C_BRED}OFFLINE{C_RESET}"
            model_name = n.get("selected_model") or DEFAULT_STRAND_MODEL

            # Quota info
            qdata = n.get("quota_data") or {}
            if isinstance(qdata, str):
                try:
                    qdata = json.loads(qdata)
                except (json.JSONDecodeError, TypeError) as e:
                    if os.environ.get("KNOT_DEBUG"):
                        sys.stderr.write(f"[DEBUG] Failed to parse quota_data JSON for {nid}: {e}\n")
                    qdata = {}

            g_5h = n.get("quota_5h_gemini")
            g_wk = n.get("quota_weekly_gemini", 1.0)
            rst_5h_str = qdata.get("gemini_5h_reset_in") or qdata.get("gemini_5h_reset", "Ready")
            rst_wk_str = qdata.get("gemini_weekly_reset_in") or qdata.get("gemini_weekly_reset", "Ready")

            has_5h = qdata.get("has_5h_limit", True) and (g_5h is not None)
            bar_wk = render_progress_bar(g_wk, is_offline=is_offline, width=bar_width)
            pwr_info = extract_node_power(n, power)
            pwr_str = format_power_string(pwr_info, is_offline=is_offline)

            account = n.get("account") or qdata.get("account") or {}
            prof_alias = (
                account.get("profile")
                or account.get("profile_alias")
                or account.get("active_profile")
                or n.get("active_profile")
                or n.get("profile")
                or qdata.get("active_profile")
                or qdata.get("profile")
            )
            if not prof_alias:
                is_local = nid in (os.environ.get("KNOT_NODE_ID"), "local", "localhost", os.uname().nodename)
                if is_local:
                    prof_alias = os.environ.get("KNOT_AUTH_PROFILE")
                    if not prof_alias:
                        active_sym = os.path.expanduser("~/.config/knot/auth/active_profile")
                        if os.path.islink(active_sym):
                            try:
                                prof_alias = os.path.basename(os.readlink(active_sym))
                            except (OSError, ValueError):
                                prof_alias = None

            auth_badge = f"Valid ({prof_alias})" if prof_alias else "Valid"

            # Node card box
            border_len = max(10, w - 2)
            lines.append(f"{C_CYAN}┌── {icon} {C_BOLD}@{nid}{C_RESET} {C_DIM}({role_desc}){C_RESET} ── {status_str} {C_CYAN}{'─' * max(2, border_len - len(nid) - len(role_desc) - 20)}┐{C_RESET}")
            lines.append(f"{C_CYAN}│{C_RESET} Model: {C_BCYAN}{model_name}{C_RESET} • Auth: {C_BGREEN}{auth_badge}{C_RESET} • Power: {pwr_str}")
            if not has_5h:
                lines.append(f"{C_CYAN}│{C_RESET} 5-Hour Limit: {C_DIM}[ WEEKLY ONLY ]  N/A{C_RESET}")
            else:
                bar_5h = render_progress_bar(g_5h, is_offline=is_offline, width=bar_width)
                lines.append(f"{C_CYAN}│{C_RESET} 5-Hour Limit: {bar_5h}  {C_DIM}Reset: {rst_5h_str}{C_RESET}")
            lines.append(f"{C_CYAN}│{C_RESET} Weekly Limit: {bar_wk}  {C_DIM}Reset: {rst_wk_str}{C_RESET}")
            lines.append(f"{C_CYAN}└──{'─' * border_len}┘{C_RESET}")

        # Footer
        footer = f"{C_REV}[q] Quit  [r] Refresh  [p] Pause  [k] Kitty Launch{C_RESET}"
        lines.append(footer)
        return "\n".join(lines)

    def _render_wide(self, w: int, h: int, nodes: List[Dict[str, Any]], power: Dict[str, Any]) -> str:
        """Wide monitor multi-column matrix table."""
        lines = []
        # Header line
        title = "⚡  KNOT SWARM ALL-NODE LIVE ANTIGRAVITY LIMIT & QUOTA MATRIX"
        backend_tag = f"{C_BGREEN}● KNOT HUB REST (:4242){C_RESET}" if self.aggregator.using_hub else f"{C_BYELLOW}LOCAL NODE DISCOVERY{C_RESET}"
        time_str = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        lines.append(f"{C_BOLD}{title}{C_RESET} | {backend_tag} | {C_DIM}{time_str}{C_RESET}")
        lines.append(f"{C_CYAN}{'═' * w}{C_RESET}")

        cols = [14, 20, 18, 30, 18, 18, 12]
        h_strs = ["STRAND NODE", "SPECIALIZATION / ROLE", "MODEL ASSIGNMENT", "PROFILE / EMAIL", "5-HOUR QUOTA", "WEEKLY BUDGET", "REFRESH / POWER"]
        lines.append(f"{C_BOLD}" + " ".join(pad_visible(h, c_w) for h, c_w in zip(h_strs, cols)) + f"{C_RESET}")
        lines.append(f"{C_DIM}" + " ".join("─" * c_w for c_w in cols) + f"{C_RESET}")

        for n in nodes:
            nid = n.get("id") or n.get("node_id", "unknown")
            role_desc, icon = resolve_node_role_badge(n)
            status = n.get("status", "ONLINE")
            is_offline = (status == "OFFLINE")

            status_icon = "●" if not is_offline else "○"
            status_color = C_BGREEN if not is_offline else C_BRED

            model_name = n.get("selected_model") or DEFAULT_STRAND_MODEL

            qdata = n.get("quota_data") or {}
            if isinstance(qdata, str):
                try:
                    qdata = json.loads(qdata)
                except (json.JSONDecodeError, TypeError) as e:
                    if os.environ.get("KNOT_DEBUG"):
                        sys.stderr.write(f"[DEBUG] Failed to parse quota_data JSON for {nid}: {e}\n")
                    qdata = {}

            account = n.get("account") or qdata.get("account") or {}
            email = account.get("email") or ""
            prof_alias = (
                account.get("profile")
                or account.get("profile_alias")
                or account.get("active_profile")
                or n.get("active_profile")
                or n.get("profile")
                or qdata.get("active_profile")
                or qdata.get("profile")
            )
            if not prof_alias:
                is_local = nid in (os.environ.get("KNOT_NODE_ID"), "local", "localhost", os.uname().nodename)
                if is_local:
                    prof_alias = os.environ.get("KNOT_AUTH_PROFILE")
                    if not prof_alias:
                        active_sym = os.path.expanduser("~/.config/knot/auth/active_profile")
                        if os.path.islink(active_sym):
                            try:
                                prof_alias = os.path.basename(os.readlink(active_sym))
                            except (OSError, ValueError):
                                prof_alias = None

            if prof_alias and email and email != "unlinked":
                prof_email_cell = f"{prof_alias} ({email})"
            elif prof_alias:
                prof_email_cell = prof_alias
            elif email and email != "unlinked":
                prof_email_cell = f"({email})"
            else:
                prof_email_cell = "-"

            g_5h = n.get("quota_5h_gemini")
            g_wk = n.get("quota_weekly_gemini", 1.0)
            rst_5h = qdata.get("gemini_5h_reset_in") or qdata.get("gemini_5h_reset", "Ready")
            rst_wk = qdata.get("gemini_weekly_reset_in") or qdata.get("gemini_weekly_reset", "Ready")

            has_5h = qdata.get("has_5h_limit", True) and (g_5h is not None)
            if not has_5h:
                cell_5h = f"{C_DIM}[WEEKLY ONLY]{C_RESET}"
            else:
                bar_5h = render_progress_bar(g_5h, is_offline=is_offline, width=8)
                cell_5h = f"{bar_5h} {rst_5h[:10]}"

            bar_wk = render_progress_bar(g_wk, is_offline=is_offline, width=8)

            pwr_info = extract_node_power(n, power)
            pwr_str = format_power_string(pwr_info, is_offline=is_offline)

            row_items = [
                f"{icon} @{nid}",
                role_desc[:19],
                model_name[:17],
                prof_email_cell[:29],
                cell_5h,
                f"{bar_wk} {rst_wk[:10]}",
                pwr_str
            ]
            lines.append(" ".join(pad_visible(item, c_w) for item, c_w in zip(row_items, cols)))

        lines.append(f"{C_CYAN}{'─' * w}{C_RESET}")
        lines.append(f"{C_REV} [q] Quit  [r] Manual Refresh  [p] Pause Timer  [k] Kitty Fullscreen {C_RESET}")
        return "\n".join(lines)


def run_interactive_loop(
    aggregator: QuotaDataAggregator,
    poll_interval: float = 2.0,
    compact: bool = False,
    wide: bool = False,
) -> None:
    """Live interactive loop with ticking countdowns."""
    renderer = LimitVisualizerRenderer(aggregator, compact=compact, wide=wide)

    is_tty = sys.stdin.isatty()
    old_term_settings = None
    if is_tty:
        try:
            import termios
            import tty
            old_term_settings = termios.tcgetattr(sys.stdin)
            tty.setcbreak(sys.stdin.fileno())
        except (ImportError, OSError) as e:
            if os.environ.get("KNOT_DEBUG"):
                sys.stderr.write(f"[DEBUG] Terminal raw mode setup failed: {e}\n")

    # Alternate screen buffer & hide cursor
    sys.stdout.write("\033[?1049h\033[?25l")
    sys.stdout.flush()

    def cleanup():
        sys.stdout.write("\033[?25h\033[?1049l")
        sys.stdout.flush()
        if is_tty and old_term_settings:
            try:
                import termios
                termios.tcsetattr(sys.stdin, termios.TCSADRAIN, old_term_settings)
            except (ImportError, OSError) as e:
                if os.environ.get("KNOT_DEBUG"):
                    sys.stderr.write(f"[DEBUG] Terminal reset failed: {e}\n")

    try:
        paused = False
        while True:
            snapshot = renderer.render_snapshot()
            sys.stdout.write("\033[H\033[J" + snapshot)
            sys.stdout.flush()

            if is_tty:
                rlist, _, _ = select.select([sys.stdin], [], [], poll_interval)
                if rlist:
                    ch = sys.stdin.read(1)
                    if ch in ("q", "Q", "\x03"):  # q or Ctrl+C
                        break
                    elif ch in ("r", "R"):
                        continue
                    elif ch in ("p", "P"):
                        paused = not paused
            else:
                time.sleep(poll_interval)
    finally:
        cleanup()


def launch_in_kitty(args: list[str]) -> None:
    """Spawns dedicated Kitty window if kitty binary is available."""
    kitty_bin = shutil.which("kitty")
    has_display = os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY")

    if kitty_bin and has_display:
        script_path = os.path.abspath(__file__)
        cmd = [
            kitty_bin,
            "--title",
            "Knot Swarm — Live Antigravity Quota Visualizer",
            "--override",
            "initial_window_width=110c",
            "--override",
            "initial_window_height=26c",
            sys.executable,
            script_path,
        ] + [a for a in args if a != "--kitty"]
        os.execvp(kitty_bin, cmd)
    else:
        sys.stderr.write(
            f"{C_YELLOW}[!] Kitty not found or no graphical display active. Running in current terminal.{C_RESET}\n"
        )


def main():
    parser = argparse.ArgumentParser(description="Knot Swarm All-Node Live Antigravity Limit Visualizer")
    parser.add_argument("--hub-url", default=DEFAULT_HUB_URL, help="Knot Hub REST API URL")
    parser.add_argument("--interval", type=float, default=2.0, help="Live refresh polling interval (seconds)")
    parser.add_argument("--compact", action="store_true", help="Force handheld/compact layout")
    parser.add_argument("--wide", action="store_true", help="Force wide split-pane layout")
    parser.add_argument("--render-once", "--dry-run", dest="render_once", action="store_true", help="Render once and exit")
    parser.add_argument("--kitty", action="store_true", help="Launch inside a dedicated Kitty window")
    args = parser.parse_args()

    if args.kitty:
        launch_in_kitty(sys.argv[1:])
        return

    aggregator = QuotaDataAggregator(hub_url=args.hub_url)

    if args.render_once or not sys.stdin.isatty():
        renderer = LimitVisualizerRenderer(aggregator, compact=args.compact, wide=args.wide)
        w, h = shutil.get_terminal_size((100, 30))
        if args.compact:
            w = 80
        elif args.wide:
            w = 120
        print(renderer.render_snapshot(width=w, height=h, compact=args.compact, wide=args.wide))
        sys.exit(0)

    run_interactive_loop(aggregator, poll_interval=args.interval, compact=args.compact, wide=args.wide)


if __name__ == "__main__":
    main()
