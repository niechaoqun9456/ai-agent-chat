import 'dart:async';
import 'dart:convert';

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
  final dataBuffer = <String>[];

  ChatSseEvent? flushEvent() {
    if (dataBuffer.isEmpty && currentEvent == null) {
      return null;
    }
    final eventName = currentEvent ?? 'message';
    final rawData = dataBuffer.join('\n').trim();
    currentEvent = null;
    dataBuffer.clear();

    if (rawData.isEmpty) {
      return null;
    }
    return _decodeEvent(eventName, rawData);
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
    if (line.startsWith('event:')) {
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

ChatSseEvent _decodeEvent(String eventName, String rawData) {
  final Map<String, dynamic> payload;
  try {
    final decoded = jsonDecode(rawData);
    if (decoded is! Map<String, dynamic>) {
      return ErrorSseEvent(
        code: 'invalid_sse_payload',
        message: 'Malformed SSE event data: $rawData',
      );
    }
    payload = decoded;
  } on FormatException catch (e) {
    return ErrorSseEvent(
      code: 'invalid_sse_json',
      message: 'Failed to parse SSE JSON: ${e.message}',
    );
  }

  return switch (eventName) {
    'session' => SessionSseEvent(
        sessionId: (payload['session_id'] as String?) ?? '',
      ),
    'thinking' => ThinkingSseEvent(
        delta: (payload['delta'] as String?) ?? '',
      ),
    'token' => TokenSseEvent(
        delta: (payload['delta'] as String?) ?? '',
      ),
    'tool_call' => ToolCallSseEvent(
        id: (payload['id'] as String?) ?? '',
        name: (payload['name'] as String?) ?? '',
        arguments: (payload['arguments'] as String?) ?? '{}',
      ),
    'tool_result' => ToolResultSseEvent(
        id: (payload['id'] as String?) ?? '',
        name: (payload['name'] as String?) ?? '',
        result: (payload['result'] as String?) ?? '',
        isError: (payload['is_error'] as bool?) ?? false,
      ),
    'done' => DoneSseEvent(
        sessionId: (payload['session_id'] as String?) ?? '',
        finishReason: (payload['finish_reason'] as String?) ?? 'stop',
        iterations: (payload['iterations'] as num?)?.toInt() ?? 1,
      ),
    'error' => ErrorSseEvent(
        code: (payload['code'] as String?) ?? 'server_error',
        message: (payload['message'] as String?) ?? 'Unknown server error',
      ),
    _ => ErrorSseEvent(
        code: 'unknown_sse_event',
        message: 'Unrecognized SSE event type: $eventName',
      ),
  };
}
