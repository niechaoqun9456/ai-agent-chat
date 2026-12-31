import 'dart:async';

import 'package:ai_chat_app/data/chat_repository.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';
import 'package:mocktail/mocktail.dart';

class MockChatRepository extends Mock implements ChatRepository {}

/// Drives a [ChatRepository] mock through the `/api/events` sync path:
/// `sendMessage` returns a turn start response, then turn events are emitted
/// as bound SSE frames (with the session/assistant IDs the bloc reconciled to).
class SyncTestHarness {
  SyncTestHarness(this.repository, {this.defaultSessionId = 'sync_session'})
      : _lastSessionId = defaultSessionId {
    when(
      () => repository.subscribeEvents(
        sinceSeq: any(named: 'sinceSeq'),
        abortTrigger: any(named: 'abortTrigger'),
      ),
    ).thenAnswer((_) => _controller.stream);
    when(() => repository.cancelSessionTurn(any())).thenAnswer((_) async {});
  }

  final MockChatRepository repository;
  final String defaultSessionId;
  final StreamController<ChatSseEvent> _controller =
      StreamController<ChatSseEvent>.broadcast();
  int _seq = 0;
  String _lastSessionId;
  String _lastAssistantId = 'assistant_turn_1';

  Future<void> close() => _controller.close();

  void emit(ChatSseEvent event, {String? sessionId, String? assistantId}) {
    if (_controller.isClosed) return;
    _controller.add(
      _bind(
        event,
        sessionId: sessionId ?? _lastSessionId,
        assistantId: assistantId ?? _lastAssistantId,
      ),
    );
  }

  /// Stubs `sendMessage` and emits [events] after the HTTP 202 is reconciled.
  void replyWith(
    List<ChatSseEvent> events, {
    String? sessionId,
    String? assistantId,
    String? userMessageId,
    Object? error,
  }) {
    when(
      () => repository.sendMessage(
        message: any(named: 'message'),
        sessionId: any(named: 'sessionId'),
        reasoningEffort: any(named: 'reasoningEffort'),
        clientMessageId: any(named: 'clientMessageId'),
      ),
    ).thenAnswer((invocation) async {
      if (error != null) throw error;
      final requested = invocation.namedArguments[#sessionId] as String?;
      final clientId = invocation.namedArguments[#clientMessageId] as String?;
      final sid = requested ?? sessionId ?? defaultSessionId;
      final aid = assistantId ?? 'assistant_turn_1';
      final uid = userMessageId ?? 'msg_user_1';
      _lastSessionId = sid;
      _lastAssistantId = aid;
      if (events.isNotEmpty) {
        Timer.run(() {
          for (final event in events) {
            emit(event, sessionId: sid, assistantId: aid);
          }
        });
      }
      return TurnStartResponse(
        sessionId: sid,
        turnId: 'turn_1',
        userMessageId: uid,
        assistantMessageId: aid,
        clientMessageId: clientId,
      );
    });
  }

  /// Stubs `cancelSessionTurn` to emit terminal events as the server would.
  void cancelYields([
    List<ChatSseEvent> events = const [CancelledSseEvent(sessionId: '')],
  ]) {
    when(() => repository.cancelSessionTurn(any()))
        .thenAnswer((invocation) async {
          final sid = invocation.positionalArguments.first as String;
          Timer.run(() {
            for (final event in events) {
              emit(event, sessionId: sid, assistantId: _lastAssistantId);
            }
          });
        });
  }

  ChatSseEvent _bind(
    ChatSseEvent event, {
    required String sessionId,
    required String assistantId,
  }) {
    final seq = ++_seq;
    return switch (event) {
      SyncReadySseEvent(
        :final latestSeq,
        :final resyncRequired,
        :final activeSessions,
      ) =>
        SyncReadySseEvent(
          latestSeq: latestSeq,
          resyncRequired: resyncRequired,
          activeSessions: activeSessions,
          seq: seq,
        ),
      SessionCreatedSseEvent(:final session) => SessionCreatedSseEvent(
        session: session,
        seq: seq,
      ),
      SessionUpdatedSseEvent(:final session) => SessionUpdatedSseEvent(
        session: session,
        seq: seq,
      ),
      SessionDeletedSseEvent(:final sessionId) => SessionDeletedSseEvent(
        sessionId: sessionId,
        seq: seq,
      ),
      SessionSseEvent() => SessionSseEvent(sessionId: sessionId, seq: seq),
      TurnStartedSseEvent(
        :final turnId,
        :final userMessage,
        :final session,
        :final clientMessageId,
      ) =>
        TurnStartedSseEvent(
          sessionId: sessionId,
          turnId: turnId,
          userMessage: userMessage,
          assistantMessageId: assistantId,
          session: session,
          clientMessageId: clientMessageId,
          seq: seq,
        ),
      ThinkingSseEvent(:final delta) => ThinkingSseEvent(
        delta: delta,
        sessionId: sessionId,
        assistantMessageId: assistantId,
        seq: seq,
      ),
      ToolCallSseEvent(:final id, :final name, :final arguments) =>
        ToolCallSseEvent(
          id: id,
          name: name,
          arguments: arguments,
          sessionId: sessionId,
          assistantMessageId: assistantId,
          seq: seq,
        ),
      ToolResultSseEvent(
        :final id,
        :final name,
        :final result,
        :final isError,
      ) =>
        ToolResultSseEvent(
          id: id,
          name: name,
          result: result,
          isError: isError,
          sessionId: sessionId,
          assistantMessageId: assistantId,
          seq: seq,
        ),
      TokenSseEvent(:final delta) => TokenSseEvent(
        delta: delta,
        sessionId: sessionId,
        assistantMessageId: assistantId,
        seq: seq,
      ),
      DoneSseEvent(:final finishReason, :final iterations) => DoneSseEvent(
        sessionId: sessionId,
        finishReason: finishReason,
        iterations: iterations,
        assistantMessageId: assistantId,
        seq: seq,
      ),
      CancelledSseEvent() => CancelledSseEvent(
        sessionId: sessionId,
        assistantMessageId: assistantId,
        seq: seq,
      ),
      ErrorSseEvent(:final code, :final message) => ErrorSseEvent(
        code: code,
        message: message,
        sessionId: sessionId,
        assistantMessageId: assistantId,
        seq: seq,
      ),
    };
  }
}
