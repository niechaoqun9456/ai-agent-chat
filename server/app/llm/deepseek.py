"""使用官方 openai Python SDK 对接 DeepSeek API。"""

from __future__ import annotations

from collections.abc import AsyncIterator
from typing import TYPE_CHECKING, Any

from app.llm.client import (
    LLMError,
    LLMStreamChunk,
    MissingAPIKeyError,
    ToolCallDelta,
)

if TYPE_CHECKING:
    from openai import AsyncOpenAI


class DeepSeekLLMClient:
    """DeepSeek 兼容 OpenAI Chat Completions 协议，直接复用官方 SDK 即可。"""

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
        # 延迟导入并创建 AsyncOpenAI：既避免无 key 时阻塞启动，也减少 b1.tiny 冷启动耗时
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
        messages: list[dict[str, Any]],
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
            "messages": messages,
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
