"""Projects stored LLM transcript rows into presentation-ready UI timeline messages.

Keeping this projection on the server gives the client a single block-based
contract and eliminates client-side heuristics (such as guessing tool errors
from result text).
"""

from __future__ import annotations

from typing import Any

from app.storage.sqlite_store import MessageRecord


def build_timeline_messages(
    records: list[MessageRecord],
    *,
    following_user_id: int | None = None,
) -> list[dict[str, Any]]:
    """Collapse raw `user / assistant(tool_calls) / tool / assistant` rows into UI turns.

    `following_user_id` is the user turn immediately after this page, when one
    exists. It gives a trailing incomplete tool turn the same stable id that a
    full-history projection would assign.
    """
    messages: list[dict[str, Any]] = []
    pending_blocks: list[dict[str, Any]] = []
    tool_blocks_by_id: dict[str, dict[str, Any]] = {}

    def flush_assistant(message_id: str, *, cancelled: bool = False) -> None:
        if not pending_blocks:
            return
        messages.append(
            {
                "id": message_id,
                "role": "assistant",
                "cancelled": cancelled,
                "blocks": list(pending_blocks),
            }
        )
        pending_blocks.clear()
        tool_blocks_by_id.clear()

    for record in records:
        content = record.content or ""
        reasoning = record.reasoning_content or ""

        if record.role == "user":
            flush_assistant(f"msg_partial_before_{record.id}")
            messages.append(
                {
                    "id": f"msg_{record.id}",
                    "role": "user",
                    "blocks": [
                        {
                            "type": "text",
                            "id": f"text_{record.id}",
                            "content": content,
                        }
                    ],
                }
            )
            continue

        if record.role == "assistant":
            if reasoning.strip():
                pending_blocks.append(
                    {
                        "type": "thinking",
                        "id": f"think_{record.id}",
                        "content": reasoning,
                    }
                )

            if record.tool_calls:
                if content.strip():
                    pending_blocks.append(
                        {
                            "type": "text",
                            "id": f"text_{record.id}",
                            "content": content,
                        }
                    )
                for tc in record.tool_calls:
                    block: dict[str, Any] = {
                        "type": "tool_call",
                        "id": tc.id,
                        "name": tc.name,
                        "arguments": tc.arguments,
                        "result": None,
                        "is_error": False,
                    }
                    pending_blocks.append(block)
                    tool_blocks_by_id[tc.id] = block
                continue

            if content:
                pending_blocks.append(
                    {
                        "type": "text",
                        "id": f"text_{record.id}",
                        "content": content,
                    }
                )
            flush_assistant(f"msg_{record.id}", cancelled=record.is_cancelled)
            continue

        if record.role == "tool":
            tc_id = record.tool_call_id or ""
            target = tool_blocks_by_id.get(tc_id)
            if target is not None:
                target["result"] = content
                target["is_error"] = record.is_error

    trailing_id = (
        f"msg_partial_before_{following_user_id}"
        if following_user_id is not None
        else "msg_pending_tools"
    )
    flush_assistant(trailing_id)
    return messages
