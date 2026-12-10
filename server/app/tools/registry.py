"""Tool registry binding Pydantic argument schemas to execution handlers.

Adding a tool requires only a single module that defines a `Tool` instance
(Pydantic args model + handler) and registering it in `build_default_registry`.
"""

from __future__ import annotations

import inspect
import json
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any, Generic, TypeVar

from pydantic import BaseModel, ConfigDict, ValidationError

TArgs = TypeVar("TArgs", bound="ToolArgs")


class ToolArgs(BaseModel):
    """Base class for strictly validated tool parameter models."""

    model_config = ConfigDict(extra="forbid")


class EmptyArgs(ToolArgs):
    """Default parameter model for tools that accept no arguments."""


@dataclass(frozen=True)
class ToolExecutionResult:
    """Standardized result returned to the agent loop after running a tool."""

    output: str
    is_error: bool


@dataclass(frozen=True)
class Tool(Generic[TArgs]):
    """Self-contained tool definition: metadata, Pydantic schema, and handler."""

    name: str
    description: str
    handler: Callable[[TArgs], Any]
    args_model: type[TArgs] = EmptyArgs  # type: ignore[assignment]

    def to_openai_schema(self) -> dict[str, Any]:
        """Generate an OpenAI/DeepSeek function-calling schema from `args_model`."""
        raw = self.args_model.model_json_schema()
        properties = {
            prop_name: {k: v for k, v in prop_schema.items() if k != "title"}
            for prop_name, prop_schema in raw.get("properties", {}).items()
        }
        parameters: dict[str, Any] = {
            "type": "object",
            "properties": properties,
            "required": raw.get("required", []),
            "additionalProperties": False,
        }
        if "$defs" in raw:
            parameters["$defs"] = raw["$defs"]
        return {
            "type": "function",
            "function": {
                "name": self.name,
                "description": self.description,
                "parameters": parameters,
            },
        }


class ToolRegistry:
    """Stores available tools and executes calls with structured error backfill."""

    def __init__(self) -> None:
        self._tools: dict[str, Tool[Any]] = {}

    def register(self, tool: Tool[Any]) -> None:
        self._tools[tool.name] = tool

    def openai_tools(self) -> list[dict[str, Any]]:
        """Return OpenAI-format tool definitions for LLM requests."""
        return [tool.to_openai_schema() for tool in self._tools.values()]

    async def execute(self, name: str, raw_arguments: str) -> ToolExecutionResult:
        """Execute a tool by name, returning errors as JSON payloads for the model.

        Tool failures are never raised out of the agent loop so the model can
        inspect the error, adjust arguments, or explain the failure to the user.
        """
        tool = self._tools.get(name)
        if tool is None:
            return ToolExecutionResult(
                output=json.dumps({"error": f"Unknown tool: {name}"}, ensure_ascii=False),
                is_error=True,
            )

        try:
            raw_obj = json.loads(raw_arguments) if raw_arguments.strip() else {}
            if not isinstance(raw_obj, dict):
                raise ValueError("Tool arguments must be a JSON object")
            validated_args = tool.args_model.model_validate(raw_obj)
        except (json.JSONDecodeError, ValidationError, ValueError) as exc:
            return ToolExecutionResult(
                output=json.dumps(
                    {"error": f"Invalid tool arguments: {exc}"},
                    ensure_ascii=False,
                ),
                is_error=True,
            )

        try:
            result = tool.handler(validated_args)
            if inspect.isawaitable(result):
                result = await result
        except Exception as exc:  # noqa: BLE001 — return tool errors to the model instead of aborting the loop
            return ToolExecutionResult(
                output=json.dumps(
                    {"error": f"Tool '{name}' failed: {exc}"},
                    ensure_ascii=False,
                ),
                is_error=True,
            )

        serialized = result if isinstance(result, str) else json.dumps(result, ensure_ascii=False)
        return ToolExecutionResult(output=serialized, is_error=False)


def build_default_registry() -> ToolRegistry:
    from app.tools.calculator import CALCULATOR_TOOL
    from app.tools.weather import WEATHER_TOOL

    registry = ToolRegistry()
    registry.register(WEATHER_TOOL)
    registry.register(CALCULATOR_TOOL)
    return registry
