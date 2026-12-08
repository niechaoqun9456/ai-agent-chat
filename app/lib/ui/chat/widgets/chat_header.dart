import 'package:ai_chat_app/bloc/chat_bloc.dart';
import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

class ChatMobileAppBar extends StatelessWidget implements PreferredSizeWidget {
  const ChatMobileAppBar({
    required this.isBusy,
    required this.status,
    required this.onNewSession,
    required this.onOpenSettings,
    super.key,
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
            child: Text('AI Agent Chat', overflow: TextOverflow.ellipsis),
          ),
          if (status == ChatStatus.loading ||
              status == ChatStatus.streaming) ...[
            const SizedBox(width: 8),
            _StatusPill(status: status),
          ],
        ],
      ),
      actions: [
        IconButton(
          tooltip: 'New chat',
          icon: const Icon(Icons.add_comment_outlined, size: 21),
          onPressed: isBusy ? null : onNewSession,
        ),
        IconButton(
          tooltip: 'API settings',
          icon: const Icon(Icons.tune_rounded, size: 21),
          onPressed: onOpenSettings,
        ),
        const SizedBox(width: 4),
      ],
    );
  }
}

class ChatDesktopHeader extends StatelessWidget {
  const ChatDesktopHeader({
    required this.title,
    required this.status,
    required this.isBusy,
    required this.sidebarExpanded,
    required this.onExpandSidebar,
    required this.onNewSession,
    required this.onOpenSettings,
    super.key,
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
              tooltip: 'Expand sidebar',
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
              tooltip: 'New chat',
              icon: const Icon(Icons.add_comment_outlined, size: 20),
              onPressed: isBusy ? null : onNewSession,
            ),
            IconButton(
              tooltip: 'API settings',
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
        'Thinking',
        palette.accent,
        palette.accentSoft,
        palette.accentStrong,
      ),
      ChatStatus.streaming => (
        'Streaming',
        palette.accent,
        palette.accentSoft,
        palette.accentStrong,
      ),
      ChatStatus.error => (
        'Error',
        palette.danger,
        palette.dangerSoft,
        palette.danger,
      ),
      ChatStatus.initial || ChatStatus.done => (
        'Ready',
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
