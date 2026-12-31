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

/// Orchestrates session management, chat settings, streaming chat turns,
/// and multi-device real-time synchronization via `/api/events`.
class ChatBloc extends Bloc<ChatEvent, ChatState> {
  ChatBloc({
    required ChatRepository repository,
    ChatStreamReducer? streamReducer,
    this.syncReconnectDelay = const Duration(seconds: 2),
  }) : _repository = repository,
       _streamReducer = streamReducer ?? ChatStreamReducer(),
       super(ChatState(baseUrl: repository.baseUrl)) {
    on<ChatSessionsLoaded>(_onSessionsLoaded);
    on<ChatSyncStarted>(_onSyncStarted);
    on<_ChatSyncEventReceived>(_onSyncEventReceived);
    on<_ChatSyncDisconnected>(_onSyncDisconnected);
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
  final Duration syncReconnectDelay;

  int _messageSeq = 0;
  int _historyEpoch = 0;
  int _lastEventSeq = 0;
  String? _pendingSessionId;

  /// Tracking for an active turn currently rendered in [state.messages].
  String? _activeAssistantId;
  String? _pendingClientMessageId;
  String? _pendingLocalAssistantId;

  /// Persistent SSE subscription to `/api/events`.
  StreamSubscription<ChatSseEvent>? _syncSubscription;
  Completer<void>? _syncAbortCompleter;
  Timer? _reconnectTimer;
  bool _syncActive = false;

  /// Legacy single-request stream cancellation support (fallback if sync is off).
  Completer<void>? _legacyAbortCompleter;
  bool _cancelledLegacyTurn = false;

  bool _isOlderLoadError(String? message) =>
      message != null && message.startsWith('Failed to load earlier messages:');

  @override
  Future<void> close() async {
    _stopSync();
    _triggerLegacyAbort();
    await super.close();
  }

  void _triggerLegacyAbort() {
    final completer = _legacyAbortCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _stopSync() {
    _syncActive = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final abort = _syncAbortCompleter;
    _syncAbortCompleter = null;
    if (abort != null && !abort.isCompleted) {
      abort.complete();
    }
    unawaited(_syncSubscription?.cancel());
    _syncSubscription = null;
  }

  void _connectSyncStream() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final prevAbort = _syncAbortCompleter;
    if (prevAbort != null && !prevAbort.isCompleted) {
      prevAbort.complete();
    }
    unawaited(_syncSubscription?.cancel());

    final abort = Completer<void>();
    _syncAbortCompleter = abort;
    final stream = _repository.subscribeEvents(
      sinceSeq: _lastEventSeq > 0 ? _lastEventSeq : null,
      abortTrigger: abort.future,
    );

    _syncSubscription = stream.listen(
      (sseEvent) {
        if (!isClosed) {
          add(_ChatSyncEventReceived(sseEvent));
        }
      },
      onError: (_) {
        if (!isClosed && _syncActive && identical(_syncAbortCompleter, abort)) {
          add(const _ChatSyncDisconnected());
        }
      },
      onDone: () {
        if (!isClosed && _syncActive && identical(_syncAbortCompleter, abort)) {
          add(const _ChatSyncDisconnected());
        }
      },
      cancelOnError: true,
    );
  }

  Future<void> _onSyncStarted(
    ChatSyncStarted event,
    Emitter<ChatState> emit,
  ) async {
    _syncActive = true;
    _connectSyncStream();
  }

  void _onSyncDisconnected(
    _ChatSyncDisconnected event,
    Emitter<ChatState> emit,
  ) {
    if (!_syncActive || isClosed) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(syncReconnectDelay, () {
      if (_syncActive && !isClosed) {
        _connectSyncStream();
      }
    });
  }

  Future<void> _onSyncEventReceived(
    _ChatSyncEventReceived event,
    Emitter<ChatState> emit,
  ) async {
    final sseEvent = event.sseEvent;
    final seq = sseEvent.seq;
    if (seq != null) {
      if (seq <= _lastEventSeq) {
        return;
      }
      _lastEventSeq = seq;
    }

    switch (sseEvent) {
      case SyncReadySseEvent(:final latestSeq, :final resyncRequired):
        if (latestSeq > _lastEventSeq && !resyncRequired) {
          _lastEventSeq = latestSeq;
        }
        if (resyncRequired) {
          await _resyncAfterGap(emit);
        }
        return;

      case SessionCreatedSseEvent(:final session):
        emit(
          state.copyWith(
            sessions: _streamReducer.upsertSession(state.sessions, session),
          ),
        );
        return;

      case SessionUpdatedSseEvent(:final session):
        emit(
          state.copyWith(
            sessions: _streamReducer.upsertSession(state.sessions, session),
          ),
        );
        return;

      case SessionDeletedSseEvent(:final sessionId):
        _applySessionDeleted(sessionId, emit);
        return;

      case TurnStartedSseEvent():
        final nextState = _streamReducer.applyTurnStarted(
          current: state,
          event: sseEvent,
          pendingClientMessageId: _pendingClientMessageId,
          pendingLocalAssistantId: _pendingLocalAssistantId,
        );
        final matchesLocal =
            _pendingClientMessageId != null &&
            sseEvent.clientMessageId == _pendingClientMessageId;
        if (matchesLocal) {
          _pendingClientMessageId = null;
          _pendingLocalAssistantId = null;
          _activeAssistantId = sseEvent.assistantMessageId;
        } else if (nextState.currentSessionId == sseEvent.sessionId) {
          _activeAssistantId = sseEvent.assistantMessageId;
        }
        emit(nextState);
        return;

      case ThinkingSseEvent(:final sessionId, :final assistantMessageId):
      case TokenSseEvent(:final sessionId, :final assistantMessageId):
      case ToolCallSseEvent(:final sessionId, :final assistantMessageId):
      case ToolResultSseEvent(:final sessionId, :final assistantMessageId):
        if (!_matchesCurrentSession(sessionId)) return;
        final targetId = assistantMessageId ?? _activeAssistantId;
        if (targetId == null || targetId.isEmpty) return;
        _activeAssistantId = targetId;
        emit(
          _streamReducer.applyEvent(
            current: state,
            assistantId: targetId,
            userPreview: '',
            sseEvent: sseEvent,
          ),
        );
        return;

      case DoneSseEvent(:final sessionId, :final assistantMessageId):
      case CancelledSseEvent(:final sessionId, :final assistantMessageId):
        if (!_matchesCurrentSession(sessionId)) return;
        final targetId = assistantMessageId ?? _activeAssistantId;
        if (targetId == null || targetId.isEmpty) return;
        final nextState = _streamReducer.applyEvent(
          current: state,
          assistantId: targetId,
          userPreview: '',
          sseEvent: sseEvent,
        );
        if (_activeAssistantId == targetId) {
          _activeAssistantId = null;
        }
        emit(nextState);
        return;

      case ErrorSseEvent(:final sessionId, :final assistantMessageId):
        if (sessionId != null && !_matchesCurrentSession(sessionId)) return;
        final targetId = assistantMessageId ?? _activeAssistantId ?? '';
        final nextState = _streamReducer.applyEvent(
          current: state,
          assistantId: targetId,
          userPreview: '',
          sseEvent: sseEvent,
        );
        if (_activeAssistantId == targetId) {
          _activeAssistantId = null;
        }
        emit(nextState);
        return;

      case SessionSseEvent():
        return;
    }
  }

  bool _matchesCurrentSession(String? eventSessionId) {
    if (eventSessionId == null || eventSessionId.isEmpty) return false;
    return state.currentSessionId == eventSessionId;
  }

  Future<void> _resyncAfterGap(Emitter<ChatState> emit) async {
    try {
      final sessions = await _repository.listSessions();
      emit(state.copyWith(sessions: sessions));
    } catch (_) {
      // Keep current sidebar if refresh fails transiently.
    }
    final currentId = state.currentSessionId;
    if (currentId == null) return;
    final requestId = ++_historyEpoch;
    try {
      final page = await _repository.getSessionMessages(currentId);
      if (requestId != _historyEpoch || state.currentSessionId != currentId) {
        return;
      }
      _emitLoadedSessionPage(currentId, page, emit);
    } catch (_) {
      // Best-effort resync; leave current view intact on transient failure.
    }
  }

  void _emitLoadedSessionPage(
    String sessionId,
    ChatHistoryPage page,
    Emitter<ChatState> emit,
  ) {
    if (page.latestSeq != null && page.latestSeq! > _lastEventSeq) {
      _lastEventSeq = page.latestSeq!;
    }
    final messages = List<ChatMessage>.from(page.messages);
    final activeTurn = page.activeTurn;
    ChatStatus status = ChatStatus.done;
    if (activeTurn != null) {
      final assistantMsg = activeTurn.assistantMessage;
      if (!messages.any((m) => m.id == assistantMsg.id)) {
        messages.add(assistantMsg);
      }
      _activeAssistantId = assistantMsg.id;
      status = assistantMsg.hasOutput
          ? ChatStatus.streaming
          : ChatStatus.loading;
    } else {
      _activeAssistantId = null;
    }
    _pendingClientMessageId = null;
    _pendingLocalAssistantId = null;

    emit(
      state.copyWith(
        status: status,
        currentSessionId: sessionId,
        messages: messages,
        hasOlderMessages: page.hasMore,
        olderCursor: page.nextCursor,
        clearOlderCursor: page.nextCursor == null,
        isLoadingOlder: false,
        clearError: true,
      ),
    );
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
    // Allow switching sessions freely when multi-device sync is active (the
    // background turn keeps running on the server). In legacy mode, keep the
    // existing guard while an HTTP stream is still attached.
    if (state.isBusy && !_syncActive) return;

    final requestId = ++_historyEpoch;
    _pendingSessionId = event.sessionId;
    _activeAssistantId = null;
    _pendingClientMessageId = null;
    _pendingLocalAssistantId = null;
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
      _emitLoadedSessionPage(event.sessionId, page, emit);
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
    if (state.isBusy && !_syncActive) return;
    _historyEpoch++;
    _pendingSessionId = null;
    _activeAssistantId = null;
    _pendingClientMessageId = null;
    _pendingLocalAssistantId = null;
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

  void _applySessionDeleted(String sessionId, Emitter<ChatState> emit) {
    final remaining = state.sessions
        .where((s) => s.id != sessionId)
        .toList();
    final deletedCurrent = state.currentSessionId == sessionId;
    final deletedPending = _pendingSessionId == sessionId;
    if (deletedPending) {
      _pendingSessionId = null;
      _historyEpoch++;
    } else if (deletedCurrent && _pendingSessionId == null) {
      _historyEpoch++;
    }
    if (deletedCurrent) {
      _activeAssistantId = null;
      _pendingClientMessageId = null;
      _pendingLocalAssistantId = null;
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
  }

  Future<void> _onSessionDeleted(
    ChatSessionDeleted event,
    Emitter<ChatState> emit,
  ) async {
    try {
      await _repository.deleteSession(event.sessionId);
      _applySessionDeleted(event.sessionId, emit);
    } catch (e) {
      emit(
        state.copyWith(
          status: ChatStatus.error,
          errorMessage: 'Failed to delete session: $e',
        ),
      );
    }
  }

  Future<void> _onGenerationCancelled(
    ChatGenerationCancelled event,
    Emitter<ChatState> emit,
  ) async {
    if (!state.isBusy) return;

    if (_syncActive) {
      final sessionId = state.currentSessionId;
      if (sessionId == null) return;
      try {
        await _repository.cancelSessionTurn(sessionId);
      } catch (e) {
        emit(
          state.copyWith(
            status: ChatStatus.error,
            errorMessage: 'Failed to stop generation: $e',
          ),
        );
      }
      return;
    }

    if (_legacyAbortCompleter == null) return;
    _cancelledLegacyTurn = true;
    _triggerLegacyAbort();
  }

  Future<void> _onMessageSent(
    ChatMessageSent event,
    Emitter<ChatState> emit,
  ) async {
    final trimmed = event.content.trim();
    if (trimmed.isEmpty || state.isBusy) {
      return;
    }

    if (_syncActive) {
      await _sendViaSync(trimmed, emit);
      return;
    }

    await _sendViaLegacyStream(trimmed, emit);
  }

  Future<void> _sendViaSync(
    String trimmed,
    Emitter<ChatState> emit,
  ) async {
    final clientMsgId = 'client_${DateTime.now().microsecondsSinceEpoch}_${++_messageSeq}';
    final localAssistantId = 'assistant_local_${++_messageSeq}';
    final userMessage = ChatMessage.user(id: clientMsgId, content: trimmed);
    final placeholderAssistant = ChatMessage.assistant(
      id: localAssistantId,
      isStreaming: true,
    );

    _pendingClientMessageId = clientMsgId;
    _pendingLocalAssistantId = localAssistantId;
    _activeAssistantId = localAssistantId;

    emit(
      state.copyWith(
        status: ChatStatus.loading,
        messages: [...state.messages, userMessage, placeholderAssistant],
        clearError: true,
      ),
    );

    try {
      final started = await _repository.sendMessage(
        message: trimmed,
        sessionId: state.currentSessionId,
        reasoningEffort: state.reasoningEffort,
        clientMessageId: clientMsgId,
      );

      // Reconcile IDs right away in case the HTTP 202 returned before the
      // SSE `turn_started` frame was delivered.
      if (_pendingClientMessageId == clientMsgId) {
        final reconciledMessages = state.messages.map((m) {
          if (m.id == clientMsgId) {
            return ChatMessage.user(
              id: started.userMessageId,
              content: trimmed,
            );
          }
          if (m.id == localAssistantId) {
            return ChatMessage(
              id: started.assistantMessageId,
              role: MessageRole.assistant,
              blocks: m.blocks,
              isStreaming: m.isStreaming,
              isCancelled: m.isCancelled,
            );
          }
          return m;
        }).toList();
        _pendingClientMessageId = null;
        _pendingLocalAssistantId = null;
        _activeAssistantId = started.assistantMessageId;
        emit(
          state.copyWith(
            currentSessionId: started.sessionId,
            messages: reconciledMessages,
          ),
        );
      }
    } catch (e) {
      final targetAssistant = _activeAssistantId ?? localAssistantId;
      _pendingClientMessageId = null;
      _pendingLocalAssistantId = null;
      _activeAssistantId = null;
      emit(
        _streamReducer.toErrorState(
          current: state,
          assistantId: targetAssistant,
          message: e.toString(),
        ),
      );
    }
  }

  Future<void> _sendViaLegacyStream(
    String trimmed,
    Emitter<ChatState> emit,
  ) async {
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
    _legacyAbortCompleter = abortCompleter;
    _cancelledLegacyTurn = false;

    emit(
      state.copyWith(
        status: ChatStatus.loading,
        messages: [...state.messages, userMessage, placeholderAssistant],
        clearError: true,
      ),
    );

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
          if (_cancelledLegacyTurn) return state;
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
      if (identical(_legacyAbortCompleter, abortCompleter)) {
        _legacyAbortCompleter = null;
      }
    }

    if (_cancelledLegacyTurn) {
      _cancelledLegacyTurn = false;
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
    if (_syncActive) {
      _lastEventSeq = 0;
      _connectSyncStream();
      add(const ChatSessionsLoaded());
    }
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
