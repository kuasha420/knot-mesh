"""Magic URL onboarding templates, distribution bundling, and OTP pairing coordination."""

import importlib.resources
import io
import os
import secrets
import sys
import tarfile
import threading
import time
from collections import OrderedDict
from typing import Any, Optional

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
DEFAULT_PORT = 4242
MAX_ENROLLMENT_SESSIONS = 64
_DIST_BUNDLE_TTL_SEC = 300.0


class EnrollmentCoordinator:
    """Manages ephemeral cryptographic 6-digit OTP pairing and synchronous CLI rendezvous."""

    def __init__(self) -> None:
        self.sessions: "OrderedDict[str, dict[str, Any]]" = OrderedDict()
        self.lock = threading.Lock()

    def create_invite(self, expires_in: int = 600, anchor_ip: str = "") -> dict[str, Any]:
        pin = f"{secrets.randbelow(900000) + 100000}"
        from core.hub.tls import ensure_hub_tls

        tls_info = ensure_hub_tls()
        fp_short = tls_info["fingerprint_short"]
        token = f"{pin}.{fp_short}"

        now = time.time()
        session: dict[str, Any] = {
            "pin": pin,
            "token": token,
            "fingerprint": tls_info["fingerprint"],
            "fingerprint_short": fp_short,
            "anchor_ip": anchor_ip,
            "created_at": now,
            "expires_at": now + expires_in,
            "attempts": 0,
            "max_attempts": 5,
            "status": "waiting_join",
            "strand_request": None,
            "rendezvous_event": threading.Event(),
            "approval_event": threading.Event(),
            "approval_result": None,
        }
        with self.lock:
            while len(self.sessions) >= MAX_ENROLLMENT_SESSIONS:
                self.sessions.popitem(last=False)
            self.sessions[pin] = session
        return session

    def join_request(
        self,
        pin: str,
        strand_payload: dict[str, Any],
    ) -> tuple[bool, str, Optional[dict[str, Any]]]:
        with self.lock:
            if pin not in self.sessions:
                return False, "Invalid or expired PIN", None
            session = self.sessions[pin]
            if time.time() > session["expires_at"]:
                self.sessions.pop(pin, None)
                return False, "PIN has expired", None
            if session["attempts"] >= session["max_attempts"]:
                self.sessions.pop(pin, None)
                return False, "Too many failed attempts; PIN locked", None

            session["strand_request"] = strand_payload
            session["status"] = "waiting_approval"
            session["rendezvous_event"].set()

        approved = session["approval_event"].wait(timeout=120.0)
        if not approved:
            return False, "Join request timed out waiting for Anchor approval", None
        return True, "Approved", session["approval_result"]

    def wait_rendezvous(self, pin: str, timeout: float = 120.0) -> Optional[dict[str, Any]]:
        with self.lock:
            if pin not in self.sessions:
                return None
            session = self.sessions[pin]
        if session["rendezvous_event"].wait(timeout=timeout):
            return session["strand_request"]
        return None

    def approve_enrollment(
        self,
        pin: str,
        placement: str,
        anchor_meta: dict[str, Any],
    ) -> tuple[bool, str]:
        with self.lock:
            if pin not in self.sessions:
                return False, "Session not found or expired"
            session = self.sessions[pin]
            session["placement"] = placement
            session["approval_result"] = {
                "status": "accepted",
                "placement": placement,
                **anchor_meta,
            }
            session["status"] = "approved"
            session["approval_event"].set()
            return True, "Approved"


enrollment_coordinator = EnrollmentCoordinator()

_dist_bundle_cache: Optional[bytes] = None
_dist_bundle_cache_ts: float = 0.0
_dist_bundle_lock = threading.Lock()


def get_distribution_bundle() -> bytes:
    """Dynamically package a clean tarball of knot-mesh excluding heavy/build artifacts."""
    global _dist_bundle_cache, _dist_bundle_cache_ts
    now = time.time()
    with _dist_bundle_lock:
        if _dist_bundle_cache is not None and (now - _dist_bundle_cache_ts < _DIST_BUNDLE_TTL_SEC):
            return _dist_bundle_cache

        buf = io.BytesIO()
        with tarfile.open(fileobj=buf, mode="w:gz") as tar:

            def tar_filter(tarinfo: tarfile.TarInfo) -> Optional[tarfile.TarInfo]:
                name = tarinfo.name
                excluded = (
                    "/.git",
                    "/node_modules",
                    "/__pycache__",
                    ".pyc",
                    "/dist/knot-mesh.tar.gz",
                    ".log",
                )
                for excl in excluded:
                    if excl in name:
                        return None
                return tarinfo

            for item in (
                "bin",
                "core",
                "runtime",
                "systemd",
                "templates",
                "VERSION",
                "install.sh",
                "LICENSE",
                "README.md",
            ):
                path = os.path.join(REPO_ROOT, item)
                if os.path.exists(path):
                    tar.add(path, arcname=f"knot-mesh/{item}", filter=tar_filter)

        data = buf.getvalue()
        _dist_bundle_cache = data
        _dist_bundle_cache_ts = now
        return data


def get_active_swarm_info() -> tuple[str, str]:
    """Return (swarm_id, swarm_name) based on the active runtime swarm profile."""
    active_swarm = os.environ.get("KNOT_ACTIVE_SWARM", "").strip()
    if not active_swarm:
        for path in ("/run/knot/active_swarm", os.path.expanduser("~/.local/state/knot/active_swarm")):
            if os.path.isfile(path):
                try:
                    with open(path, "r", encoding="utf-8") as handle:
                        content = handle.read().strip()
                        if content and content != "none":
                            active_swarm = content
                            break
                except OSError as exc:
                    sys.stderr.write(f"[knot-hub] Error reading {path}: {exc}\n")

    if not active_swarm:
        swarms_dir = os.path.expanduser("~/.config/knot/swarms")
        if os.path.isdir(swarms_dir):
            for entry in sorted(os.listdir(swarms_dir)):
                if os.path.isfile(os.path.join(swarms_dir, entry, "topology.json")):
                    active_swarm = entry
                    break

    if not active_swarm:
        active_swarm = "home"

    swarm_name = f"{active_swarm.capitalize()} Swarm"
    conf_dirs = (
        "/etc/knot/swarms.d",
        os.path.expanduser("~/.config/knot/swarms"),
        os.path.expanduser(f"~/.config/knot/swarms/{active_swarm}"),
    )
    for conf_dir in conf_dirs:
        if os.path.basename(conf_dir) == active_swarm:
            conf_file = os.path.join(conf_dir, "swarm.conf")
        else:
            conf_file = os.path.join(conf_dir, f"{active_swarm}.conf")
        if os.path.isfile(conf_file):
            try:
                with open(conf_file, "r", encoding="utf-8") as handle:
                    for line in handle:
                        if line.startswith("SWARM_NAME="):
                            name_val = line.split("=", 1)[1].strip().strip('"').strip("'")
                            if name_val:
                                swarm_name = name_val
                                break
            except OSError as exc:
                sys.stderr.write(f"[knot-hub] Error reading {conf_file}: {exc}\n")

    return active_swarm, swarm_name


def _load_asset_text(filename: str) -> str:
    return importlib.resources.files("core.hub.assets").joinpath(filename).read_text(encoding="utf-8")


def _substitute_template(
    template: str,
    swarm_name: str,
    anchor_host: str,
    anchor_port: str,
    token: str,
    pin: str,
    fp_short: str,
) -> str:
    replacements = {
        "__SWARM_NAME__": str(swarm_name),
        "__ANCHOR_HOST__": str(anchor_host),
        "__ANCHOR_PORT__": str(anchor_port),
        "__TOKEN__": str(token),
        "__PIN__": str(pin),
        "__FP_SHORT__": str(fp_short),
    }
    rendered = template
    for placeholder, value in replacements.items():
        rendered = rendered.replace(placeholder, value)
    return rendered


def render_onboarding_html(
    swarm_name: str,
    anchor_host: str,
    anchor_port: str,
    token: str,
    pin: str,
    fp_short: str,
) -> str:
    """Render dark-mode landing page for Magic URL browser visitors."""
    return _substitute_template(
        _load_asset_text("onboarding.html"),
        swarm_name=swarm_name,
        anchor_host=anchor_host,
        anchor_port=anchor_port,
        token=token,
        pin=pin,
        fp_short=fp_short,
    )


def render_bootstrap_script(
    swarm_name: str,
    anchor_host: str,
    anchor_port: str,
    token: str,
    pin: str,
    fp_short: str,
) -> str:
    """Render dynamic, self-enrolling bash script for curl | bash execution."""
    return _substitute_template(
        _load_asset_text("bootstrap.sh"),
        swarm_name=swarm_name,
        anchor_host=anchor_host,
        anchor_port=anchor_port,
        token=token,
        pin=pin,
        fp_short=fp_short,
    )
