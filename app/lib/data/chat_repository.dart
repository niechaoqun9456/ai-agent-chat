import 'dart:convert';

import 'package:ai_chat_app/config/app_config.dart';
import 'package:ai_chat_app/data/sse_parser.dart';
import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_session.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';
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
  }) async* {
    // 关键点：普通 http.post 会把响应体全收完才返回，无法流式打字机；
    // 必须用 http.Request + client.send() 拿到 StreamedResponse.stream 边收边解析。
    final request = http.Request('POST', _uri('/api/chat/stream'))
      ..headers['Content-Type'] = 'application/json'
      ..headers['Accept'] = 'text/event-stream'
      ..body = jsonEncode({
        'message': message,
        'session_id': ?sessionId,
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

  /// 把后端存的原始 OpenAI 协议消息（assistant(tool_calls) -> tool -> assistant）
  /// 合并成适合气泡展示的 UI 消息列表，确保刷新会话后依然能看到工具调用记录。
  List<ChatMessage> _mergeHistoryMessages(List<Map<String, dynamic>> rawList) {
    final result = <ChatMessage>[];
    final pendingTraces = <ToolCallTrace>[];

    for (final item in rawList) {
      final id = '${item['id']}';
      final role = item['role'] as String? ?? '';
      final content = item['content'] as String? ?? '';

      if (role == 'user') {
        pendingTraces.clear();
        result.add(
          ChatMessage(id: 'msg_$id', role: MessageRole.user, content: content),
        );
      } else if (role == 'assistant') {
        final rawToolCalls = item['tool_calls'] as List<dynamic>?;
        if (rawToolCalls != null && rawToolCalls.isNotEmpty) {
          for (final rawTc in rawToolCalls.cast<Map<String, dynamic>>()) {
            final fn = rawTc['function'] as Map<String, dynamic>? ?? const {};
            pendingTraces.add(
              ToolCallTrace(
                id: (rawTc['id'] as String?) ?? '',
                name: (fn['name'] as String?) ?? '',
                arguments: (fn['arguments'] as String?) ?? '{}',
                status: ToolCallStatus.completed,
              ),
            );
          }
          continue;
        }
        result.add(
          ChatMessage(
            id: 'msg_$id',
            role: MessageRole.assistant,
            content: content,
            toolCalls: List<ToolCallTrace>.from(pendingTraces),
          ),
        );
        pendingTraces.clear();
      } else if (role == 'tool') {
        final tcId = item['tool_call_id'] as String? ?? '';
        final idx = pendingTraces.indexWhere((t) => t.id == tcId);
        if (idx != -1) {
          final isError = content.contains('"error"');
          pendingTraces[idx] = pendingTraces[idx].copyWith(
            status: isError ? ToolCallStatus.failed : ToolCallStatus.completed,
            result: content,
          );
        }
      }
    }

    if (pendingTraces.isNotEmpty) {
      result.add(
        ChatMessage(
          id: 'msg_pending_tools',
          role: MessageRole.assistant,
          content: '',
          toolCalls: List<ToolCallTrace>.from(pendingTraces),
        ),
      );
    }

    return result;
  }
}
