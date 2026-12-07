"""工具执行逻辑（与 schemas.py 分离）。"""

from __future__ import annotations

import ast
import operator
from typing import Any

# 预置部分城市的模拟天气数据，方便本地离线学习与演示
_MOCK_WEATHER_DATA: dict[str, dict[str, Any]] = {
    "beijing": {"city": "北京", "temp_c": 6, "condition": "晴朗微风", "humidity": 32},
    "北京": {"city": "北京", "temp_c": 6, "condition": "晴朗微风", "humidity": 32},
    "shanghai": {"city": "上海", "temp_c": 14, "condition": "多云", "humidity": 65},
    "上海": {"city": "上海", "temp_c": 14, "condition": "多云", "humidity": 65},
    "shenzhen": {"city": "深圳", "temp_c": 22, "condition": "晴间多云", "humidity": 70},
    "深圳": {"city": "深圳", "temp_c": 22, "condition": "晴间多云", "humidity": 70},
    "hangzhou": {"city": "杭州", "temp_c": 13, "condition": "小雨", "humidity": 80},
    "杭州": {"city": "杭州", "temp_c": 13, "condition": "小雨", "humidity": 80},
    "tokyo": {"city": "Tokyo", "temp_c": 11, "condition": "Clear", "humidity": 48},
    "东京": {"city": "东京", "temp_c": 11, "condition": "晴", "humidity": 48},
    "san francisco": {"city": "San Francisco", "temp_c": 15, "condition": "Foggy", "humidity": 76},
}


def get_weather(city: str, unit: str = "celsius") -> dict[str, Any]:
    """查询模拟天气数据。"""
    normalized = city.strip().lower()
    if not normalized:
        raise ValueError("city 不能为空")
    if unit not in ("celsius", "fahrenheit"):
        raise ValueError(f"不支持的温度单位: {unit}，仅支持 celsius 或 fahrenheit")

    record = _MOCK_WEATHER_DATA.get(normalized) or _MOCK_WEATHER_DATA.get(city.strip())
    if record is None:
        # 对未预置城市给一个确定性的模拟结果，避免演示时报错
        seed = sum(ord(ch) for ch in normalized)
        record = {
            "city": city.strip(),
            "temp_c": 10 + (seed % 18),
            "condition": "多云",
            "humidity": 45 + (seed % 35),
        }

    temp_c = record["temp_c"]
    if unit == "fahrenheit":
        temperature = round(temp_c * 9 / 5 + 32, 1)
        unit_label = "°F"
    else:
        temperature = temp_c
        unit_label = "°C"

    return {
        "city": record["city"],
        "temperature": temperature,
        "unit": unit_label,
        "condition": record["condition"],
        "humidity": f"{record['humidity']}%",
        "source": "mock_weather_service",
    }


_BIN_OPS = {
    ast.Add: operator.add,
    ast.Sub: operator.sub,
    ast.Mult: operator.mul,
    ast.Div: operator.truediv,
    ast.Pow: operator.pow,
    ast.Mod: operator.mod,
}
_UNARY_OPS = {
    ast.UAdd: operator.pos,
    ast.USub: operator.neg,
}


def _eval_ast_node(node: ast.AST) -> float:
    if isinstance(node, ast.Constant) and isinstance(node.value, (int, float)):
        return float(node.value)
    if isinstance(node, ast.UnaryOp) and type(node.op) in _UNARY_OPS:
        return float(_UNARY_OPS[type(node.op)](_eval_ast_node(node.operand)))
    if isinstance(node, ast.BinOp) and type(node.op) in _BIN_OPS:
        left = _eval_ast_node(node.left)
        right = _eval_ast_node(node.right)
        # 限制指数大小，避免 9**9**9 把服务内存打爆
        if isinstance(node.op, ast.Pow) and abs(right) > 100:
            raise ValueError("指数绝对值不能超过 100")
        return float(_BIN_OPS[type(node.op)](left, right))
    raise ValueError(f"不支持的表达式节点: {type(node).__name__}")


def calculate(expression: str) -> dict[str, Any]:
    """用 AST 安全求值算术表达式（绝不对模型传来的字符串直接 eval）。"""
    expr = expression.strip()
    if not expr:
        raise ValueError("expression 不能为空")
    try:
        tree = ast.parse(expr, mode="eval")
    except SyntaxError as exc:
        raise ValueError(f"表达式语法错误: {exc.msg}") from exc

    value = _eval_ast_node(tree.body)
    # 整数结果去掉 .0，输出更友好
    clean_value: int | float = int(value) if value.is_integer() else round(value, 10)
    return {"expression": expr, "result": clean_value}
