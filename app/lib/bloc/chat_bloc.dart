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
  }) : _repository = repository,
       _streamReducer = streamReducer ?? ChatStreamReducer(),
       super(ChatState(baseUrl: repository.baseUrl)) {
    on<ChatSessionsLoaded>(_onSessionsLoaded);
    on<ChatSessionSelected>(_onSessionSelected);
    on<ChatOlderMessagesRequested>(_onOlderMessagesRequested);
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
  int _historyEpoch = 0;
  String? _pendingSessionId;
  Completer<void>? _activeAbortCompleter;
  bool _cancelledCurrentTurn = false;

  bool _isOlderLoadError(String? message) =>
      message != null && message.startsWith('Failed to load earlier messages:');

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
      emit(
        state.copyWith(
          status: ChatStatus.error,
          errorMessage: 'Failed to load sessions: $e',
        ),
      );
    }
  }

  Future<void> _onSessionSelected(
    ChatSessionSelected event,
    Emitter<ChatState> emit,
  ) async {
    if (state.isBusy) return;
    final requestId = ++_historyEpoch;
    _pendingSessionId = event.sessionId;
    emit(
      state.copyWith(
        status: ChatStatus.loading,
        isLoadingOlder: false,
        clearError: true,
      ),
    );
    try {
      final page = await _repository.getSessionMessages(event.sessionId);
      if (requestId != _historyEpoch) return;
      if (_pendingSessionId == event.sessionId) _pendingSessionId = null;
      emit(
        state.copyWith(
          status: ChatStatus.done,
          currentSessionId: event.sessionId,
          messages: page.messages,
          hasOlderMessages: page.hasMore,
          olderCursor: page.nextCursor,
          clearOlderCursor: page.nextCursor == null,
          isLoadingOlder: false,
          clearError: true,
        ),
      );
    } catch (e) {
      if (requestId != _historyEpoch) return;
      if (_pendingSessionId == event.sessionId) _pendingSessionId = null;
      emit(
        state.copyWith(
          status: ChatStatus.error,
          errorMessage: 'Failed to load messages: $e',
          isLoadingOlder: false,
        ),
      );
    }
  }

  Future<void> _onOlderMessagesRequested(
    ChatOlderMessagesRequested event,
    Emitter<ChatState> emit,
  ) async {
    final sessionId = state.currentSessionId;
    final cursor = state.olderCursor;
    if (sessionId == null ||
        cursor == null ||
        !state.hasOlderMessages ||
        state.isLoadingOlder ||
        state.isBusy) {
      return;
    }
    final requestId = _historyEpoch;
    emit(state.copyWith(isLoadingOlder: true));
    try {
      final page = await _repository.getSessionMessages(
        sessionId,
        before: cursor,
      );
      if (requestId != _historyEpoch || state.currentSessionId != sessionId) {
        return;
      }
      final seenIds = state.messages.map((m) => m.id).toSet();
      final older = page.messages.where((m) => seenIds.add(m.id)).toList();
      final clearingOlderError =
          state.status == ChatStatus.error &&
          _isOlderLoadError(state.errorMessage);
      emit(
        state.copyWith(
          status: clearingOlderError ? ChatStatus.done : state.status,
          messages: [...older, ...state.messages],
          hasOlderMessages: page.hasMore,
          olderCursor: page.nextCursor,
          clearOlderCursor: page.nextCursor == null,
          isLoadingOlder: false,
          clearError: clearingOlderError,
        ),
      );
    } catch (e) {
      if (requestId != _historyEpoch || state.currentSessionId != sessionId) {
        return;
      }
      if (state.isBusy) {
        emit(state.copyWith(isLoadingOlder: false));
        return;
      }
      emit(
        state.copyWith(
          status: ChatStatus.error,
          errorMessage: 'Failed to load earlier messages: $e',
          isLoadingOlder: false,
        ),
      );
    }
  }

  void _onNewSessionStarted(
    ChatNewSessionStarted event,
    Emitter<ChatState> emit,
  ) {
    if (state.isBusy) return;
    _historyEpoch++;
    _pendingSessionId = null;
    emit(
      state.copyWith(
        status: ChatStatus.initial,
        messages: const [],
        clearCurrentSession: true,
        hasOlderMessages: false,
        clearOlderCursor: true,
        isLoadingOlder: false,
        clearError: true,
      ),
    );
  }

  Future<void> _onSessionDeleted(
    ChatSessionDeleted event,
    Emitter<ChatState> emit,
  ) async {
    try {
      await _repository.deleteSession(event.sessionId);
      final remaining = state.sessions
          .where((s) => s.id != event.sessionId)
          .toList();
      final deletedCurrent = state.currentSessionId == event.sessionId;
      final deletedPending = _pendingSessionId == event.sessionId;
      if (deletedPending) {
        _pendingSessionId = null;
        _historyEpoch++;
      } else if (deletedCurrent && _pendingSessionId == null) {
        _historyEpoch++;
      }
      final nextStatus = deletedPending
          ? (deletedCurrent || state.messages.isEmpty
                ? ChatStatus.initial
                : ChatStatus.done)
          : deletedCurrent
          ? (_pendingSessionId == null ? ChatStatus.initial : state.status)
          : state.status;
      emit(
        state.copyWith(
          sessions: remaining,
          messages: deletedCurrent ? const [] : state.messages,
          clearCurrentSession: deletedCurrent,
          status: nextStatus,
          hasOlderMessages: deletedCurrent ? false : state.hasOlderMessages,
          clearOlderCursor: deletedCurrent,
          isLoadingOlder: deletedCurrent ? false : state.isLoadingOlder,
          clearError: true,
        ),
      );
    } catch (e) {
      emit(
        state.copyWith(
          status: ChatStatus.error,
          errorMessage: 'Failed to delete session: $e',
        ),
      );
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
    emit(
      state.copyWith(
        status: ChatStatus.loading,
        messages: [...state.messages, userMessage, placeholderAssistant],
        clearError: true,
      ),
    );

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

  void _onBaseUrlUpdated(ChatBaseUrlUpdated event, Emitter<ChatState> emit) {
    _repository.baseUrl = event.baseUrl;
    emit(state.copyWith(baseUrl: _repository.baseUrl, clearError: true));
  }

  void _onErrorDismissed(ChatErrorDismissed event, Emitter<ChatState> emit) {
    emit(
      state.copyWith(
        status: state.messages.isEmpty ? ChatStatus.initial : ChatStatus.done,
        clearError: true,
      ),
    );
  }

  void _onReasoningEffortChanged(
    ChatReasoningEffortChanged event,
    Emitter<ChatState> emit,
  ) {
    emit(state.copyWith(reasoningEffort: event.effort));
  }
}
