# AI Chat Agent 骨架（FastAPI + 手写 Tool-Calling Loop + Flutter Bloc）

面向 **Agent 开发学习与求职实践** 的最小完整骨架：服务端不引入任何 Agent 框架，直接用官方 `openai` Python SDK 对接 DeepSeek，手写 `while` 循环实现流式输出与 tool calling；客户端采用 `flutter_bloc` 消费 SSE 事件流并呈现工具调用中间态与打字机效果。

## 目录结构

```text
.
├── README.md
├── server/                       # Python FastAPI 服务端
│   ├── pyproject.toml
│   ├── .env.example
│   ├── data/                     # SQLite 数据文件目录（默认 data/chat.db）
│   ├── app/
│   │   ├── config.py             # 环境变量配置（DEEPSEEK_API_KEY 等）
│   │   ├── main.py               # FastAPI 路由与 SSE 编码（create_app 工厂）
│   │   ├── llm/
│   │   │   ├── client.py         # LLMClient Protocol（依赖注入边界）
│   │   │   └── deepseek.py       # 官方 openai SDK 对接 DeepSeek 实现
│   │   ├── tools/
│   │   │   ├── schemas.py        # 工具 JSON Schema（给 LLM 看）
│   │   │   ├── handlers.py       # 工具执行逻辑（get_weather、calculate）
│   │   │   └── registry.py       # ToolRegistry（绑定与异常捕获回填）
│   │   ├── agent/
│   │   │   ├── events.py         # AgentEvent 事件模型
│   │   │   └── loop.py           # 手写 while 循环（流式拼接 tool_calls + 回填）
│   │   └── storage/
│   │       └── sqlite_store.py   # SQLite 多会话 & 完整 tool 历史持久化
│   └── tests/
│       ├── fakes.py              # FakeLLMClient（按剧本返回流式分片）
│       ├── test_agent_loop.py    # while 循环全分支单测
│       ├── test_api_sse.py       # FastAPI TestClient SSE 协议与路由测试
│       ├── test_storage.py       # SQLite 多会话持久化测试
│       └── test_smoke_live.py    # 可选真实 DeepSeek 冒烟测试（无 key 自动 skip）
└── app/                          # Flutter 客户端（flutter_bloc）
    ├── pubspec.yaml
    ├── lib/
    │   ├── main.dart
    │   ├── config/app_config.dart      # --dart-define=API_BASE_URL + 运行时切换
    │   ├── models/                     # ChatMessage / ToolCallTrace / ChatSseEvent
    │   ├── data/
    │   │   ├── sse_parser.dart         # 字节流 -> UTF-8 -> LineSplitter -> SSE 事件流
    │   │   └── chat_repository.dart    # http.Client.send(StreamedRequest) + 历史合并
    │   ├── bloc/                       # ChatBloc / ChatEvent / ChatState
    │   └── ui/                         # ChatPage / MessageBubble / ToolCallCard
    └── test/
        ├── sse_parser_test.dart        # 分片断行与多字节 UTF-8 解析测试
        ├── chat_bloc_test.dart         # bloc_test + mocktail 状态迁移测试
        └── chat_page_widget_test.dart  # 流式渲染、工具中间态、自动滚动与错误态测试
```

## 核心设计要点（学习线索）

1. **手写 Agent Loop（`server/app/agent/loop.py`）**：流式读取模型输出时实时下发 `token` 事件，同时按 `index` 拼装分片到达的 `tool_calls`。如果 `finish_reason == "tool_calls"`，依次执行工具并把结果以 `role="tool"` 回填消息历史后进入下一轮 `while`，直到 `finish_reason == "stop"` 或触发 `max_iterations` 保护上限。
2. **工具 Schema 与执行分离（`server/app/tools/`）**：新增工具只需在 `schemas.py` 加 JSON Schema、在 `handlers.py` 写执行函数，并在 `registry.py` 注册。工具内部异常与非法 JSON 参数会被转成错误字符串回填给模型，而不是炸掉整个循环。
3. **SSE 协议约定（`POST /api/chat/stream`）**：
   - `session`：`{"session_id": "..."}`
   - `tool_call`：`{"id": "...", "name": "...", "arguments": "..."}`
   - `tool_result`：`{"id": "...", "name": "...", "result": "...", "is_error": false}`
   - `token`：`{"delta": "..."}`
   - `done`：`{"session_id": "...", "finish_reason": "stop", "iterations": 2}`
   - `error`：`{"code": "...", "message": "..."}`
4. **测试分层策略**：
   - 服务端通过 `LLMClient` Protocol 注入 `FakeLLMClient`，确定性测试所有循环分支，不依赖真实网络；同时保留 `test_smoke_live.py` 验证真实 DeepSeek 连通性。
   - 客户端用 `emit.forEach` 消费 `ChatRepository.streamChat`，`bloc_test + mocktail` 验证状态机迁移，`testWidgets` 用 `StreamController` 驱动逐帧渲染与滚动。

---

## 本地启动

### 1. 启动服务端（Python / FastAPI）

建议使用 `uv`（或标准 `venv` + `pip`）：

```bash
cd server
uv sync --extra dev

# 配置 DeepSeek API Key（不配也能启动服务，真实发消息时会通过 SSE error 清晰提示）
export DEEPSEEK_API_KEY="sk-your-deepseek-key"

uv run uvicorn app.main:app --reload --host 0.0.0.0 --port 8000
```

健康检查：

```bash
curl http://127.0.0.1:8000/health
```

用 `curl` 直接观察 SSE 事件流：

```bash
curl -N -X POST http://127.0.0.1:8000/api/chat/stream \
  -H "Content-Type: application/json" \
  -d '{"message": "帮我查一下北京天气，再算一下 6 * 7"}'
```

### 2. 启动客户端（Flutter）

> 环境说明：本工程基于 Flutter 3.50.2 / Dart 3.14.2 生成（使用 `package:material_ui/material_ui.dart`）。

```bash
cd app
flutter pub get

# 默认连接 http://127.0.0.1:8000（Web / macOS / Linux / iOS 模拟器）
flutter run

# Android 模拟器访问宿主机本机服务：
flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8000

# 连接部署到云端 Box 的服务端：
flutter run --dart-define=API_BASE_URL=https://your-box-url.example.com
```

也可以在应用右上角点击 **调谐图标（设置 API 地址）** 在运行时切换后端地址。

---

## 运行测试

### 服务端（pytest）

```bash
cd server

# 离线单测（跳过真实 DeepSeek 冒烟测试）
DEEPSEEK_API_KEY="" uv run pytest -v

# 带真实 DeepSeek API 的全量测试（需已设置 DEEPSEEK_API_KEY）
uv run pytest -v
```

### 客户端（Flutter）

```bash
cd app
flutter analyze
flutter test -r expanded
```
