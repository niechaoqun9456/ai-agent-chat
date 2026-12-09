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

/// 助手消息内的有序内容块：忠实还原 DeepSeek 交错思考 -> 工具调用 -> 再思考 -> 回复的时间线。
sealed class MessageBlock extends Equatable {
  const MessageBlock();
}

final class ThinkingBlock extends MessageBlock {
  const ThinkingBlock({
    required this.id,
    required this.content,
    this.isStreaming = false,
    this.durationMs,
  });

  final String id;
  final String content;
  final bool isStreaming;
  final int? durationMs;

  ThinkingBlock copyWith({
    String? content,
    bool? isStreaming,
    int? durationMs,
  }) {
    return ThinkingBlock(
      id: id,
      content: content ?? this.content,
      isStreaming: isStreaming ?? this.isStreaming,
      durationMs: durationMs ?? this.durationMs,
    );
  }

  @override
  List<Object?> get props => [id, content, isStreaming, durationMs];
}

final class ToolCallBlock extends MessageBlock {
  const ToolCallBlock({required this.trace});

  final ToolCallTrace trace;

  ToolCallBlock copyWith({ToolCallTrace? trace}) {
    return ToolCallBlock(trace: trace ?? this.trace);
  }

  @override
  List<Object?> get props => [trace];
}

final class TextBlock extends MessageBlock {
  const TextBlock({
    required this.id,
    required this.content,
  });

  final String id;
  final String content;

  TextBlock copyWith({String? content}) {
    return TextBlock(
      id: id,
      content: content ?? this.content,
    );
  }

  @override
  List<Object?> get props => [id, content];
}

/// 聊天列表中的一条展示消息。
class ChatMessage extends Equatable {
  const ChatMessage({
    required this.id,
    required this.role,
    required this.content,
    this.toolCalls = const [],
    this.blocks = const [],
    this.isStreaming = false,
  });

  final String id;
  final MessageRole role;
  final String content;
  final List<ToolCallTrace> toolCalls;
  final List<MessageBlock> blocks;
  final bool isStreaming;

  bool get hasOutput =>
      content.isNotEmpty || toolCalls.isNotEmpty || blocks.isNotEmpty;

  bool get isActivelyThinking =>
      isStreaming && blocks.any((b) => b is ThinkingBlock && b.isStreaming);

  /// 若消息未显式构造 [blocks]（如单测或旧结构），按 toolCalls -> content 合成有序块。
  List<MessageBlock> get effectiveBlocks {
    if (blocks.isNotEmpty) return blocks;
    return [
      for (final trace in toolCalls) ToolCallBlock(trace: trace),
      if (content.isNotEmpty) TextBlock(id: '${id}_text', content: content),
    ];
  }

  ChatMessage copyWith({
    String? content,
    List<ToolCallTrace>? toolCalls,
    List<MessageBlock>? blocks,
    bool? isStreaming,
  }) {
    return ChatMessage(
      id: id,
      role: role,
      content: content ?? this.content,
      toolCalls: toolCalls ?? this.toolCalls,
      blocks: blocks ?? this.blocks,
      isStreaming: isStreaming ?? this.isStreaming,
    );
  }

  @override
  List<Object?> get props => [id, role, content, toolCalls, blocks, isStreaming];
}
