import 'package:equatable/equatable.dart';

enum MessageRole { user, assistant }

enum ToolCallStatus { running, completed, failed }

/// 单次工具调用的 UI 展示模型：用于把 Agent 中间态清晰地呈现在气泡里。
class ToolCallTrace extends Equatable {
  const ToolCallTrace({
    required this.id,
    required this.name,
    required this.arguments,
    required this.status,
    this.result,
  });

  final String id;
  final String name;
  final String arguments;
  final ToolCallStatus status;
  final String? result;

  ToolCallTrace copyWith({
    ToolCallStatus? status,
    String? result,
  }) {
    return ToolCallTrace(
      id: id,
      name: name,
      arguments: arguments,
      status: status ?? this.status,
      result: result ?? this.result,
    );
  }

  @override
  List<Object?> get props => [id, name, arguments, status, result];
}

/// 聊天列表中的一条展示消息。
class ChatMessage extends Equatable {
  const ChatMessage({
    required this.id,
    required this.role,
    required this.content,
    this.toolCalls = const [],
    this.isStreaming = false,
  });

  final String id;
  final MessageRole role;
  final String content;
  final List<ToolCallTrace> toolCalls;
  final bool isStreaming;

  ChatMessage copyWith({
    String? content,
    List<ToolCallTrace>? toolCalls,
    bool? isStreaming,
  }) {
    return ChatMessage(
      id: id,
      role: role,
      content: content ?? this.content,
      toolCalls: toolCalls ?? this.toolCalls,
      isStreaming: isStreaming ?? this.isStreaming,
    );
  }

  @override
  List<Object?> get props => [id, role, content, toolCalls, isStreaming];
}
