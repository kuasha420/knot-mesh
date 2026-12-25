"""Task queue, DAG dependency resolution, and batch fan-out repository."""

import json
import sys
import time
import uuid
from typing import Any, Optional

from core.hub.events import broadcast_event

DEFAULT_LEASE_TTL = 60


def _decode_json_field(raw: Any, fallback: Any, label: str) -> Any:
    if raw is None or raw == "":
        return fallback
    try:
        return json.loads(raw)
    except (json.JSONDecodeError, TypeError) as exc:
        sys.stderr.write(f"[knot-hub] Failed to parse task {label} JSON: {exc}\n")
        return fallback


def _hydrate_task(row: Any) -> dict[str, Any]:
    task = dict(row)
    task["dependencies"] = _decode_json_field(task.get("dependencies"), [], "dependencies")
    task["meta"] = _decode_json_field(task.get("meta"), {}, "meta")
    return task


def _build_dependency_matrix(dep_rows: list[dict[str, Any]]) -> str:
    matrix = [
        "\n\n---",
        "### [Prerequisite Subtasks Matrix]",
        "| Subtask ID | Title | Plane | Status | Output Summary |",
        "| :--- | :--- | :--- | :--- | :--- |",
    ]
    for dep in dep_rows:
        raw_res = (dep.get("result") or "").strip()
        summary = raw_res.replace("\n", " ")
        if len(summary) > 100:
            summary = summary[:97] + "..."
        summary = summary.replace("|", "\\|")
        matrix.append(
            f"| `{dep['id'][:8]}` | {dep.get('title', 'Subtask')} | "
            f"`{dep.get('target_plane', 'any')}` | {dep.get('status')} | {summary} |"
        )

    matrix.append("\n#### Detailed Subtask Traces:")
    for dep in dep_rows:
        matrix.append(
            f"\n<details><summary>Subtask {dep['id'][:8]}: {dep.get('title')} "
            f"({dep.get('target_plane')})</summary>\n\n```\n"
            f"{dep.get('result') or '(No output)'}\n```\n</details>"
        )
    return "\n".join(matrix)


class TaskRepository:
    """Handles Linda tuplespace task lifecycle, batch fan-out, and DAG resolution."""

    def __init__(self, db: Any) -> None:
        self._db = db

    def post_task(
        self,
        title: str,
        prompt: str,
        target_plane: str = "any",
        lease_ttl: int = DEFAULT_LEASE_TTL,
        batch_id: Optional[str] = None,
        parent_id: Optional[str] = None,
        dependencies: Optional[list[str]] = None,
        meta: Optional[dict[str, Any]] = None,
    ) -> dict[str, Any]:
        task_id = str(uuid.uuid4())
        now = int(time.time())
        deps_list = dependencies or []
        deps_json = json.dumps(deps_list)
        meta_json = json.dumps(meta or {})

        initial_status = "QUEUED"
        conn = self._db.get_connection()
        if deps_list:
            cur = conn.cursor()
            q_marks = ",".join("?" for _ in deps_list)
            cur.execute(
                f"SELECT COUNT(*) as c FROM tasks WHERE id IN ({q_marks}) AND status = 'COMPLETED'",
                deps_list,
            )
            row = cur.fetchone()
            if not row or row["c"] < len(deps_list):
                initial_status = "BLOCKED_ON_DEPS"

        with conn:
            conn.execute(
                """
                INSERT INTO tasks (
                    id, title, prompt, target_plane, status, lease_ttl_sec,
                    batch_id, parent_id, dependencies, meta, created_at, updated_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    task_id,
                    title,
                    prompt,
                    target_plane,
                    initial_status,
                    lease_ttl,
                    batch_id,
                    parent_id,
                    deps_json,
                    meta_json,
                    now,
                    now,
                ),
            )

        task = self.get_task(task_id)
        if task is not None:
            broadcast_event("task_created", task)
        return task or {}

    def post_fanout(
        self,
        tasks: list[dict[str, Any]],
        barrier_task: Optional[dict[str, Any]] = None,
        batch_id: Optional[str] = None,
    ) -> dict[str, Any]:
        """Post parallel subtasks and an optional barrier reducer blocked on all subtasks."""
        batch_id = batch_id or str(uuid.uuid4())
        created_subtasks: list[dict[str, Any]] = []
        subtask_ids: list[str] = []

        for tspec in tasks:
            subtask = self.post_task(
                title=tspec.get("title") or "Fan-out Subtask",
                prompt=tspec.get("prompt", ""),
                target_plane=tspec.get("target_plane", "any"),
                lease_ttl=int(tspec.get("lease_ttl", DEFAULT_LEASE_TTL)),
                batch_id=batch_id,
                meta=tspec.get("meta", {}),
            )
            created_subtasks.append(subtask)
            subtask_ids.append(subtask["id"])

        created_barrier = None
        if barrier_task:
            created_barrier = self.post_task(
                title=barrier_task.get("title") or "Barrier Reducer Task",
                prompt=barrier_task.get("prompt", "Synthesize and verify subtask results."),
                target_plane=barrier_task.get("target_plane", "any"),
                lease_ttl=int(barrier_task.get("lease_ttl", DEFAULT_LEASE_TTL)),
                batch_id=batch_id,
                dependencies=subtask_ids,
                meta=barrier_task.get("meta", {}),
            )

        return {
            "batch_id": batch_id,
            "subtasks": created_subtasks,
            "barrier_task": created_barrier,
        }

    def get_task(self, task_id: str) -> Optional[dict[str, Any]]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute(
            "SELECT * FROM tasks WHERE id = ? OR id LIKE ? ORDER BY created_at DESC LIMIT 1",
            (task_id, f"{task_id}%"),
        )
        row = cur.fetchone()
        return _hydrate_task(row) if row else None

    def list_tasks(
        self,
        status: Optional[str] = None,
        batch_id: Optional[str] = None,
        limit: int = 50,
    ) -> list[dict[str, Any]]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        conditions: list[str] = []
        params: list[Any] = []
        if status:
            conditions.append("status = ?")
            params.append(status)
        if batch_id:
            conditions.append("batch_id = ?")
            params.append(batch_id)

        where = f"WHERE {' AND '.join(conditions)}" if conditions else ""
        params.append(limit)
        cur.execute(f"SELECT * FROM tasks {where} ORDER BY created_at DESC LIMIT ?", params)
        return [_hydrate_task(row) for row in cur.fetchall()]

    def get_batch_status(self, batch_id: str) -> dict[str, Any]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute("SELECT * FROM tasks WHERE batch_id = ? ORDER BY created_at ASC", (batch_id,))
        rows = [_hydrate_task(row) for row in cur.fetchall()]

        total = len(rows)
        completed = sum(1 for r in rows if r["status"] == "COMPLETED")
        running = sum(1 for r in rows if r["status"] in ("CLAIMED", "RUNNING"))
        queued = sum(1 for r in rows if r["status"] == "QUEUED")
        blocked = sum(1 for r in rows if r["status"] == "BLOCKED_ON_DEPS")
        failed = sum(
            1 for r in rows if r["status"] in ("FAILED", "ERROR", "BLOCKED_FAILED", "TIMEOUT")
        )
        return {
            "batch_id": batch_id,
            "total_tasks": total,
            "completed": completed,
            "running": running,
            "queued": queued,
            "blocked_on_deps": blocked,
            "failed": failed,
            "is_done": (completed + failed == total) if total > 0 else False,
            "tasks": rows,
        }

    def claim_task(self, node_id: str, capabilities: list[str]) -> Optional[dict[str, Any]]:
        conn = self._db.get_connection()
        now = int(time.time())
        effective_caps = list(capabilities)

        cur = conn.cursor()
        cur.execute("SELECT quota_5h_gemini FROM nodes WHERE id = ?", (node_id,))
        node_row = cur.fetchone()
        my_quota = node_row["quota_5h_gemini"] if node_row else None
        if my_quota is not None and my_quota < 0.15:
            cur.execute(
                """
                SELECT COUNT(*) as c FROM nodes
                WHERE id != ? AND (status = 'ONLINE' OR last_heartbeat > ?)
                  AND quota_5h_gemini >= ? + 0.10
                """,
                (node_id, now - 30, my_quota),
            )
            healthier = cur.fetchone()
            if healthier and healthier["c"] > 0:
                effective_caps = [c for c in effective_caps if c not in ("any", "general")]

        with conn:
            cur = conn.cursor()
            placeholders = list(dict.fromkeys([node_id] + effective_caps))
            q_marks = ",".join("?" for _ in placeholders)
            cur.execute(
                f"""
                SELECT id, lease_ttl_sec FROM tasks
                WHERE status = 'QUEUED' AND target_plane IN ({q_marks})
                ORDER BY created_at ASC LIMIT 1
                """,
                placeholders,
            )
            row = cur.fetchone()
            if not row:
                return None

            task_id = row["id"]
            conn.execute(
                """
                UPDATE tasks
                SET status = 'CLAIMED', claimed_by = ?, claimed_at = ?, heartbeat_at = ?, updated_at = ?
                WHERE id = ? AND status = 'QUEUED'
                """,
                (node_id, now, now, now, task_id),
            )

        task = self.get_task(task_id)
        if task and task.get("claimed_by") == node_id:
            broadcast_event("task_claimed", task)
            return task
        return None

    def task_heartbeat(self, task_id: str, node_id: str) -> bool:
        now = int(time.time())
        conn = self._db.get_connection()
        with conn:
            cur = conn.cursor()
            cur.execute(
                """
                UPDATE tasks
                SET heartbeat_at = ?, status = 'RUNNING', updated_at = ?
                WHERE id = ? AND claimed_by = ? AND status IN ('CLAIMED', 'RUNNING')
                """,
                (now, now, task_id, node_id),
            )
            return cur.rowcount > 0

    def complete_task(
        self,
        task_id: str,
        node_id: str,
        status: str,
        result: str,
        session_id: str = "",
        duration_seconds: float = 0.0,
        tokens_used: int = 0,
    ) -> Optional[dict[str, Any]]:
        now = int(time.time())
        if status in ("SUCCESS", "COMPLETED"):
            status = "COMPLETED"
        conn = self._db.get_connection()
        with conn:
            conn.execute(
                """
                UPDATE tasks
                SET status = ?, result = ?, session_id = ?, duration_seconds = ?,
                    tokens_used = ?, updated_at = ?
                WHERE id = ? AND claimed_by = ?
                """,
                (status, result, session_id, duration_seconds, tokens_used, now, task_id, node_id),
            )

        task = self.get_task(task_id)
        if task:
            broadcast_event("task_finished", task)

        if status == "COMPLETED":
            self._resolve_dependencies(task_id)
        elif status in ("FAILED", "ERROR", "TIMEOUT"):
            self._fail_dependent_tasks(task_id, status)
        return task

    def _fail_dependent_tasks(self, failed_task_id: str, fail_status: str) -> None:
        conn = self._db.get_connection()
        now = int(time.time())
        with conn:
            cur = conn.cursor()
            cur.execute("SELECT id, dependencies FROM tasks WHERE status = 'BLOCKED_ON_DEPS'")
            for row in cur.fetchall():
                deps = _decode_json_field(row["dependencies"], [], "dependencies")
                if failed_task_id in deps:
                    err_msg = (
                        f"Prerequisite task {failed_task_id[:8]} failed with status {fail_status}."
                    )
                    conn.execute(
                        "UPDATE tasks SET status = 'BLOCKED_FAILED', result = ?, updated_at = ? WHERE id = ?",
                        (err_msg, now, row["id"]),
                    )
                    task = self.get_task(row["id"])
                    if task:
                        broadcast_event("task_blocked_failed", task)

    def _resolve_dependencies(self, _completed_task_id: str) -> None:
        """Unblock BLOCKED_ON_DEPS tasks once all prerequisites complete, or fail on error."""
        conn = self._db.get_connection()
        now = int(time.time())
        with conn:
            cur = conn.cursor()
            cur.execute("SELECT * FROM tasks WHERE status = 'BLOCKED_ON_DEPS'")
            blocked_tasks = [dict(r) for r in cur.fetchall()]

            for blocked in blocked_tasks:
                dep_ids = _decode_json_field(blocked.get("dependencies"), [], "dependencies")
                if not dep_ids:
                    continue

                q_marks = ",".join("?" for _ in dep_ids)
                cur.execute(
                    f"SELECT id, title, target_plane, status, result FROM tasks WHERE id IN ({q_marks})",
                    dep_ids,
                )
                dep_rows = [dict(r) for r in cur.fetchall()]

                failed = [
                    r
                    for r in dep_rows
                    if r["status"] in ("FAILED", "ERROR", "BLOCKED_FAILED", "TIMEOUT")
                ]
                if failed:
                    err_msg = f"Prerequisite task {failed[0]['id'][:8]} failed ({failed[0]['status']})."
                    conn.execute(
                        "UPDATE tasks SET status = 'BLOCKED_FAILED', result = ?, updated_at = ? WHERE id = ?",
                        (err_msg, now, blocked["id"]),
                    )
                    task = self.get_task(blocked["id"])
                    if task:
                        broadcast_event("task_blocked_failed", task)
                    continue

                completed = [r for r in dep_rows if r["status"] == "COMPLETED"]
                if len(completed) == len(dep_ids):
                    new_prompt = blocked["prompt"] + "\n" + _build_dependency_matrix(dep_rows)
                    conn.execute(
                        "UPDATE tasks SET status = 'QUEUED', prompt = ?, updated_at = ? WHERE id = ?",
                        (new_prompt, now, blocked["id"]),
                    )
                    unblocked = self.get_task(blocked["id"])
                    if unblocked:
                        broadcast_event("task_unblocked", unblocked)
