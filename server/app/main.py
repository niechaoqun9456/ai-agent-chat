"""FastAPI entrypoint exposing multi-session REST routes and SSE chat streaming."""

from __future__ import annotations

import asyncio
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
from app.tools.registry import ToolRegistry, build_default_registry

DEFAULT_HISTORY_PAGE_SIZE = 20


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


def format_sse(event_type: str, data: dict[str, Any]) -> str:
    """Encode a single SSE frame (`event` + JSON `data` + blank-line terminator)."""
    payload = json.dumps(data, ensure_ascii=False)
    return f"event: {event_type}\ndata: {payload}\n\n"


def create_app(
    *,
    settings: Settings | None = None,
    llm_client: LLMClient | None = None,
    tool_registry: ToolRegistry | None = None,
    store: SQLiteSessionStore | None = None,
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

    api = FastAPI(title="AI Chat Agent Server", version="0.1.0")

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
        return record.to_dict()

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
        return {
            "session": session.to_dict(),
            "messages": build_timeline_messages(
                page.messages,
                following_user_id=page.following_user_id,
            ),
            "has_more": page.has_more,
            "next_cursor": page.next_cursor,
        }

    @api.delete("/api/sessions/{session_id}")
    async def delete_session(session_id: str) -> dict[str, Any]:
        deleted = session_store.delete_session(session_id)
        if not deleted:
            raise HTTPException(status_code=404, detail=f"Session not found: {session_id}")
        return {"deleted": True, "session_id": session_id}

    @api.post("/api/chat/stream")
    async def chat_stream(body: ChatStreamRequest, request: Request) -> StreamingResponse:
        async def event_generator() -> AsyncIterator[str]:
            event: AgentEvent
            try:
                async for event in agent_loop.run_turn(
                    user_message=body.message,
                    session_id=body.session_id,
                    thinking_enabled=body.thinking,
                    reasoning_effort=body.reasoning_effort,
                    is_cancelled=request.is_disconnected,
                ):
                    yield format_sse(event.event_type, event.to_payload())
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
