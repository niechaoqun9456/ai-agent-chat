"""手写 Agent Tool-Calling 循环（不依赖 LangChain / AutoGen 等框架）。

核心原理其实就是一个 while 循环：
1. 把「系统提示词 + 历史消息 + 最新用户输入」和「工具 Schema」发给 LLM；
2. 边消费流式响应边把文本 token 实时推给前端，同时在内存中按 index 拼装 tool_calls；
3. 本轮流结束后看 finish_reason：
   - 如果是 tool_calls：执行每个工具，把工具结果以 role="tool" 追加回消息列表，继续下一轮 while；
   - 如果是 stop（或无工具调用）：把最终回复落库，发 done 事件并结束循环。
"""

from __future__ import annotations

from collections.abc import AsyncIterator
from dataclasses import dataclass
from typing import Any

from app.agent.events import (
    AgentEvent,
    DoneEvent,
    ErrorEvent,
    SessionEvent,
    ThinkingEvent,
    TokenEvent,
    ToolCallEvent,
    ToolResultEvent,
)
from app.config import DEFAULT_SYSTEM_PROMPT
from app.llm.client import LLMClient, LLMError, MissingAPIKeyError
from app.storage.sqlite_store import SQLiteSessionStore
from app.tools.registry import ToolRegistry


@dataclass
class _PendingToolCall:
    """用于在流式增量到达时，逐步拼接出完整的单个 tool_call。"""

    id: str = ""
    name: str = ""
    arguments: str = ""

    def to_openai_dict(self, fallback_index: int) -> dict[str, Any]:
        return {
            "id": self.id or f"call_{fallback_index}",
            "type": "function",
            "function": {
                "name": self.name,
                "arguments": self.arguments,
            },
        }


class AgentLoop:
    """负责单轮用户对话的完整 Agent 执行循环。"""

    def __init__(
        self,
        llm_client: LLMClient,
        tool_registry: ToolRegistry,
        store: SQLiteSessionStore,
        system_prompt: str = DEFAULT_SYSTEM_PROMPT,
        max_iterations: int = 8,
    ) -> None:
        self._llm = llm_client
        self._tools = tool_registry
        self._store = store
        self._system_prompt = system_prompt
        self._max_iterations = max_iterations

    async def run_turn(
        self,
        user_message: str,
        session_id: str | None = None,
        *,
        thinking_enabled: bool | None = None,
        reasoning_effort: str | None = None,
    ) -> AsyncIterator[AgentEvent]:
        clean_input = user_message.strip()
        if not clean_input:
            yield ErrorEvent(code="empty_message", message="Message cannot be empty.")
            return

        session = self._store.ensure_session(session_id)
        yield SessionEvent(session_id=session.id)

        # 系统提示词不落库，每次运行时动态拼到最前面：改提示词后老会话也能立刻生效
        openai_tools = self._tools.openai_tools()
        history_records = self._store.get_messages(session.id)
        messages: list[dict[str, Any]] = [{"role": "system", "content": self._system_prompt}]
        for record in history_records:
            msg = record.to_openai_message()
            # DeepSeek thinking + tools 要求历史每条 assistant 消息都显式带 reasoning_content（兼容旧库 NULL）
            if openai_tools and msg["role"] == "assistant" and "reasoning_content" not in msg:
                msg["reasoning_content"] = ""
            messages.append(msg)

        # 先把用户输入持久化并加入上下文
        self._store.append_message(session.id, role="user", content=clean_input)
        self._store.update_title_if_default(session.id, clean_input)
        messages.append({"role": "user", "content": clean_input})

        iteration = 0

        # 关键循环：只要模型要求调用工具，就执行并回填结果后再次询问模型，直到 finish_reason 为 stop
        while iteration < self._max_iterations:
            iteration += 1
            content_parts: list[str] = []
            reasoning_parts: list[str] = []
            pending_tools: dict[int, _PendingToolCall] = {}
            finish_reason: str | None = None

            try:
                async for chunk in self._llm.stream_chat(
                    messages=messages,
                    tools=openai_tools,
                    thinking_enabled=thinking_enabled,
                    reasoning_effort=reasoning_effort,
                ):
                    if chunk.reasoning_delta:
                        reasoning_parts.append(chunk.reasoning_delta)
                        yield ThinkingEvent(delta=chunk.reasoning_delta)

                    if chunk.content_delta:
                        content_parts.append(chunk.content_delta)
                        yield TokenEvent(delta=chunk.content_delta)

                    # 流式 tool_calls 会拆成多片到达，必须按 index 归并
                    for delta in chunk.tool_call_deltas:
                        entry = pending_tools.setdefault(delta.index, _PendingToolCall())
                        if delta.id:
                            entry.id = delta.id
                        if delta.name:
                            entry.name += delta.name
                        if delta.arguments:
                            entry.arguments += delta.arguments

                    if chunk.finish_reason is not None:
                        finish_reason = chunk.finish_reason
            except MissingAPIKeyError as exc:
                yield ErrorEvent(code=exc.code, message=str(exc))
                return
            except LLMError as exc:
                yield ErrorEvent(code=exc.code, message=str(exc))
                return
            except Exception as exc:  # noqa: BLE001 — 兜底保护，确保前端收到明确的 SSE error 事件
                yield ErrorEvent(code="unexpected_llm_error", message=f"LLM call failed: {exc}")
                return

            assistant_text = "".join(content_parts)
            assistant_reasoning = "".join(reasoning_parts)
            ordered_tool_calls = [
                pending_tools[idx].to_openai_dict(idx) for idx in sorted(pending_tools)
            ]

            if finish_reason == "tool_calls" and not ordered_tool_calls:
                yield ErrorEvent(
                    code="invalid_tool_call",
                    message="Model returned finish_reason=tool_calls but supplied no executable tool calls.",
                )
                return

            if ordered_tool_calls:
                # 1. 先把带 reasoning_content 与 tool_calls 的 assistant 消息写入历史与 SQLite
                assistant_msg: dict[str, Any] = {
                    "role": "assistant",
                    "content": assistant_text,
                    "reasoning_content": assistant_reasoning,
                    "tool_calls": ordered_tool_calls,
                }
                messages.append(assistant_msg)
                self._store.append_message(
                    session.id,
                    role="assistant",
                    content=assistant_text,
                    reasoning_content=assistant_reasoning,
                    tool_calls=ordered_tool_calls,
                )

                # 2. 依次执行工具，把结果回填为 role="tool"，同时把中间态推给前端展示
                for tc in ordered_tool_calls:
                    tc_id = tc["id"]
                    tc_name = tc["function"]["name"]
                    tc_args = tc["function"]["arguments"]

                    yield ToolCallEvent(id=tc_id, name=tc_name, arguments=tc_args)

                    exec_result = await self._tools.execute(tc_name, tc_args)

                    yield ToolResultEvent(
                        id=tc_id,
                        name=tc_name,
                        result=exec_result.output,
                        is_error=exec_result.is_error,
                    )

                    tool_msg = {
                        "role": "tool",
                        "tool_call_id": tc_id,
                        "name": tc_name,
                        "content": exec_result.output,
                    }
                    messages.append(tool_msg)
                    self._store.append_message(
                        session.id,
                        role="tool",
                        content=exec_result.output,
                        tool_call_id=tc_id,
                        name=tc_name,
                    )

                # 3. 带着工具结果进入下一轮 while 循环，让模型综合结果生成最终回答
                continue

            # 无工具调用（通常 finish_reason == "stop"）：保存最终回复与思考内容并结束循环
            self._store.append_message(
                session.id,
                role="assistant",
                content=assistant_text,
                reasoning_content=assistant_reasoning,
            )
            yield DoneEvent(
                session_id=session.id,
                finish_reason=finish_reason or "stop",
                iterations=iteration,
            )
            return

        # 超过最大迭代上限保护：防止模型在异常场景下无限循环调用工具
        yield ErrorEvent(
            code="max_iterations",
            message=(
                f"Tool call iterations exceeded the limit ({self._max_iterations}); "
                "stopped to prevent an infinite loop."
            ),
        )
