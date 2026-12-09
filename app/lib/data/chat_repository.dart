import 'dart:convert';

import 'package:ai_chat_app/config/app_config.dart';
import 'package:ai_chat_app/data/sse_parser.dart';
import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_session.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';
import 'package:ai_chat_app/models/reasoning_effort.dart';
import 'package:http/http.dart' as http;

/// 聊天数据仓库抽象：Bloc 只依赖这个接口，测试时可用 mocktail 直接 mock。
abstract class ChatRepository {
  String get baseUrl;
  set baseUrl(String value);

  Future<List<ChatSession>> listSessions();

  Future<ChatSession> createSession({String title = 'New chat'});

  Future<List<ChatMessage>> getSessionMessages(String sessionId);

  Future<void> deleteSession(String sessionId);

  Stream<ChatSseEvent> streamChat({
    required String message,
    String? sessionId,
    ReasoningEffort reasoningEffort = ReasoningEffort.high,
  });
}

class ChatApiException implements Exception {
  ChatApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// 基于 package:http 的实现：使用 `http.Client.send(http.Request)` 消费 SSE 响应流。
class HttpChatRepository implements ChatRepository {
  HttpChatRepository({
    String? baseUrl,
    http.Client? httpClient,
  })  : _baseUrl = AppConfig.normalizeBaseUrl(baseUrl ?? AppConfig.defaultBaseUrl),
        _httpClient = httpClient ?? http.Client();

  String _baseUrl;
  final http.Client _httpClient;

  @override
  String get baseUrl => _baseUrl;

  @override
  set baseUrl(String value) {
    _baseUrl = AppConfig.normalizeBaseUrl(value);
  }

  Uri _uri(String path) => Uri.parse('$_baseUrl$path');

  @override
  Future<List<ChatSession>> listSessions() async {
    final response = await _httpClient.get(_uri('/api/sessions'));
    if (response.statusCode != 200) {
      throw ChatApiException(
        'Failed to list sessions (HTTP ${response.statusCode})',
        statusCode: response.statusCode,
      );
    }
    final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    final items = (data['sessions'] as List<dynamic>? ?? const []);
    return items
        .map((item) => ChatSession.fromJson(item as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<ChatSession> createSession({String title = 'New chat'}) async {
    final response = await _httpClient.post(
      _uri('/api/sessions'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'title': title}),
    );
    if (response.statusCode != 201 && response.statusCode != 200) {
      throw ChatApiException(
        'Failed to create session (HTTP ${response.statusCode})',
        statusCode: response.statusCode,
      );
    }
    final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    return ChatSession.fromJson(data);
  }

  @override
  Future<List<ChatMessage>> getSessionMessages(String sessionId) async {
    final response = await _httpClient.get(_uri('/api/sessions/$sessionId/messages'));
    if (response.statusCode != 200) {
      throw ChatApiException(
        'Failed to load messages (HTTP ${response.statusCode})',
        statusCode: response.statusCode,
      );
    }
    final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    final rawList = (data['messages'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>();
    return _mergeHistoryMessages(rawList);
  }

  @override
  Future<void> deleteSession(String sessionId) async {
    final response = await _httpClient.delete(_uri('/api/sessions/$sessionId'));
    if (response.statusCode != 200) {
      throw ChatApiException(
        'Failed to delete session (HTTP ${response.statusCode})',
        statusCode: response.statusCode,
      );
    }
  }

  @override
  Stream<ChatSseEvent> streamChat({
    required String message,
    String? sessionId,
    ReasoningEffort reasoningEffort = ReasoningEffort.high,
  }) async* {
    // 关键点：普通 http.post 会把响应体全收完才返回，无法流式打字机；
    // 必须用 http.Request + client.send() 拿到 StreamedResponse.stream 边收边解析。
    final request = http.Request('POST', _uri('/api/chat/stream'))
      ..headers['Content-Type'] = 'application/json'
      ..headers['Accept'] = 'text/event-stream'
      ..body = jsonEncode({
        'message': message,
        'session_id': ?sessionId,
        'thinking': reasoningEffort.thinkingEnabled,
        if (reasoningEffort.apiValue != null)
          'reasoning_effort': reasoningEffort.apiValue,
      });

    final http.StreamedResponse response;
    try {
      response = await _httpClient.send(request);
    } catch (e) {
      throw ChatApiException('Cannot reach server ($_baseUrl): $e');
    }

    if (response.statusCode != 200) {
      final errorBody = await response.stream.bytesToString();
      throw ChatApiException(
        'Chat request failed (HTTP ${response.statusCode}): $errorBody',
        statusCode: response.statusCode,
      );
    }

    yield* parseSseByteStream(response.stream);
  }

  /// 把后端存的原始 OpenAI 协议消息（assistant(reasoning, tool_calls) -> tool -> assistant）
  /// 合并成适合气泡展示的有序时间线消息，确保刷新会话后依然保留交错思考与工具调用顺序。
  List<ChatMessage> _mergeHistoryMessages(List<Map<String, dynamic>> rawList) {
    final result = <ChatMessage>[];
    final pendingBlocks = <MessageBlock>[];
    final pendingTraces = <ToolCallTrace>[];

    String joinTextBlocks(List<MessageBlock> blocks) {
      return blocks
          .whereType<TextBlock>()
          .map((b) => b.content)
          .where((s) => s.isNotEmpty)
          .join('\n\n');
    }

    for (final item in rawList) {
      final id = '${item['id']}';
      final role = item['role'] as String? ?? '';
      final content = item['content'] as String? ?? '';
      final reasoning = item['reasoning_content'] as String? ?? '';

      if (role == 'user') {
        pendingBlocks.clear();
        pendingTraces.clear();
        result.add(
          ChatMessage(id: 'msg_$id', role: MessageRole.user, content: content),
        );
      } else if (role == 'assistant') {
        if (reasoning.trim().isNotEmpty) {
          pendingBlocks.add(
            ThinkingBlock(
              id: 'hist_think_$id',
              content: reasoning,
              isStreaming: false,
            ),
          );
        }

        final rawToolCalls = item['tool_calls'] as List<dynamic>?;
        if (rawToolCalls != null && rawToolCalls.isNotEmpty) {
          if (content.trim().isNotEmpty) {
            pendingBlocks.add(TextBlock(id: 'hist_text_$id', content: content));
          }
          for (final rawTc in rawToolCalls.cast<Map<String, dynamic>>()) {
            final fn = rawTc['function'] as Map<String, dynamic>? ?? const {};
            final trace = ToolCallTrace(
              id: (rawTc['id'] as String?) ?? '',
              name: (fn['name'] as String?) ?? '',
              arguments: (fn['arguments'] as String?) ?? '{}',
              status: ToolCallStatus.completed,
            );
            pendingTraces.add(trace);
            pendingBlocks.add(ToolCallBlock(trace: trace));
          }
          continue;
        }

        if (content.isNotEmpty) {
          pendingBlocks.add(TextBlock(id: 'hist_text_$id', content: content));
        }
        final blocksCopy = List<MessageBlock>.from(pendingBlocks);
        result.add(
          ChatMessage(
            id: 'msg_$id',
            role: MessageRole.assistant,
            content: content.isNotEmpty ? content : joinTextBlocks(blocksCopy),
            toolCalls: List<ToolCallTrace>.from(pendingTraces),
            blocks: blocksCopy,
          ),
        );
        pendingBlocks.clear();
        pendingTraces.clear();
      } else if (role == 'tool') {
        final tcId = item['tool_call_id'] as String? ?? '';
        final isError = content.contains('"error"');
        final status = isError ? ToolCallStatus.failed : ToolCallStatus.completed;

        final traceIdx = pendingTraces.indexWhere((t) => t.id == tcId);
        if (traceIdx != -1) {
          pendingTraces[traceIdx] = pendingTraces[traceIdx].copyWith(
            status: status,
            result: content,
          );
        }

        for (var i = 0; i < pendingBlocks.length; i++) {
          final block = pendingBlocks[i];
          if (block is ToolCallBlock && block.trace.id == tcId) {
            pendingBlocks[i] = block.copyWith(
              trace: block.trace.copyWith(status: status, result: content),
            );
            break;
          }
        }
      }
    }

    if (pendingBlocks.isNotEmpty) {
      final blocksCopy = List<MessageBlock>.from(pendingBlocks);
      result.add(
        ChatMessage(
          id: 'msg_pending_tools',
          role: MessageRole.assistant,
          content: joinTextBlocks(blocksCopy),
          toolCalls: List<ToolCallTrace>.from(pendingTraces),
          blocks: blocksCopy,
        ),
      );
    }

    return result;
  }
}
