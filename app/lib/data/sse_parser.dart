import 'dart:async';
import 'dart:convert';

import 'package:ai_chat_app/models/chat_sse_event.dart';

/// 将 HTTP 字节流解析为结构化的 [ChatSseEvent] 流。
///
/// 为什么不能直接把每次收到的 chunk 当成一条完整 SSE 事件？
/// 因为 TCP/HTTP 分包边界是任意的：
/// 1. 一个多字节中文字符可能被拆在相邻两个 chunk 里（必须用 utf8.decoder 流式解码）；
/// 2. 一条 `data: {...}` 行可能跨多个 chunk，或者一个 chunk 里挤了好几条事件。
/// 所以必须先走 `utf8.decoder` -> `LineSplitter`，再按「空行表示一条事件结束」逐条发射。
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
    // SSE 规范里以冒号开头的行是注释/心跳（如 `: keep-alive`），直接忽略
    if (line.startsWith(':')) {
      continue;
    }
    if (line.startsWith('event:')) {
      currentEvent = line.substring('event:'.length).trim();
    } else if (line.startsWith('data:')) {
      dataBuffer.add(line.substring('data:'.length).trimLeft());
    }
  }

  // 流正常关闭时，如果末尾没有补最后一个空行，也兜底把缓冲里的事件发出去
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
