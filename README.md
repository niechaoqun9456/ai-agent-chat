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
│   │   │   ├── client.py         # LLMClient Protocol + 厂商无关 LLMMessage / ToolCall
│   │   │   └── deepseek.py       # 官方 openai SDK 对接 DeepSeek（含协议适配）
│   │   ├── tools/
│   │   │   ├── registry.py       # Tool / ToolArgs（Pydantic 自动生成 Schema）与 ToolRegistry
│   │   │   ├── weather.py        # get_weather 工具（Schema + 执行内聚单文件）
│   │   │   └── calculator.py     # calculate 工具（AST 安全求值）
│   │   ├── agent/
│   │   │   ├── events.py         # AgentEvent 事件模型
│   │   │   ├── timeline.py       # 历史记录投影为前端时间线 blocks
│   │   │   └── loop.py           # 手写 while 循环（流式拼接 tool_calls + 回填）
│   │   ├── sync.py               # 多端实时同步（EventBroker 广播 + 后台 TurnCoordinator + Late Join 快照）
│   │   └── storage/
│   │       └── sqlite_store.py   # SQLite 多会话 & 完整 tool 历史（含 is_error）持久化
│   └── tests/
│       ├── fakes.py              # FakeLLMClient（按剧本返回流式分片）
│       ├── test_agent_loop.py    # while 循环全分支单测
│       ├── test_api_sse.py       # FastAPI TestClient SSE 协议与路由测试
│       ├── test_multi_device_sync.py # 多端实时广播、中途加入、显式取消与断线补发测试
│       ├── test_storage.py       # SQLite 多会话持久化测试
│       └── test_smoke_live.py    # 可选真实 DeepSeek 冒烟测试（无 key 自动 skip）
└── app/                          # Flutter 客户端（flutter_bloc）
    ├── pubspec.yaml
    ├── lib/
    │   ├── main.dart
    │   ├── config/app_config.dart      # --dart-define=API_BASE_URL + 运行时切换
    │   ├── models/                     # ChatMessage(单源 blocks) / ReasoningEffort / ChatSseEvent
    │   ├── data/
    │   │   ├── sse_parser.dart         # 字节流 -> UTF-8 -> LineSplitter -> SSE 事件流
    │   │   └── chat_repository.dart    # http.Client.send(StreamedRequest) + 直接解码服务端时间线
    │   ├── bloc/                       # ChatBloc / ChatStreamReducer / ChatEvent / ChatState
    │   └── ui/                         # ChatPage / MessageBubble / AssistantTimeline(+timeline/) / ChatInputBar
    └── test/
        ├── sse_parser_test.dart        # 分片断行、多字节 UTF-8 与同步事件解析测试
        ├── chat_bloc_test.dart         # bloc_test + mocktail 状态迁移测试
        ├── multi_device_sync_test.dart # 多端实时同步、Late Join 快照与重连补发测试
        └── chat_page_widget_test.dart  # 流式渲染、工具中间态、自动滚动与错误态测试
```

## 核心设计要点（学习线索）

1. **手写 Agent Loop（`server/app/agent/loop.py`）**：默认对接 DeepSeek `deepseek-flash` 思考模式，流式读取模型输出时实时下发 `thinking`（`reasoning_content`）和 `token` 事件，同时按 `index` 拼装分片到达的 `tool_calls`。如果 `finish_reason == "tool_calls"`，先把带 `reasoning_content` 与 `tool_calls` 的 `assistant` 消息落库并写入上下文，再依次执行工具并以 `role="tool"` 回填结果进入下一轮 `while`，直到 `finish_reason == "stop"` 或触发 `max_iterations` 保护上限。跨轮历史同样会按 DeepSeek 协议全量回传每条 `assistant` 的 `reasoning_content`（兼容旧版 `chat.db` 自动 `ALTER TABLE` 补列）。
2. **自包含 Pydantic 工具（`server/app/tools/`）**：每个工具在一个文件里同时声明参数 `ToolArgs` 模型与执行函数（如 `weather.py`、`calculator.py`），由 Pydantic 自动生成 OpenAI JSON Schema 并严格校验入参，新增工具只需新建单文件并在 `registry.py` 注册。工具内部异常与非法 JSON 参数会被转成错误字符串回填给模型，而不是炸掉整个循环。
3. **REST 指令 + 常驻 SSE 协议（`GET /api/events`）**：
   - 发消息走 REST：`POST /api/chat/messages`（或 `POST /api/sessions/{id}/messages`），请求体 `{"message": "...", "session_id": "...", "thinking": true, "reasoning_effort": "high", "client_message_id": "..."}`（除 `message` 外均可选；`reasoning_effort` 支持 `"low"` / `"high"` / `"max"`，未传时回退环境变量 `DEEPSEEK_THINKING` / `DEEPSEEK_REASONING_EFFORT`），立即返回 `202` 并在后台执行回合。
   - 所有客户端通过常驻 `GET /api/events` 接收带全局递增 `id:`（`seq`）的事件，事件类型包括 `sync_ready` / `session_created` / `session_updated` / `session_deleted` / `turn_started` / `thinking` / `tool_call` / `tool_result` / `token` / `done` / `cancelled` / `error`。
   - `thinking` / `token` 携带 `{"delta": "..."}`；`tool_call` 携带 `{"id", "name", "arguments"}`；`tool_result` 携带 `{"id", "name", "result", "is_error"}`；`done` 携带 `{"session_id", "finish_reason", "iterations"}`；`error` 携带 `{"code", "message"}`。
4. **客户端时间线与推理档位控制（`app/lib/`）**：助手消息使用有序 `MessageBlock`（`ThinkingBlock` / `ToolCallBlock` / `TextBlock`），通过 `AssistantTimeline` 竖向节点轴忠实还原交错思考与工具调用顺序，并支持刷新会话后从 SQLite 历史重建；输入框底栏提供 `Off / Low / High / Max` 推理档位切换胶囊。
5. **并发、取消与重建范围**：
   - **按会话串行**：`AgentLoop` 用引用计数的 `asyncio.Lock` 表把同一 `session_id` 的多轮请求串行化，避免两条流交叉写入破坏 `assistant(tool_calls) -> tool` 链路；不同会话仍然完全并行。
   - **工具并行与保护**：同一轮的多个工具用 `asyncio.gather` 并行执行，同步 handler 走 `asyncio.to_thread`，并带超时、输出截断；助手 `tool_calls` 与全部 `tool` 结果在工具完成后一次性落库，取消时不会留下孤儿工具调用行。
   - **端到端取消**：客户端 Stop 按钮调用 `POST /api/sessions/{id}/cancel`，服务端信号停止上游模型流并广播 `cancelled`，保留已生成的部分回复且不显示错误横幅。若取消时只产生了思考内容，也会落库供刷新后展示，但不会进入下一轮模型上下文。被取消的回复会带 `cancelled` 标记，界面显示 `Stopped` 徽标，刷新后仍可与完整回复区分。
   - **重建范围收敛**：Flutter 端用细粒度 `BlocSelector` 只重建消息列表，侧边栏、头部和输入栏在流式 token 到达时不再重建。
6. **测试分层策略**：
   - 服务端通过 `LLMClient` Protocol 注入 `FakeLLMClient`，确定性测试所有循环分支与 `reasoning_content` 回传，不依赖真实网络；同时保留 `test_smoke_live.py` 验证真实 DeepSeek 连通性。
   - 客户端通过 `ChatRepository.subscribeEvents` 消费 `/api/events`，`bloc_test + mocktail` 验证状态机迁移，`testWidgets` 用同步事件流驱动逐帧渲染、思考折叠、档位切换与滚动。
7. **对话历史向上分页**：
   - `GET /api/sessions/{id}/messages` 支持 `before=<cursor>` 和 `limit=<turns>`，默认返回最新一页完整对话轮次；页边界对齐到 `user` 消息，不会把 `assistant(tool_calls) → tool → assistant` 切断。
   - 响应额外返回 `has_more` 与 `next_cursor`；客户端使用 `reverse: true` 的列表，距顶部 200px 内触发加载更早一页，短页自动续页，前插去重后保留当前阅读位置；流式增长时按可见消息锚点修正滚动偏移，加载失败后提供 Retry 按钮并阻止在顶部连续自动重试。
8. **多端实时同步（方案 A：读写分离 + 常驻 SSE 广播）**：
   - **指令走 REST**：`POST /api/chat/messages` / `POST /api/sessions/{id}/messages` 立刻入库并启动后台 `asyncio.Task` 跑 `AgentLoop`（返回 `202` 与 `turn_id` / `assistant_message_id`，支持 `client_message_id` 去重合并）；显式取消走 `POST /api/sessions/{id}/cancel`，单端断网或切后台不会掐断其他端正在观看的回复。
   - **同步走常驻 SSE**：所有在线客户端订阅 `GET /api/events`，接收带全局递增 `id:`（`seq`）的会话增删改与回合实时事件（`sync_ready` / `session_created` / `session_updated` / `session_deleted` / `turn_started` / `thinking` / `tool_call` / `tool_result` / `token` / `done` / `cancelled` / `error`），断线自动重连并携带 `Last-Event-ID` / `since` 补发；若超出环形缓冲则下发 `resync_required` 触发全量重同步。
   - **中途加入（Late Join）**：`GET /api/sessions/{id}/messages` 附带 `active_turn` 快照与 `latest_seq`，另一端在回复生成中途切入也能立刻看到已产出的思考、工具与文本，并无缝接续后续流式增量。

---

## 本地启动

### 1. 启动服务端（Python / FastAPI）

建议使用 `uv`（或标准 `venv` + `pip`）：

```bash
cd server
uv sync --extra dev

# 配置 DeepSeek API Key（不配也能启动服务，真实发消息时会通过 SSE error 清晰提示）
export DEEPSEEK_API_KEY="sk-your-deepseek-key"
# 可选：覆盖默认模型与思考模式（默认 deepseek-flash / thinking=true / reasoning_effort=high）
# export DEEPSEEK_MODEL="deepseek-flash"
# export DEEPSEEK_THINKING="true"
# export DEEPSEEK_REASONING_EFFORT="high"

uv run uvicorn app.main:app --reload --host 0.0.0.0 --port 8000
```

健康检查：

```bash
curl http://127.0.0.1:8000/health
```

用 `curl` 观察同步 SSE 事件流并触发一次回合：

```bash
# 终端 A：订阅常驻同步事件流
curl -N http://127.0.0.1:8000/api/events

# 终端 B：发送消息（后台执行并通过 /api/events 广播）
curl -X POST http://127.0.0.1:8000/api/chat/messages \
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
