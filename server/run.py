"""Box deployment entrypoint: binds to $PORT and persists SQLite under the deployment data dir.

For local development use `uvicorn app.main:app --reload`. This wrapper exists
for `.amp/box.yaml` systemd services where shell variable expansion is unavailable.
"""

from __future__ import annotations

import os
from pathlib import Path

if not os.environ.get("CHAT_DB_PATH"):
    data_dir = os.environ.get("AMP_DEPLOYMENT_DATA_DIRECTORY")
    if data_dir:
        os.environ["CHAT_DB_PATH"] = str(Path(data_dir) / "chat.db")

import uvicorn

from app.main import app

if __name__ == "__main__":
    uvicorn.run(app, host="0.0.0.0", port=int(os.environ.get("PORT", "8000")))
