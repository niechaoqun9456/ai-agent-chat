"""LLM 客户端抽象层。

为什么要单独抽象 LLMClient Protocol？
1. 解耦 Agent 循环与具体模型厂商 SDK（今天接 DeepSeek，明天换 OpenAI / 本地 vLLM 只需换实现）。
2. 让单测变得简单且确定：测试时注入 FakeLLMClient 按剧本返回 tool_calls 和文本，
   无需真实网络请求，也不用花钱或依赖环境变量。
"""

from __future__ import annotations

from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from typing import Any, Protocol


class LLMError(Exception):
    """LLM 调用失败的基类异常。"""

    code: str = "llm_error"


class MissingAPIKeyError(LLMError):
    """未配置 API key 却尝试真实调用模型时抛出。"""

    code: str = "missing_api_key"


@dataclass(frozen=True)
class ToolCallDelta:
    """流式响应中单个 tool_call 的增量片段。

    OpenAI / DeepSeek 在 stream=True 时不会一次性返回完整的 tool_call，
    而是按 index 分片推送：第一片通常带 id 和 name，后续分片逐步拼接 arguments 字符串。
    """

    index: int
    id: str | None = None
    name: str | None = None
    arguments: str = ""


@dataclass(frozen=True)
class LLMStreamChunk:
    """统一后的单次流式增量，屏蔽底层 SDK 的嵌套字段结构。"""

    content_delta: str | None = None
    reasoning_delta: str | None = None
    tool_call_deltas: list[ToolCallDelta] = field(default_factory=list)
    finish_reason: str | None = None


class LLMClient(Protocol):
    """Agent 循环依赖的最小 LLM 接口。"""

    def stream_chat(
        self,
        messages: list[dict[str, Any]],
        tools: list[dict[str, Any]],
        *,
        thinking_enabled: bool | None = None,
        reasoning_effort: str | None = None,
    ) -> AsyncIterator[LLMStreamChunk]:
        """以流式方式请求一次模型补全，逐片产出文本或 tool_call 增量。"""
        ...
