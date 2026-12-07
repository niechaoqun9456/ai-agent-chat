"""Agent while 循环单元测试：覆盖正常回复、工具调用、异常回填、死循环保护与鉴权错误。"""

from __future__ import annotations

import json
from pathlib import Path

from app.agent.events import (
    DoneEvent,
    ErrorEvent,
    SessionEvent,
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
                LLMStreamChunk(content_delta="你好，"),
                LLMStreamChunk(content_delta="我是助手。"),
                LLMStreamChunk(finish_reason="stop"),
            ]
        ]
    )
    loop = AgentLoop(
        llm_client=fake_llm,
        tool_registry=build_default_registry(),
        store=store,
    )

    events = [event async for event in loop.run_turn("你好")]

    assert isinstance(events[0], SessionEvent)
    assert [e.delta for e in events if isinstance(e, TokenEvent)] == ["你好，", "我是助手。"]
    done = events[-1]
    assert isinstance(done, DoneEvent)
    assert done.finish_reason == "stop"
    assert done.iterations == 1

    # 验证历史持久化
    saved = store.get_messages(done.session_id)
    assert [(m.role, m.content) for m in saved] == [
        ("user", "你好"),
        ("assistant", "你好，我是助手。"),
    ]


async def test_tool_call_streaming_delta_backfill_and_second_turn(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "chat.db")
    # 第一轮：模拟 OpenAI 流式拆片推送 tool_calls；第二轮：拿到天气结果后输出最终回复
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
                        ToolCallDelta(index=0, arguments='ty": "北京"}'),
                    ]
                ),
                LLMStreamChunk(finish_reason="tool_calls"),
            ],
            [
                LLMStreamChunk(content_delta="北京目前 6°C，"),
                LLMStreamChunk(content_delta="晴朗微风。"),
                LLMStreamChunk(finish_reason="stop"),
            ],
        ]
    )
    loop = AgentLoop(
        llm_client=fake_llm,
        tool_registry=build_default_registry(),
        store=store,
    )

    events = [event async for event in loop.run_turn("北京今天天气怎么样？")]

    tool_calls = [e for e in events if isinstance(e, ToolCallEvent)]
    tool_results = [e for e in events if isinstance(e, ToolResultEvent)]
    tokens = [e.delta for e in events if isinstance(e, TokenEvent)]
    done = events[-1]

    assert len(tool_calls) == 1
    assert tool_calls[0].id == "call_weather_1"
    assert tool_calls[0].name == "get_weather"
    assert json.loads(tool_calls[0].arguments) == {"city": "北京"}

    assert len(tool_results) == 1
    assert tool_results[0].is_error is False
    parsed_result = json.loads(tool_results[0].result)
    assert parsed_result["city"] == "北京"
    assert parsed_result["temperature"] == 6

    assert "".join(tokens) == "北京目前 6°C，晴朗微风。"
    assert isinstance(done, DoneEvent)
    assert done.iterations == 2

    # 核心断言：第二轮传给 LLM 的 messages 必须包含完整的 assistant(tool_calls) -> tool 回填链路
    assert len(fake_llm.recorded_calls) == 2
    second_call_messages = fake_llm.recorded_calls[1]["messages"]
    assert [m["role"] for m in second_call_messages] == ["system", "user", "assistant", "tool"]
    assert second_call_messages[2]["tool_calls"][0]["id"] == "call_weather_1"
    assert second_call_messages[3]["tool_call_id"] == "call_weather_1"
    assert "北京" in second_call_messages[3]["content"]


async def test_parallel_tool_calls_merged_by_index(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "chat.db")
    fake_llm = FakeLLMClient(
        script=[
            [
                LLMStreamChunk(
                    tool_call_deltas=[
                        ToolCallDelta(index=0, id="call_0", name="get_weather", arguments='{"city":"上海"}'),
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
                LLMStreamChunk(content_delta="上海 14°C，算式结果是 84。"),
                LLMStreamChunk(finish_reason="stop"),
            ],
        ]
    )
    loop = AgentLoop(
        llm_client=fake_llm,
        tool_registry=build_default_registry(),
        store=store,
    )

    events = [event async for event in loop.run_turn("查上海天气并算 12*(3+4)")]

    tool_results = [e for e in events if isinstance(e, ToolResultEvent)]
    assert len(tool_results) == 2
    assert tool_results[0].name == "get_weather"
    assert json.loads(tool_results[1].result)["result"] == 84
    assert isinstance(events[-1], DoneEvent)


async def test_tool_exception_and_bad_args_backfilled_without_crashing_loop(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "chat.db")
    registry = build_default_registry()

    def exploding_tool() -> str:
        raise RuntimeError("上游气象接口超时")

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
                LLMStreamChunk(content_delta="抱歉，工具调用遇到了一点问题，但我依然可以回答你。"),
                LLMStreamChunk(finish_reason="stop"),
            ],
        ]
    )
    loop = AgentLoop(llm_client=fake_llm, tool_registry=registry, store=store)

    events = [event async for event in loop.run_turn("测试工具异常")]

    tool_results = [e for e in events if isinstance(e, ToolResultEvent)]
    assert len(tool_results) == 3
    assert all(r.is_error for r in tool_results)
    assert "上游气象接口超时" in tool_results[0].result
    assert "Invalid tool arguments" in tool_results[1].result
    assert "Unknown tool" in tool_results[2].result

    # 三条错误结果都作为 role="tool" 回填给了第二轮模型，模型正常收尾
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

    events = [event async for event in loop.run_turn("死循环测试")]

    assert len(fake_llm.recorded_calls) == 2
    assert isinstance(events[-1], ErrorEvent)
    assert events[-1].code == "max_iterations"


async def test_missing_api_key_emits_clear_error_event(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "chat.db")
    fake_llm = FakeLLMClient(script=[MissingAPIKeyError("未配置 DEEPSEEK_API_KEY")])
    loop = AgentLoop(
        llm_client=fake_llm,
        tool_registry=ToolRegistry(),
        store=store,
    )

    events = [event async for event in loop.run_turn("你好")]

    assert isinstance(events[-1], ErrorEvent)
    assert events[-1].code == "missing_api_key"
    assert "DEEPSEEK_API_KEY" in events[-1].message
