"""Hand-written tool-calling agent loop (no agent framework).

Each user turn runs a bounded `while` loop under a per-session lock:
1. Stream one model completion from `LLMClient`, emitting thinking/token deltas
   and merging chunked tool-call fragments by index.
2. If the model requested tools, run them concurrently, persist the assistant
   message and all tool results together (preventing orphaned tool_calls rows on
   cancellation), and iterate.
3. Otherwise persist the final assistant reply and emit `DoneEvent`.
"""

from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator, Awaitable, Callable
from contextlib import asynccontextmanager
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

CancellationCheck = Callable[[], Awaitable[bool]]


class _SessionLockPool:
    """Ref-counted per-session asyncio.Lock table that prunes idle locks."""

    def __init__(self) -> None:
        self._locks: dict[str, tuple[asyncio.Lock, int]] = {}

    @asynccontextmanager
    async def acquire(self, session_id: str) -> AsyncIterator[None]:
        lock, waiters = self._locks.get(session_id, (asyncio.Lock(), 0))
        self._locks[session_id] = (lock, waiters + 1)
        try:
            async with lock:
                yield
        finally:
            current_lock, current_waiters = self._locks[session_id]
            if current_waiters <= 1:
                del self._locks[session_id]
            else:
                self._locks[session_id] = (current_lock, current_waiters - 1)

    @property
    def active_lock_count(self) -> int:
        return len(self._locks)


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
    """Runs a single user turn across model streaming, parallel tools, and storage."""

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
        self._session_locks = _SessionLockPool()

    async def run_turn(
        self,
        user_message: str,
        session_id: str | None = None,
        *,
        thinking_enabled: bool | None = None,
        reasoning_effort: str | None = None,
        is_cancelled: CancellationCheck | None = None,
        user_already_persisted: bool = False,
    ) -> AsyncIterator[AgentEvent]:
        clean_input = user_message.strip()
        if not clean_input:
            yield ErrorEvent(code="empty_message", message="Message cannot be empty.")
            return

        if session_id:
            async with self._session_locks.acquire(session_id):
                async for event in self._run_locked_turn(
                    clean_input=clean_input,
                    session_id=session_id,
                    thinking_enabled=thinking_enabled,
                    reasoning_effort=reasoning_effort,
                    is_cancelled=is_cancelled,
                    user_already_persisted=user_already_persisted,
                ):
                    yield event
        else:
            session = self._store.ensure_session(None)
            async with self._session_locks.acquire(session.id):
                async for event in self._run_locked_turn(
                    clean_input=clean_input,
                    session_id=session.id,
                    thinking_enabled=thinking_enabled,
                    reasoning_effort=reasoning_effort,
                    is_cancelled=is_cancelled,
                    user_already_persisted=user_already_persisted,
                ):
                    yield event

    async def _run_locked_turn(
        self,
        *,
        clean_input: str,
        session_id: str,
        thinking_enabled: bool | None,
        reasoning_effort: str | None,
        is_cancelled: CancellationCheck | None,
        user_already_persisted: bool = False,
    ) -> AsyncIterator[AgentEvent]:
        async def cancelled() -> bool:
            return is_cancelled is not None and await is_cancelled()

        session = self._store.ensure_session(session_id)
        yield SessionEvent(session_id=session.id)

        messages = self._load_context(session.id)
        if not user_already_persisted:
            self._record_user_message(session.id, clean_input, messages)
        openai_tools = self._tools.openai_tools()

        for iteration in range(1, self._max_iterations + 1):
            if await cancelled():
                return

            step = _StepAccumulator()
            stream = self._llm.stream_chat(
                messages=messages,
                tools=openai_tools,
                thinking_enabled=thinking_enabled,
                reasoning_effort=reasoning_effort,
            )
            try:
                async for chunk in stream:
                    if await cancelled():
                        self._persist_partial_if_safe(session.id, step)
                        return
                    for event in step.absorb(chunk):
                        yield event
            except asyncio.CancelledError:
                self._persist_partial_if_safe(session.id, step)
                raise
            except (MissingAPIKeyError, LLMError) as exc:
                yield ErrorEvent(code=exc.code, message=str(exc))
                return
            except Exception as exc:  # noqa: BLE001 — surface unexpected failures cleanly over SSE
                yield ErrorEvent(code="unexpected_llm_error", message=f"LLM call failed: {exc}")
                return
            finally:
                aclose = getattr(stream, "aclose", None)
                if callable(aclose):
                    await aclose()

            if await cancelled():
                self._persist_partial_if_safe(session.id, step)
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
                for tc in tool_calls:
                    yield ToolCallEvent(id=tc.id, name=tc.name, arguments=tc.arguments)

                results = await asyncio.gather(
                    *(self._tools.execute(tc.name, tc.arguments) for tc in tool_calls)
                )

                # Commit assistant(tool_calls) and all matching tool rows together so
                # cancellation during tool execution never leaves an orphaned tool_call row.
                if await cancelled():
                    return

                self._record_assistant_message(
                    session.id,
                    content=step.content,
                    reasoning=step.reasoning,
                    tool_calls=tool_calls,
                    messages=messages,
                )
                for tc, exec_result in zip(tool_calls, results, strict=True):
                    self._store.append_message(
                        session.id,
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
                    yield ToolResultEvent(
                        id=tc.id,
                        name=tc.name,
                        result=exec_result.output,
                        is_error=exec_result.is_error,
                    )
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

    def _persist_partial_if_safe(self, session_id: str, step: _StepAccumulator) -> None:
        """Persist streamed output on cancellation unless an incomplete tool call is pending.

        Reasoning-only partials are kept too, so a turn cancelled during the
        thinking phase still shows its thought after a page reload.
        """
        if step.pending_tools:
            return
        if not step.content.strip() and not step.reasoning.strip():
            return
        self._store.append_message(
            session_id,
            role="assistant",
            content=step.content,
            reasoning_content=step.reasoning or None,
            is_cancelled=True,
        )

    def _load_context(self, session_id: str) -> list[LLMMessage]:
        # Prepend the system prompt dynamically so prompt edits apply to existing sessions.
        history = self._store.get_messages(session_id)
        # Cancelled reasoning-only partials are for display only: an answer-less
        # thought adds no model-usable context and must not reach the provider.
        context = [
            record.to_llm_message()
            for record in history
            if not (
                record.role == "assistant"
                and not (record.content or "").strip()
                and not record.tool_calls
            )
        ]
        return [LLMMessage(role="system", content=self._system_prompt), *context]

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
