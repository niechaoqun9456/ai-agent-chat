"""Optional live DeepSeek smoke test (skipped automatically when DEEPSEEK_API_KEY is unset).

Run manually with:
    DEEPSEEK_API_KEY="sk-..." uv run pytest -m live -s
"""

from __future__ import annotations

import os
from pathlib import Path

import pytest

from app.agent.events import DoneEvent, ErrorEvent, TokenEvent, ToolCallEvent
from app.agent.loop import AgentLoop
from app.llm.deepseek import DeepSeekLLMClient
from app.storage.sqlite_store import SQLiteSessionStore
from app.tools.registry import build_default_registry


@pytest.mark.live
@pytest.mark.skipif(
    not os.getenv("DEEPSEEK_API_KEY"),
    reason="DEEPSEEK_API_KEY not set; skipping real DeepSeek smoke test",
)
async def test_deepseek_live_tool_calling_smoke(tmp_path: Path) -> None:
    client = DeepSeekLLMClient(
        api_key=os.environ["DEEPSEEK_API_KEY"],
        base_url=os.getenv("DEEPSEEK_BASE_URL", "https://api.deepseek.com"),
        model=os.getenv("DEEPSEEK_MODEL", "deepseek-flash"),
    )
    loop = AgentLoop(
        llm_client=client,
        tool_registry=build_default_registry(),
        store=SQLiteSessionStore(tmp_path / "live.db"),
    )

    events = [
        event
        async for event in loop.run_turn(
            "Use the weather tool for Beijing and reply with the temperature in one sentence."
        )
    ]

    assert not any(isinstance(e, ErrorEvent) for e in events)
    assert any(isinstance(e, ToolCallEvent) and e.name == "get_weather" for e in events)
    reply = "".join(e.delta for e in events if isinstance(e, TokenEvent))
    assert reply.strip() != ""
    assert isinstance(events[-1], DoneEvent)
