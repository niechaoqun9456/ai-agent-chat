"""使用官方 openai Python SDK 对接 DeepSeek API。"""

from __future__ import annotations

from collections.abc import AsyncIterator
from typing import Any

from openai import APIConnectionError, APIError, AsyncOpenAI, AuthenticationError

from app.llm.client import (
    LLMError,
    LLMStreamChunk,
    MissingAPIKeyError,
    ToolCallDelta,
)


class DeepSeekLLMClient:
    """DeepSeek 兼容 OpenAI Chat Completions 协议，直接复用官方 SDK 即可。"""

    def __init__(
        self,
        api_key: str | None,
        base_url: str = "https://api.deepseek.com",
        model: str = "deepseek-chat",
    ) -> None:
        self._api_key = api_key
        self._base_url = base_url
        self._model = model
        # 延迟创建 AsyncOpenAI：避免在未配置 DEEPSEEK_API_KEY 时阻塞服务启动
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
            self._client = AsyncOpenAI(
                api_key=self._api_key,
                base_url=self._base_url,
            )
        return self._client

    async def stream_chat(
        self,
        messages: list[dict[str, Any]],
        tools: list[dict[str, Any]],
    ) -> AsyncIterator[LLMStreamChunk]:
        client = self._get_client()

        kwargs: dict[str, Any] = {
            "model": self._model,
            "messages": messages,
            "stream": True,
        }
        if tools:
            kwargs["tools"] = tools

        try:
            stream = await client.chat.completions.create(**kwargs)
            async for chunk in stream:
                if not chunk.choices:
                    continue
                choice = chunk.choices[0]
                delta = choice.delta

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
