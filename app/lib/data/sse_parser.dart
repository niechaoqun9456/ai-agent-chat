import 'dart:async';
import 'dart:convert';

import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_session.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';

/// Parses an HTTP byte stream into structured [ChatSseEvent] frames.
///
/// TCP chunks can split multi-byte UTF-8 characters or SSE lines arbitrarily,
/// so bytes must flow through `utf8.decoder` and `LineSplitter` before
/// dispatching complete events on blank-line boundaries.
Stream<ChatSseEvent> parseSseByteStream(Stream<List<int>> byteStream) async* {
  final lines = byteStream
      .transform(utf8.decoder)
      .transform(const LineSplitter());

  String? currentEvent;
  int? currentSeq;
  final dataBuffer = <String>[];

  ChatSseEvent? flushEvent() {
    if (dataBuffer.isEmpty && currentEvent == null) {
      currentSeq = null;
      return null;
    }
    final eventName = currentEvent ?? 'message';
    final seq = currentSeq;
    final rawData = dataBuffer.join('\n').trim();
    currentEvent = null;
    currentSeq = null;
    dataBuffer.clear();

    if (rawData.isEmpty) {
      return null;
    }
    return _decodeEvent(eventName, rawData, seq: seq);
  }

  await for (final line in lines) {
    if (line.isEmpty) {
      final parsed = flushEvent();
      if (parsed != null) {
        yield parsed;
      }
      continue;
    }
    // SSE comment/heartbeat lines start with ':' and are ignored.
    if (line.startsWith(':')) {
      continue;
    }
    if (line.startsWith('id:')) {
      currentSeq = int.tryParse(line.substring('id:'.length).trim());
    } else if (line.startsWith('event:')) {
      currentEvent = line.substring('event:'.length).trim();
    } else if (line.startsWith('data:')) {
      dataBuffer.add(line.substring('data:'.length).trimLeft());
    }
  }

  // Flush any trailing buffered event if the stream closed without a final blank line.
  final trailing = flushEvent();
  if (trailing != null) {
    yield trailing;
  }
}

ChatSseEvent _decodeEvent(String eventName, String rawData, {int? seq}) {
  final Map<String, dynamic> payload;
  try {
    final decoded = jsonDecode(rawData);
    if (decoded is! Map<String, dynamic>) {
      return ErrorSseEvent(
        code: 'invalid_sse_payload',
        message: 'Malformed SSE event data: $rawData',
        seq: seq,
      );
    }
    payload = decoded;
  } on FormatException catch (e) {
    return ErrorSseEvent(
      code: 'invalid_sse_json',
      message: 'Failed to parse SSE JSON: ${e.message}',
      seq: seq,
    );
  }

  final sessionId = payload['session_id'] as String?;
  final turnId = payload['turn_id'] as String?;
  final assistantMessageId = payload['assistant_message_id'] as String?;

  return switch (eventName) {
    'sync_ready' => SyncReadySseEvent(
        latestSeq: (payload['latest_seq'] as num?)?.toInt() ?? 0,
        resyncRequired: (payload['resync_required'] as bool?) ?? false,
        activeSessions: (payload['active_sessions'] as List<dynamic>? ?? const [])
            .whereType<String>()
            .toList(),
        seq: seq,
      ),
    'session_created' => () {
        final rawSession = payload['session'];
        if (rawSession is! Map<String, dynamic>) {
          return ErrorSseEvent(
            code: 'invalid_sse_payload',
            message: 'Missing session payload in session_created',
            seq: seq,
          );
        }
        return SessionCreatedSseEvent(
          session: ChatSession.fromJson(rawSession),
          seq: seq,
        );
      }(),
    'session_updated' => () {
        final rawSession = payload['session'];
        if (rawSession is! Map<String, dynamic>) {
          return ErrorSseEvent(
            code: 'invalid_sse_payload',
            message: 'Missing session payload in session_updated',
            seq: seq,
          );
        }
        return SessionUpdatedSseEvent(
          session: ChatSession.fromJson(rawSession),
          seq: seq,
        );
      }(),
    'session_deleted' => SessionDeletedSseEvent(
        sessionId: sessionId ?? '',
        seq: seq,
      ),
    'turn_started' => () {
        final rawUser = payload['user_message'];
        if (rawUser is! Map<String, dynamic>) {
          return ErrorSseEvent(
            code: 'invalid_sse_payload',
            message: 'Missing user_message payload in turn_started',
            seq: seq,
          );
        }
        final rawSession = payload['session'];
        return TurnStartedSseEvent(
          sessionId: sessionId ?? '',
          turnId: turnId ?? '',
          userMessage: ChatMessage.fromJson(rawUser),
          assistantMessageId: assistantMessageId ?? '',
          session: rawSession is Map<String, dynamic>
              ? ChatSession.fromJson(rawSession)
              : null,
          clientMessageId: payload['client_message_id'] as String?,
          seq: seq,
        );
      }(),
    'session' => SessionSseEvent(
        sessionId: sessionId ?? '',
        seq: seq,
      ),
    'thinking' => ThinkingSseEvent(
        delta: (payload['delta'] as String?) ?? '',
        sessionId: sessionId,
        turnId: turnId,
        assistantMessageId: assistantMessageId,
        seq: seq,
      ),
    'token' => TokenSseEvent(
        delta: (payload['delta'] as String?) ?? '',
        sessionId: sessionId,
        turnId: turnId,
        assistantMessageId: assistantMessageId,
        seq: seq,
      ),
    'tool_call' => ToolCallSseEvent(
        id: (payload['id'] as String?) ?? '',
        name: (payload['name'] as String?) ?? '',
        arguments: (payload['arguments'] as String?) ?? '{}',
        sessionId: sessionId,
        turnId: turnId,
        assistantMessageId: assistantMessageId,
        seq: seq,
      ),
    'tool_result' => ToolResultSseEvent(
        id: (payload['id'] as String?) ?? '',
        name: (payload['name'] as String?) ?? '',
        result: (payload['result'] as String?) ?? '',
        isError: (payload['is_error'] as bool?) ?? false,
        sessionId: sessionId,
        turnId: turnId,
        assistantMessageId: assistantMessageId,
        seq: seq,
      ),
    'done' => DoneSseEvent(
        sessionId: sessionId ?? '',
        finishReason: (payload['finish_reason'] as String?) ?? 'stop',
        iterations: (payload['iterations'] as num?)?.toInt() ?? 1,
        turnId: turnId,
        assistantMessageId: assistantMessageId,
        seq: seq,
      ),
    'cancelled' => CancelledSseEvent(
        sessionId: sessionId ?? '',
        turnId: turnId,
        assistantMessageId: assistantMessageId,
        seq: seq,
      ),
    'error' => ErrorSseEvent(
        code: (payload['code'] as String?) ?? 'server_error',
        message: (payload['message'] as String?) ?? 'Unknown server error',
        sessionId: sessionId,
        turnId: turnId,
        assistantMessageId: assistantMessageId,
        seq: seq,
      ),
    _ => ErrorSseEvent(
        code: 'unknown_sse_event',
        message: 'Unrecognized SSE event type: $eventName',
        seq: seq,
      ),
  };
}
