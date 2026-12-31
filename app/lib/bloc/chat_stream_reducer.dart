import 'package:ai_chat_app/bloc/chat_bloc.dart';
import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_session.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';

/// Reduces incoming [ChatSseEvent] frames into updated [ChatState] snapshots.
///
/// Extracted from [ChatBloc] so stream block assembly, elapsed-time tracking,
/// session list upserts, and error cleanup stay isolated from Bloc orchestration.
class ChatStreamReducer {
  ChatStreamReducer({DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  int _blockSeq = 0;
  final Map<String, DateTime> _thinkingStartedAt = {};

  /// Upserts a [ChatSession] into [existing], moving it to the top when
  /// updated or created so sidebar ordering stays in sync across devices.
  List<ChatSession> upsertSession(
    List<ChatSession> existing,
    ChatSession session, {
    bool moveToTop = true,
  }) {
    final without = existing.where((s) => s.id != session.id).toList();
    if (moveToTop) {
      return [session, ...without];
    }
    final index = existing.indexWhere((s) => s.id == session.id);
    if (index == -1) {
      return [session, ...without];
    }
    final next = List<ChatSession>.from(existing);
    next[index] = session;
    return next;
  }

  /// Applies a [TurnStartedSseEvent] to the currently visible session,
  /// reconciling optimistic local placeholders by [clientMessageId] / IDs
  /// or appending both the remote user message and streaming assistant stub.
  ChatState applyTurnStarted({
    required ChatState current,
    required TurnStartedSseEvent event,
    required String? pendingClientMessageId,
    required String? pendingLocalAssistantId,
  }) {
    final nextSessions = event.session != null
        ? upsertSession(current.sessions, event.session!)
        : current.sessions;

    final matchesPendingLocal =
        pendingClientMessageId != null &&
        event.clientMessageId == pendingClientMessageId;

    // Only mutate the message timeline if this event belongs to the active
    // session, completes a brand-new session we just started locally, or the
    // device is sitting on a blank "New chat" and should follow the remote turn.
    final isBlankNewChat =
        current.currentSessionId == null && current.messages.isEmpty;
    final appliesToVisible =
        current.currentSessionId == event.sessionId ||
        (current.currentSessionId == null && matchesPendingLocal) ||
        isBlankNewChat;

    if (!appliesToVisible) {
      return current.copyWith(sessions: nextSessions);
    }

    final nextMessages = List<ChatMessage>.from(current.messages);
    final serverUser = event.userMessage;
    final serverAssistantId = event.assistantMessageId;

    if (matchesPendingLocal) {
      // Replace optimistic user message with server-canonical user message.
      final userIdx = nextMessages.indexWhere(
        (m) => m.id == pendingClientMessageId || m.id == serverUser.id,
      );
      if (userIdx >= 0) {
        nextMessages[userIdx] = serverUser;
      } else {
        nextMessages.add(serverUser);
      }

      // Re-key optimistic assistant placeholder to the server's assistant ID.
      final assistantIdx = nextMessages.indexWhere(
        (m) =>
            m.id == serverAssistantId ||
            (pendingLocalAssistantId != null &&
                m.id == pendingLocalAssistantId),
      );
      if (assistantIdx >= 0) {
        final existingAssistant = nextMessages[assistantIdx];
        nextMessages[assistantIdx] = ChatMessage(
          id: serverAssistantId,
          role: MessageRole.assistant,
          blocks: existingAssistant.blocks,
          isStreaming: true,
          isCancelled: existingAssistant.isCancelled,
        );
      } else {
        nextMessages.add(
          ChatMessage.assistant(id: serverAssistantId, isStreaming: true),
        );
      }
    } else {
      // Remote device started this turn (or turn_started replayed).
      if (!nextMessages.any((m) => m.id == serverUser.id)) {
        nextMessages.add(serverUser);
      }
      if (!nextMessages.any((m) => m.id == serverAssistantId)) {
        nextMessages.add(
          ChatMessage.assistant(id: serverAssistantId, isStreaming: true),
        );
      }
    }

    return current.copyWith(
      status: current.status == ChatStatus.streaming
          ? ChatStatus.streaming
          : ChatStatus.loading,
      currentSessionId: event.sessionId,
      sessions: nextSessions,
      messages: nextMessages,
      clearError: true,
    );
  }

  ChatState applyEvent({
    required ChatState current,
    required String assistantId,
    required String userPreview,
    required ChatSseEvent sseEvent,
  }) {
    return switch (sseEvent) {
      SessionSseEvent(:final sessionId) => current.copyWith(
          currentSessionId: sessionId,
          sessions: _upsertSessionList(current.sessions, sessionId, userPreview),
        ),
      ThinkingSseEvent(:final delta) => delta.isEmpty
          ? current
          : current.copyWith(
              status: ChatStatus.streaming,
              messages: _updateOrAppendAssistant(
                current.messages,
                assistantId,
                (msg) => msg.copyWith(
                  blocks: _appendThinking(msg.blocks, delta),
                  isStreaming: true,
                ),
              ),
            ),
      ToolCallSseEvent(:final id, :final name, :final arguments) =>
        current.copyWith(
          status: ChatStatus.streaming,
          messages: _updateOrAppendAssistant(
            current.messages,
            assistantId,
            (msg) {
              final trace = ToolCallTrace(
                id: id,
                name: name,
                arguments: arguments,
                status: ToolCallStatus.running,
              );
              final nextBlocks = _finalizeThinkingBlocks(msg.blocks)
                ..add(ToolCallBlock(trace: trace));
              return msg.copyWith(blocks: nextBlocks, isStreaming: true);
            },
          ),
        ),
      ToolResultSseEvent(:final id, :final result, :final isError) =>
        current.copyWith(
          status: ChatStatus.streaming,
          messages: _updateOrAppendAssistant(
            current.messages,
            assistantId,
            (msg) {
              final nextStatus =
                  isError ? ToolCallStatus.failed : ToolCallStatus.completed;
              return msg.copyWith(
                blocks: msg.blocks.map((block) {
                  if (block is ToolCallBlock && block.trace.id == id) {
                    return block.copyWith(
                      trace: block.trace.copyWith(
                        status: nextStatus,
                        result: result,
                      ),
                    );
                  }
                  return block;
                }).toList(),
              );
            },
          ),
        ),
      TokenSseEvent(:final delta) => current.copyWith(
          status: ChatStatus.streaming,
          messages: _updateOrAppendAssistant(
            current.messages,
            assistantId,
            (msg) => msg.copyWith(
              blocks: _appendText(msg.blocks, delta),
              isStreaming: true,
            ),
          ),
        ),
      DoneSseEvent(:final sessionId) => current.copyWith(
          status: ChatStatus.done,
          currentSessionId:
              sessionId.isNotEmpty ? sessionId : current.currentSessionId,
          messages: _updateAssistant(
            current.messages,
            assistantId,
            (msg) => msg.copyWith(
              blocks: _finalizeThinkingBlocks(msg.blocks),
              isStreaming: false,
            ),
          ),
          clearError: true,
        ),
      CancelledSseEvent() => finalizeCancelledStream(
          current: current,
          assistantId: assistantId,
        ),
      ErrorSseEvent(:final message) => toErrorState(
          current: current,
          assistantId: assistantId,
          message: message,
        ),
      SyncReadySseEvent() ||
      SessionCreatedSseEvent() ||
      SessionUpdatedSseEvent() ||
      SessionDeletedSseEvent() ||
      TurnStartedSseEvent() =>
        current,
    };
  }

  /// Transitions to an error state, preserving partial output or removing an empty placeholder.
  ChatState toErrorState({
    required ChatState current,
    required String assistantId,
    required String message,
  }) {
    final cleaned = <ChatMessage>[];
    for (final msg in current.messages) {
      if (msg.id == assistantId) {
        if (!msg.hasOutput) {
          continue;
        }
        cleaned.add(
          msg.copyWith(
            blocks: _finalizeThinkingBlocks(msg.blocks),
            isStreaming: false,
          ),
        );
      } else {
        cleaned.add(msg);
      }
    }
    return current.copyWith(
      status: ChatStatus.error,
      messages: cleaned,
      errorMessage: message,
    );
  }

  /// Finalizes an in-flight turn cancelled by the user without showing an error banner.
  ChatState finalizeCancelledStream({
    required ChatState current,
    required String assistantId,
  }) {
    final cleaned = <ChatMessage>[];
    for (final msg in current.messages) {
      if (msg.id == assistantId) {
        if (!msg.hasOutput) {
          continue;
        }
        final finalizedBlocks = _finalizeThinkingBlocks(msg.blocks).map((block) {
          if (block is ToolCallBlock &&
              block.trace.status == ToolCallStatus.running) {
            return block.copyWith(
              trace: block.trace.copyWith(
                status: ToolCallStatus.failed,
                result: 'Cancelled',
              ),
            );
          }
          return block;
        }).toList();
        cleaned.add(
          msg.copyWith(
            blocks: finalizedBlocks,
            isStreaming: false,
            isCancelled: true,
          ),
        );
      } else {
        cleaned.add(msg);
      }
    }
    return current.copyWith(
      status: cleaned.isEmpty ? ChatStatus.initial : ChatStatus.done,
      messages: cleaned,
      clearError: true,
    );
  }

  /// Finalizes a stream that closed cleanly without emitting a terminal `done` or `error` frame.
  ChatState finalizeIncompleteStream({
    required ChatState current,
    required String assistantId,
  }) {
    final active =
        current.messages.where((m) => m.id == assistantId).firstOrNull;
    if (active != null && active.hasOutput) {
      return current.copyWith(
        status: ChatStatus.done,
        messages: _updateAssistant(
          current.messages,
          assistantId,
          (msg) => msg.copyWith(
            blocks: _finalizeThinkingBlocks(msg.blocks),
            isStreaming: false,
          ),
        ),
      );
    }
    return toErrorState(
      current: current,
      assistantId: assistantId,
      message: 'Connection closed before the reply completed.',
    );
  }

  List<MessageBlock> _appendThinking(List<MessageBlock> blocks, String delta) {
    final nextBlocks = List<MessageBlock>.from(blocks);
    if (nextBlocks.isNotEmpty &&
        nextBlocks.last is ThinkingBlock &&
        (nextBlocks.last as ThinkingBlock).isStreaming) {
      final prev = nextBlocks.last as ThinkingBlock;
      nextBlocks[nextBlocks.length - 1] = prev.copyWith(
        content: '${prev.content}$delta',
      );
      return nextBlocks;
    }

    final finalized = _finalizeThinkingBlocks(nextBlocks);
    final blockId = 'think_${++_blockSeq}';
    _thinkingStartedAt[blockId] = _clock();
    finalized.add(
      ThinkingBlock(
        id: blockId,
        content: delta,
        isStreaming: true,
      ),
    );
    return finalized;
  }

  List<MessageBlock> _appendText(List<MessageBlock> blocks, String delta) {
    final nextBlocks = _finalizeThinkingBlocks(blocks);
    if (nextBlocks.isNotEmpty && nextBlocks.last is TextBlock) {
      final prev = nextBlocks.last as TextBlock;
      nextBlocks[nextBlocks.length - 1] = prev.copyWith(
        content: '${prev.content}$delta',
      );
      return nextBlocks;
    }
    nextBlocks.add(TextBlock(id: 'text_${++_blockSeq}', content: delta));
    return nextBlocks;
  }

  List<MessageBlock> _finalizeThinkingBlocks(List<MessageBlock> blocks) {
    final now = _clock();
    return blocks.map((block) {
      if (block is ThinkingBlock && block.isStreaming) {
        final started = _thinkingStartedAt.remove(block.id);
        final elapsedMs = started != null
            ? now.difference(started).inMilliseconds
            : block.durationMs;
        return block.copyWith(
          isStreaming: false,
          durationMs: elapsedMs,
        );
      }
      return block;
    }).toList();
  }

  List<ChatMessage> _updateAssistant(
    List<ChatMessage> messages,
    String assistantId,
    ChatMessage Function(ChatMessage) transform,
  ) {
    return messages
        .map((m) => m.id == assistantId ? transform(m) : m)
        .toList();
  }

  List<ChatMessage> _updateOrAppendAssistant(
    List<ChatMessage> messages,
    String assistantId,
    ChatMessage Function(ChatMessage) transform,
  ) {
    final exists = messages.any((m) => m.id == assistantId);
    if (exists) {
      return _updateAssistant(messages, assistantId, transform);
    }
    return [
      ...messages,
      transform(ChatMessage.assistant(id: assistantId, isStreaming: true)),
    ];
  }

  List<ChatSession> _upsertSessionList(
    List<ChatSession> existing,
    String sessionId,
    String userPreview,
  ) {
    if (sessionId.isEmpty || existing.any((s) => s.id == sessionId)) {
      return existing;
    }
    final title = userPreview.length > 24
        ? '${userPreview.substring(0, 24)}…'
        : userPreview;
    return [
      ChatSession(
        id: sessionId,
        title: title,
        createdAt: '',
        updatedAt: '',
      ),
      ...existing,
    ];
  }
}
