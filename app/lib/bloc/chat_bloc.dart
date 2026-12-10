import 'dart:async';

import 'package:ai_chat_app/bloc/chat_stream_reducer.dart';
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

/// Orchestrates session management, chat settings, and streaming chat turns.
class ChatBloc extends Bloc<ChatEvent, ChatState> {
  ChatBloc({
    required ChatRepository repository,
    ChatStreamReducer? streamReducer,
  })  : _repository = repository,
        _streamReducer = streamReducer ?? ChatStreamReducer(),
        super(ChatState(baseUrl: repository.baseUrl)) {
    on<ChatSessionsLoaded>(_onSessionsLoaded);
    on<ChatSessionSelected>(_onSessionSelected);
    on<ChatNewSessionStarted>(_onNewSessionStarted);
    on<ChatSessionDeleted>(_onSessionDeleted);
    on<ChatMessageSent>(_onMessageSent);
    on<ChatGenerationCancelled>(_onGenerationCancelled);
    on<ChatBaseUrlUpdated>(_onBaseUrlUpdated);
    on<ChatErrorDismissed>(_onErrorDismissed);
    on<ChatReasoningEffortChanged>(_onReasoningEffortChanged);
  }

  final ChatRepository _repository;
  final ChatStreamReducer _streamReducer;
  int _messageSeq = 0;
  Completer<void>? _activeAbortCompleter;
  bool _cancelledCurrentTurn = false;

  @override
  Future<void> close() {
    _triggerActiveAbort();
    return super.close();
  }

  void _triggerActiveAbort() {
    final completer = _activeAbortCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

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

  void _onGenerationCancelled(
    ChatGenerationCancelled event,
    Emitter<ChatState> emit,
  ) {
    if (!state.isBusy || _activeAbortCompleter == null) return;
    _cancelledCurrentTurn = true;
    _triggerActiveAbort();
  }

  Future<void> _onMessageSent(
    ChatMessageSent event,
    Emitter<ChatState> emit,
  ) async {
    final trimmed = event.content.trim();
    if (trimmed.isEmpty || state.isBusy) {
      return;
    }

    final userMessage = ChatMessage.user(
      id: 'user_${++_messageSeq}',
      content: trimmed,
    );
    final assistantId = 'assistant_${++_messageSeq}';
    final placeholderAssistant = ChatMessage.assistant(
      id: assistantId,
      isStreaming: true,
    );

    final abortCompleter = Completer<void>();
    _activeAbortCompleter = abortCompleter;
    _cancelledCurrentTurn = false;

    // Emit optimistic user message and streaming assistant placeholder immediately.
    emit(state.copyWith(
      status: ChatStatus.loading,
      messages: [...state.messages, userMessage, placeholderAssistant],
      clearError: true,
    ));

    // `abortTrigger` makes the repository abort the HTTP request, which ends the
    // stream with no error. `emit.forEach` then returns and the cancelled state
    // below finalizes the turn without surfacing a failure to the user.
    final stream = _repository.streamChat(
      message: trimmed,
      sessionId: state.currentSessionId,
      reasoningEffort: state.reasoningEffort,
      abortTrigger: abortCompleter.future,
    );

    try {
      await emit.forEach<ChatSseEvent>(
        stream,
        onData: (sseEvent) {
          // Ignore frames that arrive after the user cancelled.
          if (_cancelledCurrentTurn) return state;
          return _streamReducer.applyEvent(
            current: state,
            assistantId: assistantId,
            userPreview: trimmed,
            sseEvent: sseEvent,
          );
        },
        onError: (error, _) => _streamReducer.toErrorState(
          current: state,
          assistantId: assistantId,
          message: error.toString(),
        ),
      );
    } finally {
      if (identical(_activeAbortCompleter, abortCompleter)) {
        _activeAbortCompleter = null;
      }
    }

    if (_cancelledCurrentTurn) {
      _cancelledCurrentTurn = false;
      emit(
        _streamReducer.finalizeCancelledStream(
          current: state,
          assistantId: assistantId,
        ),
      );
      return;
    }

    if (state.isBusy) {
      emit(
        _streamReducer.finalizeIncompleteStream(
          current: state,
          assistantId: assistantId,
        ),
      );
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
}
