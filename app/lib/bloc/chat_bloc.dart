import 'package:ai_chat_app/config/app_config.dart';
import 'package:ai_chat_app/data/chat_repository.dart';
import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_session.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';
import 'package:ai_chat_app/models/reasoning_effort.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

part 'chat_event.dart';
part 'chat_state.dart';

/// 聊天核心 Bloc：把 SSE 事件流映射为清晰、可测试的状态迁移。
class ChatBloc extends Bloc<ChatEvent, ChatState> {
  ChatBloc({required ChatRepository repository})
      : _repository = repository,
        super(ChatState(baseUrl: repository.baseUrl)) {
    on<ChatSessionsLoaded>(_onSessionsLoaded);
    on<ChatSessionSelected>(_onSessionSelected);
    on<ChatNewSessionStarted>(_onNewSessionStarted);
    on<ChatSessionDeleted>(_onSessionDeleted);
    on<ChatMessageSent>(_onMessageSent);
    on<ChatBaseUrlUpdated>(_onBaseUrlUpdated);
    on<ChatErrorDismissed>(_onErrorDismissed);
    on<ChatReasoningEffortChanged>(_onReasoningEffortChanged);
  }

  final ChatRepository _repository;
  int _messageSeq = 0;
  int _blockSeq = 0;
  final Map<String, DateTime> _thinkingStartedAt = {};

  Future<void> _onSessionsLoaded(
    ChatSessionsLoaded event,
    Emitter<ChatState> emit,
  ) async {
    try {
      final sessions = await _repository.listSessions();
      emit(state.copyWith(sessions: sessions, clearError: true));
    } catch (e) {
      emit(state.copyWith(
        status: ChatStatus.error,
        errorMessage: 'Failed to load sessions: $e',
      ));
    }
  }

  Future<void> _onSessionSelected(
    ChatSessionSelected event,
    Emitter<ChatState> emit,
  ) async {
    if (state.isBusy) return;
    emit(state.copyWith(status: ChatStatus.loading, clearError: true));
    try {
      final history = await _repository.getSessionMessages(event.sessionId);
      emit(state.copyWith(
        status: ChatStatus.done,
        currentSessionId: event.sessionId,
        messages: history,
        clearError: true,
      ));
    } catch (e) {
      emit(state.copyWith(
        status: ChatStatus.error,
        errorMessage: 'Failed to load messages: $e',
      ));
    }
  }

  void _onNewSessionStarted(
    ChatNewSessionStarted event,
    Emitter<ChatState> emit,
  ) {
    if (state.isBusy) return;
    emit(state.copyWith(
      status: ChatStatus.initial,
      messages: const [],
      clearCurrentSession: true,
      clearError: true,
    ));
  }

  Future<void> _onSessionDeleted(
    ChatSessionDeleted event,
    Emitter<ChatState> emit,
  ) async {
    try {
      await _repository.deleteSession(event.sessionId);
      final remaining =
          state.sessions.where((s) => s.id != event.sessionId).toList();
      final deletedCurrent = state.currentSessionId == event.sessionId;
      emit(state.copyWith(
        sessions: remaining,
        messages: deletedCurrent ? const [] : state.messages,
        clearCurrentSession: deletedCurrent,
        status: deletedCurrent ? ChatStatus.initial : state.status,
        clearError: true,
      ));
    } catch (e) {
      emit(state.copyWith(
        status: ChatStatus.error,
        errorMessage: 'Failed to delete session: $e',
      ));
    }
  }

  Future<void> _onMessageSent(
    ChatMessageSent event,
    Emitter<ChatState> emit,
  ) async {
    final trimmed = event.content.trim();
    if (trimmed.isEmpty || state.isBusy) {
      return;
    }

    final userMessage = ChatMessage(
      id: 'user_${++_messageSeq}',
      role: MessageRole.user,
      content: trimmed,
    );
    final assistantId = 'assistant_${++_messageSeq}';
    final placeholderAssistant = ChatMessage(
      id: assistantId,
      role: MessageRole.assistant,
      content: '',
      isStreaming: true,
    );

    // 1. 立即进入 loading 状态并落入用户消息与助手占位气泡，给用户即时反馈
    emit(state.copyWith(
      status: ChatStatus.loading,
      messages: [...state.messages, userMessage, placeholderAssistant],
      clearError: true,
    ));

    // 2. 用 emit.forEach 消费 SSE 流：
    // 相比手动维护 StreamSubscription + 内部事件，emit.forEach 会在 Bloc 关闭时自动取消订阅，
    // 且让 bloc_test 能按顺序精确验证每一次状态迁移（loading -> streaming -> done / error）。
    await emit.forEach<ChatSseEvent>(
      _repository.streamChat(
        message: trimmed,
        sessionId: state.currentSessionId,
        reasoningEffort: state.reasoningEffort,
      ),
      onData: (sseEvent) => _reduceSseEvent(
        current: state,
        assistantId: assistantId,
        userPreview: trimmed,
        sseEvent: sseEvent,
      ),
      onError: (error, _) => _toErrorState(
        current: state,
        assistantId: assistantId,
        message: error.toString(),
      ),
    );

    // 兜底：如果服务端异常断流导致未收到 done/error，避免界面永远卡在 streaming 状态
    if (state.status == ChatStatus.loading ||
        state.status == ChatStatus.streaming) {
      final active = state.messages
          .where((m) => m.id == assistantId)
          .firstOrNull;
      final hasOutput = active != null && active.hasOutput;
      if (hasOutput) {
        emit(state.copyWith(
          status: ChatStatus.done,
          messages: _updateAssistant(
            state.messages,
            assistantId,
            (msg) => msg.copyWith(
              blocks: _finalizeThinkingBlocks(msg.blocks),
              isStreaming: false,
            ),
          ),
        ));
      } else {
        emit(_toErrorState(
          current: state,
          assistantId: assistantId,
          message: 'Connection closed before the reply completed.',
        ));
      }
    }
  }

  void _onBaseUrlUpdated(
    ChatBaseUrlUpdated event,
    Emitter<ChatState> emit,
  ) {
    _repository.baseUrl = event.baseUrl;
    emit(state.copyWith(
      baseUrl: _repository.baseUrl,
      clearError: true,
    ));
  }

  void _onErrorDismissed(
    ChatErrorDismissed event,
    Emitter<ChatState> emit,
  ) {
    emit(state.copyWith(
      status: state.messages.isEmpty ? ChatStatus.initial : ChatStatus.done,
      clearError: true,
    ));
  }

  void _onReasoningEffortChanged(
    ChatReasoningEffortChanged event,
    Emitter<ChatState> emit,
  ) {
    emit(state.copyWith(reasoningEffort: event.effort));
  }

  ChatState _reduceSseEvent({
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
              messages: _updateAssistant(
                current.messages,
                assistantId,
                (msg) {
                  final nextBlocks = List<MessageBlock>.from(msg.blocks);
                  if (nextBlocks.isNotEmpty &&
                      nextBlocks.last is ThinkingBlock &&
                      (nextBlocks.last as ThinkingBlock).isStreaming) {
                    final prev = nextBlocks.last as ThinkingBlock;
                    nextBlocks[nextBlocks.length - 1] = prev.copyWith(
                      content: '${prev.content}$delta',
                    );
                  } else {
                    final finalized = _finalizeThinkingBlocks(nextBlocks);
                    final blockId = 'think_${++_blockSeq}';
                    _thinkingStartedAt[blockId] = DateTime.now();
                    nextBlocks
                      ..clear()
                      ..addAll(finalized)
                      ..add(
                        ThinkingBlock(
                          id: blockId,
                          content: delta,
                          isStreaming: true,
                        ),
                      );
                  }
                  return msg.copyWith(blocks: nextBlocks);
                },
              ),
            ),
      ToolCallSseEvent(:final id, :final name, :final arguments) =>
        current.copyWith(
          status: ChatStatus.streaming,
          messages: _updateAssistant(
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
              return msg.copyWith(
                toolCalls: [...msg.toolCalls, trace],
                blocks: nextBlocks,
              );
            },
          ),
        ),
      ToolResultSseEvent(:final id, :final result, :final isError) =>
        current.copyWith(
          status: ChatStatus.streaming,
          messages: _updateAssistant(
            current.messages,
            assistantId,
            (msg) {
              final nextStatus =
                  isError ? ToolCallStatus.failed : ToolCallStatus.completed;
              return msg.copyWith(
                toolCalls: msg.toolCalls.map((trace) {
                  if (trace.id != id) return trace;
                  return trace.copyWith(status: nextStatus, result: result);
                }).toList(),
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
          messages: _updateAssistant(
            current.messages,
            assistantId,
            (msg) {
              final nextBlocks = _finalizeThinkingBlocks(msg.blocks);
              if (nextBlocks.isNotEmpty && nextBlocks.last is TextBlock) {
                final prev = nextBlocks.last as TextBlock;
                nextBlocks[nextBlocks.length - 1] = prev.copyWith(
                  content: '${prev.content}$delta',
                );
              } else {
                nextBlocks.add(
                  TextBlock(id: 'text_${++_blockSeq}', content: delta),
                );
              }
              return msg.copyWith(
                content: _joinTextBlocks(nextBlocks),
                blocks: nextBlocks,
              );
            },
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
      ErrorSseEvent(:final message) => _toErrorState(
          current: current,
          assistantId: assistantId,
          message: message,
        ),
    };
  }

  List<MessageBlock> _finalizeThinkingBlocks(List<MessageBlock> blocks) {
    final now = DateTime.now();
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

  String _joinTextBlocks(List<MessageBlock> blocks) {
    return blocks
        .whereType<TextBlock>()
        .map((b) => b.content)
        .where((s) => s.isNotEmpty)
        .join('\n\n');
  }

  ChatState _toErrorState({
    required ChatState current,
    required String assistantId,
    required String message,
  }) {
    // 如果占位气泡里既没有思考、也没有文本和工具调用记录，出错时将其移除，避免留下空白气泡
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

  List<ChatMessage> _updateAssistant(
    List<ChatMessage> messages,
    String assistantId,
    ChatMessage Function(ChatMessage) transform,
  ) {
    return messages
        .map((m) => m.id == assistantId ? transform(m) : m)
        .toList();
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
