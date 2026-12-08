import 'package:ai_chat_app/bloc/chat_bloc.dart';
import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

/// 会话侧边栏：宽屏作为常驻左栏，窄屏复用在 Drawer 中。
class SessionSidebar extends StatelessWidget {
  const SessionSidebar({
    required this.state,
    required this.isDrawer,
    required this.onNewSession,
    required this.onSelectSession,
    required this.onDeleteSession,
    required this.onRefreshSessions,
    required this.onOpenSettings,
    this.onCollapse,
    super.key,
  });

  final ChatState state;
  final bool isDrawer;
  final VoidCallback onNewSession;
  final ValueChanged<String> onSelectSession;
  final ValueChanged<String> onDeleteSession;
  final VoidCallback onRefreshSessions;
  final VoidCallback onOpenSettings;
  final VoidCallback? onCollapse;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return Container(
      width: 276,
      decoration: BoxDecoration(
        color: palette.sidebar,
        border: isDrawer
            ? null
            : Border(right: BorderSide(color: palette.border)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            _buildBrandHeader(context, palette),
            if (!isDrawer) _buildNewChatButton(context, palette),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
              child: Row(
                children: [
                  Text(
                    '历史会话',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: palette.inkMuted,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.3,
                        ),
                  ),
                  if (state.sessions.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: palette.surfaceHover,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${state.sessions.length}',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: palette.inkSecondary,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  ],
                  const Spacer(),
                  IconButton(
                    tooltip: '刷新会话列表',
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: onRefreshSessions,
                  ),
                ],
              ),
            ),
            Expanded(
              child: state.sessions.isEmpty
                  ? _buildEmptySessions(context, palette)
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      itemCount: state.sessions.length,
                      itemBuilder: (context, index) {
                        final session = state.sessions[index];
                        final selected = session.id == state.currentSessionId;
                        return _SessionItemTile(
                          title: session.title,
                          selected: selected,
                          onTap: () => onSelectSession(session.id),
                          onDelete: () => onDeleteSession(session.id),
                        );
                      },
                    ),
            ),
            _buildFooterCard(context, palette),
          ],
        ),
      ),
    );
  }

  Widget _buildBrandHeader(BuildContext context, AppPalette palette) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 10, 10),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [palette.userGradientStart, palette.userGradientEnd],
              ),
              borderRadius: BorderRadius.circular(10),
              boxShadow: [
                BoxShadow(
                  color: palette.accent.withValues(alpha: 0.25),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            alignment: Alignment.center,
            child: const Icon(
              Icons.auto_awesome_rounded,
              color: Colors.white,
              size: 18,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'AI Agent Chat',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: palette.ink,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                      ),
                ),
                Text(
                  'Tool-Calling Workspace',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: palette.inkMuted,
                        fontSize: 11,
                      ),
                ),
              ],
            ),
          ),
          if (onCollapse != null)
            IconButton(
              tooltip: '收起侧边栏',
              icon: const Icon(Icons.view_sidebar_outlined, size: 19),
              visualDensity: VisualDensity.compact,
              onPressed: onCollapse,
            ),
        ],
      ),
    );
  }

  Widget _buildNewChatButton(BuildContext context, AppPalette palette) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Tooltip(
        message: '新建对话',
        child: SizedBox(
          width: double.infinity,
          child: Material(
            color: state.isBusy ? palette.surfaceMuted : palette.surface,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              onTap: state.isBusy ? null : onNewSession,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: state.isBusy ? palette.border : palette.borderStrong,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.add_rounded,
                      size: 18,
                      color: state.isBusy ? palette.inkMuted : palette.accent,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '新建对话',
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                            color:
                                state.isBusy ? palette.inkMuted : palette.ink,
                            fontWeight: FontWeight.w600,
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

  Widget _buildEmptySessions(BuildContext context, AppPalette palette) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.forum_outlined,
              size: 28,
              color: palette.inkMuted.withValues(alpha: 0.65),
            ),
            const SizedBox(height: 8),
            Text(
              '暂无历史会话',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: palette.inkMuted,
                    fontWeight: FontWeight.w500,
                  ),
            ),
            const SizedBox(height: 2),
            Text(
              '发送第一条消息后自动保存',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: palette.inkMuted.withValues(alpha: 0.8),
                  ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFooterCard(BuildContext context, AppPalette palette) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Material(
        color: palette.surface,
        borderRadius: BorderRadius.circular(13),
        child: InkWell(
          onTap: onOpenSettings,
          borderRadius: BorderRadius.circular(13),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: palette.border),
            ),
            child: Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: palette.success,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: palette.success.withValues(alpha: 0.4),
                        blurRadius: 6,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '后端服务',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: palette.inkMuted,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        state.baseUrl,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: palette.inkSecondary,
                              fontFamily: 'monospace',
                              fontSize: 11.5,
                            ),
                      ),
                    ],
                  ),
                ),
                if (!isDrawer)
                  IconButton(
                    tooltip: '设置 API 地址',
                    icon: const Icon(Icons.tune_rounded, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: onOpenSettings,
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: palette.inkMuted,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SessionItemTile extends StatelessWidget {
  const _SessionItemTile({
    required this.title,
    required this.selected,
    required this.onTap,
    required this.onDelete,
  });

  final String title;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected ? palette.surface : Colors.transparent,
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(11),
          hoverColor: palette.surfaceHover,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: selected ? palette.accentBorder : Colors.transparent,
              ),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: palette.shadowColor,
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: 3,
                  height: selected ? 18 : 0,
                  margin: const EdgeInsets.only(right: 8),
                  decoration: BoxDecoration(
                    color: palette.accent,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
                Icon(
                  selected
                      ? Icons.chat_bubble_rounded
                      : Icons.chat_bubble_outline_rounded,
                  size: 15,
                  color: selected ? palette.accent : palette.inkMuted,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: selected ? palette.ink : palette.inkSecondary,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w500,
                          fontSize: 13.5,
                        ),
                  ),
                ),
                IconButton(
                  tooltip: '删除会话',
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 17,
                    color: palette.inkMuted,
                  ),
                  visualDensity: VisualDensity.compact,
                  onPressed: onDelete,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
