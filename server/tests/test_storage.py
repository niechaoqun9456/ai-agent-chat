"""SQLite session persistence: isolation, restart recovery, tool messages, cascade delete."""

from __future__ import annotations

from pathlib import Path

from app.storage.sqlite_store import SQLiteSessionStore


def test_multi_session_isolation_and_restart_persistence(tmp_path: Path) -> None:
    db_file = tmp_path / "nested" / "chat.db"
    store = SQLiteSessionStore(db_file)

    s1 = store.create_session(title="Weather check")
    s2 = store.create_session(title="Math")

    tool_calls = [
        {
            "id": "call_1",
            "type": "function",
            "function": {"name": "get_weather", "arguments": '{"city": "Shanghai"}'},
        }
    ]
    store.append_message(s1.id, role="user", content="Shanghai weather?")
    store.append_message(s1.id, role="assistant", content="", tool_calls=tool_calls)
    store.append_message(
        s1.id,
        role="tool",
        content='{"city": "Shanghai", "temperature": 14}',
        tool_call_id="call_1",
        name="get_weather",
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

    openai_msgs = [m.to_openai_message() for m in s1_messages]
    assert openai_msgs[1]["tool_calls"] == tool_calls
    assert openai_msgs[2]["role"] == "tool"
    assert openai_msgs[2]["tool_call_id"] == "call_1"
    assert openai_msgs[2]["name"] == "get_weather"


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


def test_migrates_legacy_db_missing_reasoning_content_column(tmp_path: Path) -> None:
    import sqlite3

    db_file = tmp_path / "legacy_schema.db"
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

    store = SQLiteSessionStore(db_file)
    old_msgs = store.get_messages("s_old")
    assert len(old_msgs) == 1
    assert old_msgs[0].content == "Old answer"
    assert old_msgs[0].reasoning_content is None

    store.append_message(
        "s_old",
        role="assistant",
        content="New answer",
        reasoning_content="Checked carefully.",
    )
    updated_msgs = store.get_messages("s_old")
    assert updated_msgs[-1].reasoning_content == "Checked carefully."
    assert updated_msgs[-1].to_openai_message()["reasoning_content"] == "Checked carefully."