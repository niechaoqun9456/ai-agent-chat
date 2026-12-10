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

  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  bool _sidebarExpanded = true;
  bool _showScrollToBottom = false;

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
    super.dispose();
  }

  void _handleScroll() {
    if (!_scrollController.hasClients) return;
    final distanceFromBottom =
        _scrollController.position.maxScrollExtent - _scrollController.offset;
    final shouldShow = distanceFromBottom > 140;
    if (shouldShow != _showScrollToBottom) {
      setState(() => _showScrollToBottom = shouldShow);
    }
  }

  /// Scrolls to the bottom after new messages or streamed tokens render.
  /// ListView.builder estimates off-screen item heights, so a second post-frame
  /// check settles the scroll offset once maxScrollExtent stabilizes.
  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      final firstTarget = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo(firstTarget);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scrollController.hasClients) return;
        final settledTarget = _scrollController.position.maxScrollExtent;
        if ((_scrollController.offset - settledTarget).abs() > 1) {
          _scrollController.jumpTo(settledTarget);
        }
      });
    });
  }

  void _animateToBottom() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      _scrollController.position.maxScrollExtent,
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
        BlocSelector<ChatBloc, ChatState, String?>(
          selector: (s) =>
              s.status == ChatStatus.error ? s.errorMessage : null,
          builder: (context, errorMessage) {
            if (errorMessage == null) return const SizedBox.shrink();
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _maxContentWidth),
                child: ChatErrorBanner(
                  message: errorMessage,
                  onDismiss: () => bloc.add(const ChatErrorDismissed()),
                ),
              ),
            );
          },
        ),
        Expanded(
          child: BlocSelector<
            ChatBloc,
            ChatState,
            ({List<ChatMessage> messages, bool isBusy, String baseUrl})
          >(
            selector: (s) => (
              messages: s.messages,
              isBusy: s.isBusy,
              baseUrl: s.baseUrl,
            ),
            builder: (context, stage) {
              return Stack(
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
                      padding: const EdgeInsets.fromLTRB(0, 14, 0, 24),
                      itemCount: stage.messages.length,
                      itemBuilder: (context, index) {
                        final message = stage.messages[index];
                        return Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              maxWidth: _maxContentWidth,
                            ),
                            child: MessageBubble(
                              key: ValueKey(message.id),
                              message: message,
                            ),
                          ),
                        );
                      },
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
            child: BlocSelector<
              ChatBloc,
              ChatState,
              ({bool isBusy, ReasoningEffort reasoningEffort})
            >(
              selector: (s) => (
                isBusy: s.isBusy,
                reasoningEffort: s.reasoningEffort,
              ),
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
        if (previous.messages.length != current.messages.length) return true;
        if (current.messages.isEmpty) return false;
        if (previous.messages.last != current.messages.last) {
          // Only follow streamed updates when the user is already near the bottom.
          return !_showScrollToBottom;
        }
        return false;
      },
      listener: (context, state) => _scrollToBottom(),
      child: Scaffold(
        backgroundColor: palette.canvas,
        appBar: isDesktop
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(kToolbarHeight),
                child: BlocSelector<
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
