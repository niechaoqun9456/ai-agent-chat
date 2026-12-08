"""Tool execution logic (separate from schemas.py)."""

from __future__ import annotations

import ast
import operator
from typing import Any

# Mock weather for a few cities (offline demos).
_MOCK_WEATHER_DATA: dict[str, dict[str, Any]] = {
    "beijing": {"city": "Beijing", "temp_c": 6, "condition": "Clear and breezy", "humidity": 32},
    "shanghai": {"city": "Shanghai", "temp_c": 14, "condition": "Cloudy", "humidity": 65},
    "shenzhen": {"city": "Shenzhen", "temp_c": 22, "condition": "Partly cloudy", "humidity": 70},
    "hangzhou": {"city": "Hangzhou", "temp_c": 13, "condition": "Light rain", "humidity": 80},
    "tokyo": {"city": "Tokyo", "temp_c": 11, "condition": "Clear", "humidity": 48},
    "san francisco": {"city": "San Francisco", "temp_c": 15, "condition": "Foggy", "humidity": 76},
}


def get_weather(city: str, unit: str = "celsius") -> dict[str, Any]:
    """Return mock weather for a city."""
    normalized = city.strip().lower()
    if not normalized:
        raise ValueError("city must not be empty")
    if unit not in ("celsius", "fahrenheit"):
        raise ValueError(f"Unsupported temperature unit: {unit}; use celsius or fahrenheit")

    record = _MOCK_WEATHER_DATA.get(normalized) or _MOCK_WEATHER_DATA.get(city.strip())
    if record is None:
        seed = sum(ord(ch) for ch in normalized)
        record = {
            "city": city.strip(),
            "temp_c": 10 + (seed % 18),
            "condition": "Cloudy",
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
        if isinstance(node.op, ast.Pow) and abs(right) > 100:
            raise ValueError("Exponent absolute value must not exceed 100")
        return float(_BIN_OPS[type(node.op)](left, right))
    raise ValueError(f"Unsupported expression node: {type(node).__name__}")


def calculate(expression: str) -> dict[str, Any]:
    """Safely evaluate an arithmetic expression via AST (never eval raw strings)."""
    expr = expression.strip()
    if not expr:
        raise ValueError("expression must not be empty")
    try:
        tree = ast.parse(expr, mode="eval")
    except SyntaxError as exc:
        raise ValueError(f"Invalid expression syntax: {exc.msg}") from exc

    value = _eval_ast_node(tree.body)
    clean_value: int | float = int(value) if value.is_integer() else round(value, 10)
    return {"expression": expr, "result": clean_value}