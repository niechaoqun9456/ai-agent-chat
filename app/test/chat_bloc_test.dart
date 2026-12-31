import 'dart:async';
import 'dart:convert';

import 'package:ai_chat_app/bloc/chat_bloc.dart';
import 'package:ai_chat_app/data/chat_repository.dart';
import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_session.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';
import 'package:ai_chat_app/models/reasoning_effort.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';

import 'support/sync_test_harness.dart';

void main() {
  late MockChatRepository repository;

  setUpAll(() {
    registerFallbackValue(ReasoningEffort.high);
  });

  setUp(() {
    repository = MockChatRepository();
    when(() => repository.baseUrl).thenReturn('http://127.0.0.1:8000');
  });

  group('ChatBloc transitions', () {
    test('full sync path: reconciles IDs and finishes streaming', () async {
      final harness = SyncTestHarness(repository);
      addTearDown(harness.close);
      harness.replyWith(
        const [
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
          DoneSseEvent(sessionId: '', finishReason: 'stop', iterations: 2),
        ],
        sessionId: 'sess_1',
        assistantId: 'assistant_1',
      );

      final bloc = ChatBloc(repository: repository);
      addTearDown(bloc.close);
      bloc
        ..add(const ChatSyncStarted())
        ..add(const ChatMessageSent('Beijing weather'));

      await bloc.stream.firstWhere((s) => s.status == ChatStatus.done);

      expect(bloc.state.currentSessionId, 'sess_1');
      expect(bloc.state.messages.length, 2);
      expect(bloc.state.messages.first.id, 'msg_user_1');
      expect(bloc.state.messages.last.id, 'assistant_1');
      expect(bloc.state.messages.last.content, 'Beijing 6°C');
      expect(bloc.state.messages.last.isStreaming, isFalse);
      expect(
        bloc.state.messages.last.toolCalls.single.status,
        ToolCallStatus.completed,
      );
    });

    test('SSE error path removes empty assistant placeholder', () async {
      final harness = SyncTestHarness(repository);
      addTearDown(harness.close);
      harness.replyWith(const [
        ErrorSseEvent(
          code: 'missing_api_key',
          message: 'DEEPSEEK_API_KEY is not set',
        ),
      ], sessionId: 'sess_err');

      final bloc = ChatBloc(repository: repository);
      addTearDown(bloc.close);
      bloc
        ..add(const ChatSyncStarted())
        ..add(const ChatMessageSent('hello'));

      await bloc.stream.firstWhere((s) => s.status == ChatStatus.error);

      expect(bloc.state.currentSessionId, 'sess_err');
      expect(bloc.state.errorMessage, 'DEEPSEEK_API_KEY is not set');
      expect(bloc.state.messages.length, 1);
    });

    test('mid-stream SSE error keeps partial reply', () async {
      final harness = SyncTestHarness(repository);
      addTearDown(harness.close);
      harness.replyWith(const [
        TokenSseEvent(delta: 'Once upon a time'),
        ErrorSseEvent(
          code: 'network_disconnected',
          message: 'network disconnected',
        ),
      ], sessionId: 'sess_story');

      final bloc = ChatBloc(repository: repository);
      addTearDown(bloc.close);
      bloc
        ..add(const ChatSyncStarted())
        ..add(const ChatMessageSent('tell a story'));

      await bloc.stream.firstWhere((s) => s.status == ChatStatus.error);

      expect(bloc.state.errorMessage, 'network disconnected');
      expect(bloc.state.messages.last.content, 'Once upon a time');
      expect(bloc.state.messages.last.isStreaming, isFalse);
    });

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
          (_) async => ChatHistoryPage(
            messages: [
              ChatMessage.user(id: 'm1', content: 'old question'),
              ChatMessage.assistant(id: 'm2', content: 'old answer'),
            ],
            hasMore: false,
          ),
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
            .having((s) => s.messages.length, 'messages.length', 2)
            .having((s) => s.hasOlderMessages, 'hasOlderMessages', false),
        isA<ChatState>().having(
          (s) => s.baseUrl,
          'baseUrl',
          'https://box.example.com',
        ),
      ],
    );

    blocTest<ChatBloc, ChatState>(
      'loads older history with before cursor, prepends it, and updates paging state',
      build: () {
        when(() => repository.getSessionMessages('s_hist')).thenAnswer(
          (_) async => ChatHistoryPage(
            messages: [
              ChatMessage.user(id: 'm3', content: 'newer question'),
              ChatMessage.assistant(id: 'm4', content: 'newer answer'),
            ],
            hasMore: true,
            nextCursor: 30,
          ),
        );
        when(() => repository.getSessionMessages('s_hist', before: 30))
            .thenAnswer(
              (_) async => ChatHistoryPage(
                messages: [
                  ChatMessage.user(id: 'm1', content: 'older question'),
                  ChatMessage.assistant(id: 'm2', content: 'older answer'),
                ],
                hasMore: false,
              ),
            );
        return ChatBloc(repository: repository);
      },
      act: (bloc) async {
        bloc.add(const ChatSessionSelected('s_hist'));
        await bloc.stream.firstWhere(
          (s) => s.currentSessionId == 's_hist' && s.status == ChatStatus.done,
        );
        bloc.add(const ChatOlderMessagesRequested());
      },
      expect: () => [
        isA<ChatState>().having((s) => s.status, 'status', ChatStatus.loading),
        isA<ChatState>()
            .having((s) => s.currentSessionId, 'currentSessionId', 's_hist')
            .having((s) => s.messages.length, 'messages.length', 2)
            .having((s) => s.hasOlderMessages, 'hasOlderMessages', true)
            .having((s) => s.olderCursor, 'olderCursor', 30)
            .having((s) => s.isLoadingOlder, 'isLoadingOlder', false),
        isA<ChatState>().having(
          (s) => s.isLoadingOlder,
          'isLoadingOlder',
          true,
        ),
        isA<ChatState>()
            .having(
              (s) => s.messages.map((m) => m.id).toList(),
              'message ids',
              ['m1', 'm2', 'm3', 'm4'],
            )
            .having((s) => s.hasOlderMessages, 'hasOlderMessages', false)
            .having((s) => s.olderCursor, 'olderCursor', isNull)
            .having((s) => s.isLoadingOlder, 'isLoadingOlder', false),
      ],
      verify: (bloc) {
        verify(() => repository.getSessionMessages('s_hist', before: 30))
            .called(1);
      },
    );

    test(
      'older load failure does not clobber an active streaming turn',
      () async {
        final olderCompleter = Completer<ChatHistoryPage>();
        final harness = SyncTestHarness(repository);
        addTearDown(harness.close);
        when(() => repository.getSessionMessages('s_hist')).thenAnswer(
          (_) async => ChatHistoryPage(
            messages: [
              ChatMessage.user(id: 'm3', content: 'newer question'),
              ChatMessage.assistant(id: 'm4', content: 'newer answer'),
            ],
            hasMore: true,
            nextCursor: 30,
          ),
        );
        when(() => repository.getSessionMessages('s_hist', before: 30))
            .thenAnswer((_) => olderCompleter.future);
        harness.replyWith(const [], sessionId: 's_hist');

        final bloc = ChatBloc(repository: repository);
        addTearDown(bloc.close);
        bloc
          ..add(const ChatSyncStarted())
          ..add(const ChatSessionSelected('s_hist'));
        await bloc.stream.firstWhere(
          (s) => s.currentSessionId == 's_hist' && s.status == ChatStatus.done,
        );
        bloc.add(const ChatOlderMessagesRequested());
        await bloc.stream.firstWhere((s) => s.isLoadingOlder);

        bloc.add(const ChatMessageSent('hello'));
        await bloc.stream.firstWhere(
          (s) => s.status == ChatStatus.loading && s.messages.length == 4,
        );
        harness.emit(const TokenSseEvent(delta: 'Partial'));
        await bloc.stream.firstWhere(
          (s) =>
              s.status == ChatStatus.streaming &&
              s.messages.last.content == 'Partial',
        );

        olderCompleter.completeError(ChatApiException('offline'));
        await bloc.stream.firstWhere(
          (s) => !s.isLoadingOlder && s.status == ChatStatus.streaming,
        );

        expect(bloc.state.status, ChatStatus.streaming);
        expect(bloc.state.errorMessage, isNull);
        expect(bloc.state.messages.last.content, 'Partial');
      },
    );

    test('older load success does not clear an unrelated send error', () async {
      final olderCompleter = Completer<ChatHistoryPage>();
      final harness = SyncTestHarness(repository);
      addTearDown(harness.close);
      when(() => repository.getSessionMessages('s_hist')).thenAnswer(
        (_) async => ChatHistoryPage(
          messages: [
            ChatMessage.user(id: 'm3', content: 'newer question'),
            ChatMessage.assistant(id: 'm4', content: 'newer answer'),
          ],
          hasMore: true,
          nextCursor: 30,
        ),
      );
      when(() => repository.getSessionMessages('s_hist', before: 30))
          .thenAnswer((_) => olderCompleter.future);
      harness.replyWith(const [
        ErrorSseEvent(code: 'send_failed', message: 'network down'),
      ], sessionId: 's_hist');

      final bloc = ChatBloc(repository: repository);
      addTearDown(bloc.close);
      bloc
        ..add(const ChatSyncStarted())
        ..add(const ChatSessionSelected('s_hist'));
      await bloc.stream.firstWhere(
        (s) => s.currentSessionId == 's_hist' && s.status == ChatStatus.done,
      );
      bloc.add(const ChatOlderMessagesRequested());
      await bloc.stream.firstWhere((s) => s.isLoadingOlder);
      bloc.add(const ChatMessageSent('hello'));
      await bloc.stream.firstWhere(
        (s) => s.status == ChatStatus.error && s.errorMessage == 'network down',
      );

      olderCompleter.complete(
        ChatHistoryPage(
          messages: [
            ChatMessage.user(id: 'm1', content: 'older question'),
            ChatMessage.assistant(id: 'm2', content: 'older answer'),
          ],
          hasMore: false,
        ),
      );
      await bloc.stream.firstWhere(
        (s) => !s.isLoadingOlder && s.messages.any((m) => m.id == 'm1'),
      );

      expect(bloc.state.status, ChatStatus.error);
      expect(bloc.state.errorMessage, 'network down');
      expect(bloc.state.messages.map((m) => m.id).toList(), [
        'm1',
        'm2',
        'm3',
        'm4',
        'msg_user_1',
      ]);
    });

    test(
      'deleting a pending session ignores its in-flight selection response',
      () async {
        final selectionCompleter = Completer<ChatHistoryPage>();
        when(() => repository.getSessionMessages('s_b'))
            .thenAnswer((_) => selectionCompleter.future);
        when(() => repository.deleteSession('s_b')).thenAnswer((_) async {});

        final bloc = ChatBloc(repository: repository);
        addTearDown(bloc.close);
        bloc.add(const ChatSessionSelected('s_b'));
        await bloc.stream.firstWhere((s) => s.status == ChatStatus.loading);
        bloc.add(const ChatSessionDeleted('s_b'));
        await bloc.stream.firstWhere((s) => s.status == ChatStatus.initial);

        selectionCompleter.complete(
          ChatHistoryPage(
            messages: [ChatMessage.user(id: 'm1', content: 'stale')],
            hasMore: false,
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(bloc.state.currentSessionId, isNull);
        expect(bloc.state.messages, isEmpty);
        expect(bloc.state.status, ChatStatus.initial);
      },
    );

    test(
      'deleting the old current session keeps a pending new selection alive',
      () async {
        final selectionCompleter = Completer<ChatHistoryPage>();
        when(() => repository.getSessionMessages('s_a')).thenAnswer(
          (_) async => ChatHistoryPage(
            messages: [ChatMessage.user(id: 'a1', content: 'A')],
            hasMore: false,
          ),
        );
        when(() => repository.getSessionMessages('s_b'))
            .thenAnswer((_) => selectionCompleter.future);
        when(() => repository.deleteSession('s_a')).thenAnswer((_) async {});

        final bloc = ChatBloc(repository: repository);
        addTearDown(bloc.close);
        bloc.add(const ChatSessionSelected('s_a'));
        await bloc.stream.firstWhere((s) => s.currentSessionId == 's_a');
        bloc.add(const ChatSessionSelected('s_b'));
        await bloc.stream.firstWhere((s) => s.status == ChatStatus.loading);
        bloc.add(const ChatSessionDeleted('s_a'));
        await bloc.stream.firstWhere(
          (s) => s.currentSessionId == null && s.messages.isEmpty,
        );

        selectionCompleter.complete(
          ChatHistoryPage(
            messages: [ChatMessage.user(id: 'b1', content: 'B')],
            hasMore: false,
          ),
        );
        await bloc.stream.firstWhere((s) => s.currentSessionId == 's_b');

        expect(bloc.state.messages.single.id, 'b1');
        expect(bloc.state.status, ChatStatus.done);
      },
    );

    test('interleaved thinking and tool calls preserve block order and finalize active thinking', () async {
      final harness = SyncTestHarness(repository);
      addTearDown(harness.close);
      harness.replyWith(
        const [
          ThinkingSseEvent(delta: 'Check Shanghai '),
          ThinkingSseEvent(delta: 'first.'),
          ToolCallSseEvent(
            id: 'call_sh',
            name: 'get_weather',
            arguments: '{"city":"Shanghai"}',
          ),
          ToolResultSseEvent(
            id: 'call_sh',
            name: 'get_weather',
            result: '{"city":"Shanghai","temperature":22}',
            isError: false,
          ),
          ThinkingSseEvent(delta: 'Got 22°C, reply now.'),
          TokenSseEvent(delta: 'Shanghai is 22°C.'),
          DoneSseEvent(sessionId: '', finishReason: 'stop', iterations: 2),
        ],
        sessionId: 'sess_think',
        assistantId: 'assistant_think',
      );
      final bloc = ChatBloc(repository: repository);
      addTearDown(bloc.close);
      bloc
        ..add(const ChatSyncStarted())
        ..add(const ChatMessageSent('Compare Shanghai and Tokyo'));

      await bloc.stream.firstWhere((s) => s.status == ChatStatus.done);

      final assistant = bloc.state.messages.last;
      expect(assistant.id, 'assistant_think');
      expect(assistant.isStreaming, isFalse);
      expect(assistant.content, 'Shanghai is 22°C.');
      expect(assistant.blocks.length, 4);
      expect(
        assistant.blocks[0],
        isA<ThinkingBlock>()
            .having((b) => b.content, 'content', 'Check Shanghai first.')
            .having((b) => b.isStreaming, 'isStreaming', false)
            .having((b) => b.durationMs, 'durationMs', isNotNull),
      );
      expect(
        assistant.blocks[1],
        isA<ToolCallBlock>()
            .having((b) => b.trace.name, 'name', 'get_weather')
            .having((b) => b.trace.status, 'status', ToolCallStatus.completed),
      );
      expect(
        assistant.blocks[2],
        isA<ThinkingBlock>()
            .having((b) => b.content, 'content', 'Got 22°C, reply now.')
            .having((b) => b.isStreaming, 'isStreaming', false),
      );
      expect(
        assistant.blocks[3],
        isA<TextBlock>().having(
          (b) => b.content,
          'content',
          'Shanghai is 22°C.',
        ),
      );
    });

    test('updates reasoning effort and forwards it to sendMessage', () async {
      final harness = SyncTestHarness(repository);
      addTearDown(harness.close);
      harness.replyWith(const [
        TokenSseEvent(delta: 'Solved.'),
        DoneSseEvent(sessionId: '', finishReason: 'stop', iterations: 1),
      ], sessionId: 's_max');
      final bloc = ChatBloc(repository: repository);
      addTearDown(bloc.close);
      bloc
        ..add(const ChatSyncStarted())
        ..add(const ChatReasoningEffortChanged(ReasoningEffort.max))
        ..add(const ChatMessageSent('hard problem'));

      await bloc.stream.firstWhere((s) => s.status == ChatStatus.done);

      expect(bloc.state.reasoningEffort, ReasoningEffort.max);
      expect(bloc.state.messages.last.content, 'Solved.');
      verify(
        () => repository.sendMessage(
          message: 'hard problem',
          sessionId: null,
          reasoningEffort: ReasoningEffort.max,
          clientMessageId: any(named: 'clientMessageId'),
        ),
      ).called(1);
    });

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

  group('HttpChatRepository timeline decoding', () {
    test(
      'decodes server timeline blocks including explicit tool is_error flag',
      () async {
        final mockClient = MockClient((request) async {
          expect(request.url.path, '/api/sessions/s_hist/messages');
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'session': {
                  'id': 's_hist',
                  'title': 'Weather',
                  'created_at': '2026-12-09',
                  'updated_at': '2026-12-09',
                },
                'messages': [
                  {
                    'id': 'msg_1',
                    'role': 'user',
                    'blocks': [
                      {
                        'type': 'text',
                        'id': 'text_1',
                        'content': 'Shanghai weather?',
                      },
                    ],
                  },
                  {
                    'id': 'msg_4',
                    'role': 'assistant',
                    'blocks': [
                      {
                        'type': 'thinking',
                        'id': 'think_2',
                        'content': 'Call get_weather for Shanghai.',
                      },
                      {
                        'type': 'tool_call',
                        'id': 'tc_1',
                        'name': 'get_weather',
                        'arguments': '{"city":"Shanghai"}',
                        'result': '{"city":"Shanghai","temperature":22,"condition":"Sunny"}',
                        'is_error': false,
                      },
                      {
                        'type': 'tool_call',
                        'id': 'tc_2',
                        'name': 'backup_lookup',
                        'arguments': '{}',
                        'result': 'timed out after 5s',
                        'is_error': true,
                      },
                      {
                        'type': 'thinking',
                        'id': 'think_4',
                        'content': 'Got 22°C Sunny, summarize clearly.',
                      },
                      {
                        'type': 'text',
                        'id': 'text_4',
                        'content': 'Shanghai is 22°C and sunny.',
                      },
                    ],
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        final repo = HttpChatRepository(
          baseUrl: 'http://127.0.0.1:8000',
          httpClient: mockClient,
        );
        final page = await repo.getSessionMessages('s_hist');
        final messages = page.messages;

        expect(page.hasMore, isFalse);
        expect(page.nextCursor, isNull);
        expect(messages.length, 2);
        expect(messages[0].content, 'Shanghai weather?');
        final assistant = messages[1];
        expect(assistant.content, 'Shanghai is 22°C and sunny.');
        expect(assistant.blocks.length, 5);
        expect(
          assistant.blocks[0],
          isA<ThinkingBlock>().having(
            (b) => b.content,
            'content',
            'Call get_weather for Shanghai.',
          ),
        );
        expect(
          assistant.blocks[1],
          isA<ToolCallBlock>()
              .having((b) => b.trace.name, 'name', 'get_weather')
              .having((b) => b.trace.status, 'status', ToolCallStatus.completed)
              .having(
                (b) => b.trace.result,
                'result',
                contains('"temperature":22'),
              ),
        );
        expect(
          assistant.blocks[2],
          isA<ToolCallBlock>()
              .having((b) => b.trace.name, 'name', 'backup_lookup')
              .having((b) => b.trace.status, 'status', ToolCallStatus.failed)
              .having((b) => b.trace.result, 'result', 'timed out after 5s'),
        );
        expect(
          assistant.blocks[3],
          isA<ThinkingBlock>().having(
            (b) => b.content,
            'content',
            'Got 22°C Sunny, summarize clearly.',
          ),
        );
        expect(
          assistant.blocks[4],
          isA<TextBlock>().having(
            (b) => b.content,
            'content',
            'Shanghai is 22°C and sunny.',
          ),
        );
      },
    );

    test('decodes the cancelled flag on a stopped assistant turn', () async {
      final mockClient = MockClient((request) async {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'session': {
                'id': 's_stop',
                'title': 'Stopped',
                'created_at': '2026-12-10',
                'updated_at': '2026-12-10',
              },
              'messages': [
                {
                  'id': 'msg_1',
                  'role': 'user',
                  'blocks': [
                    {'type': 'text', 'id': 'text_1', 'content': 'Plan a trip'},
                  ],
                },
                {
                  'id': 'msg_2',
                  'role': 'assistant',
                  'cancelled': true,
                  'blocks': [
                    {
                      'type': 'thinking',
                      'id': 'think_2',
                      'content': 'Started planning, then stopped.',
                    },
                  ],
                },
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final repo = HttpChatRepository(
        baseUrl: 'http://127.0.0.1:8000',
        httpClient: mockClient,
      );
      final page = await repo.getSessionMessages('s_stop');
      final messages = page.messages;

      expect(messages.last.isCancelled, isTrue);
      expect(messages.last.isStreaming, isFalse);
      expect(messages.last.content, isEmpty);
      expect(messages.last.blocks.single, isA<ThinkingBlock>());
    });

    test(
      'sends before/limit pagination params and decodes older-page metadata',
      () async {
        final mockClient = MockClient((request) async {
          expect(request.url.path, '/api/sessions/s_page/messages');
          expect(request.url.queryParameters, {'limit': '20', 'before': '42'});
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'session': {
                  'id': 's_page',
                  'title': 'Paged',
                  'created_at': '2026-12-11',
                  'updated_at': '2026-12-11',
                },
                'messages': [
                  {
                    'id': 'msg_7',
                    'role': 'user',
                    'blocks': [
                      {
                        'type': 'text',
                        'id': 'text_7',
                        'content': 'Earlier question',
                      },
                    ],
                  },
                ],
                'has_more': true,
                'next_cursor': 12,
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        final repo = HttpChatRepository(
          baseUrl: 'http://127.0.0.1:8000',
          httpClient: mockClient,
        );
        final page = await repo.getSessionMessages('s_page', before: 42);

        expect(page.messages.single.content, 'Earlier question');
        expect(page.hasMore, isTrue);
        expect(page.nextCursor, 12);
      },
    );

    test('sendMessage sends thinking and reasoning_effort payload per effort choice', () async {
      final capturedBodies = <Map<String, dynamic>>[];
      final mockClient = MockClient((request) async {
        capturedBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'session_id': 's1',
              'turn_id': 't1',
              'user_message_id': 'u1',
              'assistant_message_id': 'a1',
            }),
          ),
          202,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final repo = HttpChatRepository(
        baseUrl: 'http://127.0.0.1:8000',
        httpClient: mockClient,
      );

      await repo.sendMessage(
        message: 'quick',
        reasoningEffort: ReasoningEffort.off,
      );
      await repo.sendMessage(
        message: 'deep',
        reasoningEffort: ReasoningEffort.max,
      );

      expect(capturedBodies[0]['thinking'], false);
      expect(capturedBodies[0].containsKey('reasoning_effort'), isFalse);
      expect(capturedBodies[1]['thinking'], true);
      expect(capturedBodies[1]['reasoning_effort'], 'max');
    });

    test('ChatGenerationCancelled cancels the server turn and preserves partial output', () async {
      final harness = SyncTestHarness(repository);
      addTearDown(harness.close);
      harness.replyWith(const [], sessionId: 's_cancel');
      harness.cancelYields();

      final bloc = ChatBloc(repository: repository);
      addTearDown(bloc.close);
      bloc
        ..add(const ChatSyncStarted())
        ..add(const ChatMessageSent('long answer'));
      await bloc.stream.firstWhere(
        (s) => s.messages.last.id == 'assistant_turn_1',
      );

      harness.emit(
        const ToolCallSseEvent(
          id: 'tc_run',
          name: 'get_weather',
          arguments: '{"city":"Beijing"}',
        ),
      );
      await bloc.stream.firstWhere((s) => s.messages.last.toolCalls.isNotEmpty);
      harness.emit(const TokenSseEvent(delta: 'Partial answer'));
      await bloc.stream.firstWhere(
        (s) =>
            s.status == ChatStatus.streaming &&
            s.messages.last.content == 'Partial answer',
      );

      bloc.add(const ChatGenerationCancelled());
      await bloc.stream.firstWhere((s) => s.messages.last.isCancelled);

      verify(() => repository.cancelSessionTurn('s_cancel')).called(1);
      expect(bloc.state.status, ChatStatus.done);
      expect(bloc.state.errorMessage, isNull);
      final assistant = bloc.state.messages.last;
      expect(assistant.isStreaming, isFalse);
      expect(assistant.content, 'Partial answer');
      expect(assistant.toolCalls.single.status, ToolCallStatus.failed);
      expect(assistant.toolCalls.single.result, 'Cancelled');
    });

    test('HttpChatRepository swallows RequestAbortedException on sync stream abort', () async {
      final mockClient = MockClient.streaming((request, bodyStream) async {
        throw http.RequestAbortedException(request.url);
      });
      final repo = HttpChatRepository(
        baseUrl: 'http://127.0.0.1:8000',
        httpClient: mockClient,
      );
      final abort = Completer<void>()..complete();
      final events = await repo
          .subscribeEvents(abortTrigger: abort.future)
          .toList();
      expect(events, isEmpty);
    });
  });
}
