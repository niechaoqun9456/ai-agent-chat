"""Multi-device real-time sync primitives: event broker and background turn coordinator.

Architecture:
- `EventBroker`: in-process pub/sub fan-out with monotonically increasing sequence
  numbers (`seq`) and a bounded ring buffer for `Last-Event-ID` catch-up.
- `ActiveTurn`: tracks an in-flight assistant turn's live UI blocks so a second
  device joining mid-generation receives the partial reply immediately via
  `GET /api/sessions/{id}/messages` (`active_turn`) and seamlessly continues
  consuming live deltas from `GET /api/events`.
- `TurnCoordinator`: decouples `AgentLoop` execution from any single HTTP client
  connection so backgrounding or disconnecting one device never aborts a turn
  that another device is watching. Cancellation happens explicitly via
  `POST /api/sessions/{id}/cancel`.
"""

from __future__ import annotations

import asyncio
from collections import deque
from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from typing import Any
import uuid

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
from app.agent.loop import AgentLoop
from app.storage.sqlite_store import SQLiteSessionStore


@dataclass(frozen=True)
class SyncEvent:
    """One sequenced event fanned out over `GET /api/events`."""

    seq: int
    event_type: str
    payload: dict[str, Any]


class EventBroker:
    """In-memory pub/sub broker with bounded replay for SSE `Last-Event-ID`."""

    def __init__(self, *, history_limit: int = 2000, queue_maxsize: int = 512) -> None:
        self._seq = 0
        self._history: deque[SyncEvent] = deque(maxlen=history_limit)
        self._subscribers: set[asyncio.Queue[SyncEvent | None]] = set()
        self._queue_maxsize = queue_maxsize

    @property
    def current_seq(self) -> int:
        return self._seq

    @property
    def subscriber_count(self) -> int:
        return len(self._subscribers)

    def publish(self, event_type: str, payload: dict[str, Any]) -> SyncEvent:
        """Assign the next global sequence number and enqueue for all subscribers."""
        self._seq += 1
        event = SyncEvent(seq=self._seq, event_type=event_type, payload=dict(payload))
        self._history.append(event)
        for queue in list(self._subscribers):
            if queue.full():
                # Drop oldest frame for a stalled consumer rather than blocking live turns.
                try:
                    queue.get_nowait()
                except asyncio.QueueEmpty:
                    pass
            try:
                queue.put_nowait(event)
            except asyncio.QueueFull:
                pass
        return event

    def replay_since(self, last_seq: int) -> tuple[list[SyncEvent], bool]:
        """Return buffered events with `seq > last_seq` and whether a gap occurred."""
        if last_seq <= 0 or not self._history:
            return ([], False)
        oldest_seq = self._history[0].seq
        if last_seq < oldest_seq - 1:
            return ([], True)
        events = [ev for ev in self._history if ev.seq > last_seq]
        return (events, False)

    def subscribe(self) -> asyncio.Queue[SyncEvent | None]:
        queue: asyncio.Queue[SyncEvent | None] = asyncio.Queue(
            maxsize=self._queue_maxsize
        )
        self._subscribers.add(queue)
        return queue

    def unsubscribe(self, queue: asyncio.Queue[SyncEvent | None]) -> None:
        self._subscribers.discard(queue)

    def close_all(self) -> None:
        """Signal all active SSE subscribers to terminate cleanly."""
        for queue in list(self._subscribers):
            try:
                queue.put_nowait(None)
            except asyncio.QueueFull:
                pass


@dataclass
class ActiveTurnState:
    """In-memory projection of a currently streaming assistant turn for late joiners."""

    turn_id: str
    session_id: str
    user_message_id: str
    client_message_id: str | None
    user_content: str
    assistant_message_id: str
    cancel_event: asyncio.Event = field(default_factory=asyncio.Event)
    blocks: list[dict[str, Any]] = field(default_factory=list)
    _block_seq: int = 0
    _tool_blocks: dict[str, dict[str, Any]] = field(default_factory=dict)
    task: asyncio.Task[None] | None = None

    def apply_agent_event(self, event: AgentEvent) -> None:
        if isinstance(event, ThinkingEvent):
            if not event.delta:
                return
            if (
                self.blocks
                and self.blocks[-1]["type"] == "thinking"
                and self.blocks[-1].get("is_streaming", False)
            ):
                self.blocks[-1]["content"] += event.delta
                return
            self._finalize_thinking()
            self._block_seq += 1
            self.blocks.append(
                {
                    "type": "thinking",
                    "id": f"think_{self.turn_id}_{self._block_seq}",
                    "content": event.delta,
                    "is_streaming": True,
                }
            )
        elif isinstance(event, ToolCallEvent):
            self._finalize_thinking()
            block: dict[str, Any] = {
                "type": "tool_call",
                "id": event.id,
                "name": event.name,
                "arguments": event.arguments,
                "result": None,
                "is_error": False,
                "status": "running",
            }
            self.blocks.append(block)
            self._tool_blocks[event.id] = block
        elif isinstance(event, ToolResultEvent):
            target = self._tool_blocks.get(event.id)
            if target is not None:
                target["result"] = event.result
                target["is_error"] = event.is_error
                target["status"] = "failed" if event.is_error else "completed"
        elif isinstance(event, TokenEvent):
            if not event.delta:
                return
            self._finalize_thinking()
            if self.blocks and self.blocks[-1]["type"] == "text":
                self.blocks[-1]["content"] += event.delta
                return
            self._block_seq += 1
            self.blocks.append(
                {
                    "type": "text",
                    "id": f"text_{self.turn_id}_{self._block_seq}",
                    "content": event.delta,
                }
            )

    def _finalize_thinking(self) -> None:
        for block in self.blocks:
            if block["type"] == "thinking" and block.get("is_streaming"):
                block["is_streaming"] = False

    def to_snapshot(self) -> dict[str, Any]:
        """Serialize the in-flight turn in the same timeline shape as stored messages."""
        return {
            "turn_id": self.turn_id,
            "session_id": self.session_id,
            "user_message_id": self.user_message_id,
            "client_message_id": self.client_message_id,
            "assistant_message": {
                "id": self.assistant_message_id,
                "role": "assistant",
                "is_streaming": True,
                "cancelled": False,
                "blocks": [dict(b) for b in self.blocks],
            },
        }


@dataclass(frozen=True)
class TurnStartResult:
    """Metadata returned synchronously when a turn is accepted."""

    session_id: str
    turn_id: str
    user_message_id: str
    assistant_message_id: str
    client_message_id: str | None


class SessionBusyError(Exception):
    """Raised when a session already has an active turn running."""

    def __init__(self, session_id: str, active_turn_id: str) -> None:
        super().__init__(f"Session {session_id} already has an active turn.")
        self.session_id = session_id
        self.active_turn_id = active_turn_id


class TurnCoordinator:
    """Runs `AgentLoop` turns in detached tasks and broadcasts events to `EventBroker`."""

    def __init__(
        self,
        *,
        agent_loop: AgentLoop,
        store: SQLiteSessionStore,
        broker: EventBroker,
    ) -> None:
        self._loop = agent_loop
        self._store = store
        self._broker = broker
        self._active_turns: dict[str, ActiveTurnState] = {}

    def get_active_turn(self, session_id: str) -> ActiveTurnState | None:
        return self._active_turns.get(session_id)

    def active_session_ids(self) -> list[str]:
        return list(self._active_turns.keys())

    def cancel_session_turn(self, session_id: str) -> bool:
        """Signal the currently running turn for `session_id` to stop."""
        active = self._active_turns.get(session_id)
        if active is None:
            return False
        active.cancel_event.set()
        return True

    def notify_session_created(self, session_dict: dict[str, Any]) -> None:
        self._broker.publish("session_created", {"session": session_dict})

    def notify_session_updated(self, session_dict: dict[str, Any]) -> None:
        self._broker.publish("session_updated", {"session": session_dict})

    def notify_session_deleted(self, session_id: str) -> None:
        self.cancel_session_turn(session_id)
        self._broker.publish("session_deleted", {"session_id": session_id})

    async def start_turn(
        self,
        *,
        user_message: str,
        session_id: str | None = None,
        thinking_enabled: bool | None = None,
        reasoning_effort: str | None = None,
        client_message_id: str | None = None,
    ) -> TurnStartResult:
        """Accept a user message, persist the user row, and launch background generation."""
        clean_input = user_message.strip()
        if not clean_input:
            raise ValueError("Message cannot be empty.")

        created_new = False
        if session_id:
            existing = self._store.get_session(session_id)
            if existing is None:
                session = self._store.create_session(session_id=session_id)
                created_new = True
            else:
                session = existing
        else:
            session = self._store.create_session()
            created_new = True

        if session.id in self._active_turns:
            raise SessionBusyError(session.id, self._active_turns[session.id].turn_id)

        title_before = session.title
        user_record = self._store.append_message(
            session.id, role="user", content=clean_input
        )
        self._store.update_title_if_default(session.id, clean_input)
        updated_session = self._store.get_session(session.id) or session

        if created_new:
            self.notify_session_created(updated_session.to_dict())
        elif updated_session.title != title_before or updated_session.updated_at != session.updated_at:
            self.notify_session_updated(updated_session.to_dict())

        turn_id = f"turn_{uuid.uuid4().hex}"
        user_msg_id = f"msg_{user_record.id}"
        assistant_msg_id = f"assistant_{turn_id}"

        active = ActiveTurnState(
            turn_id=turn_id,
            session_id=session.id,
            user_message_id=user_msg_id,
            client_message_id=client_message_id,
            user_content=clean_input,
            assistant_message_id=assistant_msg_id,
        )
        self._active_turns[session.id] = active

        self._broker.publish(
            "turn_started",
            {
                "session_id": session.id,
                "session": updated_session.to_dict(),
                "turn_id": turn_id,
                "user_message": {
                    "id": user_msg_id,
                    "role": "user",
                    "blocks": [
                        {
                            "type": "text",
                            "id": f"text_{user_record.id}",
                            "content": clean_input,
                        }
                    ],
                },
                "client_message_id": client_message_id,
                "assistant_message_id": assistant_msg_id,
            },
        )

        active.task = asyncio.create_task(
            self._run_background_turn(
                active=active,
                thinking_enabled=thinking_enabled,
                reasoning_effort=reasoning_effort,
            ),
            name=f"turn-{turn_id}",
        )

        return TurnStartResult(
            session_id=session.id,
            turn_id=turn_id,
            user_message_id=user_msg_id,
            assistant_message_id=assistant_msg_id,
            client_message_id=client_message_id,
        )

    async def _run_background_turn(
        self,
        *,
        active: ActiveTurnState,
        thinking_enabled: bool | None,
        reasoning_effort: str | None,
    ) -> None:
        async def is_cancelled() -> bool:
            return active.cancel_event.is_set()

        saw_terminal = False
        try:
            async for event in self._loop.run_turn(
                user_message=active.user_content,
                session_id=active.session_id,
                thinking_enabled=thinking_enabled,
                reasoning_effort=reasoning_effort,
                is_cancelled=is_cancelled,
                user_already_persisted=True,
            ):
                if isinstance(event, SessionEvent):
                    continue

                active.apply_agent_event(event)

                payload = {
                    **event.to_payload(),
                    "session_id": active.session_id,
                    "turn_id": active.turn_id,
                    "assistant_message_id": active.assistant_message_id,
                }
                if isinstance(event, (DoneEvent, ErrorEvent)):
                    saw_terminal = True
                self._broker.publish(event.event_type, payload)

            if not saw_terminal:
                if active.cancel_event.is_set():
                    self._broker.publish(
                        "cancelled",
                        {
                            "session_id": active.session_id,
                            "turn_id": active.turn_id,
                            "assistant_message_id": active.assistant_message_id,
                        },
                    )
                else:
                    self._broker.publish(
                        "error",
                        {
                            "session_id": active.session_id,
                            "turn_id": active.turn_id,
                            "assistant_message_id": active.assistant_message_id,
                            "code": "incomplete_turn",
                            "message": "Turn ended unexpectedly before completion.",
                        },
                    )
        except asyncio.CancelledError:
            self._broker.publish(
                "cancelled",
                {
                    "session_id": active.session_id,
                    "turn_id": active.turn_id,
                    "assistant_message_id": active.assistant_message_id,
                },
            )
            raise
        except Exception as exc:  # noqa: BLE001
            self._broker.publish(
                "error",
                {
                    "session_id": active.session_id,
                    "turn_id": active.turn_id,
                    "assistant_message_id": active.assistant_message_id,
                    "code": "unexpected_turn_error",
                    "message": str(exc),
                },
            )
        finally:
            if self._active_turns.get(active.session_id) is active:
                del self._active_turns[active.session_id]
            refreshed = self._store.get_session(active.session_id)
            if refreshed is not None:
                self.notify_session_updated(refreshed.to_dict())

    async def stream_legacy_turn(
        self,
        *,
        user_message: str,
        session_id: str | None = None,
        thinking_enabled: bool | None = None,
        reasoning_effort: str | None = None,
        is_disconnected: Any = None,
    ) -> AsyncIterator[AgentEvent]:
        """Bridge legacy `POST /api/chat/stream` callers through the same coordinator.

        Other connected devices see the turn in real time over `GET /api/events`,
        while the legacy caller still receives the original SSE event stream.
        """
        queue = self._broker.subscribe()
        try:
            started = await self.start_turn(
                user_message=user_message,
                session_id=session_id,
                thinking_enabled=thinking_enabled,
                reasoning_effort=reasoning_effort,
            )
            yield SessionEvent(session_id=started.session_id)

            while True:
                if is_disconnected is not None and await is_disconnected():
                    self.cancel_session_turn(started.session_id)
                    return
                try:
                    sync_event = await asyncio.wait_for(queue.get(), timeout=0.2)
                except asyncio.TimeoutError:
                    if started.session_id not in self._active_turns and queue.empty():
                        return
                    continue

                if sync_event is None:
                    return
                payload = sync_event.payload
                if payload.get("turn_id") != started.turn_id:
                    continue

                etype = sync_event.event_type
                if etype == "thinking":
                    yield ThinkingEvent(delta=str(payload.get("delta", "")))
                elif etype == "token":
                    yield TokenEvent(delta=str(payload.get("delta", "")))
                elif etype == "tool_call":
                    yield ToolCallEvent(
                        id=str(payload.get("id", "")),
                        name=str(payload.get("name", "")),
                        arguments=str(payload.get("arguments", "{}")),
                    )
                elif etype == "tool_result":
                    yield ToolResultEvent(
                        id=str(payload.get("id", "")),
                        name=str(payload.get("name", "")),
                        result=str(payload.get("result", "")),
                        is_error=bool(payload.get("is_error", False)),
                    )
                elif etype == "done":
                    yield DoneEvent(
                        session_id=started.session_id,
                        finish_reason=str(payload.get("finish_reason", "stop")),
                        iterations=int(payload.get("iterations", 1)),
                    )
                    return
                elif etype == "error":
                    yield ErrorEvent(
                        code=str(payload.get("code", "server_error")),
                        message=str(payload.get("message", "Unknown error")),
                    )
                    return
                elif etype == "cancelled":
                    return
        finally:
            self._broker.unsubscribe(queue)

    async def shutdown(self) -> None:
        """Cancel and await any running background turns during app shutdown."""
        tasks = [
            active.task
            for active in list(self._active_turns.values())
            if active.task is not None and not active.task.done()
        ]
        for active in list(self._active_turns.values()):
            active.cancel_event.set()
        for task in tasks:
            task.cancel()
        if tasks:
            await asyncio.gather(*tasks, return_exceptions=True)
        self._broker.close_all()
