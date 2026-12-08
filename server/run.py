"""Box 部署入口：监听 $PORT，并把 SQLite 数据写到部署数据目录。

本地开发请继续用 `uvicorn app.main:app --reload`，此文件只服务于
`.amp/box.yaml` 的 systemd 服务（该环境没有 shell 展开，需要自己读环境变量）。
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
