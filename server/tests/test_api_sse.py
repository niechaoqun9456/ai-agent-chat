"""FastAPI TestClient 测试：验证 SSE 事件序列格式、会话接口与无 API Key 时的启动行为。"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from fastapi.testclient import TestClient

from app.config import Settings
from app.llm.client import LLMStreamChunk, ToolCallDelta
from app.main import create_app
from app.storage.sqlite_store import SQLiteSessionStore
from tests.fakes import FakeLLMClient


def _parse_sse(raw_text: str) -> list[tuple[str, dict[str, Any]]]:
    """按标准 SSE 协议把响应文本拆解为 (event_name, json_data) 列表。"""
    events: list[tuple[str, dict[str, Any]]] = []
    for block in raw_text.strip().split("\n\n"):
        if not block.strip():
            continue
        event_name = ""
        data_lines: list[str] = []
        for line in block.splitlines():
            if line.startswith("event:"):
                event_name = line[len("event:") :].strip()
            elif line.startswith("data:"):
                data_lines.append(line[len("data:") :].strip())
        events.append((event_name, json.loads("\n".join(data_lines))))
    return events


def test_chat_stream_sse_event_sequence(tmp_path: Path) -> None:
    fake_llm = FakeLLMClient(
        script=[
            [
                LLMStreamChunk(reasoning_delta="Need to calculate 6 * 7."),
                LLMStreamChunk(
                    tool_call_deltas=[
                        ToolCallDelta(index=0, id="tc_1", name="calculate", arguments='{"expression":"6*7"}'),
                    ]
                ),
                LLMStreamChunk(finish_reason="tool_calls"),
            ],
            [
                LLMStreamChunk(reasoning_delta="Got 42, format final answer."),
                LLMStreamChunk(content_delta="The answer is "),
                LLMStreamChunk(content_delta="42."),
                LLMStreamChunk(finish_reason="stop"),
            ],
        ]
    )
    app = create_app(
        llm_client=fake_llm,
        store=SQLiteSessionStore(tmp_path / "api.db"),
    )
    client = TestClient(app)

    response = client.post("/api/chat/stream", json={"message": "What is 6 times 7?"})

    assert response.status_code == 200
    assert response.headers["content-type"].startswith("text/event-stream")

    events = _parse_sse(response.text)
    event_names = [name for name, _ in events]
    assert event_names == [
        "session",
        "thinking",
        "tool_call",
        "tool_result",
        "thinking",
        "token",
        "token",
        "done",
    ]

    session_id = events[0][1]["session_id"]
    assert events[1][1]["delta"] == "Need to calculate 6 * 7."
    assert events[2][1]["name"] == "calculate"
    assert json.loads(events[3][1]["result"]) == {"expression": "6*7", "result": 42}
    assert events[3][1]["is_error"] is False
    assert events[4][1]["delta"] == "Got 42, format final answer."
    assert events[5][1]["delta"] == "The answer is "
    assert events[6][1]["delta"] == "42."
    assert events[7][1]["session_id"] == session_id
    assert events[7][1]["finish_reason"] == "stop"

    # 通过历史接口读回刚才落库的会话内容
    history_resp = client.get(f"/api/sessions/{session_id}/messages")
    assert history_resp.status_code == 200
    messages = history_resp.json()["messages"]
    assert [m["role"] for m in messages] == ["user", "assistant", "tool", "assistant"]
    assert messages[1]["reasoning_content"] == "Need to calculate 6 * 7."
    assert messages[-1]["reasoning_content"] == "Got 42, format final answer."
    assert messages[-1]["content"] == "The answer is 42."


def test_server_starts_without_api_key_and_returns_clear_sse_error(tmp_path: Path) -> None:
    settings = Settings(
        deepseek_api_key=None,
        db_path=tmp_path / "no_key.db",
    )
    app = create_app(settings=settings)
    client = TestClient(app)

    health = client.get("/health")
    assert health.status_code == 200
    assert health.json()["status"] == "ok"
    assert health.json()["api_key_configured"] is False

    resp = client.post("/api/chat/stream", json={"message": "hello"})
    assert resp.status_code == 200
    events = _parse_sse(resp.text)
    assert events[0][0] == "session"
    assert events[-1][0] == "error"
    assert events[-1][1]["code"] == "missing_api_key"
    assert "DEEPSEEK_API_KEY" in events[-1][1]["message"]


def test_sessions_crud_endpoints(tmp_path: Path) -> None:
    app = create_app(
        llm_client=FakeLLMClient(script=[]),
        store=SQLiteSessionStore(tmp_path / "sessions.db"),
    )
    client = TestClient(app)

    created = client.post("/api/sessions", json={"title": "Interview prep"})
    assert created.status_code == 201
    sid = created.json()["id"]

    listed = client.get("/api/sessions")
    assert listed.status_code == 200
    assert [s["id"] for s in listed.json()["sessions"]] == [sid]

    deleted = client.delete(f"/api/sessions/{sid}")
    assert deleted.status_code == 200
    assert deleted.json()["deleted"] is True

    missing = client.get(f"/api/sessions/{sid}/messages")
    assert missing.status_code == 404


def test_chat_stream_per_request_thinking_and_effort_override(tmp_path: Path) -> None:
    fake_llm = FakeLLMClient(
        script=[
            [LLMStreamChunk(content_delta="Quick reply."), LLMStreamChunk(finish_reason="stop")],
            [
                LLMStreamChunk(reasoning_delta="Deep check."),
                LLMStreamChunk(content_delta="Max reply."),
                LLMStreamChunk(finish_reason="stop"),
            ],
        ]
    )
    app = create_app(
        llm_client=fake_llm,
        store=SQLiteSessionStore(tmp_path / "override.db"),
    )
    client = TestClient(app)

    r1 = client.post("/api/chat/stream", json={"message": "hi", "thinking": False})
    assert r1.status_code == 200
    assert fake_llm.recorded_calls[0]["thinking_enabled"] is False
    assert fake_llm.recorded_calls[0]["reasoning_effort"] is None

    r2 = client.post(
        "/api/chat/stream",
        json={"message": "hard math", "thinking": True, "reasoning_effort": "max"},
    )
    assert r2.status_code == 200
    assert fake_llm.recorded_calls[1]["thinking_enabled"] is True
    assert fake_llm.recorded_calls[1]["reasoning_effort"] == "max"

    r_bad = client.post(
        "/api/chat/stream",
        json={"message": "invalid", "reasoning_effort": "turbo"},
    )
    assert r_bad.status_code == 422
