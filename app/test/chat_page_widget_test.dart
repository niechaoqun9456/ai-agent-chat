import 'dart:async';

import 'package:ai_chat_app/bloc/chat_bloc.dart';
import 'package:ai_chat_app/data/chat_repository.dart';
import 'package:ai_chat_app/main.dart';
import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';
import 'package:ai_chat_app/ui/chat_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockChatRepository extends Mock implements ChatRepository {}

void main() {
  late MockChatRepository repository;

  setUp(() {
    repository = MockChatRepository();
    when(() => repository.baseUrl).thenReturn('http://127.0.0.1:8000');
    when(() => repository.listSessions()).thenAnswer((_) async => const []);
  });

  testWidgets('流式渲染工具调用中间态、逐字打字机输出以及结束态', (tester) async {
    final controller = StreamController<ChatSseEvent>();
    addTearDown(() => unawaited(controller.close()));

    when(
      () => repository.streamChat(
        message: '北京天气怎么样？',
        sessionId: any(named: 'sessionId'),
      ),
    ).thenAnswer((_) => controller.stream);

    await tester.pumpWidget(
      AiChatApp(repository: repository, loadInitialSessions: false),
    );

    // 输入并点击发送
    await tester.enterText(
      find.byKey(const Key('chat_input_field')),
      '北京天气怎么样？',
    );
    await tester.tap(find.byKey(const Key('chat_send_button')));
    await tester.pump();

    expect(find.text('北京天气怎么样？'), findsOneWidget);
    expect(find.text('思考中…'), findsOneWidget);

    // 1. 收到 tool_call：显示中间态卡片
    controller.add(
      const ToolCallSseEvent(
        id: 'tc_1',
        name: 'get_weather',
        arguments: '{"city":"北京"}',
      ),
    );
    await tester.pump();
    expect(find.text('正在调用 get_weather…'), findsOneWidget);

    // 2. 收到 tool_result：卡片状态更新为已调用
    controller.add(
      const ToolResultSseEvent(
        id: 'tc_1',
        name: 'get_weather',
        result: '{"city":"北京","temperature":6}',
        isError: false,
      ),
    );
    await tester.pump();
    expect(find.text('已调用 get_weather'), findsOneWidget);

    // 3. 逐片收到 token：打字机增量渲染 + 流式光标
    controller.add(const TokenSseEvent(delta: '北京目前 '));
    await tester.pump();
    expect(find.text('北京目前 ▍'), findsOneWidget);

    controller.add(const TokenSseEvent(delta: '6°C，晴朗。'));
    await tester.pump();
    expect(find.text('北京目前 6°C，晴朗。▍'), findsOneWidget);

    // 4. 收到 done：光标消失，展示完整文本
    controller.add(
      const DoneSseEvent(sessionId: 's1', finishReason: 'stop', iterations: 2),
    );
    unawaited(controller.close());
    await tester.pump();
    expect(find.text('北京目前 6°C，晴朗。'), findsOneWidget);
  });

  testWidgets('消息溢出视口时，流式输出会自动将列表滚到底部', (tester) async {
    tester.view.physicalSize = const Size(400, 500);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final controller = StreamController<ChatSseEvent>();

    when(() => repository.getSessionMessages('long_session')).thenAnswer(
      (_) async => List<ChatMessage>.generate(
        18,
        (i) => ChatMessage(
          id: 'seed_$i',
          role: i.isEven ? MessageRole.user : MessageRole.assistant,
          content: '历史消息 #$i —— 用于撑满视口测试自动滚动效果',
        ),
      ),
    );
    when(
      () => repository.streamChat(
        message: '最新一条问题',
        sessionId: 'long_session',
      ),
    ).thenAnswer((_) => controller.stream);

    final bloc = ChatBloc(repository: repository)
      ..add(const ChatSessionSelected('long_session'));
    // 注意 addTearDown 按 LIFO 顺序执行：先关流再关 Bloc，避免 emit.forEach 挂起
    addTearDown(bloc.close);
    addTearDown(() => unawaited(controller.close()));

    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider<ChatBloc>.value(
          value: bloc,
          child: const ChatPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final listFinder = find.byKey(const Key('chat_message_list'));
    final listView = tester.widget<ListView>(listFinder);
    final scrollController = listView.controller!;

    // 先手动滚回顶部，验证发新消息和流式输出时会主动滚回底部
    scrollController.jumpTo(0);
    await tester.pump();
    expect(scrollController.offset, 0);

    await tester.enterText(
      find.byKey(const Key('chat_input_field')),
      '最新一条问题',
    );
    await tester.tap(find.byKey(const Key('chat_send_button')));
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(scrollController.offset, greaterThan(0));
    expect(
      scrollController.offset,
      closeTo(scrollController.position.maxScrollExtent, 1.0),
    );

    controller.add(
      const TokenSseEvent(delta: '这是一段很长的流式回复，确保列表始终跟随到底部。\n第二行内容\n第三行内容'),
    );
    controller.add(
      const DoneSseEvent(
        sessionId: 'long_session',
        finishReason: 'stop',
        iterations: 1,
      ),
    );
    unawaited(controller.close());
    await tester.pumpAndSettle();

    expect(
      scrollController.offset,
      closeTo(scrollController.position.maxScrollExtent, 1.0),
    );
    expect(find.textContaining('第三行内容'), findsOneWidget);
  });

  testWidgets('服务端返回错误事件时展示错误横幅且可关闭', (tester) async {
    when(
      () => repository.streamChat(
        message: '触发错误',
        sessionId: any(named: 'sessionId'),
      ),
    ).thenAnswer(
      (_) => Stream<ChatSseEvent>.fromIterable(const [
        ErrorSseEvent(
          code: 'missing_api_key',
          message: '未配置 DEEPSEEK_API_KEY',
        ),
      ]),
    );

    await tester.pumpWidget(
      AiChatApp(repository: repository, loadInitialSessions: false),
    );

    await tester.enterText(find.byKey(const Key('chat_input_field')), '触发错误');
    await tester.tap(find.byKey(const Key('chat_send_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat_error_banner')), findsOneWidget);
    expect(find.text('未配置 DEEPSEEK_API_KEY'), findsOneWidget);

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat_error_banner')), findsNothing);
  });

  testWidgets('设置弹窗取消后正常关闭且不崩溃', (tester) async {
    await tester.pumpWidget(
      AiChatApp(repository: repository, loadInitialSessions: false),
    );

    await tester.tap(find.byTooltip('设置 API 地址'));
    await tester.pumpAndSettle();
    expect(find.text('后端 API 地址'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('后端 API 地址'), findsNothing);
  });

  testWidgets('设置弹窗保存后更新 Bloc 中的 baseUrl', (tester) async {
    // 用真实仓库验证 baseUrl 的写读与规范化（此流程不发起网络请求）。
    final httpRepository = HttpChatRepository(baseUrl: 'http://127.0.0.1:8000');
    await tester.pumpWidget(
      AiChatApp(repository: httpRepository, loadInitialSessions: false),
    );

    await tester.tap(find.byTooltip('设置 API 地址'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'API Base URL'),
      'http://10.0.2.2:8000',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(find.text('后端 API 地址'), findsNothing);
    expect(find.textContaining('http://10.0.2.2:8000'), findsOneWidget);
  });

  testWidgets('宽屏展示常驻侧边栏，且可折叠展开工具调用卡片详情', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    when(
      () => repository.streamChat(
        message: '北京今天天气怎么样？',
        sessionId: any(named: 'sessionId'),
      ),
    ).thenAnswer(
      (_) => Stream<ChatSseEvent>.fromIterable(const [
        SessionSseEvent(sessionId: 's_wide'),
        ToolCallSseEvent(
          id: 'tc_wide',
          name: 'get_weather',
          arguments: '{"city":"北京"}',
        ),
        ToolResultSseEvent(
          id: 'tc_wide',
          name: 'get_weather',
          result: '{"city":"北京","temperature":6,"condition":"晴朗"}',
          isError: false,
        ),
        TokenSseEvent(delta: '北京目前 **6°C**，晴朗。'),
        DoneSseEvent(
          sessionId: 's_wide',
          finishReason: 'stop',
          iterations: 2,
        ),
      ]),
    );

    await tester.pumpWidget(
      AiChatApp(repository: repository, loadInitialSessions: false),
    );
    await tester.pumpAndSettle();

    // 宽屏下历史会话侧边栏常驻可见
    expect(find.text('历史会话'), findsOneWidget);
    expect(find.byTooltip('设置 API 地址'), findsOneWidget);
    expect(find.byTooltip('新建对话'), findsOneWidget);

    // 点击推荐卡片触发对话
    await tester.tap(find.text('北京今天天气怎么样？'));
    await tester.pumpAndSettle();

    expect(find.text('已调用 get_weather'), findsOneWidget);
    // 完成后默认收起详情并展示精简摘要；点击后可展开查看 JSON 详情
    await tester.tap(find.text('已调用 get_weather'));
    await tester.pumpAndSettle();
    expect(find.text('参数'), findsOneWidget);
    expect(find.text('返回'), findsOneWidget);
  });

  testWidgets('助手回复支持流式未闭合代码块与完整 Markdown（标题、列表、引用、表格）', (tester) async {
    final controller = StreamController<ChatSseEvent>();
    addTearDown(() => unawaited(controller.close()));

    when(
      () => repository.streamChat(
        message: '给我写个温度转换示例',
        sessionId: any(named: 'sessionId'),
      ),
    ).thenAnswer((_) => controller.stream);

    await tester.pumpWidget(
      AiChatApp(repository: repository, loadInitialSessions: false),
    );

    await tester.enterText(
      find.byKey(const Key('chat_input_field')),
      '给我写个温度转换示例',
    );
    await tester.tap(find.byKey(const Key('chat_send_button')));
    await tester.pump();

    // 1. 流式阶段：未闭合围栏代码块语言标签不应被光标污染
    controller.add(
      const TokenSseEvent(
        delta: '## 温度换算\n\n```python\ndef c_to_f(c):\n    return c * 9 / 5 + 32',
      ),
    );
    await tester.pump();
    expect(find.text('温度换算'), findsOneWidget);
    expect(find.text('python'), findsOneWidget);
    expect(find.text('复制代码'), findsOneWidget);
    expect(
      find.text('def c_to_f(c):\n    return c * 9 / 5 + 32▍'),
      findsOneWidget,
    );

    // 2. 闭合代码块并追加列表、引用与表格
    controller.add(
      const TokenSseEvent(
        delta: '\n```\n\n'
            '- **北京**：6°C\n'
            '- **上海**：14°C\n\n'
            '1. 先调用 `get_weather`\n'
            '2. 再执行换算\n\n'
            '> 提示：结果保留一位小数。\n\n'
            '| 城市 | 华氏度 |\n'
            '| --- | --- |\n'
            '| 上海 | 57.2°F |',
      ),
    );
    controller.add(
      const DoneSseEvent(sessionId: 's_md', finishReason: 'stop', iterations: 1),
    );
    unawaited(controller.close());
    await tester.pumpAndSettle();

    expect(find.text('python'), findsOneWidget);
    expect(find.text('def c_to_f(c):\n    return c * 9 / 5 + 32'), findsOneWidget);
    expect(find.text('1.'), findsOneWidget);
    expect(find.text('2.'), findsOneWidget);
    expect(find.text('提示：结果保留一位小数。'), findsOneWidget);
    expect(find.text('城市'), findsOneWidget);
    expect(find.text('57.2°F'), findsOneWidget);
  });
}
