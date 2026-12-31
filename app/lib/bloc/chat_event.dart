part of 'chat_bloc.dart';

sealed class ChatEvent extends Equatable {
  const ChatEvent();

  @override
  List<Object?> get props => [];
}

/// Loads the list of saved sessions on startup or sidebar refresh.
final class ChatSessionsLoaded extends ChatEvent {
  const ChatSessionsLoaded();
}

/// Connects (or reconnects) the persistent multi-device SSE sync stream.
final class ChatSyncStarted extends ChatEvent {
  const ChatSyncStarted();
}

/// Internal event dispatched when an SSE frame arrives from `/api/events`.
final class _ChatSyncEventReceived extends ChatEvent {
  const _ChatSyncEventReceived(this.sseEvent);

  final ChatSseEvent sseEvent;

  @override
  List<Object?> get props => [sseEvent];
}

/// Internal event triggered when the sync stream disconnects and needs retry.
final class _ChatSyncDisconnected extends ChatEvent {
  const _ChatSyncDisconnected();
}

/// Switches to an existing session and loads its persisted history.
final class ChatSessionSelected extends ChatEvent {
  const ChatSessionSelected(this.sessionId);

  final String sessionId;

  @override
  List<Object?> get props => [sessionId];
}

/// Starts a fresh chat (the server creates the session on the first message).
final class ChatNewSessionStarted extends ChatEvent {
  const ChatNewSessionStarted();
}

/// Deletes a persisted session by ID.
final class ChatSessionDeleted extends ChatEvent {
  const ChatSessionDeleted(this.sessionId);

  final String sessionId;

  @override
  List<Object?> get props => [sessionId];
}

/// Sends a user prompt and starts streaming the assistant's response.
final class ChatMessageSent extends ChatEvent {
  const ChatMessageSent(this.content);

  final String content;

  @override
  List<Object?> get props => [content];
}

/// Updates the backend API base URL at runtime.
final class ChatBaseUrlUpdated extends ChatEvent {
  const ChatBaseUrlUpdated(this.baseUrl);

  final String baseUrl;

  @override
  List<Object?> get props => [baseUrl];
}

/// Dismisses the error banner.
final class ChatErrorDismissed extends ChatEvent {
  const ChatErrorDismissed();
}

/// Selects the reasoning depth preset for subsequent turns.
final class ChatReasoningEffortChanged extends ChatEvent {
  const ChatReasoningEffortChanged(this.effort);

  final ReasoningEffort effort;

  @override
  List<Object?> get props => [effort];
}

/// Requests one older page of the current session's history.
final class ChatOlderMessagesRequested extends ChatEvent {
  const ChatOlderMessagesRequested();
}

/// Cancels an in-flight assistant response stream.
final class ChatGenerationCancelled extends ChatEvent {
  const ChatGenerationCancelled();
}
