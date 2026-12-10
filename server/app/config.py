"""Application settings loaded from environment variables."""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

from dotenv import load_dotenv

SERVER_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_DB_PATH = SERVER_ROOT / "data" / "chat.db"

DEFAULT_SYSTEM_PROMPT = (
    "You are a helpful AI assistant with access to tools. "
    "Use tools whenever real-time lookup or exact calculation helps answer the user accurately. "
    "Respond concisely in the same language the user uses."
)


@dataclass(frozen=True)
class Settings:
    deepseek_api_key: str | None = None
    deepseek_base_url: str = "https://api.deepseek.com"
    deepseek_model: str = "deepseek-flash"
    deepseek_thinking: bool = True
    deepseek_reasoning_effort: str = "high"
    db_path: Path = DEFAULT_DB_PATH
    max_iterations: int = 8
    system_prompt: str = DEFAULT_SYSTEM_PROMPT

    @classmethod
    def from_env(cls) -> Settings:
        # Load repo-root and server-level .env files without overriding existing env vars.
        load_dotenv(SERVER_ROOT.parent / ".env", override=False)
        load_dotenv(SERVER_ROOT / ".env", override=False)

        raw_key = os.getenv("DEEPSEEK_API_KEY", "").strip()
        raw_db = os.getenv("CHAT_DB_PATH", "").strip()
        raw_max_iter = os.getenv("AGENT_MAX_ITERATIONS", "8").strip()
        raw_thinking = os.getenv("DEEPSEEK_THINKING", "true").strip().lower()
        raw_effort = os.getenv("DEEPSEEK_REASONING_EFFORT", "high").strip().lower()

        db_path = Path(raw_db) if raw_db else DEFAULT_DB_PATH
        if not db_path.is_absolute():
            db_path = SERVER_ROOT / db_path

        try:
            max_iterations = max(1, int(raw_max_iter))
        except ValueError:
            max_iterations = 8

        thinking_enabled = raw_thinking not in {"0", "false", "no", "off", "disabled"}
        reasoning_effort = raw_effort or "high"

        return cls(
            # Allow missing key at startup so health checks and history browsing still work.
            deepseek_api_key=raw_key or None,
            deepseek_base_url=os.getenv("DEEPSEEK_BASE_URL", "https://api.deepseek.com").strip(),
            deepseek_model=os.getenv("DEEPSEEK_MODEL", "deepseek-flash").strip(),
            deepseek_thinking=thinking_enabled,
            deepseek_reasoning_effort=reasoning_effort,
            db_path=db_path,
            max_iterations=max_iterations,
        )
