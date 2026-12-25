#!/usr/bin/env python3
"""
Knot Hub HTTP/HTTPS Client for the MCP Gateway.
Uses shared pinned TLS verification from core.hub.tls with explicit failure diagnostics.
Zero external dependencies: standard library Python 3 only.
"""

from __future__ import annotations

import http.client
import json
import os
import ssl
import sys
import urllib.error
import urllib.request
from typing import Any

_REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
if _REPO_ROOT not in sys.path:
    sys.path.insert(0, _REPO_ROOT)

from core.hub.tls import build_hub_ssl_context


class KnotHubClient:
    """HTTP client communicating with Knot Hub with automatic HTTPS/HTTP fallback."""

    DEFAULT_URLS = ["https://127.0.0.1:4242", "http://127.0.0.1:4242"]

    def __init__(self, base_url: str | None = None):
        self._explicit_url = base_url or os.environ.get("KNOT_HUB_URL")
        self._cached_active_url: str | None = None
        self._ssl_ctx: ssl.SSLContext | None = None

    def _ssl_context_for(self, url: str) -> ssl.SSLContext | None:
        if not url.startswith("https://"):
            return None
        if self._ssl_ctx is None:
            self._ssl_ctx = build_hub_ssl_context(url)
        return self._ssl_ctx

    def resolve_url(self) -> str:
        if self._explicit_url:
            return self._explicit_url.rstrip("/")
        if self._cached_active_url:
            return self._cached_active_url

        for candidate in self.DEFAULT_URLS:
            try:
                req = urllib.request.Request(
                    f"{candidate}/health",
                    headers={"Accept": "application/json"},
                )
                ctx = self._ssl_context_for(candidate)
                with urllib.request.urlopen(req, timeout=1.5, context=ctx) as resp:
                    if resp.status == 200:
                        self._cached_active_url = candidate
                        return candidate
            except (
                urllib.error.URLError,
                http.client.HTTPException,
                ssl.SSLError,
                TimeoutError,
                OSError,
            ) as err:
                sys.stderr.write(
                    f"Notice: [mcp-client] Hub health probe failed for {candidate}/health: {err}\n"
                )
                continue

        return self.DEFAULT_URLS[0]

    def request(
        self,
        path: str,
        method: str = "GET",
        data: dict[str, Any] | None = None,
        timeout: float = 10.0,
    ) -> dict[str, Any] | list[Any]:
        active = self.resolve_url()
        urls_to_try = [active]
        if not self._explicit_url:
            for candidate in self.DEFAULT_URLS:
                if candidate not in urls_to_try:
                    urls_to_try.append(candidate)

        last_err: Exception | None = None
        for url in urls_to_try:
            full_url = f"{url}{path}"
            headers = {"Accept": "application/json"}
            body: bytes | None = None
            if data is not None:
                headers["Content-Type"] = "application/json"
                body = json.dumps(data).encode("utf-8")

            req = urllib.request.Request(full_url, data=body, headers=headers, method=method)
            try:
                ctx = self._ssl_context_for(url)
                with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
                    resp_bytes = resp.read()
                    self._cached_active_url = url
                    if resp_bytes:
                        return json.loads(resp_bytes.decode("utf-8"))
                    return {}
            except urllib.error.HTTPError as err:
                err_body = err.read().decode("utf-8", errors="replace")
                try:
                    err_json = json.loads(err_body)
                    msg = err_json.get("error") or err_body
                except (json.JSONDecodeError, ValueError, AttributeError) as parse_err:
                    sys.stderr.write(
                        f"Notice: [mcp-client] Non-JSON HTTP {err.code} response from {full_url}: {parse_err}\n"
                    )
                    msg = err_body
                raise RuntimeError(f"HTTP {err.code}: {msg}") from err
            except (
                urllib.error.URLError,
                http.client.HTTPException,
                ssl.SSLError,
                json.JSONDecodeError,
                ValueError,
                TimeoutError,
                OSError,
            ) as err:
                sys.stderr.write(
                    f"Notice: [mcp-client] Request to {full_url} failed: {err}\n"
                )
                last_err = err
                continue

        raise RuntimeError(
            f"Failed to communicate with Knot Hub at {urls_to_try}: {last_err}"
        )
