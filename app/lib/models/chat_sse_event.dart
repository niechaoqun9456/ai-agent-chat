import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_session.dart';
import 'package:equatable/equatable.dart';

/// Strongly typed events decoded from the server SSE streams
/// (both global `/api/events` sync stream and legacy `/api/chat/stream`).
///
/// Using a Dart 3 sealed class forces exhaustive `switch` handling whenever
/// a new server event type is added.
sealed class ChatSseEvent extends Equatable {
  const ChatSseEvent({this.seq});

  /// Monotonic global event sequence number sent via SSE `id:` on `/api/events`.
  final int? seq;
}

final class SyncReadySseEvent extends ChatSseEvent {
  const SyncReadySseEvent({
    required this.latestSeq,
    required this.resyncRequired,
    this.activeSessions = const [],
    super.seq,
  });

  final int latestSeq;
  final bool resyncRequired;
  final List<String> activeSessions;

  @override
  List<Object?> get props => [seq, latestSeq, resyncRequired, activeSessions];
}

final class SessionCreatedSseEvent extends ChatSseEvent {
  const SessionCreatedSseEvent({required this.session, super.seq});

  final ChatSession session;

  @override
  List<Object?> get props => [seq, session];
}

final class SessionUpdatedSseEvent extends ChatSseEvent {
  const SessionUpdatedSseEvent({required this.session, super.seq});

  final ChatSession session;

  @override
  List<Object?> get props => [seq, session];
}

final class SessionDeletedSseEvent extends ChatSseEvent {
  const SessionDeletedSseEvent({required this.sessionId, super.seq});

  final String sessionId;

  @override
  List<Object?> get props => [seq, sessionId];
}

final class TurnStartedSseEvent extends ChatSseEvent {
  const TurnStartedSseEvent({
    required this.sessionId,
    required this.turnId,
    required this.userMessage,
    required this.assistantMessageId,
    this.session,
    this.clientMessageId,
    super.seq,
  });

  final String sessionId;
  final String turnId;
  final ChatMessage userMessage;
  final String assistantMessageId;
  final ChatSession? session;
  final String? clientMessageId;

  @override
  List<Object?> get props => [
    seq,
    sessionId,
    turnId,
    userMessage,
    assistantMessageId,
    session,
    clientMessageId,
  ];
}

final class SessionSseEvent extends ChatSseEvent {
  const SessionSseEvent({required this.sessionId, super.seq});

  final String sessionId;

  @override
  List<Object?> get props => [seq, sessionId];
}

final class ThinkingSseEvent extends ChatSseEvent {
  const ThinkingSseEvent({
    required this.delta,
    this.sessionId,
    this.turnId,
    this.assistantMessageId,
    super.seq,
  });

  final String delta;
  final String? sessionId;
  final String? turnId;
  final String? assistantMessageId;

  @override
  List<Object?> get props => [seq, delta, sessionId, turnId, assistantMessageId];
}

final class TokenSseEvent extends ChatSseEvent {
  const TokenSseEvent({
    required this.delta,
    this.sessionId,
    this.turnId,
    this.assistantMessageId,
    super.seq,
  });

  final String delta;
  final String? sessionId;
  final String? turnId;
  final String? assistantMessageId;

  @override
  List<Object?> get props => [seq, delta, sessionId, turnId, assistantMessageId];
}

final class ToolCallSseEvent extends ChatSseEvent {
  const ToolCallSseEvent({
    required this.id,
    required this.name,
    required this.arguments,
    this.sessionId,
    this.turnId,
    this.assistantMessageId,
    super.seq,
  });

  final String id;
  final String name;
  final String arguments;
  final String? sessionId;
  final String? turnId;
  final String? assistantMessageId;

  @override
  List<Object?> get props => [
    seq,
    id,
    name,
    arguments,
    sessionId,
    turnId,
    assistantMessageId,
  ];
}

final class ToolResultSseEvent extends ChatSseEvent {
  const ToolResultSseEvent({
    required this.id,
    required this.name,
    required this.result,
    required this.isError,
    this.sessionId,
    this.turnId,
    this.assistantMessageId,
    super.seq,
  });

  final String id;
  final String name;
  final String result;
  final bool isError;
  final String? sessionId;
  final String? turnId;
  final String? assistantMessageId;

  @override
  List<Object?> get props => [
    seq,
    id,
    name,
    result,
    isError,
    sessionId,
    turnId,
    assistantMessageId,
  ];
}

final class DoneSseEvent extends ChatSseEvent {
  const DoneSseEvent({
    required this.sessionId,
    required this.finishReason,
    required this.iterations,
    this.turnId,
    this.assistantMessageId,
    super.seq,
  });

  final String sessionId;
  final String finishReason;
  final int iterations;
  final String? turnId;
  final String? assistantMessageId;

  @override
  List<Object?> get props => [
    seq,
    sessionId,
    finishReason,
    iterations,
    turnId,
    assistantMessageId,
  ];
}

final class CancelledSseEvent extends ChatSseEvent {
  const CancelledSseEvent({
    required this.sessionId,
    this.turnId,
    this.assistantMessageId,
    super.seq,
  });

  final String sessionId;
  final String? turnId;
  final String? assistantMessageId;

  @override
  List<Object?> get props => [seq, sessionId, turnId, assistantMessageId];
}

final class ErrorSseEvent extends ChatSseEvent {
  const ErrorSseEvent({
    required this.code,
    required this.message,
    this.sessionId,
    this.turnId,
    this.assistantMessageId,
    super.seq,
  });

  final String code;
  final String message;
  final String? sessionId;
  final String? turnId;
  final String? assistantMessageId;

  @override
  List<Object?> get props => [
    seq,
    code,
    message,
    sessionId,
    turnId,
    assistantMessageId,
  ];
}
