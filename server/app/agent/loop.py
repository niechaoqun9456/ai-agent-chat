"""Hand-written tool-calling agent loop (no agent framework).

Each user turn runs a bounded `while` loop:
1. Stream one model completion from `LLMClient`, emitting thinking/token deltas
   and merging chunked tool-call fragments by index.
2. If the model requested tools, persist the assistant message, execute each
   tool, backfill `role="tool"` results, and iterate.
3. Otherwise persist the final assistant reply and emit `DoneEvent`.
"""

from __future__ import annotations

from collections.abc import AsyncIterator
from dataclasses import dataclass, field

from app.agent.events import (
    AgentEvent,
    DoneEvent,
    ErrorEvent,
    SessionEvent,
    ThinkingEvent,
    TokenEvent,
    ToolCallEvent,
    ToolResultEvent,
)
from app.config import DEFAULT_SYSTEM_PROMPT
from app.llm.client import (
    LLMClient,
    LLMError,
    LLMMessage,
    LLMStreamChunk,
    MissingAPIKeyError,
    ToolCall,
)
from app.storage.sqlite_store import SQLiteSessionStore
from app.tools.registry import ToolRegistry


@dataclass
class _PendingToolCall:
    """Mutable buffer for merging streamed tool-call fragments by index."""

    id: str = ""
    name: str = ""
    arguments: str = ""

    def build(self, fallback_index: int) -> ToolCall:
        return ToolCall(
            id=self.id or f"call_{fallback_index}",
            name=self.name,
            arguments=self.arguments,
        )


@dataclass
class _StepAccumulator:
    """Collects streamed chunks for one LLM iteration and yields UI events."""

    content_parts: list[str] = field(default_factory=list)
    reasoning_parts: list[str] = field(default_factory=list)
    pending_tools: dict[int, _PendingToolCall] = field(default_factory=dict)
    finish_reason: str | None = None

    def absorb(self, chunk: LLMStreamChunk) -> list[AgentEvent]:
        events: list[AgentEvent] = []
        if chunk.reasoning_delta:
            self.reasoning_parts.append(chunk.reasoning_delta)
            events.append(ThinkingEvent(delta=chunk.reasoning_delta))
        if chunk.content_delta:
            self.content_parts.append(chunk.content_delta)
            events.append(TokenEvent(delta=chunk.content_delta))
        for delta in chunk.tool_call_deltas:
            entry = self.pending_tools.setdefault(delta.index, _PendingToolCall())
            if delta.id:
                entry.id = delta.id
            if delta.name:
                entry.name += delta.name
            if delta.arguments:
                entry.arguments += delta.arguments
        if chunk.finish_reason is not None:
            self.finish_reason = chunk.finish_reason
        return events

    @property
    def content(self) -> str:
        return "".join(self.content_parts)

    @property
    def reasoning(self) -> str:
        return "".join(self.reasoning_parts)

    @property
    def tool_calls(self) -> tuple[ToolCall, ...]:
        return tuple(
            self.pending_tools[idx].build(idx)
            for idx in sorted(self.pending_tools)
        )


class AgentLoop:
    """Runs a single user turn across model streaming, tool execution, and storage."""

    def __init__(
        self,
        llm_client: LLMClient,
        tool_registry: ToolRegistry,
        store: SQLiteSessionStore,
        system_prompt: str = DEFAULT_SYSTEM_PROMPT,
        max_iterations: int = 8,
    ) -> None:
        self._llm = llm_client
        self._tools = tool_registry
        self._store = store
        self._system_prompt = system_prompt
        self._max_iterations = max_iterations

    async def run_turn(
        self,
        user_message: str,
        session_id: str | None = None,
        *,
        thinking_enabled: bool | None = None,
        reasoning_effort: str | None = None,
    ) -> AsyncIterator[AgentEvent]:
        clean_input = user_message.strip()
        if not clean_input:
            yield ErrorEvent(code="empty_message", message="Message cannot be empty.")
            return

        session = self._store.ensure_session(session_id)
        yield SessionEvent(session_id=session.id)

        messages = self._load_context(session.id)
        self._record_user_message(session.id, clean_input, messages)
        openai_tools = self._tools.openai_tools()

        for iteration in range(1, self._max_iterations + 1):
            step = _StepAccumulator()
            try:
                async for chunk in self._llm.stream_chat(
                    messages=messages,
                    tools=openai_tools,
                    thinking_enabled=thinking_enabled,
                    reasoning_effort=reasoning_effort,
                ):
                    for event in step.absorb(chunk):
                        yield event
            except (MissingAPIKeyError, LLMError) as exc:
                yield ErrorEvent(code=exc.code, message=str(exc))
                return
            except Exception as exc:  # noqa: BLE001 — surface unexpected failures cleanly over SSE
                yield ErrorEvent(code="unexpected_llm_error", message=f"LLM call failed: {exc}")
                return

            tool_calls = step.tool_calls
            if step.finish_reason == "tool_calls" and not tool_calls:
                yield ErrorEvent(
                    code="invalid_tool_call",
                    message=(
                        "Model returned finish_reason=tool_calls "
                        "but supplied no executable tool calls."
                    ),
                )
                return

            if tool_calls:
                self._record_assistant_message(
                    session.id,
                    content=step.content,
                    reasoning=step.reasoning,
                    tool_calls=tool_calls,
                    messages=messages,
                )
                async for event in self._execute_tool_calls(session.id, tool_calls, messages):
                    yield event
                continue

            self._record_assistant_message(
                session.id,
                content=step.content,
                reasoning=step.reasoning,
                tool_calls=(),
                messages=messages,
            )
            yield DoneEvent(
                session_id=session.id,
                finish_reason=step.finish_reason or "stop",
                iterations=iteration,
            )
            return

        yield ErrorEvent(
            code="max_iterations",
            message=(
                f"Tool call iterations exceeded the limit ({self._max_iterations}); "
                "stopped to prevent an infinite loop."
            ),
        )

    def _load_context(self, session_id: str) -> list[LLMMessage]:
        # Prepend the system prompt dynamically so prompt edits apply to existing sessions.
        history = self._store.get_messages(session_id)
        return [
            LLMMessage(role="system", content=self._system_prompt),
            *(record.to_llm_message() for record in history),
        ]

    def _record_user_message(
        self,
        session_id: str,
        content: str,
        messages: list[LLMMessage],
    ) -> None:
        self._store.append_message(session_id, role="user", content=content)
        self._store.update_title_if_default(session_id, content)
        messages.append(LLMMessage(role="user", content=content))

    def _record_assistant_message(
        self,
        session_id: str,
        *,
        content: str,
        reasoning: str,
        tool_calls: tuple[ToolCall, ...],
        messages: list[LLMMessage],
    ) -> None:
        self._store.append_message(
            session_id,
            role="assistant",
            content=content,
            reasoning_content=reasoning,
            tool_calls=tool_calls,
        )
        messages.append(
            LLMMessage(
                role="assistant",
                content=content,
                reasoning=reasoning,
                tool_calls=tool_calls,
            )
        )

    async def _execute_tool_calls(
        self,
        session_id: str,
        tool_calls: tuple[ToolCall, ...],
        messages: list[LLMMessage],
    ) -> AsyncIterator[AgentEvent]:
        for tc in tool_calls:
            yield ToolCallEvent(id=tc.id, name=tc.name, arguments=tc.arguments)
            exec_result = await self._tools.execute(tc.name, tc.arguments)
            yield ToolResultEvent(
                id=tc.id,
                name=tc.name,
                result=exec_result.output,
                is_error=exec_result.is_error,
            )
            self._store.append_message(
                session_id,
                role="tool",
                content=exec_result.output,
                tool_call_id=tc.id,
                name=tc.name,
                is_error=exec_result.is_error,
            )
            messages.append(
                LLMMessage(
                    role="tool",
                    content=exec_result.output,
                    tool_call_id=tc.id,
                    name=tc.name,
                )
            )
