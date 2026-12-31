import 'dart:convert';

import 'package:ai_chat_app/config/app_config.dart';
import 'package:ai_chat_app/data/sse_parser.dart';
import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_session.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';
import 'package:ai_chat_app/models/reasoning_effort.dart';
import 'package:http/http.dart' as http;

/// Snapshot of an in-flight assistant turn returned for late-joining clients.
class ActiveTurnSnapshot {
  const ActiveTurnSnapshot({
    required this.turnId,
    required this.sessionId,
    required this.userMessageId,
    required this.assistantMessage,
    this.clientMessageId,
  });

  factory ActiveTurnSnapshot.fromJson(Map<String, dynamic> json) {
    final rawAssistant =
        json['assistant_message'] as Map<String, dynamic>? ?? const {};
    return ActiveTurnSnapshot(
      turnId: (json['turn_id'] as String?) ?? '',
      sessionId: (json['session_id'] as String?) ?? '',
      userMessageId: (json['user_message_id'] as String?) ?? '',
      clientMessageId: json['client_message_id'] as String?,
      assistantMessage: ChatMessage.fromJson(rawAssistant),
    );
  }

  final String turnId;
  final String sessionId;
  final String userMessageId;
  final String? clientMessageId;
  final ChatMessage assistantMessage;
}

/// One chronological page of history plus paging cursor and optional live turn snapshot.
class ChatHistoryPage {
  const ChatHistoryPage({
    required this.messages,
    required this.hasMore,
    this.nextCursor,
    this.activeTurn,
    this.latestSeq,
  });

  final List<ChatMessage> messages;
  final bool hasMore;
  final int? nextCursor;
  final ActiveTurnSnapshot? activeTurn;
  final int? latestSeq;
}

/// Metadata returned when the server accepts a user message for background execution.
class TurnStartResponse {
  const TurnStartResponse({
    required this.sessionId,
    required this.turnId,
    required this.userMessageId,
    required this.assistantMessageId,
    this.clientMessageId,
  });

  factory TurnStartResponse.fromJson(Map<String, dynamic> json) {
    return TurnStartResponse(
      sessionId: (json['session_id'] as String?) ?? '',
      turnId: (json['turn_id'] as String?) ?? '',
      userMessageId: (json['user_message_id'] as String?) ?? '',
      assistantMessageId: (json['assistant_message_id'] as String?) ?? '',
      clientMessageId: json['client_message_id'] as String?,
    );
  }

  final String sessionId;
  final String turnId;
  final String userMessageId;
  final String assistantMessageId;
  final String? clientMessageId;
}

/// Data repository interface consumed by [ChatBloc] and mocked in unit tests.
abstract class ChatRepository {
  String get baseUrl;
  set baseUrl(String value);

  Future<List<ChatSession>> listSessions();

  Future<ChatSession> createSession({String title = 'New chat'});

  Future<ChatHistoryPage> getSessionMessages(
    String sessionId, {
    int? before,
    int limit = 20,
  });

  Future<void> deleteSession(String sessionId);

  /// Submits a user message to run on the server and broadcast over `/api/events`.
  Future<TurnStartResponse> sendMessage({
    required String message,
    String? sessionId,
    ReasoningEffort reasoningEffort = ReasoningEffort.high,
    String? clientMessageId,
  });

  /// Requests explicit cancellation of the currently active turn for [sessionId].
  Future<void> cancelSessionTurn(String sessionId);

  /// Opens the persistent multi-device SSE stream (`GET /api/events`).
  Stream<ChatSseEvent> subscribeEvents({
    int? sinceSeq,
    Future<void>? abortTrigger,
  });

  /// Legacy single-request SSE chat stream (`POST /api/chat/stream`).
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

/// HTTP implementation that sends commands over REST and consumes SSE via `http.Client.send`.
class HttpChatRepository implements ChatRepository {
  HttpChatRepository({String? baseUrl, http.Client? httpClient})
    : _baseUrl = AppConfig.normalizeBaseUrl(
        baseUrl ?? AppConfig.defaultBaseUrl,
      ),
      _httpClient = httpClient ?? http.Client();

  String _baseUrl;
  final http.Client _httpClient;

  @override
  String get baseUrl => _baseUrl;

  @override
  set baseUrl(String value) {
    _baseUrl = AppConfig.normalizeBaseUrl(value);
  }

  Uri _uri(String path, [Map<String, String>? queryParameters]) {
    final uri = Uri.parse('$_baseUrl$path');
    return queryParameters == null
        ? uri
        : uri.replace(queryParameters: queryParameters);
  }

  @override
  Future<List<ChatSession>> listSessions() async {
    final response = await _httpClient.get(_uri('/api/sessions'));
    if (response.statusCode != 200) {
      throw ChatApiException(
        'Failed to list sessions (HTTP ${response.statusCode})',
        statusCode: response.statusCode,
      );
    }
    final data =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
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
    final data =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    return ChatSession.fromJson(data);
  }

  @override
  Future<ChatHistoryPage> getSessionMessages(
    String sessionId, {
    int? before,
    int limit = 20,
  }) async {
    final query = <String, String>{
      'limit': '$limit',
      if (before != null) 'before': '$before',
    };
    final response = await _httpClient.get(
      _uri('/api/sessions/$sessionId/messages', query),
    );
    if (response.statusCode != 200) {
      throw ChatApiException(
        'Failed to load messages (HTTP ${response.statusCode})',
        statusCode: response.statusCode,
      );
    }
    final data =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    final items = (data['messages'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>();
    final messages = items.map(ChatMessage.fromJson).toList();
    final rawCursor = data['next_cursor'];
    final nextCursor = rawCursor is int
        ? rawCursor
        : (rawCursor is num ? rawCursor.toInt() : int.tryParse('$rawCursor'));
    final rawActiveTurn = data['active_turn'];
    final activeTurn = rawActiveTurn is Map<String, dynamic>
        ? ActiveTurnSnapshot.fromJson(rawActiveTurn)
        : null;
    final rawLatestSeq = data['latest_seq'];
    final latestSeq = rawLatestSeq is int
        ? rawLatestSeq
        : (rawLatestSeq is num ? rawLatestSeq.toInt() : null);
    return ChatHistoryPage(
      messages: messages,
      hasMore: (data['has_more'] as bool?) ?? false,
      nextCursor: nextCursor,
      activeTurn: activeTurn,
      latestSeq: latestSeq,
    );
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
  Future<TurnStartResponse> sendMessage({
    required String message,
    String? sessionId,
    ReasoningEffort reasoningEffort = ReasoningEffort.high,
    String? clientMessageId,
  }) async {
    final path = sessionId != null
        ? '/api/sessions/$sessionId/messages'
        : '/api/chat/messages';
    final body = <String, dynamic>{
      'message': message,
      'thinking': reasoningEffort.thinkingEnabled,
      if (reasoningEffort.apiValue != null)
        'reasoning_effort': reasoningEffort.apiValue,
      'client_message_id': ?clientMessageId,
    };

    final http.Response response;
    try {
      response = await _httpClient.post(
        _uri(path),
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      );
    } catch (e) {
      throw ChatApiException('Cannot reach server ($_baseUrl): $e');
    }

    if (response.statusCode != 202 && response.statusCode != 200) {
      final errorBody = utf8.decode(response.bodyBytes, allowMalformed: true);
      throw ChatApiException(
        'Chat request failed (HTTP ${response.statusCode}): $errorBody',
        statusCode: response.statusCode,
      );
    }
    final data =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    return TurnStartResponse.fromJson(data);
  }

  @override
  Future<void> cancelSessionTurn(String sessionId) async {
    final http.Response response;
    try {
      response = await _httpClient.post(_uri('/api/sessions/$sessionId/cancel'));
    } catch (e) {
      throw ChatApiException('Failed to cancel turn ($_baseUrl): $e');
    }
    if (response.statusCode != 200) {
      throw ChatApiException(
        'Failed to cancel turn (HTTP ${response.statusCode})',
        statusCode: response.statusCode,
      );
    }
  }

  @override
  Stream<ChatSseEvent> subscribeEvents({
    int? sinceSeq,
    Future<void>? abortTrigger,
  }) async* {
    final query = (sinceSeq != null && sinceSeq > 0)
        ? <String, String>{'since': '$sinceSeq'}
        : null;
    final request = http.AbortableRequest(
      'GET',
      _uri('/api/events', query),
      abortTrigger: abortTrigger,
    )..headers['Accept'] = 'text/event-stream';
    if (sinceSeq != null && sinceSeq > 0) {
      request.headers['Last-Event-ID'] = '$sinceSeq';
    }

    final http.StreamedResponse response;
    try {
      response = await _httpClient.send(request);
    } on http.RequestAbortedException {
      return;
    } catch (e) {
      throw ChatApiException('Cannot reach sync stream ($_baseUrl): $e');
    }

    if (response.statusCode != 200) {
      final errorBody = await response.stream.bytesToString();
      throw ChatApiException(
        'Sync stream failed (HTTP ${response.statusCode}): $errorBody',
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

  @override
  Stream<ChatSseEvent> streamChat({
    required String message,
    String? sessionId,
    ReasoningEffort reasoningEffort = ReasoningEffort.high,
    Future<void>? abortTrigger,
  }) async* {
    // Use AbortableRequest + client.send() so SSE frames stream incrementally
    // and user-initiated cancellation aborts the underlying HTTP connection.
    final request =
        http.AbortableRequest(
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
