"""DeepSeek adapter built on the official OpenAI Python SDK."""

from __future__ import annotations

from collections.abc import AsyncIterator
from typing import TYPE_CHECKING, Any

from app.llm.client import (
    LLMError,
    LLMMessage,
    LLMStreamChunk,
    MissingAPIKeyError,
    ToolCallDelta,
)

if TYPE_CHECKING:
    from openai import AsyncOpenAI


def format_messages_for_deepseek(
    messages: list[LLMMessage],
    *,
    has_tools: bool,
) -> list[dict[str, Any]]:
    """Translate provider-neutral `LLMMessage` objects into DeepSeek wire dicts.

    DeepSeek's thinking + tool-calling protocol requires every assistant message
    in history to include a `reasoning_content` string when tools are supplied
    (even if a legacy stored message had `None`).
    """
    payload: list[dict[str, Any]] = []
    for message in messages:
        wire: dict[str, Any] = {"role": message.role}
        if message.role == "assistant":
            wire["content"] = message.content
            if message.reasoning is not None:
                wire["reasoning_content"] = message.reasoning
            elif has_tools:
                wire["reasoning_content"] = ""
            if message.tool_calls:
                wire["tool_calls"] = [
                    {
                        "id": tc.id,
                        "type": "function",
                        "function": {
                            "name": tc.name,
                            "arguments": tc.arguments,
                        },
                    }
                    for tc in message.tool_calls
                ]
        elif message.role == "tool":
            wire["tool_call_id"] = message.tool_call_id or ""
            if message.name:
                wire["name"] = message.name
            wire["content"] = message.content
        else:
            wire["content"] = message.content
        payload.append(wire)
    return payload


class DeepSeekLLMClient:
    """OpenAI-compatible DeepSeek client with thinking and reasoning effort support."""

    def __init__(
        self,
        api_key: str | None,
        base_url: str = "https://api.deepseek.com",
        model: str = "deepseek-flash",
        thinking_enabled: bool = True,
        reasoning_effort: str | None = "high",
    ) -> None:
        self._api_key = api_key
        self._base_url = base_url
        self._model = model
        self._thinking_enabled = thinking_enabled
        self._reasoning_effort = reasoning_effort
        # Lazily import and construct AsyncOpenAI so the server starts without a key
        # and avoids paying OpenAI SDK import overhead on cold starts.
        self._client: AsyncOpenAI | None = None

    @property
    def is_configured(self) -> bool:
        return bool(self._api_key)

    def _get_client(self) -> AsyncOpenAI:
        if not self._api_key:
            raise MissingAPIKeyError(
                "DEEPSEEK_API_KEY is not set; cannot call the DeepSeek API. "
                "Set export DEEPSEEK_API_KEY='sk-...' and restart the server."
            )
        if self._client is None:
            from openai import AsyncOpenAI

            self._client = AsyncOpenAI(
                api_key=self._api_key,
                base_url=self._base_url,
            )
        return self._client

    async def stream_chat(
        self,
        messages: list[LLMMessage],
        tools: list[dict[str, Any]],
        *,
        thinking_enabled: bool | None = None,
        reasoning_effort: str | None = None,
    ) -> AsyncIterator[LLMStreamChunk]:
        client = self._get_client()
        from openai import APIConnectionError, APIError, AuthenticationError

        effective_thinking = (
            self._thinking_enabled if thinking_enabled is None else thinking_enabled
        )
        effective_effort = (
            self._reasoning_effort if reasoning_effort is None else reasoning_effort
        )

        kwargs: dict[str, Any] = {
            "model": self._model,
            "messages": format_messages_for_deepseek(messages, has_tools=bool(tools)),
            "stream": True,
            "extra_body": {
                "thinking": {"type": "enabled" if effective_thinking else "disabled"},
            },
        }
        if effective_thinking and effective_effort:
            kwargs["reasoning_effort"] = effective_effort
        if tools:
            kwargs["tools"] = tools

        try:
            stream = await client.chat.completions.create(**kwargs)
            async for chunk in stream:
                if not chunk.choices:
                    continue
                choice = chunk.choices[0]
                delta = choice.delta

                reasoning_delta: str | None = None
                if delta is not None:
                    raw_reasoning = getattr(delta, "reasoning_content", None)
                    if raw_reasoning is None and hasattr(delta, "model_extra") and delta.model_extra:
                        raw_reasoning = delta.model_extra.get("reasoning_content")
                    if isinstance(raw_reasoning, str) and raw_reasoning:
                        reasoning_delta = raw_reasoning

                tool_deltas: list[ToolCallDelta] = []
                if delta and delta.tool_calls:
                    for tc in delta.tool_calls:
                        fn = tc.function
                        tool_deltas.append(
                            ToolCallDelta(
                                index=tc.index,
                                id=tc.id,
                                name=fn.name if fn else None,
                                arguments=(fn.arguments or "") if fn else "",
                            )
                        )

                yield LLMStreamChunk(
                    content_delta=delta.content if delta else None,
                    reasoning_delta=reasoning_delta,
                    tool_call_deltas=tool_deltas,
                    finish_reason=choice.finish_reason,
                )
        except MissingAPIKeyError:
            raise
        except AuthenticationError as exc:
            raise LLMError(f"DeepSeek authentication failed; check DEEPSEEK_API_KEY: {exc}") from exc
        except APIConnectionError as exc:
            raise LLMError(f"Cannot reach DeepSeek ({self._base_url}): {exc}") from exc
        except APIError as exc:
            raise LLMError(f"DeepSeek API error: {exc}") from exc
