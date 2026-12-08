import 'package:ai_chat_app/bloc/chat_bloc.dart';
import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:ai_chat_app/ui/widgets/message_bubble.dart';
import 'package:ai_chat_app/ui/widgets/session_sidebar.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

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

  /// 每次新消息落入或流式 token 追加后，在帧渲染完毕时自动滚到底部。
  /// ListView.builder 对视口外条目会先估算高度，滚到底部并渲染出真实条目后，
  /// maxScrollExtent 可能微调，因此必要时再补齐一次滚到真实底部。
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
    final updated = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _BaseUrlDialog(currentUrl: currentUrl),
    );
    if (updated != null && context.mounted) {
      context.read<ChatBloc>().add(ChatBaseUrlUpdated(updated));
    }
  }

  String _activeSessionTitle(ChatState state) {
    final currentId = state.currentSessionId;
    if (currentId == null) return '新对话';
    for (final session in state.sessions) {
      if (session.id == currentId && session.title.trim().isNotEmpty) {
        return session.title;
      }
    }
    return '当前对话';
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final isDesktop = MediaQuery.sizeOf(context).width >= _desktopBreakpoint;

    return BlocListener<ChatBloc, ChatState>(
      listenWhen: (previous, current) {
        if (previous.messages.length != current.messages.length) return true;
        if (current.messages.isEmpty) return false;
        return previous.messages.last != current.messages.last;
      },
      listener: (context, state) => _scrollToBottom(),
      child: BlocBuilder<ChatBloc, ChatState>(
        builder: (context, state) {
          final showDesktopSidebar = isDesktop && _sidebarExpanded;
          final bloc = context.read<ChatBloc>();

          final mainStage = Column(
            children: [
              if (isDesktop)
                _DesktopHeader(
                  title: _activeSessionTitle(state),
                  status: state.status,
                  isBusy: state.isBusy,
                  sidebarExpanded: _sidebarExpanded,
                  onExpandSidebar: () =>
                      setState(() => _sidebarExpanded = true),
                  onNewSession: () => bloc.add(const ChatNewSessionStarted()),
                  onOpenSettings: () =>
                      _showBaseUrlDialog(context, state.baseUrl),
                ),
              if (state.status == ChatStatus.error &&
                  state.errorMessage != null)
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: _maxContentWidth,
                    ),
                    child: _ErrorBanner(
                      message: state.errorMessage!,
                      onDismiss: () => bloc.add(const ChatErrorDismissed()),
                    ),
                  ),
                ),
              Expanded(
                child: Stack(
                  children: [
                    if (state.messages.isEmpty)
                      _EmptyChatHint(
                        baseUrl: state.baseUrl,
                        onOpenSettings: () =>
                            _showBaseUrlDialog(context, state.baseUrl),
                        onPromptTap: state.isBusy
                            ? null
                            : (prompt) => bloc.add(ChatMessageSent(prompt)),
                      )
                    else
                      ListView.builder(
                        key: const Key('chat_message_list'),
                        controller: _scrollController,
                        padding: const EdgeInsets.fromLTRB(0, 14, 0, 24),
                        itemCount: state.messages.length,
                        itemBuilder: (context, index) {
                          return Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                maxWidth: _maxContentWidth,
                              ),
                              child: MessageBubble(
                                message: state.messages[index],
                              ),
                            ),
                          );
                        },
                      ),
                    if (_showScrollToBottom && state.messages.isNotEmpty)
                      Positioned(
                        right: 20,
                        bottom: 12,
                        child: _ScrollToBottomButton(
                          onPressed: _animateToBottom,
                        ),
                      ),
                  ],
                ),
              ),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: _maxContentWidth,
                  ),
                  child: _InputBar(
                    controller: _inputController,
                    isBusy: state.isBusy,
                    showDesktopHint: isDesktop,
                    onSend: _sendCurrentInput,
                  ),
                ),
              ),
            ],
          );

          return Scaffold(
            backgroundColor: palette.canvas,
            appBar: isDesktop
                ? null
                : _MobileAppBar(
                    isBusy: state.isBusy,
                    status: state.status,
                    onNewSession: () => bloc.add(const ChatNewSessionStarted()),
                    onOpenSettings: () =>
                        _showBaseUrlDialog(context, state.baseUrl),
                  ),
            drawer: isDesktop
                ? null
                : Drawer(
                    backgroundColor: palette.sidebar,
                    surfaceTintColor: Colors.transparent,
                    child: SessionSidebar(
                      state: state,
                      isDrawer: true,
                      onNewSession: () {
                        Navigator.of(context).pop();
                        bloc.add(const ChatNewSessionStarted());
                      },
                      onSelectSession: (id) {
                        Navigator.of(context).pop();
                        bloc.add(ChatSessionSelected(id));
                      },
                      onDeleteSession: (id) =>
                          bloc.add(ChatSessionDeleted(id)),
                      onRefreshSessions: () =>
                          bloc.add(const ChatSessionsLoaded()),
                      onOpenSettings: () {
                        Navigator.of(context).pop();
                        _showBaseUrlDialog(context, state.baseUrl);
                      },
                    ),
                  ),
            body: SafeArea(
              child: Row(
                children: [
                  if (showDesktopSidebar)
                    SessionSidebar(
                      state: state,
                      isDrawer: false,
                      onCollapse: () =>
                          setState(() => _sidebarExpanded = false),
                      onNewSession: () =>
                          bloc.add(const ChatNewSessionStarted()),
                      onSelectSession: (id) =>
                          bloc.add(ChatSessionSelected(id)),
                      onDeleteSession: (id) =>
                          bloc.add(ChatSessionDeleted(id)),
                      onRefreshSessions: () =>
                          bloc.add(const ChatSessionsLoaded()),
                      onOpenSettings: () =>
                          _showBaseUrlDialog(context, state.baseUrl),
                    ),
                  Expanded(child: mainStage),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _MobileAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _MobileAppBar({
    required this.isBusy,
    required this.status,
    required this.onNewSession,
    required this.onOpenSettings,
  });

  final bool isBusy;
  final ChatStatus status;
  final VoidCallback onNewSession;
  final VoidCallback onOpenSettings;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppBar(
      backgroundColor: palette.canvas,
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Container(height: 1, color: palette.border),
      ),
      title: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [palette.userGradientStart, palette.userGradientEnd],
              ),
              borderRadius: BorderRadius.circular(8),
            ),
            alignment: Alignment.center,
            child: const Icon(
              Icons.auto_awesome_rounded,
              color: Colors.white,
              size: 15,
            ),
          ),
          const SizedBox(width: 9),
          const Flexible(
            child: Text(
              'AI Agent Chat',
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (status == ChatStatus.loading || status == ChatStatus.streaming) ...[
            const SizedBox(width: 8),
            _StatusPill(status: status),
          ],
        ],
      ),
      actions: [
        IconButton(
          tooltip: '新建对话',
          icon: const Icon(Icons.add_comment_outlined, size: 21),
          onPressed: isBusy ? null : onNewSession,
        ),
        IconButton(
          tooltip: '设置 API 地址',
          icon: const Icon(Icons.tune_rounded, size: 21),
          onPressed: onOpenSettings,
        ),
        const SizedBox(width: 4),
      ],
    );
  }
}

class _DesktopHeader extends StatelessWidget {
  const _DesktopHeader({
    required this.title,
    required this.status,
    required this.isBusy,
    required this.sidebarExpanded,
    required this.onExpandSidebar,
    required this.onNewSession,
    required this.onOpenSettings,
  });

  final String title;
  final ChatStatus status;
  final bool isBusy;
  final bool sidebarExpanded;
  final VoidCallback onExpandSidebar;
  final VoidCallback onNewSession;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Container(
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        color: palette.canvas,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: Row(
        children: [
          if (!sidebarExpanded) ...[
            IconButton(
              tooltip: '展开侧边栏',
              icon: const Icon(Icons.view_sidebar_outlined, size: 20),
              onPressed: onExpandSidebar,
            ),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: palette.ink,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.2,
                  ),
            ),
          ),
          _StatusPill(status: status),
          if (!sidebarExpanded) ...[
            const SizedBox(width: 8),
            IconButton(
              tooltip: '新建对话',
              icon: const Icon(Icons.add_comment_outlined, size: 20),
              onPressed: isBusy ? null : onNewSession,
            ),
            IconButton(
              tooltip: '设置 API 地址',
              icon: const Icon(Icons.tune_rounded, size: 20),
              onPressed: onOpenSettings,
            ),
          ],
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.status});

  final ChatStatus status;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final (label, dotColor, bgColor, textColor) = switch (status) {
      ChatStatus.loading => (
          '思考中',
          palette.accent,
          palette.accentSoft,
          palette.accentStrong,
        ),
      ChatStatus.streaming => (
          '输出中',
          palette.accent,
          palette.accentSoft,
          palette.accentStrong,
        ),
      ChatStatus.error => (
          '请求异常',
          palette.danger,
          palette.dangerSoft,
          palette.danger,
        ),
      ChatStatus.initial || ChatStatus.done => (
          '就绪',
          palette.success,
          palette.successSoft,
          palette.success,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: textColor,
                  fontWeight: FontWeight.w600,
                  fontSize: 11.5,
                ),
          ),
        ],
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

class _BaseUrlDialog extends StatefulWidget {
  const _BaseUrlDialog({required this.currentUrl});

  final String currentUrl;

  @override
  State<_BaseUrlDialog> createState() => _BaseUrlDialogState();
}

class _BaseUrlDialogState extends State<_BaseUrlDialog> {
  late final TextEditingController _controller;

  static const _presets = [
    ('本机服务', 'http://127.0.0.1:8000'),
    ('Android 模拟器', 'http://10.0.2.2:8000'),
  ];

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.currentUrl);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(24, 22, 24, 8),
      contentPadding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 20, 16),
      title: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: palette.accentSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Icon(Icons.dns_outlined, size: 18, color: palette.accent),
          ),
          const SizedBox(width: 12),
          Text(
            '后端 API 地址',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: palette.ink,
                  fontWeight: FontWeight.w600,
                  fontSize: 18,
                ),
          ),
        ],
      ),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '开发期连接本机服务，部署后可切换为云端地址。',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: palette.inkSecondary,
                  ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _controller,
              decoration: InputDecoration(
                labelText: 'API Base URL',
                hintText: 'http://127.0.0.1:8000',
                filled: true,
                fillColor: palette.surfaceMuted,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.accent, width: 1.5),
                ),
              ),
              autofocus: true,
              onSubmitted: (value) => Navigator.of(context).pop(value),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (label, url) in _presets)
                  Semantics(
                    button: true,
                    label: label,
                    child: Material(
                      color: palette.surfaceMuted,
                      borderRadius: BorderRadius.circular(999),
                      child: InkWell(
                        onTap: () {
                          _controller.text = url;
                          _controller.selection = TextSelection.collapsed(
                            offset: url.length,
                          );
                        },
                        borderRadius: BorderRadius.circular(999),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: palette.border),
                          ),
                          child: Text(
                            label,
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(
                                  color: palette.inkSecondary,
                                  fontWeight: FontWeight.w500,
                                ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({
    required this.message,
    required this.onDismiss,
  });

  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Material(
        key: const Key('chat_error_banner'),
        color: palette.dangerSoft,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: palette.dangerBorder),
          ),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: palette.danger.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.error_outline_rounded,
                  size: 17,
                  color: palette.danger,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  message,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: palette.danger,
                        fontWeight: FontWeight.w500,
                        fontSize: 13.5,
                      ),
                ),
              ),
              IconButton(
                tooltip: '关闭',
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: palette.danger,
                ),
                visualDensity: VisualDensity.compact,
                onPressed: onDismiss,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PromptSuggestion {
  const _PromptSuggestion({
    required this.category,
    required this.prompt,
    required this.icon,
    required this.tint,
    required this.bgTint,
  });

  final String category;
  final String prompt;
  final IconData icon;
  final Color tint;
  final Color bgTint;
}

class _EmptyChatHint extends StatelessWidget {
  const _EmptyChatHint({
    required this.baseUrl,
    required this.onOpenSettings,
    required this.onPromptTap,
  });

  final String baseUrl;
  final VoidCallback onOpenSettings;
  final ValueChanged<String>? onPromptTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final suggestions = [
      _PromptSuggestion(
        category: '实时天气',
        prompt: '北京今天天气怎么样？',
        icon: Icons.wb_sunny_outlined,
        tint: palette.warning,
        bgTint: palette.warningSoft,
      ),
      _PromptSuggestion(
        category: '数学计算',
        prompt: '帮我算一下 (128 + 372) * 15',
        icon: Icons.calculate_outlined,
        tint: palette.accent,
        bgTint: palette.accentSoft,
      ),
      _PromptSuggestion(
        category: '多工具协作',
        prompt: '同时查上海天气，再算 14 * 9 / 5 + 32',
        icon: Icons.bolt_rounded,
        tint: palette.success,
        bgTint: palette.successSoft,
      ),
    ];

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 品牌徽章
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      palette.userGradientStart,
                      palette.userGradientEnd,
                    ],
                  ),
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: palette.accent.withValues(alpha: 0.28),
                      blurRadius: 24,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: const Icon(
                  Icons.auto_awesome_rounded,
                  size: 30,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 20),
              Text(
                '有什么我可以帮你的？',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      color: palette.ink,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.5,
                    ),
              ),
              const SizedBox(height: 8),
              Text(
                '手写 Agent Loop + SSE 流式对话，实时展示工具调用过程',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: palette.inkSecondary,
                      height: 1.45,
                    ),
              ),
              const SizedBox(height: 14),
              // 后端地址状态胶囊
              Material(
                color: palette.surface,
                borderRadius: BorderRadius.circular(999),
                child: InkWell(
                  onTap: onOpenSettings,
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: palette.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: palette.success,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            '当前后端：$baseUrl',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: palette.inkSecondary,
                                      fontFamily: 'monospace',
                                      fontSize: 12,
                                    ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.edit_outlined,
                          size: 13,
                          color: palette.inkMuted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 28),
              LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 600;
                  if (wide) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var i = 0; i < suggestions.length; i++) ...[
                          if (i > 0) const SizedBox(width: 12),
                          Expanded(
                            child: _PromptSuggestionCard(
                              suggestion: suggestions[i],
                              onTap: onPromptTap == null
                                  ? null
                                  : () => onPromptTap!(suggestions[i].prompt),
                            ),
                          ),
                        ],
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < suggestions.length; i++) ...[
                        if (i > 0) const SizedBox(height: 10),
                        _PromptSuggestionCard(
                          suggestion: suggestions[i],
                          compact: true,
                          onTap: onPromptTap == null
                              ? null
                              : () => onPromptTap!(suggestions[i].prompt),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PromptSuggestionCard extends StatefulWidget {
  const _PromptSuggestionCard({
    required this.suggestion,
    required this.onTap,
    this.compact = false,
  });

  final _PromptSuggestion suggestion;
  final VoidCallback? onTap;
  final bool compact;

  @override
  State<_PromptSuggestionCard> createState() => _PromptSuggestionCardState();
}

class _PromptSuggestionCardState extends State<_PromptSuggestionCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final suggestion = widget.suggestion;

    return Semantics(
      button: true,
      label: suggestion.prompt,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          constraints: widget.compact
              ? null
              : const BoxConstraints(minHeight: 138),
          transform: Matrix4.translationValues(0, _hovered ? -2 : 0, 0),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: _hovered ? palette.accentBorder : palette.border,
            ),
            boxShadow: [
              BoxShadow(
                color: _hovered
                    ? palette.accent.withValues(alpha: 0.08)
                    : palette.shadowColor,
                blurRadius: _hovered ? 18 : 10,
                offset: Offset(0, _hovered ? 6 : 2),
              ),
            ],
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              onTap: widget.onTap,
              borderRadius: BorderRadius.circular(16),
              child: Padding(
                padding: EdgeInsets.all(widget.compact ? 14 : 16),
                child: widget.compact
                    ? Row(
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: suggestion.bgTint,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              suggestion.icon,
                              size: 19,
                              color: suggestion.tint,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  suggestion.category,
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelSmall
                                      ?.copyWith(
                                        color: palette.inkMuted,
                                        fontWeight: FontWeight.w600,
                                      ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  suggestion.prompt,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodyMedium
                                      ?.copyWith(
                                        color: palette.ink,
                                        fontWeight: FontWeight.w500,
                                        fontSize: 13.5,
                                      ),
                                ),
                              ],
                            ),
                          ),
                          Icon(
                            Icons.arrow_forward_rounded,
                            size: 16,
                            color: _hovered ? palette.accent : palette.inkMuted,
                          ),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: suggestion.bgTint,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  suggestion.icon,
                                  size: 18,
                                  color: suggestion.tint,
                                ),
                              ),
                              const Spacer(),
                              Icon(
                                Icons.arrow_outward_rounded,
                                size: 16,
                                color: _hovered
                                    ? palette.accent
                                    : palette.inkMuted.withValues(alpha: 0.7),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            suggestion.category,
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(
                                  color: palette.inkMuted,
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            suggestion.prompt,
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(
                                  color: palette.ink,
                                  fontWeight: FontWeight.w500,
                                  height: 1.45,
                                  fontSize: 13.5,
                                ),
                          ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _InputBar extends StatefulWidget {
  const _InputBar({
    required this.controller,
    required this.isBusy,
    required this.showDesktopHint,
    required this.onSend,
  });

  final TextEditingController controller;
  final bool isBusy;
  final bool showDesktopHint;
  final VoidCallback onSend;

  @override
  State<_InputBar> createState() => _InputBarState();
}

class _InputBarState extends State<_InputBar> {
  final FocusNode _focusNode = FocusNode();
  bool _isFocused = false;
  bool _hasText = false;

  @override
  void initState() {
    super.initState();
    _hasText = widget.controller.text.trim().isNotEmpty;
    _focusNode.addListener(_onFocusChanged);
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant _InputBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
      _hasText = widget.controller.text.trim().isNotEmpty;
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChanged);
    widget.controller.removeListener(_onTextChanged);
    _focusNode.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (_focusNode.hasFocus != _isFocused) {
      setState(() => _isFocused = _focusNode.hasFocus);
    }
  }

  void _onTextChanged() {
    final nextHasText = widget.controller.text.trim().isNotEmpty;
    if (nextHasText != _hasText) {
      setState(() => _hasText = nextHasText);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final activeSend = !widget.isBusy && _hasText;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        6,
        16,
        widget.showDesktopHint ? 12 : 14,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.fromLTRB(18, 7, 7, 7),
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: _isFocused ? palette.accent : palette.borderStrong,
                width: _isFocused ? 1.5 : 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: _isFocused
                      ? palette.accent.withValues(alpha: 0.14)
                      : palette.shadowColor,
                  blurRadius: _isFocused ? 20 : 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('chat_input_field'),
                    controller: widget.controller,
                    focusNode: _focusNode,
                    enabled: !widget.isBusy,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => widget.onSend(),
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          color: palette.ink,
                          fontSize: 15,
                          height: 1.45,
                        ),
                    decoration: InputDecoration(
                      hintText:
                          widget.isBusy ? '正在回复中…' : '输入消息，按回车或点击发送…',
                      hintStyle: TextStyle(
                        color: palette.inkMuted,
                        fontSize: 14.5,
                      ),
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 9),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 38,
                  height: 38,
                  child: FilledButton(
                    key: const Key('chat_send_button'),
                    onPressed: widget.isBusy ? null : widget.onSend,
                    style: FilledButton.styleFrom(
                      padding: EdgeInsets.zero,
                      shape: const CircleBorder(),
                      backgroundColor: activeSend
                          ? palette.accent
                          : palette.accent.withValues(alpha: 0.72),
                      disabledBackgroundColor: palette.surfaceMuted,
                      foregroundColor: Colors.white,
                    ),
                    child: widget.isBusy
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: palette.accent,
                            ),
                          )
                        : const Icon(Icons.arrow_upward_rounded, size: 20),
                  ),
                ),
              ],
            ),
          ),
          if (widget.showDesktopHint) ...[
            const SizedBox(height: 7),
            Text(
              '按 Enter 发送 · 流式 SSE 输出 · 实时展示工具调用轨迹',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: palette.inkMuted,
                    fontSize: 11.5,
                  ),
            ),
          ],
        ],
      ),
    );
  }
}
