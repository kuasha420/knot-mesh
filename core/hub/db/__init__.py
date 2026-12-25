"""Slim Database facade delegating to Task, Workspace, and Coordination repositories."""

import os
import sqlite3
import threading
import time
from collections import OrderedDict
from typing import Any, Optional

from core.hub.db.coordination import CoordinationRepository, DEFAULT_ARTIFACT_LEASE_TTL
from core.hub.db.schema import init_schema
from core.hub.db.tasks import DEFAULT_LEASE_TTL, TaskRepository
from core.hub.db.workspaces import WorkspaceRepository
from core.hub.models import DEFAULT_SWARM_MODEL

MAX_NODE_ACTIVITIES = 128


class Database:
    """Thread-local SQLite facade preserving full backward compatibility via domain repos."""

    def __init__(self, db_path: str) -> None:
        self.db_path = db_path
        os.makedirs(os.path.dirname(os.path.abspath(db_path)), exist_ok=True)
        self._local = threading.local()
        self._node_activities: "OrderedDict[str, dict[str, Any]]" = OrderedDict()
        self._activities_lock = threading.Lock()
        self._manual_wake_until: int = 0

        self.tasks = TaskRepository(self)
        self.workspaces = WorkspaceRepository(self)
        self.coord = CoordinationRepository(self)

        init_schema(self.db_path, self.workspaces.sync_native_antigravity_projects)

    @staticmethod
    def normalize_home_path(path_or_uri: str, target_home: Optional[str] = None) -> str:
        return WorkspaceRepository.normalize_home_path(path_or_uri, target_home=target_home)

    def set_node_activity(self, node_id: str, activity: dict[str, Any]) -> None:
        with self._activities_lock:
            if node_id in self._node_activities:
                self._node_activities.move_to_end(node_id)
            while len(self._node_activities) >= MAX_NODE_ACTIVITIES:
                self._node_activities.popitem(last=False)
            self._node_activities[node_id] = activity

    def clear_node_activity(self, *node_ids: str) -> None:
        with self._activities_lock:
            for nid in node_ids:
                self._node_activities.pop(nid, None)

    def get_node_activity(self, node_id: str) -> dict[str, Any]:
        with self._activities_lock:
            return self._node_activities.get(node_id, {})

    def get_all_node_activities(self) -> dict[str, dict[str, Any]]:
        with self._activities_lock:
            return dict(self._node_activities)

    def get_connection(self) -> sqlite3.Connection:
        if not hasattr(self._local, "conn"):
            conn = sqlite3.connect(self.db_path, check_same_thread=False)
            conn.execute("PRAGMA journal_mode=WAL;")
            conn.execute("PRAGMA synchronous=NORMAL;")
            conn.row_factory = sqlite3.Row
            self._local.conn = conn
        return self._local.conn

    def get_setting(self, key: str, default: str = "") -> str:
        conn = self.get_connection()
        cur = conn.cursor()
        cur.execute("SELECT value FROM settings WHERE key = ?", (key,))
        row = cur.fetchone()
        return row["value"] if row else default

    def set_setting(self, key: str, value: str) -> None:
        conn = self.get_connection()
        now = int(time.time())
        with conn:
            conn.execute(
                """
                INSERT INTO settings (key, value, updated_at)
                VALUES (?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET
                    value = excluded.value,
                    updated_at = excluded.updated_at
                """,
                (key, value, now),
            )

    def get_node_model(self, node_id: str) -> str:
        conn = self.get_connection()
        cur = conn.cursor()
        cur.execute("SELECT model FROM node_models WHERE node_id = ?", (node_id,))
        row = cur.fetchone()
        if row and row["model"]:
            return row["model"]
        return self.get_setting("default_swarm_model", DEFAULT_SWARM_MODEL)

    def set_node_model(self, node_id: str, model: str) -> None:
        conn = self.get_connection()
        now = int(time.time())
        with conn:
            conn.execute(
                """
                INSERT INTO node_models (node_id, model, updated_at)
                VALUES (?, ?, ?)
                ON CONFLICT(node_id) DO UPDATE SET
                    model = excluded.model,
                    updated_at = excluded.updated_at
                """,
                (node_id, model, now),
            )

    def get_all_node_models(self) -> dict[str, str]:
        conn = self.get_connection()
        cur = conn.cursor()
        cur.execute("SELECT node_id, model FROM node_models")
        return {row["node_id"]: row["model"] for row in cur.fetchall()}

    def set_all_node_models(self, model: str) -> None:
        conn = self.get_connection()
        now = int(time.time())
        with conn:
            self.set_setting("default_swarm_model", model)
            cur = conn.cursor()
            cur.execute("SELECT id FROM nodes")
            for row in cur.fetchall():
                conn.execute(
                    """
                    INSERT INTO node_models (node_id, model, updated_at)
                    VALUES (?, ?, ?)
                    ON CONFLICT(node_id) DO UPDATE SET
                        model = excluded.model,
                        updated_at = excluded.updated_at
                    """,
                    (row["id"], model, now),
                )

    def __getattr__(self, name: str) -> Any:
        for repo in (self.tasks, self.workspaces, self.coord):
            if hasattr(repo, name):
                return getattr(repo, name)
        raise AttributeError(f"'{type(self).__name__}' object has no attribute '{name}'")


__all__ = [
    "Database",
    "DEFAULT_LEASE_TTL",
    "DEFAULT_ARTIFACT_LEASE_TTL",
    "TaskRepository",
    "WorkspaceRepository",
    "CoordinationRepository",
]
