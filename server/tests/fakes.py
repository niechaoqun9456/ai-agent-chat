"""Programmable FakeLLMClient that replays scripted streaming chunks and records calls."""

from __future__ import annotations

import copy
from collections.abc import AsyncIterator
from typing import Any

from app.llm.client import LLMMessage, LLMStreamChunk


class FakeLLMClient:
    """Deterministic fake LLM for testing every branch of `AgentLoop`."""

    def __init__(self, script: list[list[LLMStreamChunk] | Exception]) -> None:
        self._script = list(script)
        self.recorded_calls: list[dict[str, Any]] = []

    async def stream_chat(
        self,
        messages: list[LLMMessage],
        tools: list[dict[str, Any]],
        *,
        thinking_enabled: bool | None = None,
        reasoning_effort: str | None = None,
    ) -> AsyncIterator[LLMStreamChunk]:
        # Deep-copy each call's context so tests can assert exact per-iteration inputs.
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
