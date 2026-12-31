"""Tests for multi-device real-time sync: event fan-out, late join, cancel, and replay."""

from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator
import contextlib
import json
from pathlib import Path
import socket
from typing import Any

import httpx
import uvicorn

from app.llm.client import LLMMessage, LLMStreamChunk, ToolCallDelta
from app.main import create_app
from app.storage.sqlite_store import SQLiteSessionStore
from app.sync import EventBroker
from tests.fakes import FakeLLMClient


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


@contextlib.asynccontextmanager
async def _run_uvicorn(app: Any) -> AsyncIterator[str]:
    """Run FastAPI over loopback TCP so concurrent SSE streams actually stream."""
    port = _free_port()
    config = uvicorn.Config(app, host="127.0.0.1", port=port, log_level="error")
    server = uvicorn.Server(config)
    task = asyncio.create_task(server.serve())
    while not server.started:
        await asyncio.sleep(0.01)
    try:
        yield f"http://127.0.0.1:{port}"
    finally:
        server.should_exit = True
        await asyncio.wait_for(task, timeout=5.0)


class _SseReader:
    """Wraps a single `response.aiter_lines()` iterator so callers can read in stages."""

    def __init__(self, response: httpx.Response) -> None:
        self._lines = response.aiter_lines().__aiter__()

    async def read_until(
        self,
        stop_when: Any,
        *,
        timeout: float = 3.0,
    ) -> list[tuple[int | None, str, dict[str, Any]]]:
        collected: list[tuple[int | None, str, dict[str, Any]]] = []
        event_id: int | None = None
        event_name = "message"
        data_lines: list[str] = []

        async def _consume() -> None:
            nonlocal event_id, event_name, data_lines
            async for line in self._lines:
                if line == "":
                    if data_lines:
                        payload = json.loads("\n".join(data_lines))
                        collected.append((event_id, event_name, payload))
                        event_id = None
                        event_name = "message"
                        data_lines = []
                        if stop_when(collected):
                            return
                    continue
                if line.startswith(":"):
                    continue
                if line.startswith("id:"):
                    raw = line[len("id:") :].strip()
                    event_id = int(raw) if raw.isdigit() else None
                elif line.startswith("event:"):
                    event_name = line[len("event:") :].strip()
                elif line.startswith("data:"):
                    data_lines.append(line[len("data:") :].strip())

        await asyncio.wait_for(_consume(), timeout=timeout)
        return collected


class _GatedStreamingLLM:
    """Deterministic LLM that pauses between chunks so tests can inspect mid-turn state."""

    def __init__(self) -> None:
        self.first_chunk_emitted = asyncio.Event()
        self.release_rest = asyncio.Event()
        self.recorded_calls: list[dict[str, Any]] = []

    async def stream_chat(
        self,
        messages: list[LLMMessage],
        tools: list[dict[str, Any]],
        *,
        thinking_enabled: bool | None = None,
        reasoning_effort: str | None = None,
    ) -> AsyncIterator[LLMStreamChunk]:
        self.recorded_calls.append(
            {
                "messages": list(messages),
                "thinking_enabled": thinking_enabled,
                "reasoning_effort": reasoning_effort,
            }
        )
        yield LLMStreamChunk(reasoning_delta="Checking details...")
        yield LLMStreamChunk(content_delta="First part ")
        self.first_chunk_emitted.set()
        await self.release_rest.wait()
        yield LLMStreamChunk(content_delta="second part.")
        yield LLMStreamChunk(finish_reason="stop")


async def test_two_devices_receive_same_turn_events_in_real_time(tmp_path: Path) -> None:
    fake_llm = FakeLLMClient(
        script=[
            [
                LLMStreamChunk(reasoning_delta="Calculate 6 * 7."),
                LLMStreamChunk(
                    tool_call_deltas=[
                        ToolCallDelta(
                            index=0,
                            id="tc_sync",
                            name="calculate",
                            arguments='{"expression":"6*7"}',
                        )
                    ]
                ),
                LLMStreamChunk(finish_reason="tool_calls"),
            ],
            [
                LLMStreamChunk(content_delta="Answer: "),
                LLMStreamChunk(content_delta="42"),
                LLMStreamChunk(finish_reason="stop"),
            ],
        ]
    )
    app = create_app(
        llm_client=fake_llm,
        store=SQLiteSessionStore(tmp_path / "two_devices.db"),
    )

    async with _run_uvicorn(app) as base_url:
        async with httpx.AsyncClient(base_url=base_url) as client:
            async with (
                client.stream("GET", "/api/events") as device_a,
                client.stream("GET", "/api/events") as device_b,
            ):
                reader_a = _SseReader(device_a)
                reader_b = _SseReader(device_b)
                ready_a = await reader_a.read_until(
                    lambda evs: evs[-1][1] == "sync_ready"
                )
                ready_b = await reader_b.read_until(
                    lambda evs: evs[-1][1] == "sync_ready"
                )
                assert ready_a[0][2]["resync_required"] is False
                assert ready_b[0][2]["resync_required"] is False

                # Device A sends a message via REST.
                send_resp = await client.post(
                    "/api/chat/messages",
                    json={
                        "message": "6 * 7?",
                        "client_message_id": "client_local_1",
                        "thinking": True,
                        "reasoning_effort": "high",
                    },
                )
                assert send_resp.status_code == 202
                started = send_resp.json()
                sid = started["session_id"]
                turn_id = started["turn_id"]
                assert started["client_message_id"] == "client_local_1"

                # Both Device A and Device B observe the exact same live sequence.
                events_a, events_b = await asyncio.gather(
                    reader_a.read_until(lambda evs: evs[-1][1] == "done"),
                    reader_b.read_until(lambda evs: evs[-1][1] == "done"),
                )

                names_a = [name for _, name, _ in events_a]
                names_b = [name for _, name, _ in events_b]
                assert names_a == names_b
                assert names_a == [
                    "session_created",
                    "turn_started",
                    "thinking",
                    "tool_call",
                    "tool_result",
                    "token",
                    "token",
                    "done",
                ]
                seqs_a = [seq for seq, _, _ in events_a]
                seqs_b = [seq for seq, _, _ in events_b]
                assert seqs_a == seqs_b
                assert all(s is not None for s in seqs_a)
                assert seqs_a == sorted(seqs_a)

                turn_started_payload = events_b[1][2]
                assert turn_started_payload["session_id"] == sid
                assert turn_started_payload["turn_id"] == turn_id
                assert turn_started_payload["client_message_id"] == "client_local_1"
                assert (
                    turn_started_payload["user_message"]["blocks"][0]["content"]
                    == "6 * 7?"
                )


async def test_late_join_returns_active_turn_snapshot_and_continues_live_stream(
    tmp_path: Path,
) -> None:
    gated = _GatedStreamingLLM()
    app = create_app(
        llm_client=gated,
        store=SQLiteSessionStore(tmp_path / "late_join.db"),
    )

    async with _run_uvicorn(app) as base_url:
        async with httpx.AsyncClient(base_url=base_url) as client:
            send_resp = await client.post(
                "/api/chat/messages",
                json={"message": "Explain sync", "client_message_id": "c_mid"},
            )
            assert send_resp.status_code == 202
            sid = send_resp.json()["session_id"]
            turn_id = send_resp.json()["turn_id"]

            await asyncio.wait_for(gated.first_chunk_emitted.wait(), timeout=2.0)
            await asyncio.sleep(0.03)

            # Second device opens the session mid-generation.
            history = await client.get(f"/api/sessions/{sid}/messages")
            assert history.status_code == 200
            body = history.json()
            assert body["messages"][-1]["role"] == "user"
            active_turn = body["active_turn"]
            assert active_turn is not None
            assert active_turn["turn_id"] == turn_id
            assistant_snap = active_turn["assistant_message"]
            assert assistant_snap["is_streaming"] is True
            assert [b["type"] for b in assistant_snap["blocks"]] == ["thinking", "text"]
            assert assistant_snap["blocks"][0]["content"] == "Checking details..."
            assert assistant_snap["blocks"][1]["content"] == "First part "

            # Sending a second message while this session is busy returns 409.
            busy = await client.post(
                f"/api/sessions/{sid}/messages",
                json={"message": "Another while busy"},
            )
            assert busy.status_code == 409

            # Subscribe from the snapshot seq so no deltas are missed or duplicated.
            snapshot_seq = body["latest_seq"]
            async with client.stream(
                "GET", f"/api/events?since={snapshot_seq}"
            ) as late_stream:
                late_reader = _SseReader(late_stream)
                await late_reader.read_until(lambda evs: evs[-1][1] == "sync_ready")
                gated.release_rest.set()
                remaining = await late_reader.read_until(
                    lambda evs: evs[-1][1] == "done"
                )

            assert [name for _, name, _ in remaining] == ["token", "done"]
            assert remaining[0][2]["delta"] == "second part."


async def test_explicit_cancel_stops_turn_and_broadcasts_cancelled_while_disconnect_does_not(
    tmp_path: Path,
) -> None:
    gated = _GatedStreamingLLM()
    app = create_app(
        llm_client=gated,
        store=SQLiteSessionStore(tmp_path / "cancel_sync.db"),
    )

    async with _run_uvicorn(app) as base_url:
        async with httpx.AsyncClient(base_url=base_url) as client:
            # Device A connects, starts a turn, then closes its SSE stream.
            async with client.stream("GET", "/api/events") as device_a:
                reader_a = _SseReader(device_a)
                await reader_a.read_until(lambda evs: evs[-1][1] == "sync_ready")
                send_resp = await client.post(
                    "/api/chat/messages", json={"message": "Keep going"}
                )
                assert send_resp.status_code == 202
                sid = send_resp.json()["session_id"]
                await asyncio.wait_for(gated.first_chunk_emitted.wait(), timeout=2.0)

            # Device A disconnected, yet the turn must still be active for Device B.
            await asyncio.sleep(0.03)
            assert app.state.coordinator.get_active_turn(sid) is not None

            # Device B subscribes and explicitly cancels the turn.
            async with client.stream("GET", "/api/events") as device_b:
                reader_b = _SseReader(device_b)
                await reader_b.read_until(lambda evs: evs[-1][1] == "sync_ready")
                cancel_resp = await client.post(f"/api/sessions/{sid}/cancel")
                assert cancel_resp.status_code == 200
                assert cancel_resp.json() == {"cancelled": True, "session_id": sid}
                gated.release_rest.set()

                events_b = await reader_b.read_until(
                    lambda evs: evs[-1][1] == "cancelled"
                )
                assert events_b[-1][1] == "cancelled"
                assert events_b[-1][2]["session_id"] == sid

            # Partial output persisted as cancelled in SQLite.
            history = (await client.get(f"/api/sessions/{sid}/messages")).json()
            assert history["active_turn"] is None
            assert history["messages"][-1]["role"] == "assistant"
            assert history["messages"][-1]["cancelled"] is True
            assert history["messages"][-1]["blocks"][-1]["content"] == "First part "


async def test_session_crud_and_last_event_id_replay(tmp_path: Path) -> None:
    app = create_app(
        llm_client=FakeLLMClient(script=[]),
        store=SQLiteSessionStore(tmp_path / "crud_sync.db"),
    )

    async with _run_uvicorn(app) as base_url:
        async with httpx.AsyncClient(base_url=base_url) as client:
            s1 = (
                await client.post("/api/sessions", json={"title": "Mobile note"})
            ).json()
            s2 = (await client.post("/api/sessions", json={"title": "Web note"})).json()
            await client.delete(f"/api/sessions/{s1['id']}")

            # Reconnect with Last-Event-ID: 1 -> replays s2 creation and s1 deletion.
            async with client.stream(
                "GET", "/api/events", headers={"Last-Event-ID": "1"}
            ) as replayed:
                events = await _SseReader(replayed).read_until(
                    lambda evs: len(evs) == 3
                )
            assert [name for _, name, _ in events] == [
                "sync_ready",
                "session_created",
                "session_deleted",
            ]
            assert events[0][2]["resync_required"] is False
            assert events[1][2]["session"]["id"] == s2["id"]
            assert events[2][2]["session_id"] == s1["id"]


def test_event_broker_flags_resync_when_client_falls_behind_ring_buffer() -> None:
    broker = EventBroker(history_limit=3)
    for i in range(1, 7):
        broker.publish("token", {"delta": str(i)})

    # Ring buffer now holds seqs 4, 5, 6.
    events_ok, gap_ok = broker.replay_since(3)
    assert gap_ok is False
    assert [e.seq for e in events_ok] == [4, 5, 6]

    events_gap, gap_flag = broker.replay_since(1)
    assert gap_flag is True
    assert events_gap == []
