"""SQLite schema initialization and idempotent column migrations for Knot Hub."""

import sqlite3
import sys
import time

from core.hub.models import DEFAULT_SWARM_MODEL

RETIRED_MODEL_PATTERNS: tuple[str, ...] = (
    "gemini-2.%",
    "gemini-3.%",
    "claude-sonnet-4-6",
    "claude-opus-4-6%",
)


def _create_core_tables(conn: sqlite3.Connection) -> None:
    conn.execute("""
        CREATE TABLE IF NOT EXISTS tasks (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            prompt TEXT NOT NULL,
            target_plane TEXT NOT NULL DEFAULT 'any',
            status TEXT NOT NULL DEFAULT 'QUEUED',
            claimed_by TEXT,
            claimed_at INTEGER,
            lease_ttl_sec INTEGER DEFAULT 60,
            heartbeat_at INTEGER,
            result TEXT,
            session_id TEXT,
            duration_seconds REAL,
            tokens_used INTEGER,
            retry_count INTEGER DEFAULT 0,
            batch_id TEXT,
            parent_id TEXT,
            dependencies TEXT DEFAULT '[]',
            meta TEXT DEFAULT '{}',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
    """)
    conn.execute("CREATE INDEX IF NOT EXISTS idx_tasks_status ON tasks(status);")
    conn.execute("CREATE INDEX IF NOT EXISTS idx_tasks_target ON tasks(target_plane);")

    conn.execute("""
        CREATE TABLE IF NOT EXISTS nodes (
            id TEXT PRIMARY KEY,
            hostname TEXT NOT NULL,
            capabilities TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'ONLINE',
            last_heartbeat INTEGER NOT NULL,
            agy_version TEXT,
            agy_auth TEXT,
            quota_5h_gemini REAL DEFAULT 1.0,
            quota_weekly_gemini REAL DEFAULT 1.0,
            quota_5h_3p REAL DEFAULT 1.0,
            quota_weekly_3p REAL DEFAULT 1.0,
            quota_data TEXT DEFAULT '{}',
            quota_updated_at INTEGER DEFAULT 0,
            power_state TEXT DEFAULT '{}',
            ip TEXT DEFAULT ''
        );
    """)
    conn.execute("""
        CREATE TABLE IF NOT EXISTS node_models (
            node_id TEXT PRIMARY KEY,
            model TEXT NOT NULL,
            updated_at INTEGER NOT NULL
        );
    """)
    conn.execute("""
        CREATE TABLE IF NOT EXISTS settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL,
            updated_at INTEGER NOT NULL
        );
    """)


def _migrate_table_columns(
    conn: sqlite3.Connection,
    table: str,
    migrations: dict[str, str],
) -> None:
    cur = conn.cursor()
    cur.execute(f"PRAGMA table_info({table})")
    existing = {row[1] for row in cur.fetchall()}
    for col_name, col_def in migrations.items():
        if col_name not in existing:
            conn.execute(f"ALTER TABLE {table} ADD COLUMN {col_name} {col_def}")


def _run_column_migrations(conn: sqlite3.Connection) -> None:
    _migrate_table_columns(
        conn,
        "tasks",
        {
            "batch_id": "TEXT",
            "parent_id": "TEXT",
            "dependencies": "TEXT DEFAULT '[]'",
            "meta": "TEXT DEFAULT '{}'",
        },
    )
    conn.execute("CREATE INDEX IF NOT EXISTS idx_tasks_batch ON tasks(batch_id);")

    _migrate_table_columns(
        conn,
        "nodes",
        {
            "power_state": "TEXT DEFAULT '{}'",
            "ip": "TEXT DEFAULT ''",
            "quota_5h_gemini": "REAL DEFAULT 1.0",
            "quota_weekly_gemini": "REAL DEFAULT 1.0",
            "quota_5h_3p": "REAL DEFAULT 1.0",
            "quota_weekly_3p": "REAL DEFAULT 1.0",
            "quota_data": "TEXT DEFAULT '{}'",
            "quota_updated_at": "INTEGER DEFAULT 0",
        },
    )


def _migrate_retired_models(conn: sqlite3.Connection) -> int:
    """Idempotently migrate persisted retired pre-Gemini 4 model IDs to DEFAULT_SWARM_MODEL."""
    target = DEFAULT_SWARM_MODEL
    now = int(time.time())
    like_clause = " OR ".join("LOWER({col}) LIKE ?" for _ in RETIRED_MODEL_PATTERNS)
    patterns = tuple(p.lower() for p in RETIRED_MODEL_PATTERNS)
    migrated: dict[str, int] = {}

    cur = conn.execute(
        f"UPDATE settings SET value = ?, updated_at = ? "
        f"WHERE key = 'default_swarm_model' AND ({like_clause.format(col='value')})",
        (target, now, *patterns),
    )
    if cur.rowcount > 0:
        migrated["settings"] = cur.rowcount

    cur = conn.execute(
        f"UPDATE node_models SET model = ?, updated_at = ? "
        f"WHERE {like_clause.format(col='model')}",
        (target, now, *patterns),
    )
    if cur.rowcount > 0:
        migrated["node_models"] = cur.rowcount

    nodes_cols = {row[1] for row in conn.execute("PRAGMA table_info(nodes)").fetchall()}
    if "selected_model" in nodes_cols:
        cur = conn.execute(
            f"UPDATE nodes SET selected_model = ? WHERE {like_clause.format(col='selected_model')}",
            (target, *patterns),
        )
        if cur.rowcount > 0:
            migrated["nodes"] = cur.rowcount

    total = sum(migrated.values())
    if total > 0:
        summary = ", ".join(f"{tbl}={cnt}" for tbl, cnt in migrated.items())
        sys.stderr.write(
            f"Notice: [hub-db] Migrated {total} retired pre-Gemini 4 model row(s) "
            f"to '{target}' ({summary})\n"
        )
    return total


def init_schema(db_path: str) -> None:
    """Create all Hub tables and run idempotent column and model migrations."""
    conn = sqlite3.connect(db_path)
    try:
        conn.execute("PRAGMA journal_mode=WAL;")
        with conn:
            _create_core_tables(conn)
            _run_column_migrations(conn)
            _migrate_retired_models(conn)
    finally:
        conn.close()
