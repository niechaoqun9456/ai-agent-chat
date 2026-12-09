import 'package:equatable/equatable.dart';

/// 服务端 SSE 协议映射出的强类型事件。
///
/// 使用 Dart 3 sealed class 的好处：在 ChatBloc 里用 switch 分发时，
/// 编译器会强制检查是否覆盖了所有事件分支，新增后端事件时不会漏改客户端。
sealed class ChatSseEvent extends Equatable {
  const ChatSseEvent();
}

final class SessionSseEvent extends ChatSseEvent {
  const SessionSseEvent({required this.sessionId});

  final String sessionId;

  @override
  List<Object?> get props => [sessionId];
}

final class ThinkingSseEvent extends ChatSseEvent {
  const ThinkingSseEvent({required this.delta});

  final String delta;

  @override
  List<Object?> get props => [delta];
}

final class TokenSseEvent extends ChatSseEvent {
  const TokenSseEvent({required this.delta});

  final String delta;

  @override
  List<Object?> get props => [delta];
}

final class ToolCallSseEvent extends ChatSseEvent {
  const ToolCallSseEvent({
    required this.id,
    required this.name,
    required this.arguments,
  });

  final String id;
  final String name;
  final String arguments;

  @override
  List<Object?> get props => [id, name, arguments];
}

final class ToolResultSseEvent extends ChatSseEvent {
  const ToolResultSseEvent({
    required this.id,
    required this.name,
    required this.result,
    required this.isError,
  });

  final String id;
  final String name;
  final String result;
  final bool isError;

  @override
  List<Object?> get props => [id, name, result, isError];
}

final class DoneSseEvent extends ChatSseEvent {
  const DoneSseEvent({
    required this.sessionId,
    required this.finishReason,
    required this.iterations,
  });

  final String sessionId;
  final String finishReason;
  final int iterations;

  @override
  List<Object?> get props => [sessionId, finishReason, iterations];
}

final class ErrorSseEvent extends ChatSseEvent {
  const ErrorSseEvent({
    required this.code,
    required this.message,
  });

  final String code;
  final String message;

  @override
  List<Object?> get props => [code, message];
}
