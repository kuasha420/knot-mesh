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
        conn.execute(
            "INSERT OR REPLACE INTO conversations (id, project_id, title, selected_model, created_at, updated_at) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            ("conv-retired", "knot", "Legacy Conv", "gemini-3.1-pro-high", now, now),
        )
        conn.execute(
            "INSERT OR REPLACE INTO conversations (id, project_id, title, selected_model, created_at, updated_at) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            ("conv-frontier", "knot", "Frontier Conv", "gemini-helium-high", now, now),
        )
        conn.execute(
            "INSERT OR REPLACE INTO conversation_node_models (conv_id, node_id, model, updated_at) "
            "VALUES (?, ?, ?, ?)",
            ("conv-retired", "anchor-node", "gemini-3.8-flash-high", now),
        )
        conn.execute(
            "INSERT OR REPLACE INTO conversation_node_models (conv_id, node_id, model, updated_at) "
            "VALUES (?, ?, ?, ?)",
            ("conv-frontier", "strand-frontier", "gemini-4-neon-high", now),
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

    c2 = db_reopened.get_connection()
    conv_retired = c2.execute(
        "SELECT selected_model FROM conversations WHERE id = 'conv-retired'"
    ).fetchone()["selected_model"]
    conv_frontier = c2.execute(
        "SELECT selected_model FROM conversations WHERE id = 'conv-frontier'"
    ).fetchone()["selected_model"]
    assert conv_retired == DEFAULT_SWARM_MODEL
    assert conv_frontier == "gemini-helium-high"

    cnm_retired = c2.execute(
        "SELECT model FROM conversation_node_models WHERE conv_id = 'conv-retired' AND node_id = 'anchor-node'"
    ).fetchone()["model"]
    cnm_frontier = c2.execute(
        "SELECT model FROM conversation_node_models WHERE conv_id = 'conv-frontier' AND node_id = 'strand-frontier'"
    ).fetchone()["model"]
    assert cnm_retired == DEFAULT_SWARM_MODEL
    assert cnm_frontier == "gemini-4-neon-high"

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
