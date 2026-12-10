"""Safe arithmetic expression evaluator backed by Python's AST."""

from __future__ import annotations

import ast
import operator
from typing import Any

from pydantic import Field

from app.tools.registry import Tool, ToolArgs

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


class CalculateArgs(ToolArgs):
    expression: str = Field(
        ...,
        description="Math expression to evaluate, e.g. '(12 + 8) * 3.5'.",
    )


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


def calculate(args: CalculateArgs) -> dict[str, Any]:
    """Evaluate a basic arithmetic expression via AST without `eval`."""
    expr = args.expression.strip()
    if not expr:
        raise ValueError("expression must not be empty")
    try:
        tree = ast.parse(expr, mode="eval")
    except SyntaxError as exc:
        raise ValueError(f"Invalid expression syntax: {exc.msg}") from exc

    value = _eval_ast_node(tree.body)
    clean_value: int | float = int(value) if value.is_integer() else round(value, 10)
    return {"expression": expr, "result": clean_value}


CALCULATOR_TOOL = Tool(
    name="calculate",
    description="Evaluate basic arithmetic (+, -, *, /, **, parentheses). Prefer for exact math.",
    args_model=CalculateArgs,
    handler=calculate,
)
