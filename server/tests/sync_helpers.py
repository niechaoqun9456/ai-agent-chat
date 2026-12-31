"""Shared live-server SSE helpers for tests that need real concurrent streaming."""

from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator
import contextlib
import json
import socket
from typing import Any

import httpx
import uvicorn


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


@contextlib.asynccontextmanager
async def _run_uvicorn(app: Any) -> AsyncIterator[str]:
    """Run FastAPI over loopback TCP so concurrent SSE streams actually stream."""
    port = _free_port()
    config = uvicorn.Config(app, host="127.0.0.1", port=port, log_level="error")
    server = uvicorn.Server(config)
    task = asyncio.create_task(server.serve())
    while not server.started:
        await asyncio.sleep(0.01)
    try:
        yield f"http://127.0.0.1:{port}"
    finally:
        server.should_exit = True
        await asyncio.wait_for(task, timeout=5.0)


class _SseReader:
    """Wraps a single `response.aiter_lines()` iterator so callers can read in stages."""

    def __init__(self, response: httpx.Response) -> None:
        self._lines = response.aiter_lines().__aiter__()

    async def read_until(
        self,
        stop_when: Any,
        *,
        timeout: float = 3.0,
    ) -> list[tuple[int | None, str, dict[str, Any]]]:
        collected: list[tuple[int | None, str, dict[str, Any]]] = []
        event_id: int | None = None
        event_name = "message"
        data_lines: list[str] = []

        async def _consume() -> None:
            nonlocal event_id, event_name, data_lines
            async for line in self._lines:
                if line == "":
                    if data_lines:
                        payload = json.loads("\n".join(data_lines))
                        collected.append((event_id, event_name, payload))
                        event_id = None
                        event_name = "message"
                        data_lines = []
                        if stop_when(collected):
                            return
                    continue
                if line.startswith(":"):
                    continue
                if line.startswith("id:"):
                    raw = line[len("id:") :].strip()
                    event_id = int(raw) if raw.isdigit() else None
                elif line.startswith("event:"):
                    event_name = line[len("event:") :].strip()
                elif line.startswith("data:"):
                    data_lines.append(line[len("data:") :].strip())

        await asyncio.wait_for(_consume(), timeout=timeout)
        return collected
