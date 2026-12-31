import 'package:equatable/equatable.dart';

enum MessageRole { user, assistant }

enum ToolCallStatus { running, completed, failed }

/// UI model for a single tool invocation shown inside an assistant timeline.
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

/// Ordered content block inside a [ChatMessage], preserving interleaved
/// thinking, tool calls, and text in exact arrival order.
sealed class MessageBlock extends Equatable {
  const MessageBlock();

  static MessageBlock? fromJson(Map<String, dynamic> json) {
    final type = json['type'] as String? ?? '';
    return switch (type) {
      'thinking' => ThinkingBlock(
          id: (json['id'] as String?) ?? '',
          content: (json['content'] as String?) ?? '',
          isStreaming: (json['is_streaming'] as bool?) ?? false,
        ),
      'tool_call' => ToolCallBlock(
          trace: ToolCallTrace(
            id: (json['id'] as String?) ?? '',
            name: (json['name'] as String?) ?? '',
            arguments: (json['arguments'] as String?) ?? '{}',
            status: switch (json['status'] as String?) {
              'running' => ToolCallStatus.running,
              'failed' => ToolCallStatus.failed,
              'completed' => ToolCallStatus.completed,
              _ => (json['is_error'] as bool? ?? false)
                  ? ToolCallStatus.failed
                  : ToolCallStatus.completed,
            },
            result: json['result'] as String?,
          ),
        ),
      'text' => TextBlock(
          id: (json['id'] as String?) ?? '',
          content: (json['content'] as String?) ?? '',
        ),
      _ => null,
    };
  }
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

/// A single turn displayed in the chat list.
///
/// [blocks] is the single source of truth; [content] and [toolCalls] are
/// derived views so live streaming and persisted history never drift.
class ChatMessage extends Equatable {
  const ChatMessage({
    required this.id,
    required this.role,
    this.blocks = const [],
    this.isStreaming = false,
    this.isCancelled = false,
  });

  factory ChatMessage.user({
    required String id,
    required String content,
  }) {
    return ChatMessage(
      id: id,
      role: MessageRole.user,
      blocks: content.isEmpty
          ? const []
          : [TextBlock(id: '${id}_text', content: content)],
    );
  }

  factory ChatMessage.assistant({
    required String id,
    String? content,
    List<MessageBlock>? blocks,
    bool isStreaming = false,
  }) {
    final resolvedBlocks = blocks ??
        [
          if (content != null && content.isNotEmpty)
            TextBlock(id: '${id}_text', content: content),
        ];
    return ChatMessage(
      id: id,
      role: MessageRole.assistant,
      blocks: resolvedBlocks,
      isStreaming: isStreaming,
    );
  }

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final rawRole = json['role'] as String? ?? 'assistant';
    final role = rawRole == 'user' ? MessageRole.user : MessageRole.assistant;
    final rawBlocks = (json['blocks'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>();
    final parsedBlocks = <MessageBlock>[];
    for (final raw in rawBlocks) {
      final block = MessageBlock.fromJson(raw);
      if (block != null) {
        parsedBlocks.add(block);
      }
    }
    return ChatMessage(
      id: (json['id'] as String?) ?? '',
      role: role,
      blocks: parsedBlocks,
      isStreaming: (json['is_streaming'] as bool?) ?? false,
      isCancelled: (json['cancelled'] as bool?) ?? false,
    );
  }

  final String id;
  final MessageRole role;
  final List<MessageBlock> blocks;
  final bool isStreaming;

  /// True when the user stopped this reply before it completed.
  final bool isCancelled;

  String get content => blocks
      .whereType<TextBlock>()
      .map((b) => b.content)
      .where((s) => s.isNotEmpty)
      .join('\n\n');

  List<ToolCallTrace> get toolCalls =>
      blocks.whereType<ToolCallBlock>().map((b) => b.trace).toList();

  bool get hasOutput => blocks.isNotEmpty;

  bool get isActivelyThinking =>
      isStreaming && blocks.any((b) => b is ThinkingBlock && b.isStreaming);

  ChatMessage copyWith({
    List<MessageBlock>? blocks,
    bool? isStreaming,
    bool? isCancelled,
  }) {
    return ChatMessage(
      id: id,
      role: role,
      blocks: blocks ?? this.blocks,
      isStreaming: isStreaming ?? this.isStreaming,
      isCancelled: isCancelled ?? this.isCancelled,
    );
  }

  @override
  List<Object?> get props => [id, role, blocks, isStreaming, isCancelled];
}
