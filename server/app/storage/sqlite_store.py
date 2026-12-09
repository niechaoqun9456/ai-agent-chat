"""SQLite 多会话与消息历史持久化。

关键设计点：
除了 user/assistant 文本外，这里还持久化了 assistant 的 `tool_calls_json`
以及 `role="tool"` 的 `tool_call_id` 和 `name`。
原因：OpenAI/DeepSeek 协议要求多轮上下文保持完整的
`user -> assistant(tool_calls) -> tool(tool_call_id) -> assistant` 链路，
如果只存纯文本，重新加载历史后模型会丢失之前查过的工具结果。
"""

from __future__ import annotations

import json
import sqlite3
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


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
    role: str
    content: str | None
    tool_calls: list[dict[str, Any]] | None
    tool_call_id: str | None
    name: str | None
    created_at: str
    reasoning_content: str | None = None

    def to_openai_message(self) -> dict[str, Any]:
        """转换为直接传给 OpenAI / DeepSeek Chat Completions API 的字典格式。"""
        msg: dict[str, Any] = {"role": self.role}
        if self.role == "assistant":
            msg["content"] = self.content or ""
            if self.reasoning_content is not None:
                msg["reasoning_content"] = self.reasoning_content
            if self.tool_calls:
                msg["tool_calls"] = self.tool_calls
        elif self.role == "tool":
            msg["tool_call_id"] = self.tool_call_id or ""
            if self.name:
                msg["name"] = self.name
            msg["content"] = self.content or ""
        else:
            msg["content"] = self.content or ""
        return msg

    def to_api_dict(self) -> dict[str, Any]:
        """返回给前端展示历史消息的结构化数据。"""
        return {
            "id": self.id,
            "session_id": self.session_id,
            "role": self.role,
            "content": self.content or "",
            "reasoning_content": self.reasoning_content or "",
            "tool_calls": self.tool_calls,
            "tool_call_id": self.tool_call_id,
            "name": self.name,
            "created_at": self.created_at,
        }


class SQLiteSessionStore:
    """基于标准库 sqlite3 的轻量会话存储。"""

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
                    created_at TEXT NOT NULL,
                    FOREIGN KEY (session_id) REFERENCES sessions(id) ON DELETE CASCADE
                );

                CREATE INDEX IF NOT EXISTS idx_messages_session_id
                    ON messages(session_id, id);
                """
            )
            # 兼容已存在的旧版 chat.db：补齐 reasoning_content 列
            columns = {
                row["name"]
                for row in conn.execute("PRAGMA table_info(messages)").fetchall()
            }
            if "reasoning_content" not in columns:
                conn.execute("ALTER TABLE messages ADD COLUMN reasoning_content TEXT")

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
        """首次发消息时，如果会话标题还是默认的“新对话”，自动截取首句作为标题。"""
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
        role: str,
        content: str | None = None,
        tool_calls: list[dict[str, Any]] | None = None,
        tool_call_id: str | None = None,
        name: str | None = None,
        reasoning_content: str | None = None,
    ) -> MessageRecord:
        now = _utc_now_iso()
        tool_calls_json = (
            json.dumps(tool_calls, ensure_ascii=False) if tool_calls is not None else None
        )
        with self._connect() as conn:
            cursor = conn.execute(
                """
                INSERT INTO messages (
                    session_id, role, content, reasoning_content, tool_calls_json, tool_call_id, name, created_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    session_id,
                    role,
                    content,
                    reasoning_content,
                    tool_calls_json,
                    tool_call_id,
                    name,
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
            tool_calls=tool_calls,
            tool_call_id=tool_call_id,
            name=name,
            created_at=now,
            reasoning_content=reasoning_content,
        )

    def get_messages(self, session_id: str) -> list[MessageRecord]:
        with self._connect() as conn:
            rows = conn.execute(
                """
                SELECT id, session_id, role, content, reasoning_content, tool_calls_json, tool_call_id, name, created_at
                FROM messages
                WHERE session_id = ?
                ORDER BY id ASC
                """,
                (session_id,),
            ).fetchall()
        return [
            MessageRecord(
                id=row["id"],
                session_id=row["session_id"],
                role=row["role"],
                content=row["content"],
                tool_calls=json.loads(row["tool_calls_json"])
                if row["tool_calls_json"]
                else None,
                tool_call_id=row["tool_call_id"],
                name=row["name"],
                created_at=row["created_at"],
                reasoning_content=row["reasoning_content"],
            )
            for row in rows
        ]
