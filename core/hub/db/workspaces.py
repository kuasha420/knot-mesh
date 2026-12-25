"""Multi-project workspaces, conversations, and Swarm Konversations chat ledger."""

import glob
import json
import os
import re
import sqlite3
import sys
import time
import uuid
from typing import Any, Optional

from core.hub.events import broadcast_event
from core.hub.onboarding import REPO_ROOT


def _parse_json(raw: Any, fallback: Any, label: str) -> Any:
    if raw is None or raw == "":
        return fallback
    try:
        return json.loads(raw)
    except (json.JSONDecodeError, TypeError) as exc:
        sys.stderr.write(f"[knot-hub] Failed to parse workspace {label} JSON: {exc}\n")
        return fallback


def _hydrate_conversation(cur: sqlite3.Cursor, conv: dict[str, Any]) -> dict[str, Any]:
    cid = conv["id"]
    cur.execute("SELECT COUNT(*) as cnt FROM messages WHERE conv_id = ?", (cid,))
    conv["message_count"] = cur.fetchone()["cnt"]

    cur.execute(
        "SELECT id, sender, content, created_at FROM messages WHERE conv_id = ? ORDER BY created_at DESC LIMIT 1",
        (cid,),
    )
    last_m = cur.fetchone()
    conv["last_message"] = dict(last_m) if last_m else None

    cur.execute(
        "SELECT node_id, agy_session_id FROM node_conversation_sessions WHERE conv_id = ?",
        (cid,),
    )
    conv["node_sessions"] = {row["node_id"]: row["agy_session_id"] for row in cur.fetchall()}

    cur.execute(
        "SELECT node_id, model FROM conversation_node_models WHERE conv_id = ?",
        (cid,),
    )
    conv["node_models"] = {row["node_id"]: row["model"] for row in cur.fetchall()}
    return conv


class WorkspaceRepository:
    """Manages projects, multi-group conversations, session bindings, and chat messages."""

    def __init__(self, db: Any) -> None:
        self._db = db

    @staticmethod
    def normalize_home_path(path_or_uri: str, target_home: Optional[str] = None) -> str:
        """Normalize paths between different user home directories, preserving file:// prefix."""
        if not path_or_uri:
            return path_or_uri
        home = target_home or os.path.expanduser("~")
        prefix = ""
        target = path_or_uri
        if target.startswith("file://"):
            prefix = "file://"
            target = target[7:]

        if target.startswith("/home/"):
            parts = target.split("/", 3)
            if len(parts) >= 3:
                rel = parts[3] if len(parts) > 3 else ""
                target = os.path.join(home, rel) if rel else home
        elif target.startswith("~/"):
            target = os.path.join(home, target[2:])

        return f"{prefix}{target}"

    def sync_native_antigravity_projects(self, conn: Optional[sqlite3.Connection] = None) -> None:
        """Sync native Antigravity project JSON files into the SQLite projects registry."""
        close_at_end = False
        if conn is None:
            conn = self._db.get_connection()
            close_at_end = True

        projects_dir = os.path.expanduser("~/.gemini/config/projects")
        now = int(time.time())
        knot_folder_uri = f"file://{REPO_ROOT}/"

        if os.path.isdir(projects_dir):
            for fpath in glob.glob(os.path.join(projects_dir, "*.json")):
                pid = os.path.basename(fpath)[:-5]
                try:
                    with open(fpath, "r", encoding="utf-8") as handle:
                        pdata = json.load(handle)
                    pid = pdata.get("id") or pid
                    pname = pdata.get("name") or pid
                    if pid in ("default-cli-project", "outside-of-project"):
                        continue

                    resources = pdata.get("projectResources", {}).get("resources", [])
                    folders: list[str] = []
                    for res in resources:
                        furi = res.get("gitFolder", {}).get("folderUri") or res.get("folderUri")
                        if furi:
                            norm_furi = self.normalize_home_path(furi)
                            if norm_furi not in folders:
                                folders.append(norm_furi)

                    with conn:
                        conn.execute(
                            """
                            INSERT INTO projects (id, name, description, folders, default_channel, created_at, updated_at)
                            VALUES (?, ?, ?, ?, 'main', ?, ?)
                            ON CONFLICT(id) DO UPDATE SET
                                name = excluded.name,
                                folders = excluded.folders,
                                updated_at = excluded.updated_at
                            """,
                            (
                                pid,
                                pname,
                                f"Native Antigravity project ({len(folders)} folders)",
                                json.dumps(folders),
                                now,
                                now,
                            ),
                        )
                        main_conv_id = (
                            f"{pid}-main"
                            if pid not in ("1da6ae24-e267-49d2-8aac-44bdf83d7d0e", "knot")
                            else "main"
                        )
                        conn.execute(
                            """
                            INSERT OR IGNORE INTO conversations (id, project_id, title, description, created_by, created_at, updated_at)
                            VALUES (?, ?, 'Main Swarm', 'Primary swarm coordination channel', 'system', ?, ?)
                            """,
                            (main_conv_id, pid, now, now),
                        )
                except (OSError, json.JSONDecodeError, sqlite3.Error, TypeError) as exc:
                    sys.stderr.write(
                        f"Notice: [hub] Failed to register project conversation {pid}: {exc}\n"
                    )

        with conn:
            cur = conn.cursor()
            cur.execute("SELECT id FROM projects WHERE id = 'knot' OR name = 'knot'")
            if not cur.fetchone():
                conn.execute(
                    """
                    INSERT OR IGNORE INTO projects (id, name, description, folders, default_channel, created_at, updated_at)
                    VALUES ('knot', 'knot', 'Knot Swarm Core repository', ?, 'main', ?, ?)
                    """,
                    (json.dumps([knot_folder_uri]), now, now),
                )
            conn.execute(
                """
                INSERT OR IGNORE INTO conversations (id, project_id, title, description, created_by, created_at, updated_at)
                VALUES ('main', 'knot', 'Main Swarm', 'Primary swarm coordination channel', 'system', ?, ?)
                """,
                (now, now),
            )
            conn.execute(
                """
                INSERT OR IGNORE INTO conversations (id, project_id, title, description, created_by, created_at, updated_at)
                SELECT DISTINCT conv_id, 'knot', '#' || conv_id, 'Migrated conversation',
                       'system', MIN(created_at), MAX(created_at)
                FROM messages GROUP BY conv_id
                """
            )

        if close_at_end:
            conn.close()

    def list_projects(self) -> list[dict[str, Any]]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute("SELECT * FROM projects ORDER BY updated_at DESC")
        rows = [dict(r) for r in cur.fetchall()]
        for row in rows:
            row["folders"] = _parse_json(row.get("folders"), [], "folders")
        return rows

    def get_project(self, project_id: str) -> Optional[dict[str, Any]]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute("SELECT * FROM projects WHERE id = ? OR name = ?", (project_id, project_id))
        row = cur.fetchone()
        if not row:
            return None
        proj = dict(row)
        proj["folders"] = _parse_json(proj.get("folders"), [], "folders")
        return proj

    def create_project(
        self,
        project_id: str,
        name: str,
        description: str = "",
        folders: Optional[list[str]] = None,
    ) -> dict[str, Any]:
        now = int(time.time())
        folders_list = folders or []
        conn = self._db.get_connection()
        with conn:
            conn.execute(
                """
                INSERT INTO projects (id, name, description, folders, default_channel, created_at, updated_at)
                VALUES (?, ?, ?, ?, 'main', ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    description = excluded.description,
                    folders = excluded.folders,
                    updated_at = excluded.updated_at
                """,
                (project_id, name, description, json.dumps(folders_list), now, now),
            )
            main_conv_id = f"{project_id}-main" if project_id != "knot" else "main"
            conn.execute(
                """
                INSERT OR IGNORE INTO conversations (id, project_id, title, description, created_by, created_at, updated_at)
                VALUES (?, ?, 'Main Swarm', 'Primary swarm coordination channel', 'system', ?, ?)
                """,
                (main_conv_id, project_id, now, now),
            )

        projects_dir = os.path.expanduser("~/.gemini/config/projects")
        if os.path.isdir(projects_dir):
            target_json = os.path.join(projects_dir, f"{project_id}.json")
            resources = [
                {"gitFolder": {"folderUri": self.normalize_home_path(furi), "defaultBranch": "main"}}
                for furi in folders_list
            ]
            native_spec = {
                "id": project_id,
                "name": name,
                "projectResources": {"resources": resources},
                "settings": {},
                "isWorkspaceOnly": False,
            }
            try:
                with open(target_json, "w", encoding="utf-8") as handle:
                    json.dump(native_spec, handle, indent=2)
            except OSError as exc:
                sys.stderr.write(
                    f"Notice: [hub] Failed to write native project spec {target_json}: {exc}\n"
                )

        proj = self.get_project(project_id)
        if proj:
            broadcast_event("project_created", proj)
        return proj or {}

    def list_conversations(
        self,
        project_id: Optional[str] = None,
        include_archived: bool = False,
    ) -> list[dict[str, Any]]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        query = (
            "SELECT c.*, p.name as project_name FROM conversations c "
            "LEFT JOIN projects p ON c.project_id = p.id"
        )
        params: list[Any] = []
        conditions: list[str] = []
        if project_id:
            conditions.append("(c.project_id = ? OR p.name = ?)")
            params.extend([project_id, project_id])
        if not include_archived:
            conditions.append("c.is_archived = 0")
        if conditions:
            query += " WHERE " + " AND ".join(conditions)
        query += " ORDER BY c.updated_at DESC"

        cur.execute(query, params)
        return [_hydrate_conversation(cur, dict(r)) for r in cur.fetchall()]

    def get_conversation(self, conv_id: str) -> Optional[dict[str, Any]]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute(
            """
            SELECT c.*, p.name as project_name FROM conversations c
            LEFT JOIN projects p ON c.project_id = p.id
            WHERE c.id = ?
            """,
            (conv_id,),
        )
        row = cur.fetchone()
        return _hydrate_conversation(cur, dict(row)) if row else None

    def create_conversation(
        self,
        conv_id: str,
        title: str,
        project_id: str = "knot",
        description: str = "",
        created_by: str = "human",
    ) -> dict[str, Any]:
        now = int(time.time())
        conn = self._db.get_connection()
        with conn:
            cur = conn.cursor()
            cur.execute("SELECT id FROM projects WHERE id = ? OR name = ?", (project_id, project_id))
            prow = cur.fetchone()
            resolved_proj_id = prow["id"] if prow else project_id
            if not prow:
                conn.execute(
                    """
                    INSERT OR IGNORE INTO projects (id, name, description, folders, default_channel, created_at, updated_at)
                    VALUES (?, ?, 'Auto-created project', '[]', 'main', ?, ?)
                    """,
                    (resolved_proj_id, resolved_proj_id, now, now),
                )
            conn.execute(
                """
                INSERT INTO conversations (id, project_id, title, description, created_by, is_archived, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, 0, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title,
                    description = excluded.description,
                    updated_at = excluded.updated_at
                """,
                (conv_id, resolved_proj_id, title, description, created_by, now, now),
            )

        conv = self.get_conversation(conv_id)
        if conv:
            broadcast_event("conversation_created", conv)
        return conv or {}

    def get_node_session(self, conv_id: str, node_id: str) -> Optional[str]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute(
            "SELECT agy_session_id FROM node_conversation_sessions WHERE conv_id = ? AND node_id = ?",
            (conv_id, node_id),
        )
        row = cur.fetchone()
        return row["agy_session_id"] if row else None

    def set_node_session(self, conv_id: str, node_id: str, agy_session_id: str) -> None:
        now = int(time.time())
        conn = self._db.get_connection()
        with conn:
            conn.execute(
                """
                INSERT INTO node_conversation_sessions (conv_id, node_id, agy_session_id, updated_at)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(conv_id, node_id) DO UPDATE SET
                    agy_session_id = excluded.agy_session_id,
                    updated_at = excluded.updated_at
                """,
                (conv_id, node_id, agy_session_id, now),
            )

    def get_conversation_models(self, conv_id: str) -> dict[str, Any]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute("SELECT selected_model FROM conversations WHERE id = ?", (conv_id,))
        row = cur.fetchone()
        default_model = row["selected_model"] if row and row["selected_model"] else ""

        cur.execute("SELECT node_id, model FROM conversation_node_models WHERE conv_id = ?", (conv_id,))
        node_models = {r["node_id"]: r["model"] for r in cur.fetchall()}
        return {
            "conv_id": conv_id,
            "default_model": default_model,
            "node_models": node_models,
        }

    def set_conversation_model(
        self,
        conv_id: str,
        model: str,
        node_id: Optional[str] = None,
    ) -> dict[str, Any]:
        conn = self._db.get_connection()
        now = int(time.time())
        with conn:
            if node_id:
                if model:
                    conn.execute(
                        """
                        INSERT INTO conversation_node_models (conv_id, node_id, model, updated_at)
                        VALUES (?, ?, ?, ?)
                        ON CONFLICT(conv_id, node_id) DO UPDATE SET
                            model = excluded.model,
                            updated_at = excluded.updated_at
                        """,
                        (conv_id, node_id, model, now),
                    )
                else:
                    conn.execute(
                        "DELETE FROM conversation_node_models WHERE conv_id = ? AND node_id = ?",
                        (conv_id, node_id),
                    )
            else:
                conn.execute(
                    "UPDATE conversations SET selected_model = ?, updated_at = ? WHERE id = ?",
                    (model, now, conv_id),
                )

        res = self.get_conversation_models(conv_id)
        broadcast_event("conversation_model_updated", res)
        return res

    def post_chat_message(
        self,
        sender: str,
        content: str,
        conv_id: str = "main",
        mentions: Optional[list[str]] = None,
        artifacts: Optional[list[str]] = None,
        reply_to: Optional[str] = None,
        meta: Optional[dict[str, Any]] = None,
    ) -> dict[str, Any]:
        msg_id = str(uuid.uuid4())
        now = int(time.time())
        extracted = list(set(re.findall(r"@([a-zA-Z0-9_\-]+)", content)))
        merged_mentions = (
            list(set([m.lstrip("@") for m in mentions] + extracted)) if mentions else extracted
        )

        conn = self._db.get_connection()
        with conn:
            conn.execute(
                """
                INSERT OR IGNORE INTO conversations (id, project_id, title, description, created_by, created_at, updated_at)
                VALUES (?, 'knot', ?, 'Auto-created group channel', ?, ?, ?)
                """,
                (conv_id, f"#{conv_id}", sender, now, now),
            )
            conn.execute("UPDATE conversations SET updated_at = ? WHERE id = ?", (now, conv_id))
            conn.execute(
                """
                INSERT INTO messages (id, conv_id, sender, mentions, content, artifacts, reply_to, meta, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    msg_id,
                    conv_id,
                    sender,
                    json.dumps(merged_mentions),
                    content,
                    json.dumps(artifacts or []),
                    reply_to,
                    json.dumps(meta or {}),
                    now,
                ),
            )

        msg = self.get_chat_message(msg_id)
        if msg is not None:
            broadcast_event("chat_message", msg)
        return msg or {}

    def get_chat_message(self, msg_id: str) -> Optional[dict[str, Any]]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        cur.execute("SELECT * FROM messages WHERE id = ?", (msg_id,))
        row = cur.fetchone()
        if not row:
            return None
        msg = dict(row)
        msg["mentions"] = _parse_json(msg.get("mentions"), [], "mentions")
        msg["artifacts"] = _parse_json(msg.get("artifacts"), [], "artifacts")
        msg["meta"] = _parse_json(msg.get("meta"), {}, "meta")
        return msg

    def list_chat_messages(
        self,
        conv_id: str = "main",
        limit: int = 50,
        before_ts: Optional[int] = None,
    ) -> list[dict[str, Any]]:
        conn = self._db.get_connection()
        cur = conn.cursor()
        if conv_id == "all":
            if before_ts:
                cur.execute(
                    "SELECT * FROM messages WHERE created_at < ? ORDER BY created_at DESC LIMIT ?",
                    (before_ts, limit),
                )
            else:
                cur.execute("SELECT * FROM messages ORDER BY created_at DESC LIMIT ?", (limit,))
        elif before_ts:
            cur.execute(
                "SELECT * FROM messages WHERE conv_id = ? AND created_at < ? ORDER BY created_at DESC LIMIT ?",
                (conv_id, before_ts, limit),
            )
        else:
            cur.execute(
                "SELECT * FROM messages WHERE conv_id = ? ORDER BY created_at DESC LIMIT ?",
                (conv_id, limit),
            )

        rows = [dict(r) for r in cur.fetchall()]
        rows.reverse()
        for row in rows:
            row["mentions"] = _parse_json(row.get("mentions"), [], "mentions")
            row["artifacts"] = _parse_json(row.get("artifacts"), [], "artifacts")
        return rows
