"""Agent loop unit tests: direct reply, tools, error backfill, max iterations, DeepSeek adapter."""

from __future__ import annotations

import json
from pathlib import Path
from types import SimpleNamespace
from typing import Any

from app.agent.events import (
    DoneEvent,
    ErrorEvent,
    SessionEvent,
    ThinkingEvent,
    TokenEvent,
    ToolCallEvent,
    ToolResultEvent,
)
from app.agent.loop import AgentLoop
from app.agent.timeline import build_timeline_messages
from app.llm.client import (
    LLMMessage,
    LLMStreamChunk,
    MissingAPIKeyError,
    ToolCall,
    ToolCallDelta,
)
from app.llm.deepseek import DeepSeekLLMClient, format_messages_for_deepseek
from app.storage.sqlite_store import SQLiteSessionStore
from app.tools.registry import EmptyArgs, Tool, ToolRegistry, build_default_registry
from tests.fakes import FakeLLMClient


async def test_direct_stop_streams_tokens_and_persists(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "chat.db")
    fake_llm = FakeLLMClient(
        script=[
            [
                LLMStreamChunk(content_delta="Hello, "),
                LLMStreamChunk(content_delta="I am your assistant."),
                LLMStreamChunk(finish_reason="stop"),
            ]
        ]
    )
    loop = AgentLoop(
        llm_client=fake_llm,
        tool_registry=build_default_registry(),
        store=store,
    )

    events = [event async for event in loop.run_turn("hello")]

    assert isinstance(events[0], SessionEvent)
    assert [e.delta for e in events if isinstance(e, TokenEvent)] == [
        "Hello, ",
        "I am your assistant.",
    ]
    done = events[-1]
    assert isinstance(done, DoneEvent)
    assert done.finish_reason == "stop"
    assert done.iterations == 1

    saved = store.get_messages(done.session_id)
    assert [(m.role, m.content) for m in saved] == [
        ("user", "hello"),
        ("assistant", "Hello, I am your assistant."),
    ]


async def test_tool_call_streaming_delta_backfill_and_second_turn(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "chat.db")
    fake_llm = FakeLLMClient(
        script=[
            [
                LLMStreamChunk(
                    tool_call_deltas=[
                        ToolCallDelta(index=0, id="call_weather_1", name="get_weather", arguments='{"ci'),
                    ]
                ),
                LLMStreamChunk(
                    tool_call_deltas=[
                        ToolCallDelta(index=0, arguments='ty": "Beijing"}'),
                    ]
                ),
                LLMStreamChunk(finish_reason="tool_calls"),
            ],
            [
                LLMStreamChunk(content_delta="Beijing is currently 6°C, "),
                LLMStreamChunk(content_delta="clear and breezy."),
                LLMStreamChunk(finish_reason="stop"),
            ],
        ]
    )
    loop = AgentLoop(
        llm_client=fake_llm,
        tool_registry=build_default_registry(),
        store=store,
    )

    events = [event async for event in loop.run_turn("What's the weather in Beijing today?")]

    tool_calls = [e for e in events if isinstance(e, ToolCallEvent)]
    tool_results = [e for e in events if isinstance(e, ToolResultEvent)]
    tokens = [e.delta for e in events if isinstance(e, TokenEvent)]
    done = events[-1]

    assert len(tool_calls) == 1
    assert tool_calls[0].id == "call_weather_1"
    assert tool_calls[0].name == "get_weather"
    assert json.loads(tool_calls[0].arguments) == {"city": "Beijing"}

    assert len(tool_results) == 1
    assert tool_results[0].is_error is False
    parsed_result = json.loads(tool_results[0].result)
    assert parsed_result["city"] == "Beijing"
    assert parsed_result["temperature"] == 6

    assert "".join(tokens) == "Beijing is currently 6°C, clear and breezy."
    assert isinstance(done, DoneEvent)
    assert done.iterations == 2

    assert len(fake_llm.recorded_calls) == 2
    second_call_messages: list[LLMMessage] = fake_llm.recorded_calls[1]["messages"]
    assert [m.role for m in second_call_messages] == ["system", "user", "assistant", "tool"]
    assert second_call_messages[2].tool_calls[0].id == "call_weather_1"
    assert second_call_messages[3].tool_call_id == "call_weather_1"
    assert "Beijing" in second_call_messages[3].content


async def test_parallel_tool_calls_merged_by_index(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "chat.db")
    fake_llm = FakeLLMClient(
        script=[
            [
                LLMStreamChunk(
                    tool_call_deltas=[
                        ToolCallDelta(index=0, id="call_0", name="get_weather", arguments='{"city":"Shanghai"}'),
                        ToolCallDelta(index=1, id="call_1", name="calculate", arguments='{"expression":'),
                    ]
                ),
                LLMStreamChunk(
                    tool_call_deltas=[
                        ToolCallDelta(index=1, arguments='"12 * (3 + 4)"}'),
                    ]
                ),
                LLMStreamChunk(finish_reason="tool_calls"),
            ],
            [
                LLMStreamChunk(content_delta="Shanghai is 14°C; the expression evaluates to 84."),
                LLMStreamChunk(finish_reason="stop"),
            ],
        ]
    )
    loop = AgentLoop(
        llm_client=fake_llm,
        tool_registry=build_default_registry(),
        store=store,
    )

    events = [event async for event in loop.run_turn("Shanghai weather and 12*(3+4)")]

    tool_results = [e for e in events if isinstance(e, ToolResultEvent)]
    assert len(tool_results) == 2
    assert tool_results[0].name == "get_weather"
    assert json.loads(tool_results[1].result)["result"] == 84
    assert isinstance(events[-1], DoneEvent)


async def test_tool_exception_and_bad_args_backfilled_without_crashing_loop(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "chat.db")
    registry = build_default_registry()

    def exploding_tool(_args: EmptyArgs) -> str:
        raise RuntimeError("upstream weather API timed out")

    registry.register(
        Tool(
            name="exploding_tool",
            description="Always fails for testing.",
            handler=exploding_tool,
        )
    )

    fake_llm = FakeLLMClient(
        script=[
            [
                LLMStreamChunk(
                    tool_call_deltas=[
                        ToolCallDelta(index=0, id="call_err_1", name="exploding_tool", arguments="{}"),
                        ToolCallDelta(index=1, id="call_err_2", name="get_weather", arguments="{broken json"),
                        ToolCallDelta(index=2, id="call_err_3", name="nonexistent_tool", arguments="{}"),
                        ToolCallDelta(index=3, id="call_err_4", name="get_weather", arguments='{"city":"Beijing","extra":1}'),
                    ]
                ),
                LLMStreamChunk(finish_reason="tool_calls"),
            ],
            [
                LLMStreamChunk(
                    content_delta="Sorry, a tool failed, but I can still reply.",
                ),
                LLMStreamChunk(finish_reason="stop"),
            ],
        ]
    )
    loop = AgentLoop(llm_client=fake_llm, tool_registry=registry, store=store)

    events = [event async for event in loop.run_turn("tool error test")]

    tool_results = [e for e in events if isinstance(e, ToolResultEvent)]
    assert len(tool_results) == 4
    assert all(r.is_error for r in tool_results)
    assert "upstream weather API timed out" in tool_results[0].result
    assert "Invalid tool arguments" in tool_results[1].result
    assert "Unknown tool" in tool_results[2].result
    assert "Invalid tool arguments" in tool_results[3].result

    second_msgs: list[LLMMessage] = fake_llm.recorded_calls[1]["messages"]
    tool_msgs = [m for m in second_msgs if m.role == "tool"]
    assert [m.tool_call_id for m in tool_msgs] == [
        "call_err_1",
        "call_err_2",
        "call_err_3",
        "call_err_4",
    ]
    assert isinstance(events[-1], DoneEvent)

    session_id = events[0].session_id  # type: ignore[union-attr]
    saved_tool_rows = [m for m in store.get_messages(session_id) if m.role == "tool"]
    assert all(row.is_error for row in saved_tool_rows)


async def test_max_iterations_stops_infinite_tool_loop(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "chat.db")
    endless_tool_turn = [
        LLMStreamChunk(
            tool_call_deltas=[
                ToolCallDelta(index=0, id="call_loop", name="calculate", arguments='{"expression":"1+1"}'),
            ]
        ),
        LLMStreamChunk(finish_reason="tool_calls"),
    ]
    fake_llm = FakeLLMClient(script=[endless_tool_turn, endless_tool_turn, endless_tool_turn])
    loop = AgentLoop(
        llm_client=fake_llm,
        tool_registry=build_default_registry(),
        store=store,
        max_iterations=2,
    )

    events = [event async for event in loop.run_turn("infinite loop test")]

    assert len(fake_llm.recorded_calls) == 2
    assert isinstance(events[-1], ErrorEvent)
    assert events[-1].code == "max_iterations"


async def test_missing_api_key_emits_clear_error_event(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "chat.db")
    fake_llm = FakeLLMClient(script=[MissingAPIKeyError("DEEPSEEK_API_KEY is not set")])
    loop = AgentLoop(
        llm_client=fake_llm,
        tool_registry=ToolRegistry(),
        store=store,
    )

    events = [event async for event in loop.run_turn("hello")]

    assert isinstance(events[-1], ErrorEvent)
    assert events[-1].code == "missing_api_key"
    assert "DEEPSEEK_API_KEY" in events[-1].message


async def test_interleaved_thinking_backfills_reasoning_within_and_across_turns(
    tmp_path: Path,
) -> None:
    store = SQLiteSessionStore(tmp_path / "thinking.db")
    fake_llm = FakeLLMClient(
        script=[
            [
                LLMStreamChunk(reasoning_delta="Need Beijing weather first."),
                LLMStreamChunk(
                    tool_call_deltas=[
                        ToolCallDelta(
                            index=0,
                            id="call_w1",
                            name="get_weather",
                            arguments='{"city":"Beijing"}',
                        ),
                    ]
                ),
                LLMStreamChunk(finish_reason="tool_calls"),
            ],
            [
                LLMStreamChunk(reasoning_delta="Got 6°C, share concisely."),
                LLMStreamChunk(content_delta="Beijing is 6°C."),
                LLMStreamChunk(finish_reason="stop"),
            ],
            [
                LLMStreamChunk(reasoning_delta="User asked a follow-up."),
                LLMStreamChunk(content_delta="Wear a warm coat."),
                LLMStreamChunk(finish_reason="stop"),
            ],
        ]
    )
    loop = AgentLoop(
        llm_client=fake_llm,
        tool_registry=build_default_registry(),
        store=store,
    )

    turn1_events = [event async for event in loop.run_turn("Beijing weather?")]
    assert [e.event_type for e in turn1_events] == [
        "session",
        "thinking",
        "tool_call",
        "tool_result",
        "thinking",
        "token",
        "done",
    ]
    assert [e.delta for e in turn1_events if isinstance(e, ThinkingEvent)] == [
        "Need Beijing weather first.",
        "Got 6°C, share concisely.",
    ]

    iter2_msgs: list[LLMMessage] = fake_llm.recorded_calls[1]["messages"]
    assert iter2_msgs[2].role == "assistant"
    assert iter2_msgs[2].reasoning == "Need Beijing weather first."

    session_id = turn1_events[0].session_id  # type: ignore[union-attr]
    turn2_events = [
        event async for event in loop.run_turn("What should I wear?", session_id=session_id)
    ]
    assert isinstance(turn2_events[-1], DoneEvent)

    turn2_msgs: list[LLMMessage] = fake_llm.recorded_calls[2]["messages"]
    assistant_msgs = [m for m in turn2_msgs if m.role == "assistant"]
    assert [m.reasoning for m in assistant_msgs] == [
        "Need Beijing weather first.",
        "Got 6°C, share concisely.",
    ]


def test_deepseek_formatter_backfills_empty_reasoning_for_legacy_assistant_when_tools_present() -> None:
    messages = [
        LLMMessage(role="user", content="hi"),
        LLMMessage(role="assistant", content="hello!", reasoning=None),
        LLMMessage(
            role="assistant",
            content="",
            reasoning="checking",
            tool_calls=(ToolCall(id="c1", name="get_weather", arguments='{"city":"Beijing"}'),),
        ),
        LLMMessage(role="tool", tool_call_id="c1", name="get_weather", content='{"temp":6}'),
    ]

    with_tools = format_messages_for_deepseek(messages, has_tools=True)
    assert with_tools[1]["reasoning_content"] == ""
    assert with_tools[2]["reasoning_content"] == "checking"
    assert with_tools[2]["tool_calls"][0]["function"]["name"] == "get_weather"
    assert with_tools[3]["tool_call_id"] == "c1"

    without_tools = format_messages_for_deepseek(messages[:2], has_tools=False)
    assert "reasoning_content" not in without_tools[1]


def test_default_registry_generates_strict_openai_schemas() -> None:
    tools = build_default_registry().openai_tools()
    by_name = {t["function"]["name"]: t["function"]["parameters"] for t in tools}

    assert set(by_name) == {"get_weather", "calculate"}
    assert by_name["get_weather"]["required"] == ["city"]
    assert by_name["get_weather"]["additionalProperties"] is False
    assert by_name["get_weather"]["properties"]["unit"]["enum"] == ["celsius", "fahrenheit"]
    assert by_name["calculate"]["required"] == ["expression"]


async def test_deepseek_client_sends_thinking_params_and_extracts_reasoning_delta() -> None:
    captured_kwargs: dict[str, object] = {}

    async def fake_stream():
        yield SimpleNamespace(
            choices=[
                SimpleNamespace(
                    delta=SimpleNamespace(
                        content=None,
                        reasoning_content="Step 1: check weather",
                        tool_calls=None,
                    ),
                    finish_reason=None,
                )
            ]
        )
        yield SimpleNamespace(
            choices=[
                SimpleNamespace(
                    delta=SimpleNamespace(
                        content="It is sunny.",
                        reasoning_content=None,
                        tool_calls=None,
                    ),
                    finish_reason="stop",
                )
            ]
        )

    async def fake_create(**kwargs: object):
        captured_kwargs.update(kwargs)
        return fake_stream()

    client = DeepSeekLLMClient(api_key="test-key")
    client._client = SimpleNamespace(
        chat=SimpleNamespace(completions=SimpleNamespace(create=fake_create))
    )  # type: ignore[assignment]

    chunks = [
        c
        async for c in client.stream_chat(
            messages=[LLMMessage(role="user", content="hi")],
            tools=[],
        )
    ]
    assert captured_kwargs["model"] == "deepseek-flash"
    assert captured_kwargs["extra_body"] == {"thinking": {"type": "enabled"}}
    assert captured_kwargs["reasoning_effort"] == "high"
    assert captured_kwargs["messages"] == [{"role": "user", "content": "hi"}]
    assert chunks[0].reasoning_delta == "Step 1: check weather"
    assert chunks[0].content_delta is None
    assert chunks[1].content_delta == "It is sunny."
    assert chunks[1].finish_reason == "stop"

    # Per-request override: disabling thinking omits reasoning_effort.
    captured_kwargs.clear()
    _ = [
        c
        async for c in client.stream_chat(
            messages=[LLMMessage(role="user", content="hi")],
            tools=[],
            thinking_enabled=False,
            reasoning_effort="max",
        )
    ]
    assert captured_kwargs["extra_body"] == {"thinking": {"type": "disabled"}}
    assert "reasoning_effort" not in captured_kwargs

    # Per-request override: switch effort to max.
    captured_kwargs.clear()
    _ = [
        c
        async for c in client.stream_chat(
            messages=[LLMMessage(role="user", content="hi")],
            tools=[],
            thinking_enabled=True,
            reasoning_effort="max",
        )
    ]
    assert captured_kwargs["extra_body"] == {"thinking": {"type": "enabled"}}
    assert captured_kwargs["reasoning_effort"] == "max"


async def test_per_session_lock_serializes_same_session_and_allows_parallel_sessions(
    tmp_path: Path,
) -> None:
    import asyncio
    from collections.abc import AsyncIterator

    store = SQLiteSessionStore(tmp_path / "locks.db")
    s1 = store.create_session(title="Shared")
    s2 = store.create_session(title="Other")

    s1_turn1_in_tool = asyncio.Event()
    release_s1_turn1 = asyncio.Event()
    s2_started = asyncio.Event()

    async def gated_tool(_args: EmptyArgs) -> str:
        s1_turn1_in_tool.set()
        await release_s1_turn1.wait()
        return "done"

    registry = ToolRegistry()
    registry.register(Tool(name="gated_tool", description="Pauses until released.", handler=gated_tool))

    class MultiSessionLLM:
        async def stream_chat(
            self,
            messages: list[LLMMessage],
            tools: list[dict[str, Any]],
            *,
            thinking_enabled: bool | None = None,
            reasoning_effort: str | None = None,
        ) -> AsyncIterator[LLMStreamChunk]:
            last = messages[-1]
            if last.role == "user" and last.content == "turn1":
                yield LLMStreamChunk(
                    tool_call_deltas=[ToolCallDelta(index=0, id="c1", name="gated_tool", arguments="{}")]
                )
                yield LLMStreamChunk(finish_reason="tool_calls")
            elif last.role == "tool":
                yield LLMStreamChunk(content_delta="reply1")
                yield LLMStreamChunk(finish_reason="stop")
            elif last.role == "user" and last.content == "turn2":
                yield LLMStreamChunk(content_delta="reply2")
                yield LLMStreamChunk(finish_reason="stop")
            else:
                s2_started.set()
                yield LLMStreamChunk(content_delta="other_session_reply")
                yield LLMStreamChunk(finish_reason="stop")

    loop = AgentLoop(llm_client=MultiSessionLLM(), tool_registry=registry, store=store)

    async def collect(msg: str, sid: str) -> list[object]:
        return [ev async for ev in loop.run_turn(msg, session_id=sid)]

    t1 = asyncio.create_task(collect("turn1", s1.id))
    await asyncio.wait_for(s1_turn1_in_tool.wait(), timeout=2.0)

    # Start a second turn on the SAME session and a turn on a DIFFERENT session while t1 is mid-tool.
    t2_same = asyncio.create_task(collect("turn2", s1.id))
    t3_other = asyncio.create_task(collect("other", s2.id))

    # Different session must NOT be blocked by s1's lock.
    await asyncio.wait_for(s2_started.wait(), timeout=2.0)
    await asyncio.wait_for(t3_other, timeout=2.0)
    assert not t2_same.done()

    release_s1_turn1.set()
    await asyncio.wait_for(asyncio.gather(t1, t2_same), timeout=2.0)

    # Strict non-interleaved sequence in SQLite for s1 and zero leaked locks.
    roles = [m.role for m in store.get_messages(s1.id)]
    assert roles == ["user", "assistant", "tool", "assistant", "user", "assistant"]
    assert loop._session_locks.active_lock_count == 0


async def test_parallel_tool_execution_timeout_and_truncation(tmp_path: Path) -> None:
    import asyncio
    import time

    store = SQLiteSessionStore(tmp_path / "parallel.db")
    registry = ToolRegistry(default_timeout_seconds=0.15, max_output_chars=40)

    async def slow_ok(_args: EmptyArgs) -> str:
        await asyncio.sleep(0.06)
        return "x" * 100

    def slow_sync_hang(_args: EmptyArgs) -> str:
        time.sleep(0.3)
        return "never"

    registry.register(Tool(name="slow_a", description="Slow tool A", handler=slow_ok))
    registry.register(Tool(name="slow_b", description="Slow tool B", handler=slow_ok))
    registry.register(Tool(name="hang", description="Times out", handler=slow_sync_hang))

    fake_llm = FakeLLMClient(
        script=[
            [
                LLMStreamChunk(
                    tool_call_deltas=[
                        ToolCallDelta(index=0, id="tc_a", name="slow_a", arguments="{}"),
                        ToolCallDelta(index=1, id="tc_b", name="slow_b", arguments="{}"),
                    ]
                ),
                LLMStreamChunk(finish_reason="tool_calls"),
            ],
            [LLMStreamChunk(content_delta="All done."), LLMStreamChunk(finish_reason="stop")],
        ]
    )
    loop = AgentLoop(llm_client=fake_llm, tool_registry=registry, store=store)

    t0 = time.monotonic()
    events = [ev async for ev in loop.run_turn("run parallel")]
    elapsed = time.monotonic() - t0

    results = [ev for ev in events if isinstance(ev, ToolResultEvent)]
    assert [r.id for r in results] == ["tc_a", "tc_b"]
    # Ran concurrently (2 * 0.06s sequential would be >= 0.12s).
    assert elapsed < 0.115
    assert all(len(r.result) <= 40 and r.result.endswith("… [truncated]") for r in results)

    timeout_res = await registry.execute("hang", "{}")
    assert timeout_res.is_error is True
    assert "timed out" in timeout_res.output


async def test_cancellation_mid_text_persists_partial_and_mid_tool_avoids_orphan_rows(
    tmp_path: Path,
) -> None:
    import asyncio

    store = SQLiteSessionStore(tmp_path / "cancel.db")

    # 1. Cancel mid-text stream -> stops early, no DoneEvent, partial text persisted.
    seen_chunks = 0

    async def cancel_after_first() -> bool:
        return seen_chunks >= 1

    class MultiChunkLLM:
        async def stream_chat(self, messages, tools, *, thinking_enabled=None, reasoning_effort=None):
            nonlocal seen_chunks
            for token in ["Hello ", "world ", "never sent"]:
                yield LLMStreamChunk(content_delta=token)
                seen_chunks += 1
            yield LLMStreamChunk(finish_reason="stop")

    loop = AgentLoop(llm_client=MultiChunkLLM(), tool_registry=ToolRegistry(), store=store)
    events = [ev async for ev in loop.run_turn("say hi", is_cancelled=cancel_after_first)]
    sid = events[0].session_id  # type: ignore[union-attr]
    assert not any(isinstance(e, DoneEvent) for e in events)
    assert [e.delta for e in events if isinstance(e, TokenEvent)] == ["Hello "]
    saved = store.get_messages(sid)
    assert [(m.role, m.content) for m in saved] == [("user", "say hi"), ("assistant", "Hello ")]

    # 2. Cancel during tool execution -> no orphaned assistant(tool_calls) row in SQLite.
    cancel_flag = False

    async def trigger_cancel_tool(_args: EmptyArgs) -> str:
        nonlocal cancel_flag
        await asyncio.sleep(0.01)
        cancel_flag = True
        return "tool output"

    registry = ToolRegistry()
    registry.register(Tool(name="cancel_tool", description="Cancels turn", handler=trigger_cancel_tool))

    fake_llm = FakeLLMClient(
        script=[
            [
                LLMStreamChunk(
                    tool_call_deltas=[ToolCallDelta(index=0, id="tc_c", name="cancel_tool", arguments="{}")]
                ),
                LLMStreamChunk(finish_reason="tool_calls"),
            ]
        ]
    )
    loop2 = AgentLoop(llm_client=fake_llm, tool_registry=registry, store=store)
    s_tool = store.create_session(title="Cancel tool")

    async def check_cancel() -> bool:
        return cancel_flag

    tool_events = [
        ev async for ev in loop2.run_turn("run tool", session_id=s_tool.id, is_cancelled=check_cancel)
    ]
    assert any(isinstance(e, ToolCallEvent) for e in tool_events)
    assert not any(isinstance(e, DoneEvent) for e in tool_events)
    # Only the user message should remain; no orphaned assistant(tool_calls) row.
    assert [m.role for m in store.get_messages(s_tool.id)] == ["user"]


async def test_cancelled_reasoning_only_partial_survives_reload_but_stays_out_of_model_context(
    tmp_path: Path,
) -> None:
    store = SQLiteSessionStore(tmp_path / "cancel_think.db")
    seen_chunks = 0

    async def cancel_after_first_reasoning_chunk() -> bool:
        return seen_chunks >= 1

    class ReasoningOnlyLLM:
        async def stream_chat(self, messages, tools, *, thinking_enabled=None, reasoning_effort=None):
            nonlocal seen_chunks
            for token in ["Weigh the options. ", "Then answer."]:
                yield LLMStreamChunk(reasoning_delta=token)
                seen_chunks += 1
            yield LLMStreamChunk(content_delta="never sent")
            yield LLMStreamChunk(finish_reason="stop")

    loop = AgentLoop(llm_client=ReasoningOnlyLLM(), tool_registry=ToolRegistry(), store=store)
    events = [
        ev
        async for ev in loop.run_turn(
            "think it through", is_cancelled=cancel_after_first_reasoning_chunk
        )
    ]
    sid = events[0].session_id  # type: ignore[union-attr]
    assert not any(isinstance(e, DoneEvent) for e in events)

    # The thinking that streamed before cancellation is stored for display.
    saved = store.get_messages(sid)
    assert [(m.role, m.content, m.reasoning_content, m.is_cancelled) for m in saved] == [
        ("user", "think it through", None, False),
        ("assistant", "", "Weigh the options. ", True),
    ]

    # Reloaded history renders it as a thinking block with no answer text.
    timeline = build_timeline_messages(saved)
    assert [m["role"] for m in timeline] == ["user", "assistant"]
    assert timeline[1]["cancelled"] is True
    assert [b["type"] for b in timeline[1]["blocks"]] == ["thinking"]
    assert timeline[1]["blocks"][0]["content"] == "Weigh the options. "

    # A follow-up turn must not send that answer-less assistant row to the provider.
    follow = FakeLLMClient(
        script=[[LLMStreamChunk(content_delta="ok"), LLMStreamChunk(finish_reason="stop")]]
    )
    loop2 = AgentLoop(llm_client=follow, tool_registry=ToolRegistry(), store=store)
    _ = [ev async for ev in loop2.run_turn("continue", session_id=sid)]
    sent: list[LLMMessage] = follow.recorded_calls[0]["messages"]
    assert [m.role for m in sent] == ["system", "user", "user"]
    assert sent[1].content == "think it through"
    assert sent[2].content == "continue"

