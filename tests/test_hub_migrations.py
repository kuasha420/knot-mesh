#!/usr/bin/env python3
"""Hermetic unit tests for Knot Hub SQLite retired-model migrations."""

import sqlite3
import time

from core.hub.db import Database
from core.hub.models import DEFAULT_SWARM_MODEL


def test_retired_models_migrated_and_frontier_preserved(tmp_path, capsys):
    """Retired pre-Gemini 4 persisted models migrate to DEFAULT_SWARM_MODEL while frontier models stay intact."""
    db_path = str(tmp_path / "hub.db")

    # Seed initial schema and populate mixed retired + frontier model assignments
    db = Database(db_path)
    now = int(time.time())
    conn = db.get_connection()
    with conn:
        conn.execute(
            "INSERT OR REPLACE INTO settings (key, value, updated_at) VALUES (?, ?, ?)",
            ("default_swarm_model", "gemini-3.8-flash-high", now),
        )
        conn.execute(
            "INSERT OR REPLACE INTO node_models (node_id, model, updated_at) VALUES (?, ?, ?)",
            ("anchor-node", "gemini-3.8-flash-high", now),
        )
        conn.execute(
            "INSERT OR REPLACE INTO node_models (node_id, model, updated_at) VALUES (?, ?, ?)",
            ("strand-legacy-pro", "gemini-2.5-pro", now),
        )
        conn.execute(
            "INSERT OR REPLACE INTO node_models (node_id, model, updated_at) VALUES (?, ?, ?)",
            ("strand-claude", "claude-sonnet-4-6", now),
        )
        conn.execute(
            "INSERT OR REPLACE INTO node_models (node_id, model, updated_at) VALUES (?, ?, ?)",
            ("strand-opus", "claude-opus-4-6-thinking", now),
        )
        conn.execute(
            "INSERT OR REPLACE INTO node_models (node_id, model, updated_at) VALUES (?, ?, ?)",
            ("strand-frontier", "gemini-helium-high", now),
        )

    capsys.readouterr()

    # Re-open Database to trigger init_schema -> _migrate_retired_models
    db_reopened = Database(db_path)
    captured = capsys.readouterr()
    assert "Migrated" in captured.err
    assert DEFAULT_SWARM_MODEL in captured.err

    assert db_reopened.get_setting("default_swarm_model") == DEFAULT_SWARM_MODEL
    assert db_reopened.get_node_model("anchor-node") == DEFAULT_SWARM_MODEL
    assert db_reopened.get_node_model("strand-legacy-pro") == DEFAULT_SWARM_MODEL
    assert db_reopened.get_node_model("strand-claude") == DEFAULT_SWARM_MODEL
    assert db_reopened.get_node_model("strand-opus") == DEFAULT_SWARM_MODEL
    assert db_reopened.get_node_model("strand-frontier") == "gemini-helium-high"

    # Idempotency: re-running init_schema migrates 0 rows and emits no migration notice
    Database(db_path)
    second_capture = capsys.readouterr()
    assert "Migrated" not in second_capture.err


def test_legacy_nodes_selected_model_column_migrated(tmp_path):
    """If an older hub.db carries a nodes.selected_model column, retired rows migrate cleanly."""
    db_path = str(tmp_path / "legacy_hub.db")
    Database(db_path)

    raw_conn = sqlite3.connect(db_path)
    now = int(time.time())
    with raw_conn:
        raw_conn.execute("ALTER TABLE nodes ADD COLUMN selected_model TEXT DEFAULT ''")
        raw_conn.execute(
            "INSERT INTO nodes (id, hostname, capabilities, status, last_heartbeat, selected_model) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            ("legacy-node", "legacy-host", "[]", "ONLINE", now, "gemini-3.8-flash-high"),
        )
        raw_conn.execute(
            "INSERT INTO nodes (id, hostname, capabilities, status, last_heartbeat, selected_model) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            ("modern-node", "modern-host", "[]", "ONLINE", now, "gemini-helium-high"),
        )
    raw_conn.close()

    Database(db_path)

    verify_conn = sqlite3.connect(db_path)
    rows = dict(verify_conn.execute("SELECT id, selected_model FROM nodes").fetchall())
    verify_conn.close()

    assert rows["legacy-node"] == DEFAULT_SWARM_MODEL
    assert rows["modern-node"] == "gemini-helium-high"
