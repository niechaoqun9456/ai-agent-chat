"""工具 Schema 定义（OpenAI Function Calling 格式）。

为什么要把 Schema 和执行逻辑分开？
- Schema 是给 LLM 看的“说明书”：描述工具用途、参数名、类型与必填项；
- 执行逻辑是给后端跑的 Python 函数，可能依赖数据库/外部 API；
拆分后，优化 Prompt/Schema 不会误改业务逻辑，新增工具也只需两步：
1. 在这里追加一份 schema；
2. 在 handlers.py 实现同名函数并在 registry.py 注册。
"""

from __future__ import annotations

from typing import Any

GET_WEATHER_SCHEMA: dict[str, Any] = {
    "type": "function",
    "function": {
        "name": "get_weather",
        "description": "查询指定城市的当前天气信息（Mock 示例工具，适合演示 tool calling）。",
        "parameters": {
            "type": "object",
            "properties": {
                "city": {
                    "type": "string",
                    "description": "城市名称，例如 北京、上海、Shanghai、Tokyo。",
                },
                "unit": {
                    "type": "string",
                    "enum": ["celsius", "fahrenheit"],
                    "description": "温度单位，默认 celsius（摄氏度）。",
                },
            },
            "required": ["city"],
            "additionalProperties": False,
        },
    },
}

CALCULATE_SCHEMA: dict[str, Any] = {
    "type": "function",
    "function": {
        "name": "calculate",
        "description": "精确计算基础算术表达式，支持 +、-、*、/、** 和括号。涉及精确计算时应优先调用。",
        "parameters": {
            "type": "object",
            "properties": {
                "expression": {
                    "type": "string",
                    "description": "待计算的数学表达式，例如 '(12 + 8) * 3.5'。",
                },
            },
            "required": ["expression"],
            "additionalProperties": False,
        },
    },
}

DEFAULT_TOOL_SCHEMAS: list[dict[str, Any]] = [
    GET_WEATHER_SCHEMA,
    CALCULATE_SCHEMA,
]
