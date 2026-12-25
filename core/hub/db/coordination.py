"""Artifact leases, Swarm Council registry, node heartbeats, and lease reaper."""

import json
import sys
import time
from datetime import datetime, timezone
from typing import Any, Optional

from core.hub.db.tasks import DEFAULT_LEASE_TTL
from core.hub.events import broadcast_event
from core.hub.models import format_reset_countdown
from core.hub.screen import (
    get_canonical_node_id,
    get_node_manifest,
    get_registered_swarm_node_ids,
    get_swarm_node_order,
    resolve_hub_attr,
)

DEFAULT_ARTIFACT_LEASE_TTL = 120


def _decode_json(raw: Any, fallback: Any, label: str) -> Any:
    if raw is None or raw == "":
        return fallback
    try:
        return json.loads(raw)
    except (json.JSONDecodeError, TypeError) as exc:
        sys.stderr.write(f"Notice: [hub] Failed to parse {label} JSON: {exc}\n")
        return fallback


def _format_council_comment(row: Any) -> dict[str, Any]:
    mbody = row["body"]
    header = f"<!-- KNOT-NODE: {row['node_id']} | RUN: {row['run_id']} | STATUS: {row['status']} -->\n"
    full_body = header + mbody if not mbody.startswith("<!-- KNOT-NODE:") else mbody
    return {
        "id": row["id"],
        "createdAt": row["created_at"],
        "author": {"login": row["node_id"]},
        "body": full_body,
    }


def _merge_existing_quota(conn: Any, node_id: str, quota: dict[str, Any]) -> None:
    cur = conn.cursor()
    cur.execute("SELECT quota_data, quota_updated_at FROM nodes WHERE id = ?", (node_id,))
    row = cur.fetchone()
    if not row or not row[0]:
        return
    existing_qd = _decode_json(row[0], {}, "quota_data")
    if not isinstance(existing_qd, dict):
        return
    existing_email = existing_qd.get("account", {}).get("email")
    incoming_email = quota.get("account", {}).get("email")
    if not (existing_email and incoming_email and existing_email == incoming_email):
        return
    for key in (
        "gemini_5h_reset",
        "gemini_weekly_reset",
        "third_party_5h_reset",
        "third_party_weekly_reset",
    ):
        if key in existing_qd and not quota.get(key):
            quota[key] = existing_qd[key]
    for key in (
        "gemini_5h_fraction",
        "gemini_weekly_fraction",
        "third_party_5h_fraction",
        "third_party_weekly_fraction",
    ):
        if key in existing_qd and quota.get(key) is None:
            quota[key] = existing_qd[key]


def _enrich_node_row(
    row_dict: dict[str, Any],
    can_id: str,
    selected_model: str,
    activity: dict[str, Any],
    now: int,
) -> dict[str, Any]:
    manifest_fn = resolve_hub_attr("get_node_manifest", get_node_manifest)
    manifest = manifest_fn(can_id)

    row_dict["id"] = can_id
    row_dict["capabilities"] = _decode_json(row_dict.get("capabilities"), [], "capabilities")
    row_dict["selected_model"] = selected_model

    manifest_ip = manifest.get("ip_hint") or ""
    if not manifest_ip and isinstance(manifest.get("interfaces"), dict):
        for iface in manifest["interfaces"].values():
            if isinstance(iface, dict) and iface.get("ip"):
                manifest_ip = iface["ip"]
                break

    current_ip = row_dict.get("ip") or ""
    row_dict["ip"] = current_ip if (current_ip and current_ip != "127.0.0.1") else (manifest_ip or "127.0.0.1")
    row_dict["user"] = manifest.get("user") or row_dict.get("user") or "user"
    row_dict["port"] = manifest.get("port") or 22
    if manifest.get("hostname") and not row_dict.get("hostname"):
        row_dict["hostname"] = manifest["hostname"]

    if row_dict.get("quota_data"):
        row_dict["quota_data"] = _decode_json(row_dict["quota_data"], {}, "quota_data")
    if isinstance(row_dict.get("quota_data"), dict):
        qd = row_dict["quota_data"]
        for reset_key in (
            "gemini_5h_reset",
            "gemini_weekly_reset",
            "third_party_5h_reset",
            "third_party_weekly_reset",
        ):
            if reset_key in qd:
                qd[f"{reset_key}_in"] = format_reset_countdown(qd.get(reset_key))
        if "account" in qd:
            row_dict["account"] = qd["account"]

    row_dict["power"] = (
        _decode_json(row_dict["power_state"], {}, "power_state") if row_dict.get("power_state") else {}
    )
    row_dict["activity"] = activity
    if isinstance(row_dict["power"], dict) and activity:
        row_dict["power"]["activity"] = activity
    if now - row_dict.get("last_heartbeat", 0) > 30:
        row_dict["status"] = "OFFLINE"
    return row_dict


class CoordinationRepository:
    """Manages artifact leases, Swarm Council threads, node telemetry, and lease reaping."""

    def __init__(self, db: Any) -> None:
        self._db = db

    def lock_artifact(
        self,
        name: str,
        locked_by: str,
        ttl_sec: int = DEFAULT_ARTIFACT_LEASE_TTL,
        state: str = "LOCKED_SURGERY",
    ) -> dict[str, Any]:
        now = int(time.time())
        expires_at = now + ttl_sec
        conn = self._db.get_connection()
        with conn:
            cur = conn.cursor()
            cur.execute("SELECT * FROM artifact_leases WHERE name = ?", (name,))
            row = cur.fetchone()
            if row:
                cur_locked_by = row["locked_by"]
                cur_expires = row["expires_at"] or 0
                if cur_locked_by and cur_locked_by != locked_by and now < cur_expires:
                    return {
                        "ok": False,
                        "error": (
                            f"Artifact '{name}' is currently locked by '{cur_locked_by}' "
                            f"until {cur_expires} ({cur_expires - now}s remaining)."
                        ),
                        "lease": dict(row),
                    }
                conn.execute(
                    """
                    UPDATE artifact_leases
                    SET state = ?, locked_by = ?, lease_ttl_sec = ?, locked_at = ?,
                        expires_at = ?, updated_at = ?
                    WHERE name = ?
                    """,
                    (state, locked_by, ttl_sec, now, expires_at, now, name),
                )
            else:
                conn.execute(
                    """
                    INSERT INTO artifact_leases (name, state, locked_by, lease_ttl_sec, locked_at, expires_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                    (name, state, locked_by, ttl_sec, now, expires_at, now),
                )

        lease = self.get_artifact_lease(name)
        if lease is not None:
            broadcast_event("artifact_locked", lease)
        return {"ok": True, "lease": lease}

    def release_artifact(
        self,
        name: str,
        node_id: str,
        new_state: str = "VERIFIED_COMMITTED",
    ) -> dict[str, Any]:
        now = int(time.time())
        conn = self._db.get_connection()
        with conn:
            cur = conn.cursor()
            cur.execute("SELECT * FROM artifact_leases WHERE name = ?", (name,))
            row = cur.fetchone()
            if not row:
                return {"ok": False, "error": f"Artifact lease '{name}' not found."}

            cur_locked_by = row["locked_by"]
            cur_expires = row["expires_at"] or 0
            if cur_locked_by and cur_locked_by != node_id and now < cur_expires:
                return {
                    "ok": False,
                    "error": f"Cannot release: locked by '{cur_locked_by}', not '{node_id}'",
                }
            conn.execute(
                """
                UPDATE artifact_leases
                SET state = ?, locked_by = NULL, locked_at = NULL, expires_at = NULL, updated_at = ?
                WHERE name = ?
                """,
                (new_state, now, name),
            )

        lease = self.get_artifact_lease(name)
        if lease is not None:
            broadcast_event("artifact_released", lease)
        return {"ok": True, "lease": lease}

    def get_artifact_lease(self, name: str) -> Optional[dict[str, Any]]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute("SELECT * FROM artifact_leases WHERE name = ?", (name,))
        row = cur.fetchone()
        if not row:
            return None
        lease = dict(row)
        lease["meta"] = _decode_json(lease.get("meta"), {}, "artifact meta")
        return lease

    def list_artifact_leases(self) -> list[dict[str, Any]]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute("SELECT * FROM artifact_leases ORDER BY updated_at DESC")
        rows = [dict(r) for r in cur.fetchall()]
        for row in rows:
            row["meta"] = _decode_json(row.get("meta"), {}, "artifact meta")
        return rows

    def reap_expired_artifact_leases(self) -> None:
        now = int(time.time())
        conn = self._db.get_connection()
        with conn:
            cur = conn.cursor()
            cur.execute(
                "SELECT name, locked_by FROM artifact_leases WHERE locked_by IS NOT NULL AND expires_at < ?",
                (now,),
            )
            for exp in cur.fetchall():
                conn.execute(
                    """
                    UPDATE artifact_leases
                    SET state = 'DRAFTING', locked_by = NULL, locked_at = NULL,
                        expires_at = NULL, updated_at = ?
                    WHERE name = ?
                    """,
                    (now, exp["name"]),
                )
                broadcast_event(
                    "artifact_lease_expired",
                    {"name": exp["name"], "expired_from": exp["locked_by"]},
                )

    def create_council_thread(
        self,
        thread_id: str,
        run_id: str,
        title: str,
        body: str,
        category: str = "general",
        url: str = "",
    ) -> dict[str, Any]:
        conn = self._db.get_connection()
        now_iso = datetime.now(timezone.utc).isoformat()
        resolved_url = url or f"knot://mesh/council/{thread_id}"
        with conn:
            conn.execute(
                """
                INSERT OR REPLACE INTO council_threads (id, run_id, title, body, category, url, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                (thread_id, run_id or thread_id, title, body, category, resolved_url, now_iso),
            )
        return {"id": thread_id, "number": 1, "url": resolved_url, "title": title}

    def post_council_message(
        self,
        msg_id: str,
        thread_id: str,
        run_id: str,
        node_id: str,
        status: str,
        body: str,
        created_at: str = "",
    ) -> dict[str, Any]:
        conn = self._db.get_connection()
        now_iso = created_at or datetime.now(timezone.utc).isoformat()
        with conn:
            conn.execute(
                """
                INSERT INTO council_messages (id, thread_id, run_id, node_id, status, body, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                (msg_id, thread_id, run_id, node_id, status, body, now_iso),
            )
        return {"id": msg_id, "url": f"knot://mesh/council/{thread_id}#{msg_id}", "createdAt": now_iso}

    def get_council_thread(self, thread_id: str) -> dict[str, Any]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute(
            "SELECT id, run_id, title, body, url, created_at FROM council_threads WHERE id = ? OR run_id = ?",
            (thread_id, thread_id),
        )
        t_row = cur.fetchone()
        if t_row:
            tid, ttitle, tbody, turl, ttime = (
                t_row["id"],
                t_row["title"],
                t_row["body"],
                t_row["url"],
                t_row["created_at"],
            )
        else:
            tid = thread_id
            ttitle = f"Mesh Council Mission: {thread_id}"
            tbody = "Mesh registry mission thread"
            turl = f"knot://mesh/council/{thread_id}"
            ttime = datetime.now(timezone.utc).isoformat()

        cur.execute(
            "SELECT id, run_id, node_id, status, body, created_at FROM council_messages "
            "WHERE thread_id = ? OR run_id = ? ORDER BY created_at ASC",
            (tid, tid),
        )
        comments = [_format_council_comment(r) for r in cur.fetchall()]
        return {
            "id": tid,
            "number": 1,
            "title": ttitle,
            "url": turl,
            "body": tbody,
            "createdAt": ttime,
            "comments": {"totalCount": len(comments), "nodes": comments},
        }

    def get_council_delta(self, thread_id: str, last_count: int = 0) -> dict[str, Any]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute(
            "SELECT id, run_id, node_id, status, body, created_at FROM council_messages "
            "WHERE thread_id = ? ORDER BY created_at ASC",
            (thread_id,),
        )
        rows = cur.fetchall()
        total = len(rows)
        if total <= last_count:
            return {"totalCount": total, "new_comments": []}
        return {
            "totalCount": total,
            "new_comments": [_format_council_comment(r) for r in rows[last_count:]],
        }

    def list_council_threads(self) -> list[dict[str, Any]]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute(
            "SELECT id, run_id, title, url, created_at, "
            "(SELECT COUNT(*) FROM council_messages WHERE thread_id = council_threads.id) as msg_count "
            "FROM council_threads ORDER BY created_at DESC"
        )
        return [
            {
                "id": r["id"],
                "run_id": r["run_id"],
                "title": r["title"],
                "url": r["url"],
                "created_at": r["created_at"],
                "messages": r["msg_count"],
            }
            for r in cur.fetchall()
        ]

    def register_node_heartbeat(
        self,
        node_id: str,
        hostname: str,
        capabilities: list[str],
        agy_ver: str = "",
        agy_auth: str = "",
        quota: Optional[dict[str, Any]] = None,
        power: Optional[dict[str, Any]] = None,
        ip: str = "",
    ) -> dict[str, Any]:
        node_id = get_canonical_node_id(node_id)
        now = int(time.time())
        conn = self._db.get_connection()

        has_quota_metrics = bool(
            quota
            and any(
                k in quota
                for k in (
                    "gemini_5h_fraction",
                    "gemini_weekly_fraction",
                    "third_party_5h_fraction",
                    "third_party_weekly_fraction",
                )
            )
        )
        q_5h_gem = quota.get("gemini_5h_fraction") if (quota and has_quota_metrics) else None
        q_wk_gem = quota.get("gemini_weekly_fraction") if (quota and has_quota_metrics) else None
        q_5h_3p = quota.get("third_party_5h_fraction") if (quota and has_quota_metrics) else None
        q_wk_3p = quota.get("third_party_weekly_fraction") if (quota and has_quota_metrics) else None
        q_ts = now if has_quota_metrics else None

        if quota:
            _merge_existing_quota(conn, node_id, quota)

        with conn:
            conn.execute(
                """
                INSERT INTO nodes (
                    id, hostname, capabilities, status, last_heartbeat, agy_version, agy_auth,
                    quota_5h_gemini, quota_weekly_gemini, quota_5h_3p, quota_weekly_3p,
                    quota_data, quota_updated_at, power_state, ip
                )
                VALUES (?, ?, ?, 'ONLINE', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    hostname = excluded.hostname,
                    capabilities = excluded.capabilities,
                    status = 'ONLINE',
                    last_heartbeat = excluded.last_heartbeat,
                    agy_version = excluded.agy_version,
                    agy_auth = excluded.agy_auth,
                    quota_5h_gemini = CASE WHEN excluded.quota_updated_at IS NOT NULL THEN excluded.quota_5h_gemini ELSE nodes.quota_5h_gemini END,
                    quota_weekly_gemini = CASE WHEN excluded.quota_updated_at IS NOT NULL THEN excluded.quota_weekly_gemini ELSE nodes.quota_weekly_gemini END,
                    quota_5h_3p = CASE WHEN excluded.quota_updated_at IS NOT NULL THEN excluded.quota_5h_3p ELSE nodes.quota_5h_3p END,
                    quota_weekly_3p = CASE WHEN excluded.quota_updated_at IS NOT NULL THEN excluded.quota_weekly_3p ELSE nodes.quota_weekly_3p END,
                    quota_data = COALESCE(excluded.quota_data, nodes.quota_data),
                    quota_updated_at = COALESCE(excluded.quota_updated_at, nodes.quota_updated_at),
                    power_state = COALESCE(excluded.power_state, nodes.power_state),
                    ip = CASE WHEN excluded.ip != '' AND excluded.ip != '127.0.0.1' THEN excluded.ip ELSE nodes.ip END
                """,
                (
                    node_id,
                    hostname,
                    json.dumps(capabilities),
                    now,
                    agy_ver,
                    agy_auth,
                    q_5h_gem,
                    q_wk_gem,
                    q_5h_3p,
                    q_wk_3p,
                    json.dumps(quota) if quota else None,
                    q_ts,
                    json.dumps(power) if power else None,
                    ip,
                ),
            )

        selected_model = self._db.get_node_model(node_id)
        broadcast_event("node_heartbeat", {"node_id": node_id, "selected_model": selected_model})
        return {"id": node_id, "status": "ONLINE", "last_heartbeat": now, "selected_model": selected_model}

    def delete_node(self, node_id: str) -> int:
        """Remove a decommissioned node record from SQLite and clear its cached activity."""
        can_id = get_canonical_node_id(node_id)
        conn = self._db.get_connection()
        with conn:
            cur = conn.execute("DELETE FROM nodes WHERE id = ? OR id = ?", (node_id, can_id))
            deleted = cur.rowcount
        self._db.clear_node_activity(node_id, can_id)
        return deleted

    def list_nodes(self) -> list[dict[str, Any]]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute("SELECT * FROM nodes ORDER BY last_heartbeat DESC")
        rows = cur.fetchall()
        now = int(time.time())

        reg_ids_fn = resolve_hub_attr("get_registered_swarm_node_ids", get_registered_swarm_node_ids)
        registered_ids = reg_ids_fn()
        result_map: dict[str, dict[str, Any]] = {}

        for row in rows:
            raw = dict(row)
            can_id = get_canonical_node_id(raw.get("id", ""))
            if registered_ids and can_id not in registered_ids:
                continue
            if can_id in result_map:
                continue
            result_map[can_id] = _enrich_node_row(
                raw,
                can_id=can_id,
                selected_model=self._db.get_node_model(can_id),
                activity=self._db.get_node_activity(can_id),
                now=now,
            )

        dynamic_order = get_swarm_node_order()
        sorted_nodes: list[dict[str, Any]] = []
        for cid in dynamic_order:
            if cid in result_map:
                sorted_nodes.append(result_map.pop(cid))
        for remaining in sorted(result_map.keys()):
            sorted_nodes.append(result_map[remaining])
        return sorted_nodes

    def get_swarm_activity(self, idle_timeout_sec: int = 1800) -> dict[str, Any]:
        """Compute swarm activity across tasks, messages, and manual wake holds."""
        now = int(time.time())
        conn = self._db.get_connection()
        cur = conn.cursor()

        cur.execute("SELECT COUNT(*) as c FROM tasks WHERE status IN ('QUEUED', 'CLAIMED', 'RUNNING')")
        active_tasks = cur.fetchone()["c"]

        cur.execute("SELECT MAX(updated_at) as m FROM tasks")
        task_row = cur.fetchone()
        last_task_ts = task_row["m"] if task_row and task_row["m"] else 0

        cur.execute("SELECT MAX(created_at) as m FROM messages")
        msg_row = cur.fetchone()
        last_msg_ts = msg_row["m"] if msg_row and msg_row["m"] else 0

        manual_hold_until = getattr(self._db, "_manual_wake_until", 0)
        manual_hold_remaining = max(0, int(manual_hold_until - now))
        latest_activity_ts = max(last_task_ts, last_msg_ts)
        sec_since_activity = (now - latest_activity_ts) if latest_activity_ts > 0 else 999999

        reasons: list[str] = []
        if active_tasks > 0:
            reasons.append(f"tasks_running ({active_tasks} active)")
        if manual_hold_remaining > 0:
            reasons.append(f"manual_hold ({manual_hold_remaining}s remaining)")
        if sec_since_activity < idle_timeout_sec:
            reasons.append(f"recent_activity ({sec_since_activity}s ago)")

        return {
            "active": bool(reasons),
            "reasons": reasons,
            "active_tasks_count": active_tasks,
            "last_activity_sec_ago": sec_since_activity,
            "idle_timeout_sec": idle_timeout_sec,
            "manual_hold_sec_remaining": manual_hold_remaining,
        }

    def reap_expired_leases(self) -> None:
        now = int(time.time())
        conn = self._db.get_connection()
        with conn:
            cur = conn.cursor()
            cur.execute(
                "SELECT id, claimed_by, heartbeat_at, lease_ttl_sec "
                "FROM tasks WHERE status IN ('CLAIMED', 'RUNNING')"
            )
            for row in cur.fetchall():
                heartbeat = row["heartbeat_at"] or 0
                ttl = row["lease_ttl_sec"] or DEFAULT_LEASE_TTL
                if now - heartbeat > ttl:
                    task_id = row["id"]
                    claimed_by = row["claimed_by"]
                    conn.execute(
                        """
                        UPDATE tasks
                        SET status = 'QUEUED', claimed_by = NULL, claimed_at = NULL,
                            heartbeat_at = NULL, retry_count = retry_count + 1, updated_at = ?
                        WHERE id = ?
                        """,
                        (now, task_id),
                    )
                    print(f"[*] Lease expired for task {task_id} on node {claimed_by}; requeued.")
                    broadcast_event(
                        "lease_expired",
                        {"id": task_id, "expired_from": claimed_by, "reason": "lease_timeout"},
                    )
