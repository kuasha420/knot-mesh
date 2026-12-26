"""Frontier model catalog, dynamic CLI discovery, and quota countdown helpers."""

import os
import re
import shutil
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone
from typing import Optional

OFFICIAL_MODELS: list[dict[str, str]] = [
    {
        "id": "gemini-4-neon-high",
        "name": "Gemini 4 Neon (High)",
        "tier": "neon",
        "provider": "google",
        "description": "Frontier Gemini 4 Neon reasoning model (high effort)",
    },
    {
        "id": "gemini-4-neon-medium",
        "name": "Gemini 4 Neon (Medium)",
        "tier": "neon",
        "provider": "google",
        "description": "Balanced Gemini 4 Neon reasoning model (medium effort)",
    },
    {
        "id": "gemini-4-neon-xhigh",
        "name": "Gemini 4 Neon (XHigh)",
        "tier": "neon",
        "provider": "google",
        "description": "Maximum reasoning effort Gemini 4 Neon model",
    },
    {
        "id": "gemini-helium-high",
        "name": "Gemini Helium (High)",
        "tier": "helium",
        "provider": "google",
        "description": "High-speed Gemini Helium model with high reasoning effort",
    },
    {
        "id": "gemini-helium-medium",
        "name": "Gemini Helium (Medium)",
        "tier": "helium",
        "provider": "google",
        "description": "Ultra-responsive Gemini Helium model for rapid iteration",
    },
    {
        "id": "gemini-4-carbon-high",
        "name": "Gemini 4 Carbon (High)",
        "tier": "carbon",
        "provider": "google",
        "description": "Heavyweight Gemini 4 Carbon model for deep architecture",
    },
    {
        "id": "gemini-4-hydrogen-high",
        "name": "Gemini 4 Hydrogen (High)",
        "tier": "hydrogen",
        "provider": "google",
        "description": "Efficient Gemini 4 Hydrogen model for high-throughput tasks",
    },
]

AVAILABLE_MODELS = OFFICIAL_MODELS
DEFAULT_SWARM_MODEL = os.environ.get("KNOT_DEFAULT_MODEL", "gemini-4-neon-high")

_MODELS_CACHE_TTL_SEC = 300.0
_MODELS_REFRESH_TIMEOUT_SEC = 15
_cached_live_models: Optional[list[dict[str, str]]] = None
_cached_live_models_ts: float = 0.0
_models_lock = threading.Lock()
_models_refresh_inflight = False
_ANSI_RE = re.compile(r"\x1B(?:[@-Z\\-_]|\[[0-?]*[ -/]*[@-~])")


def _classify_model(model_id: str) -> tuple[str, str]:
    mid = model_id.lower()
    if "neon" in mid:
        tier = "neon"
    elif "helium" in mid:
        tier = "helium"
    elif "carbon" in mid:
        tier = "carbon"
    elif "hydrogen" in mid:
        tier = "hydrogen"
    elif "flash" in mid:
        tier = "flash"
    elif "pro" in mid:
        tier = "pro"
    elif "claude" in mid:
        tier = "claude"
    elif "oss" in mid:
        tier = "oss"
    else:
        tier = "general"

    if "gemini" in mid:
        provider = "google"
    elif "claude" in mid:
        provider = "anthropic"
    elif "gpt" in mid:
        provider = "openai"
    else:
        provider = "other"

    return tier, provider


def _parse_agy_models_output(stdout: str) -> list[dict[str, str]]:
    parsed: list[dict[str, str]] = []
    for line in stdout.splitlines():
        clean = _ANSI_RE.sub("", line).strip()
        if not clean or "Fetching" in clean or clean.startswith(("⠋", "⠙")):
            continue
        parts = clean.split(None, 1)
        if len(parts) == 2:
            mid, mname = parts[0].strip(), parts[1].strip()
            tier, prov = _classify_model(mid)
            parsed.append({
                "id": mid,
                "name": mname,
                "tier": tier,
                "provider": prov,
                "description": f"Antigravity official model: {mname}",
            })
    return parsed


def _refresh_models_async(agy_bin: str) -> None:
    global _cached_live_models, _cached_live_models_ts, _models_refresh_inflight
    try:
        res = subprocess.run(
            [agy_bin, "models"],
            capture_output=True,
            text=True,
            timeout=_MODELS_REFRESH_TIMEOUT_SEC,
            check=False,
        )
        parsed = (
            _parse_agy_models_output(res.stdout)
            if (res.returncode == 0 and res.stdout)
            else []
        )
        with _models_lock:
            if parsed:
                _cached_live_models = parsed
            elif _cached_live_models is None:
                _cached_live_models = OFFICIAL_MODELS
            _cached_live_models_ts = time.time()
    except (OSError, subprocess.SubprocessError) as exc:
        sys.stderr.write(f"[knot-hub] Error querying agy models: {exc}\n")
        with _models_lock:
            if _cached_live_models is None:
                _cached_live_models = OFFICIAL_MODELS
            _cached_live_models_ts = time.time()
    finally:
        with _models_lock:
            _models_refresh_inflight = False


def get_available_models() -> list[dict[str, str]]:
    """Return cached/static models immediately and trigger async background refresh if stale."""
    global _cached_live_models, _cached_live_models_ts, _models_refresh_inflight
    now = time.time()
    should_refresh = False
    with _models_lock:
        current = _cached_live_models or OFFICIAL_MODELS
        is_stale = (
            _cached_live_models is None
            or (now - _cached_live_models_ts >= _MODELS_CACHE_TTL_SEC)
        )
        if is_stale and not _models_refresh_inflight:
            _models_refresh_inflight = True
            should_refresh = True

    if should_refresh:
        agy_bin = shutil.which("agy") or os.path.expanduser("~/.local/bin/agy")
        if agy_bin and os.path.exists(agy_bin):
            thread = threading.Thread(
                target=_refresh_models_async,
                args=(agy_bin,),
                daemon=True,
                name="knot-models-refresh",
            )
            thread.start()
        else:
            with _models_lock:
                if _cached_live_models is None:
                    _cached_live_models = OFFICIAL_MODELS
                _cached_live_models_ts = now
                _models_refresh_inflight = False

    return current


def format_reset_countdown(reset_iso: Optional[str]) -> str:
    """Format an ISO-8601 quota reset timestamp into a concise relative countdown."""
    if not reset_iso:
        return "-"
    try:
        clean_iso = re.sub(r"(\.\d{6})\d+", r"\1", str(reset_iso))
        dt = datetime.fromisoformat(clean_iso.replace("Z", "+00:00"))
        now = datetime.now(timezone.utc)
        secs = int((dt - now).total_seconds())
        if secs <= 0:
            return "Ready"
        hrs = secs // 3600
        mins = (secs % 3600) // 60
        days = hrs // 24
        if days > 0:
            return f"in {days}d {hrs % 24}h"
        return f"in {hrs}h {mins}m"
    except (ValueError, TypeError) as exc:
        sys.stderr.write(f"[knot-hub] Invalid reset countdown timestamp '{reset_iso}': {exc}\n")
        return str(reset_iso)[:16]
