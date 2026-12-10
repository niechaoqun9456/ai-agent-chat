"""Typed events emitted by `AgentLoop` and serialized over SSE."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any


@dataclass(frozen=True)
class SessionEvent:
    session_id: str
    event_type: str = "session"

    def to_payload(self) -> dict[str, Any]:
        return {"session_id": self.session_id}


@dataclass(frozen=True)
class ThinkingEvent:
    delta: str
    event_type: str = "thinking"

    def to_payload(self) -> dict[str, Any]:
        return {"delta": self.delta}


@dataclass(frozen=True)
class TokenEvent:
    delta: str
    event_type: str = "token"

    def to_payload(self) -> dict[str, Any]:
        return {"delta": self.delta}


@dataclass(frozen=True)
class ToolCallEvent:
    id: str
    name: str
    arguments: str
    event_type: str = "tool_call"

    def to_payload(self) -> dict[str, Any]:
        return {"id": self.id, "name": self.name, "arguments": self.arguments}


@dataclass(frozen=True)
class ToolResultEvent:
    id: str
    name: str
    result: str
    is_error: bool
    event_type: str = "tool_result"

    def to_payload(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "name": self.name,
            "result": self.result,
            "is_error": self.is_error,
        }


@dataclass(frozen=True)
class DoneEvent:
    session_id: str
    finish_reason: str
    iterations: int
    event_type: str = "done"

    def to_payload(self) -> dict[str, Any]:
        return {
            "session_id": self.session_id,
            "finish_reason": self.finish_reason,
            "iterations": self.iterations,
        }


@dataclass(frozen=True)
class ErrorEvent:
    code: str
    message: str
    event_type: str = "error"

    def to_payload(self) -> dict[str, Any]:
        return {"code": self.code, "message": self.message}


AgentEvent = (
    SessionEvent
    | ThinkingEvent
    | TokenEvent
    | ToolCallEvent
    | ToolResultEvent
    | DoneEvent
    | ErrorEvent
)
