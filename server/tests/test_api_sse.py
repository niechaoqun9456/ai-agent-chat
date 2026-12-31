"""FastAPI TestClient tests for SSE streaming, timeline history API, and session CRUD."""

from __future__ import annotations

import json
from pathlib import Path
import time
from typing import Any

from fastapi.testclient import TestClient
import httpx

from app.config import Settings
from app.llm.client import LLMStreamChunk, ToolCallDelta
from app.main import create_app
from app.storage.sqlite_store import SQLiteSessionStore
from tests.fakes import FakeLLMClient
from tests.sync_helpers import _SseReader, _run_uvicorn


def _wait_for_turn(client: TestClient, session_id: str, timeout: float = 5.0) -> dict[str, Any]:
    """Poll history until the background turn finishes and returns the final page."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        body = client.get(f"/api/sessions/{session_id}/messages").json()
        if body["active_turn"] is None and any(
            m["role"] == "assistant" for m in body["messages"]
        ):
            return body
        time.sleep(0.01)
    raise AssertionError("background turn did not finish before timeout")


def test_chat_message_timeline_history(tmp_path: Path) -> None:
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

    response = client.post("/api/chat/messages", json={"message": "What is 6 times 7?"})
    assert response.status_code == 202
    session_id = response.json()["session_id"]

    body = _wait_for_turn(client, session_id)
    messages = body["messages"]
    assert [m["role"] for m in messages] == ["user", "assistant"]
    assert messages[0]["blocks"] == [
        {"type": "text", "id": messages[0]["blocks"][0]["id"], "content": "What is 6 times 7?"}
    ]
    blocks = messages[1]["blocks"]
    assert messages[1]["cancelled"] is False
    assert [b["type"] for b in blocks] == ["thinking", "tool_call", "thinking", "text"]
    assert blocks[0]["content"] == "Need to calculate 6 * 7."
    assert blocks[1]["name"] == "calculate"
    assert blocks[1]["is_error"] is False
    assert json.loads(blocks[1]["result"]) == {"expression": "6*7", "result": 42}
    assert blocks[2]["content"] == "Got 42, format final answer."
    assert blocks[3]["content"] == "The answer is 42."


def test_history_preserves_explicit_tool_is_error_flag(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "err_flag.db")
    session = store.create_session(title="Tool errors")
    from app.llm.client import ToolCall

    store.append_message(session.id, role="user", content="run failing tool")
    store.append_message(
        session.id,
        role="assistant",
        content="",
        tool_calls=(ToolCall(id="tc_fail", name="custom_tool", arguments="{}"),),
    )
    # Result intentionally omits the word "error" to verify the persisted boolean flag is used.
    store.append_message(
        session.id,
        role="tool",
        tool_call_id="tc_fail",
        name="custom_tool",
        content="timeout after 5s",
        is_error=True,
    )
    store.append_message(session.id, role="assistant", content="That timed out.")

    app = create_app(llm_client=FakeLLMClient(script=[]), store=store)
    client = TestClient(app)

    resp = client.get(f"/api/sessions/{session.id}/messages")
    assert resp.status_code == 200
    assistant_blocks = resp.json()["messages"][1]["blocks"]
    assert assistant_blocks[0]["type"] == "tool_call"
    assert assistant_blocks[0]["is_error"] is True
    assert assistant_blocks[0]["result"] == "timeout after 5s"


def test_history_marks_a_cancelled_partial_turn(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "cancelled.db")
    session = store.create_session(title="Cancelled")
    store.append_message(session.id, role="user", content="Plan a trip")
    store.append_message(
        session.id,
        role="assistant",
        content="",
        reasoning_content="Started planning, then stopped.",
        is_cancelled=True,
    )

    app = create_app(llm_client=FakeLLMClient(script=[]), store=store)
    resp = TestClient(app).get(f"/api/sessions/{session.id}/messages")

    assert resp.status_code == 200
    messages = resp.json()["messages"]
    assert messages[-1]["role"] == "assistant"
    assert messages[-1]["cancelled"] is True
    assert [b["type"] for b in messages[-1]["blocks"]] == ["thinking"]


def test_history_pagination_returns_complete_turns_oldest_first(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "paged_history.db")
    session = store.create_session(title="Long history")
    from app.llm.client import ToolCall

    for i in range(1, 5):
        store.append_message(session.id, role="user", content=f"Question {i}")
        if i % 2 == 0:
            store.append_message(
                session.id,
                role="assistant",
                content="",
                tool_calls=(
                    ToolCall(
                        id=f"tc_{i}",
                        name="calculate",
                        arguments='{"expression":"6*7"}',
                    ),
                ),
            )
            store.append_message(
                session.id,
                role="tool",
                tool_call_id=f"tc_{i}",
                name="calculate",
                content='{"result": 42}',
            )
        store.append_message(session.id, role="assistant", content=f"Answer {i}")

    app = create_app(llm_client=FakeLLMClient(script=[]), store=store)
    client = TestClient(app)

    latest = client.get(f"/api/sessions/{session.id}/messages", params={"limit": 2})
    assert latest.status_code == 200
    latest_body = latest.json()
    assert latest_body["has_more"] is True
    assert isinstance(latest_body["next_cursor"], int)
    assert [m["role"] for m in latest_body["messages"]] == [
        "user",
        "assistant",
        "user",
        "assistant",
    ]
    assert latest_body["messages"][0]["blocks"][0]["content"] == "Question 3"
    assert latest_body["messages"][1]["blocks"][0]["content"] == "Answer 3"
    assert latest_body["messages"][2]["blocks"][0]["content"] == "Question 4"
    turn_four_blocks = latest_body["messages"][3]["blocks"]
    assert [b["type"] for b in turn_four_blocks] == ["tool_call", "text"]
    assert turn_four_blocks[0]["name"] == "calculate"
    assert turn_four_blocks[0]["result"] == '{"result": 42}'
    assert turn_four_blocks[1]["content"] == "Answer 4"

    older = client.get(
        f"/api/sessions/{session.id}/messages",
        params={"limit": 2, "before": latest_body["next_cursor"]},
    )
    assert older.status_code == 200
    older_body = older.json()
    assert older_body["has_more"] is False
    assert older_body["next_cursor"] is None
    assert [m["blocks"][0]["content"] for m in older_body["messages"] if m["role"] == "user"] == [
        "Question 1",
        "Question 2",
    ]
    assert older_body["messages"][-1]["blocks"][-1]["content"] == "Answer 2"
    turn_two_tool = older_body["messages"][-1]["blocks"][0]
    assert turn_two_tool["type"] == "tool_call"
    assert turn_two_tool["result"] == '{"result": 42}'


def test_history_keeps_legacy_assistant_rows_reachable_before_first_user_turn(
    tmp_path: Path,
) -> None:
    store = SQLiteSessionStore(tmp_path / "legacy_mixed.db")
    session = store.create_session(title="Legacy mixed")
    store.append_message(session.id, role="assistant", content="Legacy answer")
    store.append_message(session.id, role="user", content="New question")
    store.append_message(session.id, role="assistant", content="New answer")

    app = create_app(llm_client=FakeLLMClient(script=[]), store=store)
    client = TestClient(app)

    latest = client.get(f"/api/sessions/{session.id}/messages", params={"limit": 20})
    assert latest.status_code == 200
    latest_body = latest.json()
    assert latest_body["has_more"] is True
    assert isinstance(latest_body["next_cursor"], int)
    assert [m["role"] for m in latest_body["messages"]] == ["user", "assistant"]

    older = client.get(
        f"/api/sessions/{session.id}/messages",
        params={"limit": 20, "before": latest_body["next_cursor"]},
    )
    assert older.status_code == 200
    older_body = older.json()
    assert older_body["has_more"] is False
    assert older_body["next_cursor"] is None
    assert [m["role"] for m in older_body["messages"]] == ["assistant"]
    assert older_body["messages"][0]["blocks"][0]["content"] == "Legacy answer"


def test_history_paginates_incomplete_tool_turns_with_unique_boundary_ids(
    tmp_path: Path,
) -> None:
    store = SQLiteSessionStore(tmp_path / "pending_tools_pages.db")
    session = store.create_session(title="Incomplete tools")
    from app.llm.client import ToolCall

    for i in (1, 2):
        store.append_message(session.id, role="user", content=f"Question {i}")
        store.append_message(
            session.id,
            role="assistant",
            content="",
            tool_calls=(
                ToolCall(
                    id=f"tc_{i}",
                    name="calculate",
                    arguments='{"expression":"1+1"}',
                ),
            ),
        )
        store.append_message(
            session.id,
            role="tool",
            tool_call_id=f"tc_{i}",
            name="calculate",
            content='{"result": 2}',
        )
    store.append_message(session.id, role="user", content="Question 3")
    store.append_message(session.id, role="assistant", content="Answer 3")

    app = create_app(llm_client=FakeLLMClient(script=[]), store=store)
    client = TestClient(app)

    page_one = client.get(
        f"/api/sessions/{session.id}/messages", params={"limit": 1}
    ).json()
    assert page_one["has_more"] is True
    assert page_one["next_cursor"] == 7

    page_two = client.get(
        f"/api/sessions/{session.id}/messages",
        params={"limit": 1, "before": page_one["next_cursor"]},
    ).json()
    assert page_two["has_more"] is True
    assert page_two["next_cursor"] == 4
    page_two_assistant = page_two["messages"][-1]
    assert page_two_assistant["id"] == "msg_partial_before_7"
    assert page_two_assistant["blocks"][0]["type"] == "tool_call"

    page_three = client.get(
        f"/api/sessions/{session.id}/messages",
        params={"limit": 1, "before": page_two["next_cursor"]},
    ).json()
    assert page_three["has_more"] is False
    assert page_three["next_cursor"] is None
    page_three_assistant = page_three["messages"][-1]
    assert page_three_assistant["id"] == "msg_partial_before_4"
    assert page_three_assistant["id"] != page_two_assistant["id"]


async def test_server_starts_without_api_key_and_returns_clear_sse_error(
    tmp_path: Path,
) -> None:
    settings = Settings(
        deepseek_api_key=None,
        db_path=tmp_path / "no_key.db",
    )
    app = create_app(settings=settings)

    async with _run_uvicorn(app) as base_url:
        async with httpx.AsyncClient(base_url=base_url) as client:
            health = await client.get("/health")
            assert health.status_code == 200
            assert health.json()["status"] == "ok"
            assert health.json()["api_key_configured"] is False

            async with client.stream("GET", "/api/events") as stream:
                reader = _SseReader(stream)
                await reader.read_until(lambda evs: evs[-1][1] == "sync_ready")
                resp = await client.post("/api/chat/messages", json={"message": "hello"})
                assert resp.status_code == 202
                events = await reader.read_until(lambda evs: evs[-1][1] == "error")
                assert events[-1][2]["code"] == "missing_api_key"
                assert "DEEPSEEK_API_KEY" in events[-1][2]["message"]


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


def test_chat_message_per_request_thinking_and_effort_override(tmp_path: Path) -> None:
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

    r1 = client.post("/api/chat/messages", json={"message": "hi", "thinking": False})
    assert r1.status_code == 202
    _wait_for_turn(client, r1.json()["session_id"])
    assert fake_llm.recorded_calls[0]["thinking_enabled"] is False
    assert fake_llm.recorded_calls[0]["reasoning_effort"] is None

    r2 = client.post(
        "/api/chat/messages",
        json={"message": "hard math", "thinking": True, "reasoning_effort": "max"},
    )
    assert r2.status_code == 202
    _wait_for_turn(client, r2.json()["session_id"])
    assert fake_llm.recorded_calls[1]["thinking_enabled"] is True
    assert fake_llm.recorded_calls[1]["reasoning_effort"] == "max"

    r_bad = client.post(
        "/api/chat/messages",
        json={"message": "invalid", "reasoning_effort": "turbo"},
    )
    assert r_bad.status_code == 422
