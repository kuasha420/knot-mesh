#!/usr/bin/env python3
"""
Knot Swarm Agent Authentication, Keyring & Quota Telemetry Helpers
Manages KWallet/Secret Service lock probes, OAuth token file synchronization,
bounded in-memory Google account info caching, Antigravity CLI discovery, and
zero-token model quota telemetry via `agy /usage`.
"""

from __future__ import annotations

from collections import OrderedDict
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

_REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
if _REPO_ROOT not in sys.path:
    sys.path.insert(0, _REPO_ROOT)

try:
    from core.hub.agent_sys import get_headless_systemd_env, is_headless, is_online
except ImportError:
    from agent_sys import get_headless_systemd_env, is_headless, is_online

MAX_ACCOUNT_CACHE = 4
_ACCOUNT_CACHE_TTL_SEC = 3600.0
_account_info_cache: OrderedDict[str, dict] = OrderedDict()
_account_subscription_tier: str = ""
_last_token_sig: str = ""


def _cache_put_account(token_sig: str, info: dict, cached_at: float) -> dict:
    """Stores an account entry in the bounded LRU cache, evicting oldest entries past MAX_ACCOUNT_CACHE."""
    if token_sig in _account_info_cache:
        _account_info_cache.move_to_end(token_sig)
    else:
        while len(_account_info_cache) >= MAX_ACCOUNT_CACHE:
            _account_info_cache.popitem(last=False)
    stored = dict(info)
    _account_info_cache[token_sig] = {"info": stored, "cached_at": cached_at}
    return dict(stored)


def _cache_get_latest() -> dict:
    """Returns a copy of the most recently cached account info, or empty dict."""
    if not _account_info_cache:
        return {}
    latest_key = next(reversed(_account_info_cache))
    return dict(_account_info_cache[latest_key]["info"])


def is_kwallet_unlocked() -> bool:
    """
    Checks if KWallet or the desktop Secret Service keyring is unlocked.
    Returns True if unlocked, or if KWallet is not enabled/installed.
    Returns False if KWallet/Secret Service is present and confirmed locked.
    """
    try:
        p_sec = subprocess.run(
            [
                "busctl", "--user", "get-property", "org.freedesktop.secrets",
                "/org/freedesktop/secrets/aliases/default",
                "org.freedesktop.Secret.Collection", "Locked",
            ],
            capture_output=True, text=True, timeout=1.5,
        )
        if p_sec.returncode == 0:
            if "false" in p_sec.stdout:
                return True
            if "true" in p_sec.stdout:
                return False
    except (OSError, subprocess.SubprocessError) as err:
        sys.stderr.write(f"Notice: [agent_auth] Secret Service lock check failed: {err}\n")

    for service, path in (
        ("org.kde.kwalletd6", "/modules/kwalletd6"),
        ("org.kde.kwalletd5", "/modules/kwalletd5"),
    ):
        try:
            p_enabled = subprocess.run(
                ["busctl", "--user", "call", service, path, "org.kde.KWallet", "isEnabled"],
                capture_output=True, text=True, timeout=1.5,
            )
            if p_enabled.returncode == 0 and "true" in p_enabled.stdout:
                wallet = "kdewallet"
                p_wallet = subprocess.run(
                    ["busctl", "--user", "call", service, path, "org.kde.KWallet", "localWallet"],
                    capture_output=True, text=True, timeout=1.5,
                )
                if p_wallet.returncode == 0:
                    match = re.search(r"\"([^\"]+)\"", p_wallet.stdout)
                    if match:
                        wallet = match.group(1)
                p_open = subprocess.run(
                    ["busctl", "--user", "call", service, path, "org.kde.KWallet", "isOpen", "s", wallet],
                    capture_output=True, text=True, timeout=1.5,
                )
                if p_open.returncode == 0:
                    if "true" in p_open.stdout:
                        return True
                    if "false" in p_open.stdout:
                        return False
        except (OSError, subprocess.SubprocessError) as err:
            sys.stderr.write(f"Notice: [agent_auth] KWallet DBus check ({service}) failed: {err}\n")

    try:
        p_st = subprocess.run(
            ["secret-tool", "search", "service", "gemini"],
            capture_output=True, text=True, timeout=1.5,
        )
        if p_st.returncode == 0 and p_st.stdout:
            for line in p_st.stdout.splitlines():
                if line.startswith("secret = "):
                    return bool(line[len("secret = "):].strip())
    except (OSError, subprocess.SubprocessError) as err:
        sys.stderr.write(f"Notice: [agent_auth] secret-tool fallback check failed: {err}\n")

    return True


def _oauth_token_candidates() -> tuple[str, str]:
    return (
        os.path.expanduser("~/.gemini/antigravity-cli/antigravity-oauth-token"),
        os.path.expanduser("~/.gemini/jetski-standalone-oauth-token"),
    )


def sync_oauth_token_file() -> dict | None:
    """
    Synchronizes and parses OAuth token from active profile token file or Secret Service fallback.
    Respects sandboxed profiles and avoids clobbering existing active symlinks.
    """
    candidates = _oauth_token_candidates()
    primary_token = candidates[0]

    for tf in candidates:
        if os.path.exists(tf) and os.path.getsize(tf) > 50:
            try:
                with open(tf, "r", encoding="utf-8") as f:
                    data = json.load(f)
                    if isinstance(data, dict) and (
                        "token" in data or "refresh_token" in data or "access_token" in data
                    ):
                        return data
            except (OSError, ValueError, json.JSONDecodeError) as err:
                sys.stderr.write(f"Notice: [agent_auth] Failed reading OAuth token file {tf}: {err}\n")

    if is_kwallet_unlocked():
        try:
            sp = subprocess.run(
                ["secret-tool", "search", "service", "gemini"],
                capture_output=True, text=True, timeout=3,
            )
            for line in sp.stdout.splitlines():
                if line.startswith("secret = "):
                    secret_json = line[len("secret = "):].strip()
                    if "refresh_token" in secret_json or "access_token" in secret_json:
                        parsed = json.loads(secret_json)
                        os.makedirs(os.path.dirname(primary_token), exist_ok=True)
                        with open(primary_token, "w", encoding="utf-8") as tf:
                            tf.write(secret_json + "\n")
                        os.chmod(primary_token, 0o600)
                        return parsed
        except (OSError, subprocess.SubprocessError, ValueError, json.JSONDecodeError) as err:
            sys.stderr.write(f"Notice: [agent_auth] Secret Service token sync failed: {err}\n")

    return None


def has_oauth_token_file() -> bool:
    """
    Checks if an OAuth token file exists on disk with a valid token payload.
    Allows headless operations on autologin nodes even if KWallet is locked.
    """
    for tf in _oauth_token_candidates():
        if os.path.exists(tf) and os.path.getsize(tf) > 50:
            try:
                with open(tf, "r", encoding="utf-8") as f:
                    data = json.load(f)
                    tok = data.get("token", {}) if isinstance(data, dict) else {}
                    if isinstance(tok, dict) and (tok.get("access_token") or tok.get("refresh_token")):
                        return True
            except (OSError, ValueError, json.JSONDecodeError) as err:
                sys.stderr.write(f"Notice: [agent_auth] Failed inspecting token file {tf}: {err}\n")
    return False


def fetch_account_info() -> dict:
    """
    Fetches Google account identity (email, name, picture) and subscription tier.
    Cached in a bounded LRU OrderedDict (max 4 tokens) for 1 hour to prevent API
    throttling, invalidating immediately on token change. Zero token cost.
    """
    global _account_subscription_tier, _last_token_sig
    now = time.time()
    tdata = sync_oauth_token_file()
    if not tdata:
        return _cache_get_latest()

    token_obj = tdata.get("token", {}) if isinstance(tdata.get("token"), dict) else {}
    access_token = token_obj.get("access_token")
    refresh_token = token_obj.get("refresh_token", "")
    token_expiry = token_obj.get("expiry", "")
    auth_method = tdata.get("auth_method", "consumer")
    token_sig = hashlib.sha256((refresh_token or access_token or "").encode("utf-8")).hexdigest()

    if _last_token_sig and _last_token_sig != token_sig:
        _account_subscription_tier = ""
    _last_token_sig = token_sig

    subscription = _account_subscription_tier or (
        "Google AI Pro" if auth_method == "consumer" else "Google Workspace"
    )

    cached_entry = _account_info_cache.get(token_sig)
    if (
        cached_entry
        and (now - cached_entry["cached_at"] < _ACCOUNT_CACHE_TTL_SEC)
        and cached_entry["info"].get("email")
    ):
        updated = dict(cached_entry["info"])
        updated["token_expiry"] = token_expiry
        if _account_subscription_tier:
            updated["subscription"] = _account_subscription_tier
        return _cache_put_account(token_sig, updated, cached_entry["cached_at"])

    result = {
        "email": "",
        "name": "",
        "picture": "",
        "subscription": subscription,
        "token_expiry": token_expiry,
        "auth_method": auth_method,
    }

    if not access_token or not is_online():
        if cached_entry:
            fallback = dict(cached_entry["info"])
            fallback["token_expiry"] = token_expiry
            return _cache_put_account(token_sig, fallback, cached_entry["cached_at"])
        return result

    try:
        req = urllib.request.Request(
            "https://www.googleapis.com/oauth2/v3/userinfo",
            headers={"Authorization": f"Bearer {access_token}"},
        )
        with urllib.request.urlopen(req, timeout=4.0) as resp:
            uinfo = json.loads(resp.read().decode("utf-8"))
            result["email"] = uinfo.get("email", "")
            result["name"] = uinfo.get("name", "")
            result["picture"] = uinfo.get("picture", "")
            if result["email"]:
                return _cache_put_account(token_sig, result, now)
    except (urllib.error.URLError, OSError, ValueError, json.JSONDecodeError) as err:
        sys.stderr.write(f"Notice: [agent_auth] Google userinfo request failed: {err}\n")
        if cached_entry:
            fallback = dict(cached_entry["info"])
            fallback["token_expiry"] = token_expiry
            return _cache_put_account(token_sig, fallback, cached_entry["cached_at"])

    return result


def find_agy_binary() -> str:
    """Locates the Antigravity CLI binary (`agy` or `antigravity`)."""
    local_bin = os.path.expanduser("~/.local/bin/agy")
    return (
        shutil.which("agy")
        or shutil.which("antigravity")
        or (local_bin if os.path.exists(local_bin) else None)
        or "/usr/bin/agy"
    )


def get_agy_info() -> tuple[str, str]:
    """Detects Antigravity CLI version and authentication status."""
    ver = "unknown"
    auth = "unknown"
    agy_bin = find_agy_binary()
    try:
        proc = subprocess.run([agy_bin, "--version"], capture_output=True, text=True, timeout=3)
        if proc.returncode == 0 and proc.stdout.strip():
            ver = proc.stdout.strip().split()[-1]
    except (OSError, subprocess.SubprocessError) as err:
        sys.stderr.write(f"Notice: [agent_auth] Failed to query agy version ({agy_bin}): {err}\n")
        ver = "not_found"

    tdata = sync_oauth_token_file()
    tok = tdata.get("token", {}) if isinstance(tdata, dict) else {}
    has_valid_token = bool(isinstance(tok, dict) and (tok.get("refresh_token") or tok.get("access_token")))

    if has_valid_token:
        return ver, "AUTHENTICATED"

    if not is_online():
        return ver, "UNAUTHENTICATED"

    if not is_kwallet_unlocked() and is_headless():
        print("[knot-agent] KWallet is locked on autologin node; skipping headless auth probe")
        return ver, "UNAUTHENTICATED"

    try:
        cmd = ["systemd-run", "--user", "--pipe"] + get_headless_systemd_env() + [
            agy_bin, "-p", "ping", "--output-format", "json",
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
        if proc.returncode == 0 and '"status":"SUCCESS"' in proc.stdout.replace(" ", ""):
            auth = "AUTHENTICATED"
        else:
            auth = "UNAUTHENTICATED"
    except (OSError, subprocess.SubprocessError) as err:
        sys.stderr.write(f"Notice: [agent_auth] Headless agy auth probe failed: {err}\n")
        auth = "UNAUTHENTICATED"

    return ver, auth


def fetch_model_quota() -> dict | None:
    """
    Queries `agy /usage` in JSON format to extract 5h and weekly quota fractions.
    Consumes zero tokens. Enforces headless shims and preflight network check.
    """
    global _account_subscription_tier
    if not is_online():
        return None

    if not is_kwallet_unlocked() and not has_oauth_token_file():
        print("[knot-agent] KWallet is locked on autologin node and no token file found; skipping headless quota probe")
        return None

    agy_bin = find_agy_binary()
    cmd = ["systemd-run", "--user", "--pipe"] + get_headless_systemd_env() + [
        agy_bin, "-p", "/usage", "--output-format", "json",
    ]
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=150)
        json_line = None
        for line in reversed(proc.stdout.strip().splitlines()):
            stripped = line.strip()
            if stripped.startswith("{") and ('"command"' in stripped or '"groups"' in stripped):
                json_line = stripped
                break
        if not json_line:
            return None

        data = json.loads(json_line)
        groups = data.get("command", {}).get("data", {}).get("groups", [])

        has_5h_bucket = False
        gemini_5h_val = None
        gemini_5h_reset = ""
        gemini_weekly_val = 1.0
        gemini_weekly_reset = ""
        tp_5h_val = None
        tp_5h_reset = ""
        tp_weekly_val = 1.0
        tp_weekly_reset = ""

        for group in groups:
            gname = group.get("name", "").lower()
            for bucket in group.get("buckets", []):
                window = bucket.get("window", "")
                frac = float(bucket.get("remaining_fraction", 1.0))
                reset = bucket.get("reset_time", "")
                bid = bucket.get("id", "")
                is_5h = window == "5h" or "5h" in bid
                is_weekly = window == "weekly" or "weekly" in bid

                if "gemini" in gname:
                    if is_5h:
                        has_5h_bucket = True
                        gemini_5h_val = frac
                        gemini_5h_reset = reset
                    elif is_weekly:
                        gemini_weekly_val = frac
                        gemini_weekly_reset = reset
                else:
                    if is_5h:
                        has_5h_bucket = True
                        tp_5h_val = frac
                        tp_5h_reset = reset
                    elif is_weekly:
                        tp_weekly_val = frac
                        tp_weekly_reset = reset

        tier = "Google AI Pro" if has_5h_bucket else "Antigravity Starter Quota"
        _account_subscription_tier = tier
        if _last_token_sig and _last_token_sig in _account_info_cache:
            entry = _account_info_cache[_last_token_sig]
            updated = dict(entry["info"])
            updated["subscription"] = tier
            _cache_put_account(_last_token_sig, updated, entry["cached_at"])

        acc_info = fetch_account_info()
        if acc_info:
            acc_info["subscription"] = tier

        return {
            "has_5h_limit": has_5h_bucket,
            "gemini_5h_fraction": gemini_5h_val,
            "gemini_5h_reset": gemini_5h_reset,
            "gemini_weekly_fraction": gemini_weekly_val,
            "gemini_weekly_reset": gemini_weekly_reset,
            "third_party_5h_fraction": tp_5h_val,
            "third_party_5h_reset": tp_5h_reset,
            "third_party_weekly_fraction": tp_weekly_val,
            "third_party_weekly_reset": tp_weekly_reset,
            "account": acc_info,
            "fetched_at": int(time.time()),
        }
    except (OSError, subprocess.SubprocessError, ValueError, json.JSONDecodeError, TypeError) as err:
        sys.stderr.write(f"[!] Quota fetch failed: {err}\n")
        return None
