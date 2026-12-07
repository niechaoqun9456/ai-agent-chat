import 'package:ai_chat_app/bloc/chat_bloc.dart';
import 'package:ai_chat_app/data/chat_repository.dart';
import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_session.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockChatRepository extends Mock implements ChatRepository {}

void main() {
  late MockChatRepository repository;

  setUp(() {
    repository = MockChatRepository();
    when(() => repository.baseUrl).thenReturn('http://127.0.0.1:8000');
  });

  group('ChatBloc 状态迁移', () {
    blocTest<ChatBloc, ChatState>(
      '完整流式路径：loading -> streaming (tool_call / tool_result / token) -> done',
      build: () {
        when(
          () => repository.streamChat(
            message: '北京天气',
            sessionId: null,
          ),
        ).thenAnswer(
          (_) => Stream<ChatSseEvent>.fromIterable(const [
            SessionSseEvent(sessionId: 'sess_1'),
            ToolCallSseEvent(
              id: 'call_1',
              name: 'get_weather',
              arguments: '{"city":"北京"}',
            ),
            ToolResultSseEvent(
              id: 'call_1',
              name: 'get_weather',
              result: '{"city":"北京","temperature":6}',
              isError: false,
            ),
            TokenSseEvent(delta: '北京 '),
            TokenSseEvent(delta: '6°C'),
            DoneSseEvent(
              sessionId: 'sess_1',
              finishReason: 'stop',
              iterations: 2,
            ),
          ]),
        );
        return ChatBloc(repository: repository);
      },
      act: (bloc) => bloc.add(const ChatMessageSent('北京天气')),
      expect: () => [
        // 1. 发出请求 -> loading（落入用户消息 + 流式占位气泡）
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.loading)
            .having((s) => s.messages.length, 'messages.length', 2)
            .having((s) => s.messages.last.isStreaming, 'isStreaming', true),
        // 2. 收到 session 事件 -> 记录 sessionId，仍处于 loading 等待首包内容
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.loading)
            .having((s) => s.currentSessionId, 'sessionId', 'sess_1'),
        // 3. 收到 tool_call -> streaming，挂载运行中的工具卡片
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.streaming)
            .having(
              (s) => s.messages.last.toolCalls.single.status,
              'tool status',
              ToolCallStatus.running,
            ),
        // 4. 收到 tool_result -> streaming，工具卡片变为 completed
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.streaming)
            .having(
              (s) => s.messages.last.toolCalls.single.status,
              'tool status',
              ToolCallStatus.completed,
            ),
        // 5. 收到第一个 token -> streaming
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.streaming)
            .having((s) => s.messages.last.content, 'content', '北京 '),
        // 6. 收到第二个 token -> streaming
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.streaming)
            .having((s) => s.messages.last.content, 'content', '北京 6°C'),
        // 7. 收到 done -> done，结束流式光标
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.done)
            .having((s) => s.messages.last.content, 'content', '北京 6°C')
            .having((s) => s.messages.last.isStreaming, 'isStreaming', false),
      ],
    );

    blocTest<ChatBloc, ChatState>(
      'SSE error 路径：loading -> error，并清理空白助手占位气泡',
      build: () {
        when(
          () => repository.streamChat(message: '你好', sessionId: null),
        ).thenAnswer(
          (_) => Stream<ChatSseEvent>.fromIterable(const [
            SessionSseEvent(sessionId: 'sess_err'),
            ErrorSseEvent(
              code: 'missing_api_key',
              message: '未配置 DEEPSEEK_API_KEY',
            ),
          ]),
        );
        return ChatBloc(repository: repository);
      },
      act: (bloc) => bloc.add(const ChatMessageSent('你好')),
      expect: () => [
        isA<ChatState>().having((s) => s.status, 'status', ChatStatus.loading),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.loading)
            .having((s) => s.currentSessionId, 'sessionId', 'sess_err'),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.error)
            .having((s) => s.errorMessage, 'error', '未配置 DEEPSEEK_API_KEY')
            // 空白的助手占位气泡已被移除，只保留用户消息
            .having((s) => s.messages.length, 'messages.length', 1),
      ],
    );

    blocTest<ChatBloc, ChatState>(
      '流中途抛网络异常：loading -> streaming -> error，且保留已输出的半截回复',
      build: () {
        when(
          () => repository.streamChat(message: '讲个故事', sessionId: null),
        ).thenAnswer((_) async* {
          yield const TokenSseEvent(delta: '从前有座山');
          throw ChatApiException('网络断开');
        });
        return ChatBloc(repository: repository);
      },
      act: (bloc) => bloc.add(const ChatMessageSent('讲个故事')),
      expect: () => [
        isA<ChatState>().having((s) => s.status, 'status', ChatStatus.loading),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.streaming)
            .having((s) => s.messages.last.content, 'content', '从前有座山'),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.error)
            .having((s) => s.errorMessage, 'error', '网络断开')
            .having((s) => s.messages.last.content, 'content', '从前有座山')
            .having((s) => s.messages.last.isStreaming, 'isStreaming', false),
      ],
    );

    blocTest<ChatBloc, ChatState>(
      '切换历史会话与修改 API Base URL',
      build: () {
        var currentUrl = 'http://127.0.0.1:8000';
        when(() => repository.baseUrl).thenAnswer((_) => currentUrl);
        when(() => repository.baseUrl = any()).thenAnswer((invocation) {
          currentUrl = invocation.positionalArguments.first as String;
          return currentUrl;
        });
        when(() => repository.getSessionMessages('s_old')).thenAnswer(
          (_) async => const [
            ChatMessage(id: 'm1', role: MessageRole.user, content: '历史问题'),
            ChatMessage(id: 'm2', role: MessageRole.assistant, content: '历史回答'),
          ],
        );
        return ChatBloc(repository: repository);
      },
      act: (bloc) {
        bloc
          ..add(const ChatSessionSelected('s_old'))
          ..add(const ChatBaseUrlUpdated('https://box.example.com'));
      },
      expect: () => [
        isA<ChatState>().having((s) => s.status, 'status', ChatStatus.loading),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.done)
            .having((s) => s.currentSessionId, 'sessionId', 's_old')
            .having((s) => s.messages.length, 'messages.length', 2),
        isA<ChatState>()
            .having((s) => s.baseUrl, 'baseUrl', 'https://box.example.com'),
      ],
    );

    blocTest<ChatBloc, ChatState>(
      '加载会话列表成功',
      build: () {
        when(() => repository.listSessions()).thenAnswer(
          (_) async => const [
            ChatSession(
              id: 's1',
              title: '天气查询',
              createdAt: '2026-01-01',
              updatedAt: '2026-01-01',
            ),
          ],
        );
        return ChatBloc(repository: repository);
      },
      act: (bloc) => bloc.add(const ChatSessionsLoaded()),
      expect: () => [
        isA<ChatState>().having((s) => s.sessions.length, 'sessions', 1),
      ],
    );
  });
}
