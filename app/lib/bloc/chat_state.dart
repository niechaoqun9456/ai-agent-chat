part of 'chat_bloc.dart';

/// Chat lifecycle states:
/// `initial -> loading -> streaming -> done | error`.
enum ChatStatus { initial, loading, streaming, done, error }

class ChatState extends Equatable {
  const ChatState({
    this.status = ChatStatus.initial,
    this.messages = const [],
    this.sessions = const [],
    this.currentSessionId,
    this.errorMessage,
    this.baseUrl = AppConfig.defaultBaseUrl,
    this.reasoningEffort = ReasoningEffort.high,
    this.hasOlderMessages = false,
    this.olderCursor,
    this.isLoadingOlder = false,
  });

  final ChatStatus status;
  final List<ChatMessage> messages;
  final List<ChatSession> sessions;
  final String? currentSessionId;
  final String? errorMessage;
  final String baseUrl;
  final ReasoningEffort reasoningEffort;

  /// True when older history exists before the oldest loaded message.
  final bool hasOlderMessages;

  /// Cursor to pass as `before` when loading the next older page.
  final int? olderCursor;

  /// True while an older history page request is in flight.
  final bool isLoadingOlder;

  bool get isBusy =>
      status == ChatStatus.loading || status == ChatStatus.streaming;

  ChatState copyWith({
    ChatStatus? status,
    List<ChatMessage>? messages,
    List<ChatSession>? sessions,
    String? currentSessionId,
    bool clearCurrentSession = false,
    String? errorMessage,
    bool clearError = false,
    String? baseUrl,
    ReasoningEffort? reasoningEffort,
    bool? hasOlderMessages,
    int? olderCursor,
    bool clearOlderCursor = false,
    bool? isLoadingOlder,
  }) {
    return ChatState(
      status: status ?? this.status,
      messages: messages ?? this.messages,
      sessions: sessions ?? this.sessions,
      currentSessionId: clearCurrentSession
          ? null
          : (currentSessionId ?? this.currentSessionId),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      baseUrl: baseUrl ?? this.baseUrl,
      reasoningEffort: reasoningEffort ?? this.reasoningEffort,
      hasOlderMessages: hasOlderMessages ?? this.hasOlderMessages,
      olderCursor: clearOlderCursor ? null : (olderCursor ?? this.olderCursor),
      isLoadingOlder: isLoadingOlder ?? this.isLoadingOlder,
    );
  }

  @override
  List<Object?> get props => [
    status,
    messages,
    sessions,
    currentSessionId,
    errorMessage,
    baseUrl,
    reasoningEffort,
    hasOlderMessages,
    olderCursor,
    isLoadingOlder,
  ];
}
