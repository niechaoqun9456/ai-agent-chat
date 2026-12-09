"""测试用 FakeLLMClient：按剧本逐轮返回流式分片或抛错，并记录每次收到的消息快照。"""

from __future__ import annotations

import copy
from collections.abc import AsyncIterator
from typing import Any

from app.llm.client import LLMStreamChunk


class FakeLLMClient:
    """可编程的假 LLM，用于确定性地覆盖 Agent 循环的所有分支。"""

    def __init__(self, script: list[list[LLMStreamChunk] | Exception]) -> None:
        self._script = list(script)
        self.recorded_calls: list[dict[str, Any]] = []

    async def stream_chat(
        self,
        messages: list[dict[str, Any]],
        tools: list[dict[str, Any]],
        *,
        thinking_enabled: bool | None = None,
        reasoning_effort: str | None = None,
    ) -> AsyncIterator[LLMStreamChunk]:
        # 深拷贝保存每一轮传给模型的上下文，方便测试断言 tool 结果是否准确回填
        self.recorded_calls.append(
            {
                "messages": copy.deepcopy(messages),
                "tools": copy.deepcopy(tools),
                "thinking_enabled": thinking_enabled,
                "reasoning_effort": reasoning_effort,
            }
        )
        if not self._script:
            raise AssertionError("FakeLLMClient script exhausted; unexpected extra LLM call.")

        turn = self._script.pop(0)
        if isinstance(turn, Exception):
            raise turn

        for chunk in turn:
            yield chunk
