"""Provider-neutral LLM client protocol and message types.

Keeping `LLMClient` independent of any vendor SDK decouples the agent loop and
storage layer from provider quirks (such as DeepSeek's `reasoning_content`
rules) and makes unit tests deterministic via `FakeLLMClient`.
"""

from __future__ import annotations

from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from typing import Any, Literal, Protocol


class LLMError(Exception):
    """Base error raised when an LLM provider call fails."""

    code: str = "llm_error"


class MissingAPIKeyError(LLMError):
    """Raised when attempting a live model call without an API key."""

    code: str = "missing_api_key"


@dataclass(frozen=True)
class ToolCall:
    """Completed tool invocation requested by the assistant."""

    id: str
    name: str
    arguments: str


@dataclass(frozen=True)
class LLMMessage:
    """Provider-neutral conversation message passed to an `LLMClient`."""

    role: Literal["system", "user", "assistant", "tool"]
    content: str = ""
    reasoning: str | None = None
    tool_calls: tuple[ToolCall, ...] = ()
    tool_call_id: str | None = None
    name: str | None = None


@dataclass(frozen=True)
class ToolCallDelta:
    """Incremental streaming fragment for a single tool call.

    Streaming providers split each tool call across chunks by `index`: the first
    chunk carries `id` and `name`, and later chunks append `arguments` JSON.
    """

    index: int
    id: str | None = None
    name: str | None = None
    arguments: str = ""


@dataclass(frozen=True)
class LLMStreamChunk:
    """Normalized streaming delta emitted by an `LLMClient`."""

    content_delta: str | None = None
    reasoning_delta: str | None = None
    tool_call_deltas: list[ToolCallDelta] = field(default_factory=list)
    finish_reason: str | None = None


class LLMClient(Protocol):
    """Minimal streaming interface required by `AgentLoop`."""

    def stream_chat(
        self,
        messages: list[LLMMessage],
        tools: list[dict[str, Any]],
        *,
        thinking_enabled: bool | None = None,
        reasoning_effort: str | None = None,
    ) -> AsyncIterator[LLMStreamChunk]:
        """Stream one completion turn, yielding text, reasoning, or tool deltas."""
        ...
