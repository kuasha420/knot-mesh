#!/usr/bin/env python3
"""
Knot Swarm Blackboard Hub (knot-hub)
Lightweight coordination daemon implementing Linda Tuplespace primitives (OUT, IN, RD),
DAG task dependency resolution, batch fan-out / barrier joins, Swarm Konversations channel ledger,
3-state atomic artifact lease vault, and real-time Server-Sent Events (SSE).
Zero external dependencies (uses standard library Python 3).
"""

import json
import logging
import mimetypes
import os
import sqlite3
import ssl
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer, ThreadingHTTPServer
from typing import Any, Optional
from urllib.parse import parse_qs, urlparse

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
HUB_DIR = os.path.abspath(os.path.dirname(__file__))
for _p in (REPO_ROOT, HUB_DIR):
    if _p not in sys.path:
        sys.path.insert(0, _p)

from core.hub.db import (
    DEFAULT_ARTIFACT_LEASE_TTL,
    DEFAULT_LEASE_TTL,
    Database,
)
from core.hub.events import (
    _events_socket_clients,
    _strand_subscribers,
    _subscribers,
    broadcast_event,
    publish_strand_event,
    start_events_socket_server,
    stop_events_socket_server,
)
from core.hub.models import (
    AVAILABLE_MODELS,
    DEFAULT_SWARM_MODEL,
    OFFICIAL_MODELS,
    format_reset_countdown,
    get_available_models,
)
from core.hub.onboarding import (
    DEFAULT_PORT,
    EnrollmentCoordinator,
    enrollment_coordinator,
    get_active_swarm_info,
    get_distribution_bundle,
    render_bootstrap_script,
    render_onboarding_html,
)
from core.hub.routes_get import dispatch_get
from core.hub.routes_post import dispatch_post
from core.hub.screen import (
    DEFAULT_DB_PATH,
    KNOT_ROOT,
    REGISTRY_NODES_DIR,
    SCREEN_CACHE_DIR,
    SCREEN_CACHE_TTL,
    SCREEN_CACHE_TTL_HI,
    _detect_local_wayland_display,
    _generate_screen_placeholder_svg,
    _get_screen_lock,
    capture_node_screen,
    get_canonical_node_id,
    get_node_manifest,
    get_registered_swarm_node_ids,
    install_authorized_key,
    recompile_and_restart_deskflow,
    sync_ssh_config,
)

logger = logging.getLogger("knot-hub")

WEB_DIST_DIR = os.path.abspath(
    os.environ.get("KNOT_WEB_DIST_DIR")
    or os.path.join(REPO_ROOT, "labs", "kafe", "web", "dist")
)


class HubRequestHandler(BaseHTTPRequestHandler):
    """Slim HTTP handler delegating GET/POST routes to focused domain dispatchers."""

    db: Optional[Database] = None

    def _send_json(self, data: Any, status_code: int = 200) -> None:
        body = json.dumps(data, indent=2).encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def _send_html(self, html_content: str, status_code: int = 200) -> None:
        body = html_content.encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def _send_image(
        self,
        data: bytes,
        content_type: str = "image/jpeg",
        status_code: int = 200,
    ) -> None:
        self.send_response(status_code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-cache, no-store, must-revalidate")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(data)

    def _send_error(self, message: str, status_code: int = 400) -> None:
        self._send_json({"error": message, "status": "ERROR"}, status_code)

    def _send_text(
        self,
        text: str,
        content_type: str = "text/plain; charset=utf-8",
        status_code: int = 200,
    ) -> None:
        body = text.encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def _send_bytes(
        self,
        data: bytes,
        content_type: str,
        status_code: int = 200,
        headers: Optional[dict[str, str]] = None,
    ) -> None:
        self.send_response(status_code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Access-Control-Allow-Origin", "*")
        if headers:
            for key, val in headers.items():
                self.send_header(key, val)
        self.end_headers()
        self.wfile.write(data)

    def _serve_static(self, path: str) -> None:
        dist_dir = os.path.abspath(os.environ.get("KNOT_WEB_DIST_DIR") or WEB_DIST_DIR)
        if not os.path.isdir(dist_dir):
            self._send_html(
                "<!DOCTYPE html><html><head><title>Knot Cockpit</title></head>"
                "<body style='background:#16161e;color:#c0caf5;font-family:monospace;padding:2rem;'>"
                "<h2>Knot Cockpit Static Assets Not Built</h2>"
                "<p>Run: <code>cd labs/kafe/web &amp;&amp; pnpm build</code></p>"
                "<p>Or run development server: <code>cd labs/kafe/web &amp;&amp; pnpm dev</code> (http://localhost:5173)</p>"
                "</body></html>",
                status_code=200,
            )
            return

        clean_path = path.lstrip("/")
        if not clean_path or clean_path in ("kafe", "cockpit", "dag", "projects"):
            target = os.path.join(dist_dir, "index.html")
        else:
            target = os.path.abspath(os.path.join(dist_dir, clean_path))
            if not target.startswith(dist_dir):
                self._send_error("Forbidden", 403)
                return
            if not os.path.isfile(target):
                target = os.path.join(dist_dir, "index.html")

        if not os.path.isfile(target):
            self._send_error("File not found", 404)
            return

        mime_type, _ = mimetypes.guess_type(target)
        mime_type = mime_type or "application/octet-stream"
        try:
            with open(target, "rb") as handle:
                content = handle.read()
            self.send_response(200)
            self.send_header(
                "Content-Type",
                f"{mime_type}; charset=utf-8" if mime_type.startswith("text/") else mime_type,
            )
            self.send_header("Content-Length", str(len(content)))
            if "/assets/" in target or target.endswith((".js", ".css", ".svg", ".png", ".woff2")):
                self.send_header("Cache-Control", "public, max-age=31536000, immutable")
            else:
                self.send_header("Cache-Control", "no-cache")
            self.send_header("Access-Control-Allow-Origin", "*")
            self.end_headers()
            self.wfile.write(content)
        except OSError as exc:
            self._send_error(f"Failed to serve file: {exc}", 500)

    def do_OPTIONS(self) -> None:
        self.send_response(200)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        self.end_headers()

    def do_HEAD(self) -> None:
        self.do_GET()

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        dispatch_get(self, parsed.path, parse_qs(parsed.query))

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        content_type = self.headers.get("Content-Type", "")
        content_length = int(self.headers.get("Content-Length", 0))
        post_data = self.rfile.read(content_length) if content_length > 0 else b"{}"

        if content_type.startswith("image/") or content_type.startswith("application/octet-stream"):
            body: Any = {"raw_bytes": post_data}
        else:
            try:
                body = json.loads(post_data.decode("utf-8")) if post_data else {}
            except (UnicodeDecodeError, json.JSONDecodeError) as exc:
                sys.stderr.write(f"[knot-hub] Rejected malformed JSON request: {exc}\n")
                self._send_error("Invalid JSON body", 400)
                return

        dispatch_post(self, parsed.path, body)

    def log_message(self, fmt: str, *args: Any) -> None:
        if args and str(args[1]) in ("200", "201"):
            if "/tasks/claim" in str(args[0]):
                return
        super().log_message(fmt, *args)


def lease_reaper_loop(db: Database, stop_event: threading.Event) -> None:
    """Periodically reap expired task and artifact leases."""
    while not stop_event.is_set():
        try:
            db.reap_expired_leases()
        except (sqlite3.Error, OSError, RuntimeError) as exc:
            print(f"[!] Error in lease reaper: {exc}", file=sys.stderr)
        stop_event.wait(5.0)


def _configure_tls(server: ThreadingHTTPServer) -> bool:
    if os.environ.get("KNOT_HUB_DISABLE_TLS"):
        return False
    try:
        from core.hub.tls import ensure_hub_tls

        tls_info = ensure_hub_tls()
        cert_path = tls_info["cert_path"]
        key_path = tls_info["key_path"]
        if os.path.exists(cert_path) and os.path.exists(key_path):
            ssl_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ssl_ctx.load_cert_chain(certfile=cert_path, keyfile=key_path)
            server.socket = ssl_ctx.wrap_socket(server.socket, server_side=True)
            print(f"[*] TLS encryption active (SHA256: {tls_info['fingerprint_short']}...)")
            return True
    except (ImportError, OSError, ssl.SSLError, RuntimeError) as exc:
        print(f"[!] Warning: TLS initialization failed ({exc}), falling back to plain HTTP", file=sys.stderr)
    return False


def main() -> None:
    port = int(os.environ.get("KNOT_HUB_PORT", DEFAULT_PORT))
    db_path = os.environ.get("KNOT_HUB_DB", DEFAULT_DB_PATH)

    db = Database(db_path)
    HubRequestHandler.db = db
    server = ThreadingHTTPServer(("0.0.0.0", port), HubRequestHandler)

    protocol = "https" if _configure_tls(server) else "http"
    print(f"[*] Knot Swarm Blackboard Hub listening on {protocol}://0.0.0.0:{port}")
    print(f"[*] Database: {db_path} (WAL mode active)")
    print(f"[*] Web Cockpit available at: {protocol}://0.0.0.0:{port}/kafe")

    events_sock = os.environ.get("KNOT_EVENTS_SOCK", os.path.expanduser("~/.config/knot/events.sock"))
    start_events_socket_server(events_sock)
    print(f"[*] Strand Event Bus UNIX domain socket active at: {events_sock}")

    stop_event = threading.Event()
    reaper_thread = threading.Thread(target=lease_reaper_loop, args=(db, stop_event), daemon=True)
    reaper_thread.start()

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n[*] Shutting down Knot Hub...")
    finally:
        stop_events_socket_server()
        stop_event.set()
        server.server_close()


__all__ = [
    "AVAILABLE_MODELS",
    "BaseHTTPRequestHandler",
    "DEFAULT_ARTIFACT_LEASE_TTL",
    "DEFAULT_DB_PATH",
    "DEFAULT_LEASE_TTL",
    "DEFAULT_PORT",
    "DEFAULT_SWARM_MODEL",
    "Database",
    "EnrollmentCoordinator",
    "HTTPServer",
    "HubRequestHandler",
    "KNOT_ROOT",
    "OFFICIAL_MODELS",
    "REGISTRY_NODES_DIR",
    "REPO_ROOT",
    "SCREEN_CACHE_DIR",
    "SCREEN_CACHE_TTL",
    "SCREEN_CACHE_TTL_HI",
    "ThreadingHTTPServer",
    "WEB_DIST_DIR",
    "_detect_local_wayland_display",
    "_events_socket_clients",
    "_generate_screen_placeholder_svg",
    "_get_screen_lock",
    "_strand_subscribers",
    "_subscribers",
    "broadcast_event",
    "capture_node_screen",
    "enrollment_coordinator",
    "format_reset_countdown",
    "get_active_swarm_info",
    "get_available_models",
    "get_canonical_node_id",
    "get_distribution_bundle",
    "get_node_manifest",
    "get_registered_swarm_node_ids",
    "install_authorized_key",
    "lease_reaper_loop",
    "main",
    "publish_strand_event",
    "recompile_and_restart_deskflow",
    "render_bootstrap_script",
    "render_onboarding_html",
    "start_events_socket_server",
    "stop_events_socket_server",
    "subprocess",
    "sync_ssh_config",
]

if __name__ == "__main__":
    main()
