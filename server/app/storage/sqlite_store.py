"""SQLite persistence for multi-session conversation history.

Stores full tool-calling chains (`user -> assistant(tool_calls) -> tool -> assistant`)
along with reasoning traces and tool error flags so reloaded sessions preserve
both model context and UI timeline fidelity.
"""

from __future__ import annotations

import json
import sqlite3
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Literal

from app.llm.client import LLMMessage, ToolCall

MessageRole = Literal["system", "user", "assistant", "tool"]


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _serialize_tool_calls(tool_calls: tuple[ToolCall, ...] | list[ToolCall] | None) -> str | None:
    if not tool_calls:
        return None
    return json.dumps(
        [
            {"id": tc.id, "name": tc.name, "arguments": tc.arguments}
            for tc in tool_calls
        ],
        ensure_ascii=False,
    )


def _deserialize_tool_calls(raw_json: str | None) -> tuple[ToolCall, ...]:
    if not raw_json:
        return ()
    items = json.loads(raw_json)
    parsed: list[ToolCall] = []
    for item in items:
        if "function" in item and isinstance(item["function"], dict):
            # Support legacy rows stored in OpenAI wire format.
            fn = item["function"]
            parsed.append(
                ToolCall(
                    id=str(item.get("id") or ""),
                    name=str(fn.get("name") or ""),
                    arguments=str(fn.get("arguments") or "{}"),
                )
            )
        else:
            parsed.append(
                ToolCall(
                    id=str(item.get("id") or ""),
                    name=str(item.get("name") or ""),
                    arguments=str(item.get("arguments") or "{}"),
                )
            )
    return tuple(parsed)


@dataclass(frozen=True)
class SessionRecord:
    id: str
    title: str
    created_at: str
    updated_at: str

    def to_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "title": self.title,
            "created_at": self.created_at,
            "updated_at": self.updated_at,
        }


@dataclass(frozen=True)
class MessageRecord:
    id: int
    session_id: str
    role: MessageRole
    content: str | None
    tool_calls: tuple[ToolCall, ...]
    tool_call_id: str | None
    name: str | None
    created_at: str
    reasoning_content: str | None = None
    is_error: bool = False
    is_cancelled: bool = False

    def to_llm_message(self) -> LLMMessage:
        """Convert this stored row into a provider-neutral `LLMMessage`."""
        return LLMMessage(
            role=self.role,
            content=self.content or "",
            reasoning=self.reasoning_content,
            tool_calls=self.tool_calls,
            tool_call_id=self.tool_call_id,
            name=self.name,
        )


@dataclass(frozen=True)
class MessagePage:
    """One chronological page of messages plus the cursor for older history."""

    messages: list[MessageRecord]
    has_more: bool
    next_cursor: int | None
    following_user_id: int | None = None


def _message_from_row(row: sqlite3.Row) -> MessageRecord:
    return MessageRecord(
        id=row["id"],
        session_id=row["session_id"],
        role=row["role"],
        content=row["content"],
        tool_calls=_deserialize_tool_calls(row["tool_calls_json"]),
        tool_call_id=row["tool_call_id"],
        name=row["name"],
        created_at=row["created_at"],
        reasoning_content=row["reasoning_content"],
        is_error=bool(row["is_error"]),
        is_cancelled=bool(row["is_cancelled"]),
    )


class SQLiteSessionStore:
    """Lightweight session and message store backed by stdlib sqlite3."""

    def __init__(self, db_path: Path) -> None:
        self._db_path = Path(db_path)
        self._db_path.parent.mkdir(parents=True, exist_ok=True)
        self._init_schema()

    def _connect(self) -> sqlite3.Connection:
        conn = sqlite3.connect(self._db_path)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA foreign_keys = ON")
        return conn

    def _init_schema(self) -> None:
        with self._connect() as conn:
            conn.execute("PRAGMA journal_mode = WAL")
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS sessions (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS messages (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    session_id TEXT NOT NULL,
                    role TEXT NOT NULL,
                    content TEXT,
                    reasoning_content TEXT,
                    tool_calls_json TEXT,
                    tool_call_id TEXT,
                    name TEXT,
                    is_error INTEGER NOT NULL DEFAULT 0,
                    is_cancelled INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL,
                    FOREIGN KEY (session_id) REFERENCES sessions(id) ON DELETE CASCADE
                );

                CREATE INDEX IF NOT EXISTS idx_messages_session_id
                    ON messages(session_id, id);
                """
            )
            columns = {
                row["name"]
                for row in conn.execute("PRAGMA table_info(messages)").fetchall()
            }
            if "reasoning_content" not in columns:
                conn.execute("ALTER TABLE messages ADD COLUMN reasoning_content TEXT")
            if "is_error" not in columns:
                conn.execute(
                    "ALTER TABLE messages ADD COLUMN is_error INTEGER NOT NULL DEFAULT 0"
                )
            if "is_cancelled" not in columns:
                conn.execute(
                    "ALTER TABLE messages ADD COLUMN is_cancelled INTEGER NOT NULL DEFAULT 0"
                )

    def create_session(
        self,
        title: str = "New chat",
        session_id: str | None = None,
    ) -> SessionRecord:
        sid = session_id or uuid.uuid4().hex
        now = _utc_now_iso()
        clean_title = title.strip() or "New chat"
        with self._connect() as conn:
            conn.execute(
                """
                INSERT INTO sessions (id, title, created_at, updated_at)
                VALUES (?, ?, ?, ?)
                """,
                (sid, clean_title, now, now),
            )
        return SessionRecord(id=sid, title=clean_title, created_at=now, updated_at=now)

    def get_session(self, session_id: str) -> SessionRecord | None:
        with self._connect() as conn:
            row = conn.execute(
                "SELECT id, title, created_at, updated_at FROM sessions WHERE id = ?",
                (session_id,),
            ).fetchone()
        if row is None:
            return None
        return SessionRecord(
            id=row["id"],
            title=row["title"],
            created_at=row["created_at"],
            updated_at=row["updated_at"],
        )

    def ensure_session(
        self,
        session_id: str | None,
        default_title: str = "New chat",
    ) -> SessionRecord:
        if session_id:
            existing = self.get_session(session_id)
            if existing is not None:
                return existing
            return self.create_session(title=default_title, session_id=session_id)
        return self.create_session(title=default_title)

    def list_sessions(self) -> list[SessionRecord]:
        with self._connect() as conn:
            rows = conn.execute(
                """
                SELECT id, title, created_at, updated_at
                FROM sessions
                ORDER BY updated_at DESC, rowid DESC
                """
            ).fetchall()
        return [
            SessionRecord(
                id=row["id"],
                title=row["title"],
                created_at=row["created_at"],
                updated_at=row["updated_at"],
            )
            for row in rows
        ]

    def update_title_if_default(self, session_id: str, first_user_message: str) -> None:
        """Replace the default 'New chat' title with a snippet of the first user message."""
        snippet = first_user_message.strip().replace("\n", " ")
        if not snippet:
            return
        new_title = snippet[:24] + ("…" if len(snippet) > 24 else "")
        with self._connect() as conn:
            conn.execute(
                """
                UPDATE sessions
                SET title = ?, updated_at = ?
                WHERE id = ? AND title = 'New chat'
                """,
                (new_title, _utc_now_iso(), session_id),
            )

    def delete_session(self, session_id: str) -> bool:
        with self._connect() as conn:
            cursor = conn.execute("DELETE FROM sessions WHERE id = ?", (session_id,))
        return cursor.rowcount > 0

    def append_message(
        self,
        session_id: str,
        role: MessageRole,
        content: str | None = None,
        tool_calls: tuple[ToolCall, ...] | list[ToolCall] | None = None,
        tool_call_id: str | None = None,
        name: str | None = None,
        reasoning_content: str | None = None,
        is_error: bool = False,
        is_cancelled: bool = False,
    ) -> MessageRecord:
        now = _utc_now_iso()
        normalized_calls = tuple(tool_calls) if tool_calls else ()
        tool_calls_json = _serialize_tool_calls(normalized_calls)
        with self._connect() as conn:
            cursor = conn.execute(
                """
                INSERT INTO messages (
                    session_id, role, content, reasoning_content,
                    tool_calls_json, tool_call_id, name, is_error, is_cancelled, created_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    session_id,
                    role,
                    content,
                    reasoning_content,
                    tool_calls_json,
                    tool_call_id,
                    name,
                    int(is_error),
                    int(is_cancelled),
                    now,
                ),
            )
            conn.execute(
                "UPDATE sessions SET updated_at = ? WHERE id = ?",
                (now, session_id),
            )
            message_id = int(cursor.lastrowid or 0)
        return MessageRecord(
            id=message_id,
            session_id=session_id,
            role=role,
            content=content,
            tool_calls=normalized_calls,
            tool_call_id=tool_call_id,
            name=name,
            created_at=now,
            reasoning_content=reasoning_content,
            is_error=is_error,
            is_cancelled=is_cancelled,
        )

    def get_messages(self, session_id: str) -> list[MessageRecord]:
        with self._connect() as conn:
            rows = conn.execute(
                """
                SELECT
                    id, session_id, role, content, reasoning_content,
                    tool_calls_json, tool_call_id, name, is_error, is_cancelled, created_at
                FROM messages
                WHERE session_id = ?
                ORDER BY id ASC
                """,
                (session_id,),
            ).fetchall()
        return [_message_from_row(row) for row in rows]

    def get_messages_page(
        self,
        session_id: str,
        *,
        before: int | None = None,
        limit: int = 20,
    ) -> MessagePage:
        """Return complete turns in chronological order, loading older turns first.

        A page boundary always aligns to a `user` message so a tool-calling turn
        is never split across pages. `next_cursor` is the oldest user message id
        in this page and is passed back as `before` to load earlier turns.
        """
        page_limit = max(1, limit)

        def following_user_id(conn: sqlite3.Connection, after_id: int) -> int | None:
            row = conn.execute(
                """
                SELECT id
                FROM messages
                WHERE session_id = ? AND role = 'user' AND id > ?
                ORDER BY id ASC
                LIMIT 1
                """,
                (session_id, after_id),
            ).fetchone()
            return int(row["id"]) if row is not None else None

        with self._connect() as conn:
            user_rows = conn.execute(
                """
                SELECT id
                FROM messages
                WHERE session_id = ?
                  AND role = 'user'
                  AND (? IS NULL OR id < ?)
                ORDER BY id DESC
                LIMIT ?
                """,
                (session_id, before, before, page_limit + 1),
            ).fetchall()
            user_ids = [int(row["id"]) for row in user_rows]
            if user_ids:
                has_more = len(user_ids) > page_limit
                page_user_ids = user_ids[:page_limit]
                oldest_user_id = page_user_ids[-1]
                if not has_more:
                    # A legacy session can start with assistant-only rows before
                    # its first user turn; keep them reachable via the raw fallback.
                    older_row = conn.execute(
                        """
                        SELECT 1 FROM messages
                        WHERE session_id = ? AND id < ?
                        LIMIT 1
                        """,
                        (session_id, oldest_user_id),
                    ).fetchone()
                    if older_row is not None:
                        has_more = True
                if before is None:
                    rows = conn.execute(
                        """
                        SELECT
                            id, session_id, role, content, reasoning_content,
                            tool_calls_json, tool_call_id, name, is_error, is_cancelled, created_at
                        FROM messages
                        WHERE session_id = ? AND id >= ?
                        ORDER BY id ASC
                        """,
                        (session_id, oldest_user_id),
                    ).fetchall()
                else:
                    rows = conn.execute(
                        """
                        SELECT
                            id, session_id, role, content, reasoning_content,
                            tool_calls_json, tool_call_id, name, is_error, is_cancelled, created_at
                        FROM messages
                        WHERE session_id = ? AND id >= ? AND id < ?
                        ORDER BY id ASC
                        """,
                        (session_id, oldest_user_id, before),
                    ).fetchall()
                messages = [_message_from_row(row) for row in rows]
                return MessagePage(
                    messages=messages,
                    has_more=has_more,
                    next_cursor=oldest_user_id if has_more else None,
                    following_user_id=(
                        following_user_id(conn, messages[-1].id) if messages else None
                    ),
                )

            # Legacy sessions may contain assistant-only rows with no user turn.
            if before is None:
                rows = conn.execute(
                    """
                    SELECT
                        id, session_id, role, content, reasoning_content,
                        tool_calls_json, tool_call_id, name, is_error, is_cancelled, created_at
                    FROM messages
                    WHERE session_id = ?
                    ORDER BY id DESC
                    LIMIT ?
                    """,
                    (session_id, page_limit + 1),
                ).fetchall()
            else:
                rows = conn.execute(
                    """
                    SELECT
                        id, session_id, role, content, reasoning_content,
                        tool_calls_json, tool_call_id, name, is_error, is_cancelled, created_at
                    FROM messages
                    WHERE session_id = ? AND id < ?
                    ORDER BY id DESC
                    LIMIT ?
                    """,
                    (session_id, before, page_limit + 1),
                ).fetchall()
            has_more = len(rows) > page_limit
            page_rows = list(reversed(rows[:page_limit]))
            messages = [_message_from_row(row) for row in page_rows]
            return MessagePage(
                messages=messages,
                has_more=has_more,
                next_cursor=int(page_rows[0]["id"]) if has_more and page_rows else None,
                following_user_id=(
                    following_user_id(conn, messages[-1].id) if messages else None
                ),
            )
