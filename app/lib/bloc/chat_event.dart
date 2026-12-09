part of 'chat_bloc.dart';

sealed class ChatEvent extends Equatable {
  const ChatEvent();

  @override
  List<Object?> get props => [];
}

/// 启动时或打开侧边栏时加载服务端会话列表。
final class ChatSessionsLoaded extends ChatEvent {
  const ChatSessionsLoaded();
}

/// 切换到历史会话并加载其消息记录。
final class ChatSessionSelected extends ChatEvent {
  const ChatSessionSelected(this.sessionId);

  final String sessionId;

  @override
  List<Object?> get props => [sessionId];
}

/// 开始一段全新对话（下一条消息发送时由服务端自动创建 session）。
final class ChatNewSessionStarted extends ChatEvent {
  const ChatNewSessionStarted();
}

/// 删除指定历史会话。
final class ChatSessionDeleted extends ChatEvent {
  const ChatSessionDeleted(this.sessionId);

  final String sessionId;

  @override
  List<Object?> get props => [sessionId];
}

/// 用户发送一条新消息，触发 SSE 流式请求。
final class ChatMessageSent extends ChatEvent {
  const ChatMessageSent(this.content);

  final String content;

  @override
  List<Object?> get props => [content];
}

/// 运行时切换后端 API 地址（如从本机切到云端 Box）。
final class ChatBaseUrlUpdated extends ChatEvent {
  const ChatBaseUrlUpdated(this.baseUrl);

  final String baseUrl;

  @override
  List<Object?> get props => [baseUrl];
}

/// 手动关闭错误提示条。
final class ChatErrorDismissed extends ChatEvent {
  const ChatErrorDismissed();
}

/// 切换下一轮发送使用的推理档位（Off / Low / High / Max）。
final class ChatReasoningEffortChanged extends ChatEvent {
  const ChatReasoningEffortChanged(this.effort);

  final ReasoningEffort effort;

  @override
  List<Object?> get props => [effort];
}
