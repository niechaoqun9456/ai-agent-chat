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

  group('ChatBloc transitions', () {
    blocTest<ChatBloc, ChatState>(
      'full stream path: loading -> streaming -> done',
      build: () {
        when(
          () => repository.streamChat(
            message: 'Beijing weather',
            sessionId: null,
          ),
        ).thenAnswer(
          (_) => Stream<ChatSseEvent>.fromIterable(const [
            SessionSseEvent(sessionId: 'sess_1'),
            ToolCallSseEvent(
              id: 'call_1',
              name: 'get_weather',
              arguments: '{"city":"Beijing"}',
            ),
            ToolResultSseEvent(
              id: 'call_1',
              name: 'get_weather',
              result: '{"city":"Beijing","temperature":6}',
              isError: false,
            ),
            TokenSseEvent(delta: 'Beijing '),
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
      act: (bloc) => bloc.add(const ChatMessageSent('Beijing weather')),
      expect: () => [
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.loading)
            .having((s) => s.messages.length, 'messages.length', 2)
            .having((s) => s.messages.last.isStreaming, 'isStreaming', true),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.loading)
            .having((s) => s.currentSessionId, 'sessionId', 'sess_1'),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.streaming)
            .having(
              (s) => s.messages.last.toolCalls.single.status,
              'tool status',
              ToolCallStatus.running,
            ),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.streaming)
            .having(
              (s) => s.messages.last.toolCalls.single.status,
              'tool status',
              ToolCallStatus.completed,
            ),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.streaming)
            .having((s) => s.messages.last.content, 'content', 'Beijing '),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.streaming)
            .having((s) => s.messages.last.content, 'content', 'Beijing 6°C'),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.done)
            .having((s) => s.messages.last.content, 'content', 'Beijing 6°C')
            .having((s) => s.messages.last.isStreaming, 'isStreaming', false),
      ],
    );

    blocTest<ChatBloc, ChatState>(
      'SSE error path removes empty assistant placeholder',
      build: () {
        when(
          () => repository.streamChat(message: 'hello', sessionId: null),
        ).thenAnswer(
          (_) => Stream<ChatSseEvent>.fromIterable(const [
            SessionSseEvent(sessionId: 'sess_err'),
            ErrorSseEvent(
              code: 'missing_api_key',
              message: 'DEEPSEEK_API_KEY is not set',
            ),
          ]),
        );
        return ChatBloc(repository: repository);
      },
      act: (bloc) => bloc.add(const ChatMessageSent('hello')),
      expect: () => [
        isA<ChatState>().having((s) => s.status, 'status', ChatStatus.loading),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.loading)
            .having((s) => s.currentSessionId, 'sessionId', 'sess_err'),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.error)
            .having((s) => s.errorMessage, 'error', 'DEEPSEEK_API_KEY is not set')
            .having((s) => s.messages.length, 'messages.length', 1),
      ],
    );

    blocTest<ChatBloc, ChatState>(
      'mid-stream network error keeps partial reply',
      build: () {
        when(
          () => repository.streamChat(message: 'tell a story', sessionId: null),
        ).thenAnswer((_) async* {
          yield const TokenSseEvent(delta: 'Once upon a time');
          throw ChatApiException('network disconnected');
        });
        return ChatBloc(repository: repository);
      },
      act: (bloc) => bloc.add(const ChatMessageSent('tell a story')),
      expect: () => [
        isA<ChatState>().having((s) => s.status, 'status', ChatStatus.loading),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.streaming)
            .having((s) => s.messages.last.content, 'content', 'Once upon a time'),
        isA<ChatState>()
            .having((s) => s.status, 'status', ChatStatus.error)
            .having((s) => s.errorMessage, 'error', 'network disconnected')
            .having((s) => s.messages.last.content, 'content', 'Once upon a time')
            .having((s) => s.messages.last.isStreaming, 'isStreaming', false),
      ],
    );

    blocTest<ChatBloc, ChatState>(
      'load session history and update API base URL',
      build: () {
        var currentUrl = 'http://127.0.0.1:8000';
        when(() => repository.baseUrl).thenAnswer((_) => currentUrl);
        when(() => repository.baseUrl = any()).thenAnswer((invocation) {
          currentUrl = invocation.positionalArguments.first as String;
          return currentUrl;
        });
        when(() => repository.getSessionMessages('s_old')).thenAnswer(
          (_) async => const [
            ChatMessage(id: 'm1', role: MessageRole.user, content: 'old question'),
            ChatMessage(id: 'm2', role: MessageRole.assistant, content: 'old answer'),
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
      'loads session list',
      build: () {
        when(() => repository.listSessions()).thenAnswer(
          (_) async => const [
            ChatSession(
              id: 's1',
              title: 'Weather check',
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