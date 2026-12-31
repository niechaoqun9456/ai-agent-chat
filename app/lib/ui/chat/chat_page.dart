import 'package:ai_chat_app/bloc/chat_bloc.dart';
import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_session.dart';
import 'package:ai_chat_app/models/reasoning_effort.dart';
import 'package:ai_chat_app/ui/chat/widgets/base_url_dialog.dart';
import 'package:ai_chat_app/ui/chat/widgets/chat_error_banner.dart';
import 'package:ai_chat_app/ui/chat/widgets/chat_header.dart';
import 'package:ai_chat_app/ui/chat/widgets/chat_input_bar.dart';
import 'package:ai_chat_app/ui/chat/widgets/empty_chat_hint.dart';
import 'package:ai_chat_app/ui/chat/widgets/message_bubble.dart';
import 'package:ai_chat_app/ui/chat/widgets/session_sidebar.dart';
import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  static const double _desktopBreakpoint = 900;
  static const double _maxContentWidth = 820;
  static const double _loadOlderThreshold = 200;

  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _listViewportKey = GlobalKey();
  final Map<String, GlobalKey> _messageKeys = {};

  bool _sidebarExpanded = true;
  bool _showScrollToBottom = false;
  bool _isAnchoringToBottom = false;
  bool _olderLoadBlocked = false;
  ChatState? _previousState;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_handleScroll);
    _inputController.dispose();
    _scrollController.dispose();
    _messageKeys.clear();
    super.dispose();
  }

  void _handleScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final shouldShow = position.pixels > 140;
    if (shouldShow != _showScrollToBottom) {
      setState(() => _showScrollToBottom = shouldShow);
    }
    final distanceFromTop = position.maxScrollExtent - position.pixels;
    if (distanceFromTop > _loadOlderThreshold) {
      _olderLoadBlocked = false;
    } else if (!_isAnchoringToBottom && !_olderLoadBlocked) {
      _maybeLoadOlder();
    }
  }

  void _maybeLoadOlder() {
    if (!mounted || _olderLoadBlocked) return;
    final bloc = context.read<ChatBloc>();
    final state = bloc.state;
    if (state.isBusy ||
        state.isLoadingOlder ||
        !state.hasOlderMessages ||
        state.olderCursor == null ||
        state.currentSessionId == null) {
      return;
    }
    bloc.add(const ChatOlderMessagesRequested());
  }

  void _scheduleFillViewportCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      if (_scrollController.position.maxScrollExtent <= _loadOlderThreshold) {
        _maybeLoadOlder();
      }
    });
  }

  double? _messageOffsetFromViewport(String messageId) {
    final viewport = _listViewportKey.currentContext?.findRenderObject();
    final box = _messageKeys[messageId]?.currentContext?.findRenderObject();
    if (viewport is! RenderBox ||
        !viewport.hasSize ||
        box is! RenderBox ||
        !box.hasSize) {
      return null;
    }
    final viewportTop = viewport.localToGlobal(Offset.zero).dy;
    return box.localToGlobal(Offset.zero).dy - viewportTop;
  }

  ({String id, double offset})? _captureVisibleAnchor() {
    final viewport = _listViewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return null;
    final viewportTop = viewport.localToGlobal(Offset.zero).dy;
    final viewportBottom = viewportTop + viewport.size.height;
    ({String id, double offset})? fallback;
    for (final message in context.read<ChatBloc>().state.messages) {
      final box = _messageKeys[message.id]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      final bottom = top + box.size.height;
      if (bottom <= viewportTop || top >= viewportBottom) continue;
      final anchor = (id: message.id, offset: top - viewportTop);
      if (top >= viewportTop + 8 && bottom <= viewportBottom - 8) {
        return anchor;
      }
      fallback ??= anchor;
    }
    return fallback;
  }

  /// Reverse list: offset 0 is the bottom. When bottom content grows while the
  /// user reads older messages, shift the offset by the anchor's measured delta
  /// so the visible message stays where it is.
  void _preserveReadingPosition() {
    final anchor = _captureVisibleAnchor();
    if (anchor == null || !_scrollController.hasClients) return;
    final oldOffset = _scrollController.offset;

    void correct() {
      if (!mounted || !_scrollController.hasClients) return;
      final newOffset = _messageOffsetFromViewport(anchor.id);
      if (newOffset == null) return;
      final delta = newOffset - anchor.offset;
      if (delta.abs() <= 0.5) return;
      final position = _scrollController.position;
      final target = (oldOffset - delta)
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      if ((target - position.pixels).abs() > 0.5) {
        position.jumpTo(target);
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      correct();
      WidgetsBinding.instance.addPostFrameCallback((_) => correct());
    });
  }

  bool _isOlderPrepend(ChatState previous, ChatState current) {
    final added = current.messages.length - previous.messages.length;
    if (added <= 0 || previous.messages.isEmpty) return false;
    for (var i = 0; i < previous.messages.length; i++) {
      if (current.messages[added + i].id != previous.messages[i].id) {
        return false;
      }
    }
    return true;
  }

  void _handleStateChange(ChatState previous, ChatState current) {
    if (previous.currentSessionId != current.currentSessionId) {
      _olderLoadBlocked = false;
      _messageKeys.clear();
      _scrollToBottom();
      return;
    }
    if (_isOlderPrepend(previous, current)) {
      _olderLoadBlocked = false;
      _scheduleFillViewportCheck();
      return;
    }
    final olderFinished = previous.isLoadingOlder && !current.isLoadingOlder;
    if (olderFinished) {
      final isOlderError =
          current.status == ChatStatus.error &&
          (current.errorMessage ?? '').startsWith(
            'Failed to load earlier messages:',
          );
      if (isOlderError) {
        _olderLoadBlocked = true;
      }
      return;
    }
    if (previous.status == ChatStatus.error &&
        current.status != ChatStatus.error) {
      _olderLoadBlocked = false;
      _scheduleFillViewportCheck();
      return;
    }
    if (current.messages.isEmpty) return;
    if (previous.messages.length != current.messages.length) {
      _scrollToBottom();
      return;
    }
    if (previous.messages.last != current.messages.last) {
      // Optimistic ID reconciliation keeps the loading state, so it is still
      // part of starting a new turn rather than content growth while reading.
      final isStartingTurn =
          previous.status == ChatStatus.loading &&
          current.status == ChatStatus.loading;
      if (_showScrollToBottom && !isStartingTurn) {
        _preserveReadingPosition();
      } else {
        _scrollToBottom();
      }
    }
  }

  void _scrollToBottom() {
    _isAnchoringToBottom = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _isAnchoringToBottom = false;
      if (!mounted || !_scrollController.hasClients) return;
      if (_scrollController.offset != 0) {
        _scrollController.jumpTo(0);
      }
      _scheduleFillViewportCheck();
    });
  }

  void _animateToBottom() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  void _sendCurrentInput() {
    final text = _inputController.text.trim();
    if (text.isEmpty) return;
    _inputController.clear();
    context.read<ChatBloc>().add(ChatMessageSent(text));
  }

  Future<void> _showBaseUrlDialog(
    BuildContext context,
    String currentUrl,
  ) async {
    final updated = await showBaseUrlDialog(context, currentUrl);
    if (updated != null && context.mounted) {
      context.read<ChatBloc>().add(ChatBaseUrlUpdated(updated));
    }
  }

  String _activeSessionTitle(ChatState state) {
    final currentId = state.currentSessionId;
    if (currentId == null) return 'New chat';
    for (final session in state.sessions) {
      if (session.id == currentId && session.title.trim().isNotEmpty) {
        return session.title;
      }
    }
    return 'Current chat';
  }

  Widget _buildSidebar({
    required BuildContext context,
    required bool isDrawer,
    VoidCallback? onCollapse,
  }) {
    final bloc = context.read<ChatBloc>();
    return BlocSelector<
      ChatBloc,
      ChatState,
      ({
        List<ChatSession> sessions,
        String? currentSessionId,
        bool isBusy,
        String baseUrl,
      })
    >(
      selector: (s) => (
        sessions: s.sessions,
        currentSessionId: s.currentSessionId,
        isBusy: s.isBusy,
        baseUrl: s.baseUrl,
      ),
      builder: (context, slice) {
        return SessionSidebar(
          sessions: slice.sessions,
          currentSessionId: slice.currentSessionId,
          isBusy: slice.isBusy,
          baseUrl: slice.baseUrl,
          isDrawer: isDrawer,
          onCollapse: onCollapse,
          onNewSession: () {
            if (isDrawer) Navigator.of(context).pop();
            bloc.add(const ChatNewSessionStarted());
          },
          onSelectSession: (id) {
            if (isDrawer) Navigator.of(context).pop();
            bloc.add(ChatSessionSelected(id));
          },
          onDeleteSession: (id) => bloc.add(ChatSessionDeleted(id)),
          onRefreshSessions: () => bloc.add(const ChatSessionsLoaded()),
          onOpenSettings: () {
            if (isDrawer) Navigator.of(context).pop();
            _showBaseUrlDialog(context, slice.baseUrl);
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final isDesktop = MediaQuery.sizeOf(context).width >= _desktopBreakpoint;
    final showDesktopSidebar = isDesktop && _sidebarExpanded;
    final bloc = context.read<ChatBloc>();

    final mainStage = Column(
      children: [
        if (isDesktop)
          BlocSelector<
            ChatBloc,
            ChatState,
            ({String title, ChatStatus status, bool isBusy, String baseUrl})
          >(
            selector: (s) => (
              title: _activeSessionTitle(s),
              status: s.status,
              isBusy: s.isBusy,
              baseUrl: s.baseUrl,
            ),
            builder: (context, header) {
              return ChatDesktopHeader(
                title: header.title,
                status: header.status,
                isBusy: header.isBusy,
                sidebarExpanded: _sidebarExpanded,
                onExpandSidebar: () => setState(() => _sidebarExpanded = true),
                onNewSession: () => bloc.add(const ChatNewSessionStarted()),
                onOpenSettings: () =>
                    _showBaseUrlDialog(context, header.baseUrl),
              );
            },
          ),
        BlocSelector<
          ChatBloc,
          ChatState,
          ({String? message, bool canRetryOlder})
        >(
          selector: (s) {
            final message = s.status == ChatStatus.error
                ? s.errorMessage
                : null;
            return (
              message: message,
              canRetryOlder:
                  !s.isLoadingOlder &&
                  message != null &&
                  message.startsWith('Failed to load earlier messages:'),
            );
          },
          builder: (context, error) {
            final message = error.message;
            if (message == null) return const SizedBox.shrink();
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _maxContentWidth),
                child: ChatErrorBanner(
                  message: message,
                  onRetry: error.canRetryOlder
                      ? () {
                          _olderLoadBlocked = false;
                          bloc.add(const ChatOlderMessagesRequested());
                        }
                      : null,
                  onDismiss: () => bloc.add(const ChatErrorDismissed()),
                ),
              ),
            );
          },
        ),
        Expanded(
          child:
              BlocSelector<
                ChatBloc,
                ChatState,
                ({
                  List<ChatMessage> messages,
                  bool isBusy,
                  bool isLoadingOlder,
                  String baseUrl,
                })
              >(
                selector: (s) => (
                  messages: s.messages,
                  isBusy: s.isBusy,
                  isLoadingOlder: s.isLoadingOlder,
                  baseUrl: s.baseUrl,
                ),
                builder: (context, stage) {
                  return Stack(
                    key: _listViewportKey,
                    children: [
                      if (stage.messages.isEmpty)
                        EmptyChatHint(
                          baseUrl: stage.baseUrl,
                          onOpenSettings: () =>
                              _showBaseUrlDialog(context, stage.baseUrl),
                          onPromptTap: stage.isBusy
                              ? null
                              : (prompt) => bloc.add(ChatMessageSent(prompt)),
                        )
                      else
                        ListView.builder(
                          key: const Key('chat_message_list'),
                          controller: _scrollController,
                          reverse: true,
                          padding: const EdgeInsets.fromLTRB(0, 14, 0, 24),
                          itemCount: stage.messages.length,
                          itemBuilder: (context, index) {
                            final message = stage
                                .messages[stage.messages.length - 1 - index];
                            final messageKey = _messageKeys.putIfAbsent(
                              message.id,
                              () => GlobalKey(
                                debugLabel: 'message_${message.id}',
                              ),
                            );
                            return Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: _maxContentWidth,
                                ),
                                child: MessageBubble(
                                  key: messageKey,
                                  message: message,
                                ),
                              ),
                            );
                          },
                        ),
                      if (stage.isLoadingOlder)
                        Positioned(
                          top: 8,
                          left: 0,
                          right: 0,
                          child: IgnorePointer(
                            child: Center(
                              child: Semantics(
                                label: 'Loading earlier messages',
                                child: Container(
                                  key: const Key('history_loading_indicator'),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: palette.surface,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(color: palette.border),
                                  ),
                                  child: SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: palette.accent,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (_showScrollToBottom && stage.messages.isNotEmpty)
                        Positioned(
                          right: 20,
                          bottom: 12,
                          child: _ScrollToBottomButton(
                            onPressed: _animateToBottom,
                          ),
                        ),
                    ],
                  );
                },
              ),
        ),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _maxContentWidth),
            child:
                BlocSelector<
                  ChatBloc,
                  ChatState,
                  ({bool isBusy, ReasoningEffort reasoningEffort})
                >(
                  selector: (s) =>
                      (isBusy: s.isBusy, reasoningEffort: s.reasoningEffort),
                  builder: (context, composer) {
                    return ChatInputBar(
                      controller: _inputController,
                      isBusy: composer.isBusy,
                      showDesktopHint: isDesktop,
                      reasoningEffort: composer.reasoningEffort,
                      onReasoningEffortChanged: (effort) =>
                          bloc.add(ChatReasoningEffortChanged(effort)),
                      onSend: _sendCurrentInput,
                      onCancel: () => bloc.add(const ChatGenerationCancelled()),
                    );
                  },
                ),
          ),
        ),
      ],
    );

    return BlocListener<ChatBloc, ChatState>(
      listenWhen: (previous, current) {
        _previousState = previous;
        if (previous.currentSessionId != current.currentSessionId) return true;
        if (_isOlderPrepend(previous, current)) return true;
        if (previous.isLoadingOlder != current.isLoadingOlder) return true;
        if (previous.status != current.status) return true;
        if (previous.messages.length != current.messages.length) return true;
        if (current.messages.isEmpty) return false;
        return previous.messages.last != current.messages.last;
      },
      listener: (context, state) {
        _handleStateChange(_previousState ?? state, state);
      },
      child: Scaffold(
        backgroundColor: palette.canvas,
        appBar: isDesktop
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(kToolbarHeight),
                child:
                    BlocSelector<
                      ChatBloc,
                      ChatState,
                      ({ChatStatus status, bool isBusy, String baseUrl})
                    >(
                      selector: (s) => (
                        status: s.status,
                        isBusy: s.isBusy,
                        baseUrl: s.baseUrl,
                      ),
                      builder: (context, bar) {
                        return ChatMobileAppBar(
                          isBusy: bar.isBusy,
                          status: bar.status,
                          onNewSession: () =>
                              bloc.add(const ChatNewSessionStarted()),
                          onOpenSettings: () =>
                              _showBaseUrlDialog(context, bar.baseUrl),
                        );
                      },
                    ),
              ),
        drawer: isDesktop
            ? null
            : Drawer(
                backgroundColor: palette.sidebar,
                surfaceTintColor: Colors.transparent,
                child: _buildSidebar(context: context, isDrawer: true),
              ),
        body: SafeArea(
          child: Row(
            children: [
              if (showDesktopSidebar)
                _buildSidebar(
                  context: context,
                  isDrawer: false,
                  onCollapse: () => setState(() => _sidebarExpanded = false),
                ),
              Expanded(child: mainStage),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScrollToBottomButton extends StatelessWidget {
  const _ScrollToBottomButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Material(
      color: palette.surface,
      elevation: 0,
      shape: CircleBorder(side: BorderSide(color: palette.borderStrong)),
      child: InkWell(
        onTap: onPressed,
        customBorder: const CircleBorder(),
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: palette.shadowColor,
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          alignment: Alignment.center,
          child: Icon(
            Icons.arrow_downward_rounded,
            size: 18,
            color: palette.inkSecondary,
          ),
        ),
      ),
    );
  }
}
