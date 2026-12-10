"""SQLite session persistence: isolation, restart recovery, tool messages, migrations."""

from __future__ import annotations

import json
import sqlite3
from pathlib import Path

from app.llm.client import ToolCall
from app.storage.sqlite_store import SQLiteSessionStore


def test_multi_session_isolation_and_restart_persistence(tmp_path: Path) -> None:
    db_file = tmp_path / "nested" / "chat.db"
    store = SQLiteSessionStore(db_file)

    s1 = store.create_session(title="Weather check")
    s2 = store.create_session(title="Math")

    tool_calls = (
        ToolCall(id="call_1", name="get_weather", arguments='{"city": "Shanghai"}'),
    )
    store.append_message(s1.id, role="user", content="Shanghai weather?")
    store.append_message(s1.id, role="assistant", content="", tool_calls=tool_calls)
    store.append_message(
        s1.id,
        role="tool",
        content='{"city": "Shanghai", "temperature": 14}',
        tool_call_id="call_1",
        name="get_weather",
        is_error=False,
    )
    store.append_message(s1.id, role="assistant", content="Shanghai is currently 14°C.")
    store.append_message(s2.id, role="user", content="1+1=?")

    reopened = SQLiteSessionStore(db_file)

    sessions = reopened.list_sessions()
    assert len(sessions) == 2
    assert {s.id for s in sessions} == {s1.id, s2.id}

    s1_messages = reopened.get_messages(s1.id)
    s2_messages = reopened.get_messages(s2.id)
    assert len(s1_messages) == 4
    assert len(s2_messages) == 1

    llm_msgs = [m.to_llm_message() for m in s1_messages]
    assert llm_msgs[1].tool_calls == tool_calls
    assert llm_msgs[2].role == "tool"
    assert llm_msgs[2].tool_call_id == "call_1"
    assert llm_msgs[2].name == "get_weather"
    assert s1_messages[2].is_error is False


def test_delete_session_cascades_messages(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "cascade.db")
    session = store.create_session()
    store.append_message(session.id, role="user", content="First line")
    store.update_title_if_default(session.id, "First line")

    updated = store.get_session(session.id)
    assert updated is not None
    assert updated.title == "First line"

    assert store.delete_session(session.id) is True
    assert store.get_session(session.id) is None
    assert store.get_messages(session.id) == []


def test_migrates_legacy_db_missing_reasoning_and_is_error_columns(tmp_path: Path) -> None:
    db_file = tmp_path / "legacy_schema.db"
    legacy_tool_calls = json.dumps(
        [
            {
                "id": "legacy_tc_1",
                "type": "function",
                "function": {"name": "get_weather", "arguments": '{"city":"Tokyo"}'},
            }
        ]
    )
    with sqlite3.connect(db_file) as conn:
        conn.executescript(
            """
            CREATE TABLE sessions (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE TABLE messages (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                session_id TEXT NOT NULL,
                role TEXT NOT NULL,
                content TEXT,
                tool_calls_json TEXT,
                tool_call_id TEXT,
                name TEXT,
                created_at TEXT NOT NULL
            );
            INSERT INTO sessions VALUES ('s_old', 'Old chat', '2026-01-01', '2026-01-01');
            INSERT INTO messages (session_id, role, content, created_at)
                VALUES ('s_old', 'assistant', 'Old answer', '2026-01-01');
            """
        )
        conn.execute(
            """
            INSERT INTO messages (session_id, role, content, tool_calls_json, created_at)
            VALUES ('s_old', 'assistant', '', ?, '2026-01-01')
            """,
            (legacy_tool_calls,),
        )

    store = SQLiteSessionStore(db_file)
    old_msgs = store.get_messages("s_old")
    assert len(old_msgs) == 2
    assert old_msgs[0].content == "Old answer"
    assert old_msgs[0].reasoning_content is None
    assert old_msgs[0].is_error is False
    assert old_msgs[0].is_cancelled is False
    # Legacy OpenAI-shaped tool_calls_json is deserialized into ToolCall seamlessly.
    assert old_msgs[1].tool_calls == (
        ToolCall(id="legacy_tc_1", name="get_weather", arguments='{"city":"Tokyo"}'),
    )

    store.append_message(
        "s_old",
        role="assistant",
        content="New answer",
        reasoning_content="Checked carefully.",
    )
    store.append_message(
        "s_old",
        role="tool",
        tool_call_id="tc_err",
        name="calculate",
        content='{"error":"bad expr"}',
        is_error=True,
    )
    updated_msgs = store.get_messages("s_old")
    assert updated_msgs[-2].reasoning_content == "Checked carefully."
    assert updated_msgs[-2].to_llm_message().reasoning == "Checked carefully."
    assert updated_msgs[-1].is_error is True

    cancelled = store.append_message(
        "s_old",
        role="assistant",
        content="",
        reasoning_content="Stopped mid-thought.",
        is_cancelled=True,
    )
    assert cancelled.is_cancelled is True
    assert store.get_messages("s_old")[-1].is_cancelled is True
