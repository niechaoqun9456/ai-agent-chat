"""工具注册表：把 Schema 与执行函数绑定，并统一处理参数解析与异常捕获。"""

from __future__ import annotations

import inspect
import json
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any

from app.tools.handlers import calculate, get_weather
from app.tools.schemas import CALCULATE_SCHEMA, GET_WEATHER_SCHEMA

ToolHandler = Callable[..., Any]


@dataclass(frozen=True)
class ToolExecutionResult:
    """单次工具调用的标准化结果。"""

    output: str
    is_error: bool


class ToolRegistry:
    """管理全部可用工具，对外暴露 OpenAI tools 列表与安全执行入口。"""

    def __init__(self) -> None:
        self._schemas: dict[str, dict[str, Any]] = {}
        self._handlers: dict[str, ToolHandler] = {}

    def register(self, schema: dict[str, Any], handler: ToolHandler) -> None:
        name = schema["function"]["name"]
        self._schemas[name] = schema
        self._handlers[name] = handler

    def openai_tools(self) -> list[dict[str, Any]]:
        """返回直接传给 OpenAI / DeepSeek `tools=` 参数的 schema 列表。"""
        return list(self._schemas.values())

    async def execute(self, name: str, raw_arguments: str) -> ToolExecutionResult:
        """执行指定工具。

        核心设计：工具执行失败时**不要把异常抛出去中断整个 Agent 循环**，
        而是把错误信息包装成 JSON 字符串回填给模型（role="tool"），
        这样模型能知道调用出了什么错，可以修正参数重试或礼貌告知用户。
        """
        handler = self._handlers.get(name)
        if handler is None:
            return ToolExecutionResult(
                output=json.dumps({"error": f"Unknown tool: {name}"}, ensure_ascii=False),
                is_error=True,
            )

        try:
            args = json.loads(raw_arguments) if raw_arguments.strip() else {}
            if not isinstance(args, dict):
                raise ValueError("Tool arguments must be a JSON object")
        except (json.JSONDecodeError, ValueError) as exc:
            return ToolExecutionResult(
                output=json.dumps(
                    {"error": f"Invalid tool arguments: {exc}"},
                    ensure_ascii=False,
                ),
                is_error=True,
            )

        try:
            result = handler(**args)
            if inspect.isawaitable(result):
                result = await result
        except Exception as exc:  # noqa: BLE001 — 工具内部任意异常都应转成错误结果回填给模型
            return ToolExecutionResult(
                output=json.dumps(
                    {"error": f"Tool '{name}' failed: {exc}"},
                    ensure_ascii=False,
                ),
                is_error=True,
            )

        if isinstance(result, str):
            serialized = result
        else:
            serialized = json.dumps(result, ensure_ascii=False)
        return ToolExecutionResult(output=serialized, is_error=False)


def build_default_registry() -> ToolRegistry:
    registry = ToolRegistry()
    registry.register(GET_WEATHER_SCHEMA, get_weather)
    registry.register(CALCULATE_SCHEMA, calculate)
    return registry
