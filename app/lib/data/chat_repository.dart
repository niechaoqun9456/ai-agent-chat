import 'dart:convert';

import 'package:ai_chat_app/config/app_config.dart';
import 'package:ai_chat_app/data/sse_parser.dart';
import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_session.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';
import 'package:ai_chat_app/models/reasoning_effort.dart';
import 'package:http/http.dart' as http;

/// Data repository interface consumed by [ChatBloc] and mocked in unit tests.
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
    Future<void>? abortTrigger,
  });
}

class ChatApiException implements Exception {
  ChatApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// HTTP implementation that streams SSE responses via `http.Client.send`.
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
    final items = (data['messages'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>();
    return items.map(ChatMessage.fromJson).toList();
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
    Future<void>? abortTrigger,
  }) async* {
    // Use AbortableRequest + client.send() so SSE frames stream incrementally
    // and user-initiated cancellation aborts the underlying HTTP connection.
    final request = http.AbortableRequest(
      'POST',
      _uri('/api/chat/stream'),
      abortTrigger: abortTrigger,
    )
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
    } on http.RequestAbortedException {
      return;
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

    try {
      await for (final event in parseSseByteStream(response.stream)) {
        yield event;
      }
    } on http.RequestAbortedException {
      return;
    }
  }
}
