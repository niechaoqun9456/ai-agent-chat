"""Tool registry binding Pydantic argument schemas to execution handlers.

Adding a tool requires only a single module that defines a `Tool` instance
(Pydantic args model + handler) and registering it in `build_default_registry`.
"""

from __future__ import annotations

import asyncio
import inspect
import json
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any, Generic, TypeVar

from pydantic import BaseModel, ConfigDict, ValidationError

TArgs = TypeVar("TArgs", bound="ToolArgs")

DEFAULT_TOOL_TIMEOUT_SECONDS = 15.0
DEFAULT_MAX_TOOL_OUTPUT_CHARS = 16_000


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
    """Stores available tools and executes calls with timeout, truncation, and error backfill."""

    def __init__(
        self,
        *,
        default_timeout_seconds: float = DEFAULT_TOOL_TIMEOUT_SECONDS,
        max_output_chars: int = DEFAULT_MAX_TOOL_OUTPUT_CHARS,
    ) -> None:
        self._tools: dict[str, Tool[Any]] = {}
        self._default_timeout_seconds = default_timeout_seconds
        self._max_output_chars = max_output_chars

    def register(self, tool: Tool[Any]) -> None:
        self._tools[tool.name] = tool

    def openai_tools(self) -> list[dict[str, Any]]:
        """Return OpenAI-format tool definitions for LLM requests."""
        return [tool.to_openai_schema() for tool in self._tools.values()]

    async def execute(
        self,
        name: str,
        raw_arguments: str,
        *,
        timeout_seconds: float | None = None,
    ) -> ToolExecutionResult:
        """Execute a tool by name, returning errors as JSON payloads for the model.

        Sync handlers are offloaded to a worker thread so blocking I/O or CPU
        work never stalls the FastAPI event loop. Timeouts and unexpected errors
        are converted into structured error payloads rather than crashing the loop.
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

        effective_timeout = (
            self._default_timeout_seconds if timeout_seconds is None else timeout_seconds
        )

        async def _invoke() -> Any:
            if inspect.iscoroutinefunction(tool.handler):
                return await tool.handler(validated_args)
            result = await asyncio.to_thread(tool.handler, validated_args)
            if inspect.isawaitable(result):
                return await result
            return result

        try:
            result = await asyncio.wait_for(_invoke(), timeout=effective_timeout)
        except TimeoutError:
            return ToolExecutionResult(
                output=json.dumps(
                    {"error": f"Tool '{name}' timed out after {effective_timeout:g}s"},
                    ensure_ascii=False,
                ),
                is_error=True,
            )
        except Exception as exc:  # noqa: BLE001 — return tool errors to the model instead of aborting the loop
            return ToolExecutionResult(
                output=json.dumps(
                    {"error": f"Tool '{name}' failed: {exc}"},
                    ensure_ascii=False,
                ),
                is_error=True,
            )

        serialized = result if isinstance(result, str) else json.dumps(result, ensure_ascii=False)
        if len(serialized) > self._max_output_chars:
            suffix = "… [truncated]"
            keep = max(0, self._max_output_chars - len(suffix))
            serialized = serialized[:keep] + suffix
        return ToolExecutionResult(output=serialized, is_error=False)


def build_default_registry() -> ToolRegistry:
    from app.tools.calculator import CALCULATOR_TOOL
    from app.tools.weather import WEATHER_TOOL

    registry = ToolRegistry()
    registry.register(WEATHER_TOOL)
    registry.register(CALCULATOR_TOOL)
    return registry
