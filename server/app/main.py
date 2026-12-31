"""FastAPI entrypoint exposing multi-session REST routes, SSE sync stream, and chat turns."""

from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager
import json
from collections.abc import AsyncIterator
from typing import Any, Literal

from fastapi import FastAPI, HTTPException, Query, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field

from app.agent.events import AgentEvent
from app.agent.loop import AgentLoop
from app.agent.timeline import build_timeline_messages
from app.config import Settings
from app.llm.client import LLMClient
from app.llm.deepseek import DeepSeekLLMClient
from app.storage.sqlite_store import SQLiteSessionStore
from app.sync import EventBroker, SessionBusyError, TurnCoordinator
from app.tools.registry import ToolRegistry, build_default_registry

DEFAULT_HISTORY_PAGE_SIZE = 20
DEFAULT_SSE_HEARTBEAT_SECONDS = 15.0


class CreateSessionRequest(BaseModel):
    title: str = Field(default="New chat", max_length=100)


class ChatStreamRequest(BaseModel):
    message: str = Field(..., min_length=1, description="User message text")
    session_id: str | None = Field(
        default=None, description="Optional session ID; creates a new session when omitted"
    )
    thinking: bool | None = Field(
        default=None,
        description="Optional per-request override for thinking mode",
    )
    reasoning_effort: Literal["low", "high", "max"] | None = Field(
        default=None,
        description="Optional per-request reasoning effort (low, high, max)",
    )
    client_message_id: str | None = Field(
        default=None,
        max_length=128,
        description="Optional client-generated ID for deduplicating optimistic messages",
    )


class SendSessionMessageRequest(BaseModel):
    message: str = Field(..., min_length=1, description="User message text")
    thinking: bool | None = Field(
        default=None,
        description="Optional per-request override for thinking mode",
    )
    reasoning_effort: Literal["low", "high", "max"] | None = Field(
        default=None,
        description="Optional per-request reasoning effort (low, high, max)",
    )
    client_message_id: str | None = Field(
        default=None,
        max_length=128,
        description="Optional client-generated ID for deduplicating optimistic messages",
    )


def format_sse(
    event_type: str,
    data: dict[str, Any],
    *,
    event_id: int | None = None,
) -> str:
    """Encode a single SSE frame (`id` + `event` + JSON `data` + blank-line terminator)."""
    payload = json.dumps(data, ensure_ascii=False)
    id_line = f"id: {event_id}\n" if event_id is not None else ""
    return f"{id_line}event: {event_type}\ndata: {payload}\n\n"


def create_app(
    *,
    settings: Settings | None = None,
    llm_client: LLMClient | None = None,
    tool_registry: ToolRegistry | None = None,
    store: SQLiteSessionStore | None = None,
    heartbeat_seconds: float = DEFAULT_SSE_HEARTBEAT_SECONDS,
) -> FastAPI:
    """Application factory supporting dependency injection for tests."""
    cfg = settings or Settings.from_env()
    session_store = store or SQLiteSessionStore(cfg.db_path)
    registry = tool_registry or build_default_registry()
    client: LLMClient = llm_client or DeepSeekLLMClient(
        api_key=cfg.deepseek_api_key,
        base_url=cfg.deepseek_base_url,
        model=cfg.deepseek_model,
        thinking_enabled=cfg.deepseek_thinking,
        reasoning_effort=cfg.deepseek_reasoning_effort,
    )
    agent_loop = AgentLoop(
        llm_client=client,
        tool_registry=registry,
        store=session_store,
        system_prompt=cfg.system_prompt,
        max_iterations=cfg.max_iterations,
    )
    broker = EventBroker()
    coordinator = TurnCoordinator(
        agent_loop=agent_loop,
        store=session_store,
        broker=broker,
    )

    @asynccontextmanager
    async def lifespan(_app: FastAPI) -> AsyncIterator[None]:
        try:
            yield
        finally:
            await coordinator.shutdown()

    api = FastAPI(title="AI Chat Agent Server", version="0.1.0", lifespan=lifespan)
    api.state.broker = broker
    api.state.coordinator = coordinator

    # Allow cross-origin requests during local Flutter Web / mobile development.
    api.add_middleware(
        CORSMiddleware,
        allow_origins=["*"],
        allow_credentials=False,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    @api.get("/health")
    async def health() -> dict[str, Any]:
        api_key_configured = (
            client.is_configured
            if isinstance(client, DeepSeekLLMClient)
            else True
        )
        return {
            "status": "ok",
            "model": cfg.deepseek_model,
            "thinking": cfg.deepseek_thinking,
            "reasoning_effort": cfg.deepseek_reasoning_effort,
            "api_key_configured": api_key_configured,
        }

    @api.get("/api/sessions")
    async def list_sessions() -> dict[str, Any]:
        sessions = session_store.list_sessions()
        return {"sessions": [s.to_dict() for s in sessions]}

    @api.post("/api/sessions", status_code=201)
    async def create_session(body: CreateSessionRequest | None = None) -> dict[str, Any]:
        title = body.title if body else "New chat"
        record = session_store.create_session(title=title)
        session_dict = record.to_dict()
        coordinator.notify_session_created(session_dict)
        return session_dict

    @api.get("/api/sessions/{session_id}/messages")
    async def get_session_messages(
        session_id: str,
        before: int | None = Query(default=None, ge=1),
        limit: int = Query(default=DEFAULT_HISTORY_PAGE_SIZE, ge=1, le=100),
    ) -> dict[str, Any]:
        session = session_store.get_session(session_id)
        if session is None:
            raise HTTPException(status_code=404, detail=f"Session not found: {session_id}")
        page = session_store.get_messages_page(
            session_id,
            before=before,
            limit=limit,
        )
        active = coordinator.get_active_turn(session_id) if before is None else None
        return {
            "session": session.to_dict(),
            "messages": build_timeline_messages(
                page.messages,
                following_user_id=page.following_user_id,
            ),
            "has_more": page.has_more,
            "next_cursor": page.next_cursor,
            "active_turn": active.to_snapshot() if active is not None else None,
            "latest_seq": broker.current_seq,
        }

    @api.delete("/api/sessions/{session_id}")
    async def delete_session(session_id: str) -> dict[str, Any]:
        deleted = session_store.delete_session(session_id)
        if not deleted:
            raise HTTPException(status_code=404, detail=f"Session not found: {session_id}")
        coordinator.notify_session_deleted(session_id)
        return {"deleted": True, "session_id": session_id}

    @api.post("/api/chat/messages", status_code=202)
    async def send_chat_message(body: ChatStreamRequest) -> dict[str, Any]:
        try:
            started = await coordinator.start_turn(
                user_message=body.message,
                session_id=body.session_id,
                thinking_enabled=body.thinking,
                reasoning_effort=body.reasoning_effort,
                client_message_id=body.client_message_id,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        except SessionBusyError as exc:
            raise HTTPException(
                status_code=409,
                detail={
                    "code": "session_busy",
                    "message": str(exc),
                    "active_turn_id": exc.active_turn_id,
                },
            ) from exc
        return {
            "session_id": started.session_id,
            "turn_id": started.turn_id,
            "user_message_id": started.user_message_id,
            "assistant_message_id": started.assistant_message_id,
            "client_message_id": started.client_message_id,
        }

    @api.post("/api/sessions/{session_id}/messages", status_code=202)
    async def send_session_message(
        session_id: str,
        body: SendSessionMessageRequest,
    ) -> dict[str, Any]:
        try:
            started = await coordinator.start_turn(
                user_message=body.message,
                session_id=session_id,
                thinking_enabled=body.thinking,
                reasoning_effort=body.reasoning_effort,
                client_message_id=body.client_message_id,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        except SessionBusyError as exc:
            raise HTTPException(
                status_code=409,
                detail={
                    "code": "session_busy",
                    "message": str(exc),
                    "active_turn_id": exc.active_turn_id,
                },
            ) from exc
        return {
            "session_id": started.session_id,
            "turn_id": started.turn_id,
            "user_message_id": started.user_message_id,
            "assistant_message_id": started.assistant_message_id,
            "client_message_id": started.client_message_id,
        }

    @api.post("/api/sessions/{session_id}/cancel")
    async def cancel_session_turn(session_id: str) -> dict[str, Any]:
        cancelled = coordinator.cancel_session_turn(session_id)
        return {"cancelled": cancelled, "session_id": session_id}

    @api.get("/api/events")
    async def sync_events(
        request: Request,
        since: int | None = Query(default=None, ge=0),
    ) -> StreamingResponse:
        raw_last_id = request.headers.get("last-event-id")
        last_seq = since
        if last_seq is None and raw_last_id is not None:
            try:
                last_seq = int(raw_last_id.strip())
            except ValueError:
                last_seq = None

        async def event_generator() -> AsyncIterator[str]:
            queue = broker.subscribe()
            try:
                resync_required = False
                replayed = []
                if last_seq is not None and last_seq > 0:
                    replayed, resync_required = broker.replay_since(last_seq)

                yield format_sse(
                    "sync_ready",
                    {
                        "latest_seq": broker.current_seq,
                        "resync_required": resync_required,
                        "active_sessions": coordinator.active_session_ids(),
                    },
                )

                last_emitted_seq = last_seq or 0
                for item in replayed:
                    yield format_sse(item.event_type, item.payload, event_id=item.seq)
                    last_emitted_seq = max(last_emitted_seq, item.seq)

                while True:
                    if await request.is_disconnected():
                        return
                    try:
                        item = await asyncio.wait_for(
                            queue.get(),
                            timeout=heartbeat_seconds,
                        )
                    except asyncio.TimeoutError:
                        yield ": keep-alive\n\n"
                        continue
                    if item is None:
                        return
                    if item.seq <= last_emitted_seq:
                        continue
                    last_emitted_seq = item.seq
                    yield format_sse(item.event_type, item.payload, event_id=item.seq)
            except asyncio.CancelledError:
                return
            finally:
                broker.unsubscribe(queue)

        return StreamingResponse(
            event_generator(),
            media_type="text/event-stream",
            headers={
                "Cache-Control": "no-cache",
                "Connection": "keep-alive",
                "X-Accel-Buffering": "no",
            },
        )

    @api.post("/api/chat/stream")
    async def chat_stream(body: ChatStreamRequest, request: Request) -> StreamingResponse:
        async def event_generator() -> AsyncIterator[str]:
            event: AgentEvent
            try:
                async for event in coordinator.stream_legacy_turn(
                    user_message=body.message,
                    session_id=body.session_id,
                    thinking_enabled=body.thinking,
                    reasoning_effort=body.reasoning_effort,
                    is_disconnected=request.is_disconnected,
                ):
                    yield format_sse(event.event_type, event.to_payload())
            except SessionBusyError as exc:
                yield format_sse(
                    "error",
                    {"code": "session_busy", "message": str(exc)},
                )
            except asyncio.CancelledError:
                return

        return StreamingResponse(
            event_generator(),
            media_type="text/event-stream",
            headers={
                # Disable proxy buffering so SSE frames stream immediately to clients.
                "Cache-Control": "no-cache",
                "Connection": "keep-alive",
                "X-Accel-Buffering": "no",
            },
        )

    return api


# Default ASGI app instance loaded by `uvicorn app.main:app --reload`.
app = create_app()
