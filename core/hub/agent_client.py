#!/usr/bin/env python3
"""
Knot Swarm Hub HTTPS Client
Handles pinned TLS communication between worker nodes (`knot-agent`) and Knot Hub.
"""

from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request

_REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
if _REPO_ROOT not in sys.path:
    sys.path.insert(0, _REPO_ROOT)

try:
    from core.hub.tls import build_hub_ssl_context
except ImportError:
    from tls import build_hub_ssl_context


class HubClient:
    """HTTPS client for Knot Hub blackboard, heartbeat, and activity endpoints."""

    def __init__(self, hub_url: str):
        self.hub_url = hub_url.rstrip("/")
        self.ssl_ctx = build_hub_ssl_context(self.hub_url)
        self._claim_err_logged = False

    def _post(self, path: str, payload: dict, timeout: float = 10.0) -> dict | None:
        url = f"{self.hub_url}{path}"
        data = json.dumps(payload).encode("utf-8")
        req = urllib.request.Request(
            url, data=data, headers={"Content-Type": "application/json"}
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout, context=self.ssl_ctx) as resp:
                if "/tasks/claim" in path:
                    self._claim_err_logged = False
                return json.loads(resp.read().decode("utf-8"))
        except (urllib.error.URLError, OSError, ValueError, json.JSONDecodeError) as err:
            if "/tasks/claim" not in path:
                sys.stderr.write(f"[!] Hub request failed ({path}): {err}\n")
            elif not self._claim_err_logged:
                self._claim_err_logged = True
                sys.stderr.write(f"Notice: [agent_client] Hub task claim poll failed ({path}): {err}\n")
            return None

    def _get(self, path: str, timeout: float = 10.0) -> dict | list | None:
        url = f"{self.hub_url}{path}"
        req = urllib.request.Request(url, headers={"Accept": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=timeout, context=self.ssl_ctx) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except (urllib.error.URLError, OSError, ValueError, json.JSONDecodeError) as err:
            sys.stderr.write(f"Notice: [agent_client] Hub GET failed ({path}): {err}\n")
            return None

    def send_node_heartbeat(
        self,
        node_id: str,
        hostname: str,
        capabilities: list[str],
        agy_ver: str,
        agy_auth: str,
        quota: dict | None = None,
        power: dict | None = None,
    ) -> dict | None:
        payload: dict = {
            "node_id": node_id,
            "hostname": hostname,
            "capabilities": capabilities,
            "agy_version": agy_ver,
            "agy_auth": agy_auth,
        }
        if quota:
            payload["quota"] = quota
        if power:
            payload["power"] = power
        return self._post("/node/heartbeat", payload)

    def post_node_activity(self, node_id: str, activity: dict) -> bool:
        resp = self._post(
            "/node/activity",
            {"node_id": node_id, "activity": activity},
            timeout=2.0,
        )
        return bool(resp and resp.get("ok"))

    def get_swarm_activity(self, timeout_sec: int = 1800) -> dict:
        data = self._get(f"/swarm/activity?timeout_sec={timeout_sec}", timeout=3.0)
        if data and isinstance(data, dict):
            return data
        return {"active": False, "reasons": ["hub_unreachable"]}

    def claim_task(self, node_id: str, capabilities: list[str]) -> dict | None:
        resp = self._post(
            "/tasks/claim",
            {"node_id": node_id, "capabilities": capabilities},
            timeout=5.0,
        )
        if resp and resp.get("id"):
            return resp
        return None

    def send_task_heartbeat(self, task_id: str, node_id: str) -> bool:
        resp = self._post(
            "/tasks/heartbeat",
            {"task_id": task_id, "node_id": node_id},
            timeout=5.0,
        )
        return bool(resp and resp.get("ok"))

    def post_task_result(
        self,
        task_id: str,
        node_id: str,
        status: str,
        result: str,
        session_id: str = "",
        duration_sec: float = 0.0,
        tokens_used: int = 0,
    ) -> dict | None:
        return self._post(
            "/tasks/result",
            {
                "task_id": task_id,
                "node_id": node_id,
                "status": status,
                "result": result,
                "session_id": session_id,
                "duration_seconds": duration_sec,
                "tokens_used": tokens_used,
            },
        )
