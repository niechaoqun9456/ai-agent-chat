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
  });

  final ChatStatus status;
  final List<ChatMessage> messages;
  final List<ChatSession> sessions;
  final String? currentSessionId;
  final String? errorMessage;
  final String baseUrl;
  final ReasoningEffort reasoningEffort;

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
      ];
}
