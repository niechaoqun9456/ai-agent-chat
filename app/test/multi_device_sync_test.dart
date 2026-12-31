import 'dart:async';
import 'dart:convert';

import 'package:ai_chat_app/bloc/chat_bloc.dart';
import 'package:ai_chat_app/data/chat_repository.dart';
import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_session.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';
import 'package:ai_chat_app/models/reasoning_effort.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';

class MockChatRepository extends Mock implements ChatRepository {}

void main() {
  group('Multi-device ChatBloc sync', () {
    test(
      'mobile send and web watcher both render real-time turn without duplicate messages',
      () async {
        final bus = StreamController<ChatSseEvent>.broadcast();
        addTearDown(() => unawaited(bus.close()));

        final mobileRepo = MockChatRepository();
        final webRepo = MockChatRepository();
        when(() => mobileRepo.baseUrl).thenReturn('http://127.0.0.1:8000');
        when(() => webRepo.baseUrl).thenReturn('http://127.0.0.1:8000');

        when(
          () => mobileRepo.subscribeEvents(
            sinceSeq: any(named: 'sinceSeq'),
            abortTrigger: any(named: 'abortTrigger'),
          ),
        ).thenAnswer((_) => bus.stream);
        when(
          () => webRepo.subscribeEvents(
            sinceSeq: any(named: 'sinceSeq'),
            abortTrigger: any(named: 'abortTrigger'),
          ),
        ).thenAnswer((_) => bus.stream);

        when(() => mobileRepo.getSessionMessages('s_shared')).thenAnswer(
          (_) async => const ChatHistoryPage(messages: [], hasMore: false),
        );
        when(() => webRepo.getSessionMessages('s_shared')).thenAnswer(
          (_) async => const ChatHistoryPage(messages: [], hasMore: false),
        );

        String? capturedClientId;
        when(
          () => mobileRepo.sendMessage(
            message: 'Hello from mobile',
            sessionId: 's_shared',
            reasoningEffort: ReasoningEffort.high,
            clientMessageId: any(named: 'clientMessageId'),
          ),
        ).thenAnswer((invocation) async {
          capturedClientId =
              invocation.namedArguments[#clientMessageId] as String?;
          // Broadcast turn_started just as the server does.
          bus.add(
            TurnStartedSseEvent(
              seq: 1,
              sessionId: 's_shared',
              turnId: 'turn_1',
              assistantMessageId: 'assistant_turn_1',
              clientMessageId: capturedClientId,
              userMessage: ChatMessage.user(
                id: 'msg_10',
                content: 'Hello from mobile',
              ),
              session: const ChatSession(
                id: 's_shared',
                title: 'Hello from mobile',
                createdAt: '2026-12-31',
                updatedAt: '2026-12-31',
              ),
            ),
          );
          return TurnStartResponse(
            sessionId: 's_shared',
            turnId: 'turn_1',
            userMessageId: 'msg_10',
            assistantMessageId: 'assistant_turn_1',
            clientMessageId: capturedClientId,
          );
        });

        final mobileBloc = ChatBloc(repository: mobileRepo);
        final webBloc = ChatBloc(repository: webRepo);
        addTearDown(mobileBloc.close);
        addTearDown(webBloc.close);

        mobileBloc
          ..add(const ChatSyncStarted())
          ..add(const ChatSessionSelected('s_shared'));
        webBloc
          ..add(const ChatSyncStarted())
          ..add(const ChatSessionSelected('s_shared'));

        await Future<void>.delayed(Duration.zero);

        mobileBloc.add(const ChatMessageSent('Hello from mobile'));
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // Both devices see the single user message + streaming assistant placeholder.
        expect(mobileBloc.state.messages.length, 2);
        expect(mobileBloc.state.messages.first.id, 'msg_10');
        expect(webBloc.state.messages.length, 2);
        expect(webBloc.state.messages.first.content, 'Hello from mobile');
        expect(webBloc.state.status, ChatStatus.loading);

        // Stream thinking + tokens + done across the shared bus.
        bus
          ..add(
            const ThinkingSseEvent(
              seq: 2,
              sessionId: 's_shared',
              turnId: 'turn_1',
              assistantMessageId: 'assistant_turn_1',
              delta: 'Thinking...',
            ),
          )
          ..add(
            const TokenSseEvent(
              seq: 3,
              sessionId: 's_shared',
              turnId: 'turn_1',
              assistantMessageId: 'assistant_turn_1',
              delta: 'Hi there!',
            ),
          )
          ..add(
            const DoneSseEvent(
              seq: 4,
              sessionId: 's_shared',
              turnId: 'turn_1',
              assistantMessageId: 'assistant_turn_1',
              finishReason: 'stop',
              iterations: 1,
            ),
          );

        await Future<void>.delayed(const Duration(milliseconds: 10));

        for (final bloc in [mobileBloc, webBloc]) {
          expect(bloc.state.status, ChatStatus.done);
          expect(bloc.state.messages.length, 2);
          expect(bloc.state.messages.last.id, 'assistant_turn_1');
          expect(bloc.state.messages.last.content, 'Hi there!');
          expect(bloc.state.messages.last.isStreaming, isFalse);
          expect(
            bloc.state.messages.last.blocks.first,
            isA<ThinkingBlock>().having((b) => b.content, 'content', 'Thinking...'),
          );
        }
      },
    );

    test(
      'blank New chat tab auto-follows a new session started on another device',
      () async {
        final bus = StreamController<ChatSseEvent>.broadcast();
        addTearDown(() => unawaited(bus.close()));

        final repo = MockChatRepository();
        when(() => repo.baseUrl).thenReturn('http://127.0.0.1:8000');
        when(
          () => repo.subscribeEvents(
            sinceSeq: any(named: 'sinceSeq'),
            abortTrigger: any(named: 'abortTrigger'),
          ),
        ).thenAnswer((_) => bus.stream);

        final bloc = ChatBloc(repository: repo);
        addTearDown(bloc.close);

        bloc.add(const ChatSyncStarted());
        await Future<void>.delayed(Duration.zero);
        expect(bloc.state.currentSessionId, isNull);
        expect(bloc.state.messages, isEmpty);

        bus.add(
          TurnStartedSseEvent(
            seq: 1,
            sessionId: 's_new',
            turnId: 'turn_new',
            assistantMessageId: 'assistant_new',
            userMessage: ChatMessage.user(id: 'msg_new', content: 'Hello web'),
            session: const ChatSession(
              id: 's_new',
              title: 'Hello web',
              createdAt: 't1',
              updatedAt: 't1',
            ),
          ),
        );
        await bloc.stream.firstWhere(
          (s) => s.currentSessionId == 's_new' && s.messages.length == 2,
        );

        expect(bloc.state.messages.first.content, 'Hello web');
        expect(bloc.state.sessions.single.id, 's_new');
        expect(bloc.state.status, ChatStatus.loading);
      },
    );

    test(
      'late-joining device hydrates active_turn snapshot and continues live deltas',
      () async {
        final bus = StreamController<ChatSseEvent>.broadcast();
        addTearDown(() => unawaited(bus.close()));

        final repo = MockChatRepository();
        when(() => repo.baseUrl).thenReturn('http://127.0.0.1:8000');
        when(
          () => repo.subscribeEvents(
            sinceSeq: any(named: 'sinceSeq'),
            abortTrigger: any(named: 'abortTrigger'),
          ),
        ).thenAnswer((_) => bus.stream);

        when(() => repo.getSessionMessages('s_live')).thenAnswer(
          (_) async => ChatHistoryPage(
            messages: [
              ChatMessage.user(id: 'msg_1', content: 'Long question'),
            ],
            hasMore: false,
            latestSeq: 5,
            activeTurn: ActiveTurnSnapshot(
              turnId: 'turn_live',
              sessionId: 's_live',
              userMessageId: 'msg_1',
              assistantMessage: ChatMessage(
                id: 'assistant_turn_live',
                role: MessageRole.assistant,
                isStreaming: true,
                blocks: const [
                  TextBlock(id: 't1', content: 'First half '),
                ],
              ),
            ),
          ),
        );

        final bloc = ChatBloc(repository: repo);
        addTearDown(bloc.close);

        bloc
          ..add(const ChatSyncStarted())
          ..add(const ChatSessionSelected('s_live'));
        await bloc.stream.firstWhere(
          (s) => s.currentSessionId == 's_live' && s.status == ChatStatus.streaming,
        );

        expect(bloc.state.messages.length, 2);
        expect(bloc.state.messages.last.content, 'First half ');
        expect(bloc.state.messages.last.isStreaming, isTrue);

        // Stale event with seq <= latestSeq (5) is ignored; seq 6 appends cleanly.
        bus
          ..add(
            const TokenSseEvent(
              seq: 5,
              sessionId: 's_live',
              turnId: 'turn_live',
              assistantMessageId: 'assistant_turn_live',
              delta: 'First half ',
            ),
          )
          ..add(
            const TokenSseEvent(
              seq: 6,
              sessionId: 's_live',
              turnId: 'turn_live',
              assistantMessageId: 'assistant_turn_live',
              delta: 'second half.',
            ),
          )
          ..add(
            const DoneSseEvent(
              seq: 7,
              sessionId: 's_live',
              turnId: 'turn_live',
              assistantMessageId: 'assistant_turn_live',
              finishReason: 'stop',
              iterations: 1,
            ),
          );

        await bloc.stream.firstWhere((s) => s.status == ChatStatus.done);
        expect(bloc.state.messages.last.content, 'First half second half.');
        expect(bloc.state.messages.last.isStreaming, isFalse);
      },
    );

    test(
      'cancel on one device invokes REST cancel and remote CancelledSseEvent finalizes both',
      () async {
        final bus = StreamController<ChatSseEvent>.broadcast();
        addTearDown(() => unawaited(bus.close()));

        final repo = MockChatRepository();
        when(() => repo.baseUrl).thenReturn('http://127.0.0.1:8000');
        when(
          () => repo.subscribeEvents(
            sinceSeq: any(named: 'sinceSeq'),
            abortTrigger: any(named: 'abortTrigger'),
          ),
        ).thenAnswer((_) => bus.stream);
        when(() => repo.getSessionMessages('s_cancel')).thenAnswer(
          (_) async => const ChatHistoryPage(messages: [], hasMore: false),
        );
        when(() => repo.cancelSessionTurn('s_cancel')).thenAnswer((_) async {
          bus.add(
            const CancelledSseEvent(
              seq: 3,
              sessionId: 's_cancel',
              turnId: 'turn_c',
              assistantMessageId: 'assistant_c',
            ),
          );
        });

        final bloc = ChatBloc(repository: repo);
        addTearDown(bloc.close);

        bloc
          ..add(const ChatSyncStarted())
          ..add(const ChatSessionSelected('s_cancel'));
        await bloc.stream.firstWhere((s) => s.currentSessionId == 's_cancel');

        bus
          ..add(
            TurnStartedSseEvent(
              seq: 1,
              sessionId: 's_cancel',
              turnId: 'turn_c',
              assistantMessageId: 'assistant_c',
              userMessage: ChatMessage.user(id: 'msg_1', content: 'Stop me'),
            ),
          )
          ..add(
            const TokenSseEvent(
              seq: 2,
              sessionId: 's_cancel',
              turnId: 'turn_c',
              assistantMessageId: 'assistant_c',
              delta: 'Partial text',
            ),
          );
        await bloc.stream.firstWhere((s) => s.status == ChatStatus.streaming);

        bloc.add(const ChatGenerationCancelled());
        await bloc.stream.firstWhere((s) => s.status == ChatStatus.done);

        verify(() => repo.cancelSessionTurn('s_cancel')).called(1);
        expect(bloc.state.messages.last.isCancelled, isTrue);
        expect(bloc.state.messages.last.isStreaming, isFalse);
        expect(bloc.state.messages.last.content, 'Partial text');
      },
    );

    test(
      'syncs remote session creation, deletion, and resyncs after sequence gap',
      () async {
        final bus = StreamController<ChatSseEvent>.broadcast();
        addTearDown(() => unawaited(bus.close()));

        final repo = MockChatRepository();
        when(() => repo.baseUrl).thenReturn('http://127.0.0.1:8000');
        when(
          () => repo.subscribeEvents(
            sinceSeq: any(named: 'sinceSeq'),
            abortTrigger: any(named: 'abortTrigger'),
          ),
        ).thenAnswer((_) => bus.stream);
        when(() => repo.listSessions()).thenAnswer(
          (_) async => const [
            ChatSession(
              id: 's_resynced',
              title: 'Resynced chat',
              createdAt: 't',
              updatedAt: 't',
            ),
          ],
        );

        final bloc = ChatBloc(repository: repo);
        addTearDown(bloc.close);

        bloc.add(const ChatSyncStarted());
        await Future<void>.delayed(Duration.zero);

        bus.add(
          const SessionCreatedSseEvent(
            seq: 1,
            session: ChatSession(
              id: 's_remote',
              title: 'Created on phone',
              createdAt: 't1',
              updatedAt: 't1',
            ),
          ),
        );
        await bloc.stream.firstWhere(
          (s) => s.sessions.any((item) => item.id == 's_remote'),
        );

        bus.add(const SessionDeletedSseEvent(seq: 2, sessionId: 's_remote'));
        await bloc.stream.firstWhere((s) => s.sessions.isEmpty);

        // Ring buffer overflow signal triggers full session list reload.
        bus.add(
          const SyncReadySseEvent(latestSeq: 500, resyncRequired: true),
        );
        await bloc.stream.firstWhere(
          (s) => s.sessions.any((item) => item.id == 's_resynced'),
        );
        verify(() => repo.listSessions()).called(1);
      },
    );

    test(
      'auto-reconnects sync stream with sinceSeq after disconnect',
      () async {
        final receivedSinceSeqs = <int?>[];
        final firstStream = StreamController<ChatSseEvent>();
        final secondStream = StreamController<ChatSseEvent>();
        addTearDown(() => unawaited(firstStream.close()));
        addTearDown(() => unawaited(secondStream.close()));

        final repo = MockChatRepository();
        when(() => repo.baseUrl).thenReturn('http://127.0.0.1:8000');
        var callCount = 0;
        when(
          () => repo.subscribeEvents(
            sinceSeq: any(named: 'sinceSeq'),
            abortTrigger: any(named: 'abortTrigger'),
          ),
        ).thenAnswer((invocation) {
          receivedSinceSeqs.add(invocation.namedArguments[#sinceSeq] as int?);
          callCount++;
          return callCount == 1 ? firstStream.stream : secondStream.stream;
        });

        final bloc = ChatBloc(
          repository: repo,
          syncReconnectDelay: const Duration(milliseconds: 10),
        );
        addTearDown(bloc.close);

        bloc.add(const ChatSyncStarted());
        await Future<void>.delayed(Duration.zero);

        firstStream.add(
          const SessionCreatedSseEvent(
            seq: 9,
            session: ChatSession(
              id: 's_9',
              title: 'Before drop',
              createdAt: 't',
              updatedAt: 't',
            ),
          ),
        );
        await bloc.stream.firstWhere((s) => s.sessions.length == 1);

        // Simulate network drop.
        await firstStream.close();
        await Future<void>.delayed(const Duration(milliseconds: 40));

        expect(receivedSinceSeqs, [null, 9]);
      },
    );

    test(
      'reconnect applies replayed events that follow sync_ready',
      () async {
        final firstStream = StreamController<ChatSseEvent>();
        final secondStream = StreamController<ChatSseEvent>();
        addTearDown(() => unawaited(firstStream.close()));
        addTearDown(() => unawaited(secondStream.close()));

        final repo = MockChatRepository();
        when(() => repo.baseUrl).thenReturn('http://127.0.0.1:8000');
        var callCount = 0;
        when(
          () => repo.subscribeEvents(
            sinceSeq: any(named: 'sinceSeq'),
            abortTrigger: any(named: 'abortTrigger'),
          ),
        ).thenAnswer((_) {
          callCount++;
          return callCount == 1 ? firstStream.stream : secondStream.stream;
        });

        final bloc = ChatBloc(
          repository: repo,
          syncReconnectDelay: const Duration(milliseconds: 10),
        );
        addTearDown(bloc.close);

        bloc.add(const ChatSyncStarted());
        await Future<void>.delayed(Duration.zero);

        firstStream.add(
          const SessionCreatedSseEvent(
            seq: 9,
            session: ChatSession(
              id: 's_9',
              title: 'Before drop',
              createdAt: 't',
              updatedAt: 't',
            ),
          ),
        );
        await bloc.stream.firstWhere((s) => s.sessions.length == 1);

        await firstStream.close();
        await Future<void>.delayed(const Duration(milliseconds: 40));

        secondStream
          ..add(
            const SyncReadySseEvent(latestSeq: 11, resyncRequired: false),
          )
          // Replayed frames from the missed window (seq <= latestSeq).
          ..add(
            const SessionCreatedSseEvent(
              seq: 10,
              session: ChatSession(
                id: 's_10',
                title: 'Created offline',
                createdAt: 't',
                updatedAt: 't',
              ),
            ),
          )
          ..add(
            const SessionUpdatedSseEvent(
              seq: 11,
              session: ChatSession(
                id: 's_9',
                title: 'Renamed offline',
                createdAt: 't',
                updatedAt: 't2',
              ),
            ),
          );

        await bloc.stream.firstWhere(
          (s) =>
              s.sessions.any((x) => x.id == 's_10') &&
              s.sessions.any((x) => x.id == 's_9' && x.title == 'Renamed offline'),
        );

        // Live events beyond the replay window still flow normally.
        secondStream.add(
          const SessionCreatedSseEvent(
            seq: 12,
            session: ChatSession(
              id: 's_12',
              title: 'After reconnect',
              createdAt: 't',
              updatedAt: 't',
            ),
          ),
        );
        await bloc.stream.firstWhere(
          (s) => s.sessions.any((x) => x.id == 's_12'),
        );

        expect(bloc.state.sessions.map((s) => s.id).toList(), [
          's_12',
          's_9',
          's_10',
        ]);
      },
    );
  });

  group('HttpChatRepository multi-device endpoints', () {
    test('sendMessage, cancelSessionTurn, and active_turn decoding', () async {
      final capturedRequests = <http.Request>[];
      final mockClient = MockClient((request) async {
        capturedRequests.add(request);
        if (request.url.path == '/api/sessions/s1/messages' &&
            request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'session_id': 's1',
                'turn_id': 'turn_42',
                'user_message_id': 'msg_11',
                'assistant_message_id': 'assistant_turn_42',
                'client_message_id': 'c_1',
              }),
            ),
            202,
          );
        }
        if (request.url.path == '/api/sessions/s1/cancel' &&
            request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(jsonEncode({'cancelled': true, 'session_id': 's1'})),
            200,
          );
        }
        if (request.url.path == '/api/sessions/s1/messages' &&
            request.method == 'GET') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'session': {
                  'id': 's1',
                  'title': 'Live',
                  'created_at': 't',
                  'updated_at': 't',
                },
                'messages': [
                  {
                    'id': 'msg_11',
                    'role': 'user',
                    'blocks': [
                      {'type': 'text', 'id': 'text_11', 'content': 'Hi'},
                    ],
                  },
                ],
                'has_more': false,
                'next_cursor': null,
                'latest_seq': 77,
                'active_turn': {
                  'turn_id': 'turn_42',
                  'session_id': 's1',
                  'user_message_id': 'msg_11',
                  'assistant_message': {
                    'id': 'assistant_turn_42',
                    'role': 'assistant',
                    'is_streaming': true,
                    'cancelled': false,
                    'blocks': [
                      {
                        'type': 'thinking',
                        'id': 'th_1',
                        'content': 'Working...',
                        'is_streaming': true,
                      },
                      {
                        'type': 'tool_call',
                        'id': 'tc_1',
                        'name': 'calculate',
                        'arguments': '{"expression":"2+2"}',
                        'status': 'running',
                        'result': null,
                        'is_error': false,
                      },
                    ],
                  },
                },
              }),
            ),
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final repo = HttpChatRepository(
        baseUrl: 'http://127.0.0.1:8000',
        httpClient: mockClient,
      );

      final start = await repo.sendMessage(
        message: 'Hi',
        sessionId: 's1',
        reasoningEffort: ReasoningEffort.max,
        clientMessageId: 'c_1',
      );
      expect(start.turnId, 'turn_42');
      expect(start.assistantMessageId, 'assistant_turn_42');
      final sentBody = jsonDecode(capturedRequests.first.body) as Map<String, dynamic>;
      expect(sentBody['thinking'], true);
      expect(sentBody['reasoning_effort'], 'max');
      expect(sentBody['client_message_id'], 'c_1');

      final page = await repo.getSessionMessages('s1');
      expect(page.latestSeq, 77);
      expect(page.activeTurn, isNotNull);
      final liveAssistant = page.activeTurn!.assistantMessage;
      expect(liveAssistant.isStreaming, isTrue);
      expect(
        liveAssistant.blocks[0],
        isA<ThinkingBlock>().having((b) => b.isStreaming, 'isStreaming', true),
      );
      expect(
        liveAssistant.blocks[1],
        isA<ToolCallBlock>().having(
          (b) => b.trace.status,
          'status',
          ToolCallStatus.running,
        ),
      );

      await repo.cancelSessionTurn('s1');
      expect(capturedRequests.last.url.path, '/api/sessions/s1/cancel');
    });
  });
}
