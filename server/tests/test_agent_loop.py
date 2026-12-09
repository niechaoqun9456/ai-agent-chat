"""Agent loop unit tests: direct reply, tools, error backfill, max iterations, auth errors."""

from __future__ import annotations

import json
from pathlib import Path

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
from app.llm.client import LLMStreamChunk, MissingAPIKeyError, ToolCallDelta
from app.storage.sqlite_store import SQLiteSessionStore
from app.tools.registry import ToolRegistry, build_default_registry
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
    second_call_messages = fake_llm.recorded_calls[1]["messages"]
    assert [m["role"] for m in second_call_messages] == ["system", "user", "assistant", "tool"]
    assert second_call_messages[2]["tool_calls"][0]["id"] == "call_weather_1"
    assert second_call_messages[3]["tool_call_id"] == "call_weather_1"
    assert "Beijing" in second_call_messages[3]["content"]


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

    def exploding_tool() -> str:
        raise RuntimeError("upstream weather API timed out")

    registry.register(
        {
            "type": "function",
            "function": {
                "name": "exploding_tool",
                "description": "Always fails for testing.",
                "parameters": {"type": "object", "properties": {}},
            },
        },
        exploding_tool,
    )

    fake_llm = FakeLLMClient(
        script=[
            [
                LLMStreamChunk(
                    tool_call_deltas=[
                        ToolCallDelta(index=0, id="call_err_1", name="exploding_tool", arguments="{}"),
                        ToolCallDelta(index=1, id="call_err_2", name="get_weather", arguments="{broken json"),
                        ToolCallDelta(index=2, id="call_err_3", name="nonexistent_tool", arguments="{}"),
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
    assert len(tool_results) == 3
    assert all(r.is_error for r in tool_results)
    assert "upstream weather API timed out" in tool_results[0].result
    assert "Invalid tool arguments" in tool_results[1].result
    assert "Unknown tool" in tool_results[2].result

    second_msgs = fake_llm.recorded_calls[1]["messages"]
    tool_msgs = [m for m in second_msgs if m["role"] == "tool"]
    assert [m["tool_call_id"] for m in tool_msgs] == ["call_err_1", "call_err_2", "call_err_3"]
    assert isinstance(events[-1], DoneEvent)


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
            # Turn 1, iter 1: thinking -> tool call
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
            # Turn 1, iter 2: thinking -> final answer
            [
                LLMStreamChunk(reasoning_delta="Got 6°C, share concisely."),
                LLMStreamChunk(content_delta="Beijing is 6°C."),
                LLMStreamChunk(finish_reason="stop"),
            ],
            # Turn 2: direct answer, must receive Turn 1's reasoning_content on BOTH assistant msgs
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

    # Within Turn 1, iter 2 received iter 1's reasoning_content
    iter2_msgs = fake_llm.recorded_calls[1]["messages"]
    assert iter2_msgs[2]["role"] == "assistant"
    assert iter2_msgs[2]["reasoning_content"] == "Need Beijing weather first."

    session_id = turn1_events[0].session_id  # type: ignore[union-attr]
    turn2_events = [
        event async for event in loop.run_turn("What should I wear?", session_id=session_id)
    ]
    assert isinstance(turn2_events[-1], DoneEvent)

    # Turn 2 received reasoning_content on BOTH tool-calling and final assistant messages from Turn 1
    turn2_msgs = fake_llm.recorded_calls[2]["messages"]
    assistant_msgs = [m for m in turn2_msgs if m["role"] == "assistant"]
    assert [m["reasoning_content"] for m in assistant_msgs] == [
        "Need Beijing weather first.",
        "Got 6°C, share concisely.",
    ]


async def test_legacy_session_without_reasoning_backfills_empty_string_when_tools_present(
    tmp_path: Path,
) -> None:
    store = SQLiteSessionStore(tmp_path / "legacy.db")
    session = store.create_session(title="Legacy")
    store.append_message(session.id, role="user", content="hi")
    # Simulate a legacy row where reasoning_content was NULL
    store.append_message(session.id, role="assistant", content="hello!", reasoning_content=None)

    fake_llm = FakeLLMClient(
        script=[
            [
                LLMStreamChunk(reasoning_delta="Replying to follow-up."),
                LLMStreamChunk(content_delta="Still here!"),
                LLMStreamChunk(finish_reason="stop"),
            ]
        ]
    )
    loop = AgentLoop(
        llm_client=fake_llm,
        tool_registry=build_default_registry(),
        store=store,
    )

    events = [event async for event in loop.run_turn("still there?", session_id=session.id)]
    assert isinstance(events[-1], DoneEvent)

    sent_assistant = [
        m for m in fake_llm.recorded_calls[0]["messages"] if m["role"] == "assistant"
    ]
    assert sent_assistant[0]["reasoning_content"] == ""


async def test_deepseek_client_sends_thinking_params_and_extracts_reasoning_delta() -> None:
    from types import SimpleNamespace

    from app.llm.deepseek import DeepSeekLLMClient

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

    client = DeepSeekLLMClient(api_key="sk-test")
    client._client = SimpleNamespace(
        chat=SimpleNamespace(completions=SimpleNamespace(create=fake_create))
    )  # type: ignore[assignment]

    chunks = [c async for c in client.stream_chat(messages=[{"role": "user", "content": "hi"}], tools=[])]
    assert captured_kwargs["model"] == "deepseek-flash"
    assert captured_kwargs["extra_body"] == {"thinking": {"type": "enabled"}}
    assert captured_kwargs["reasoning_effort"] == "high"
    assert chunks[0].reasoning_delta == "Step 1: check weather"
    assert chunks[0].content_delta is None
    assert chunks[1].content_delta == "It is sunny."
    assert chunks[1].finish_reason == "stop"

    # Per-request override: disable thinking should omit reasoning_effort
    captured_kwargs.clear()
    _ = [
        c
        async for c in client.stream_chat(
            messages=[{"role": "user", "content": "hi"}],
            tools=[],
            thinking_enabled=False,
            reasoning_effort="max",
        )
    ]
    assert captured_kwargs["extra_body"] == {"thinking": {"type": "disabled"}}
    assert "reasoning_effort" not in captured_kwargs

    # Per-request override: switch effort to max
    captured_kwargs.clear()
    _ = [
        c
        async for c in client.stream_chat(
            messages=[{"role": "user", "content": "hi"}],
            tools=[],
            thinking_enabled=True,
            reasoning_effort="max",
        )
    ]
    assert captured_kwargs["extra_body"] == {"thinking": {"type": "enabled"}}
    assert captured_kwargs["reasoning_effort"] == "max"