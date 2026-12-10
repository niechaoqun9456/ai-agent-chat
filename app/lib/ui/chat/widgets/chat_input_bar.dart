import 'package:ai_chat_app/models/reasoning_effort.dart';
import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

class ChatInputBar extends StatefulWidget {
  const ChatInputBar({
    required this.controller,
    required this.isBusy,
    required this.showDesktopHint,
    required this.onSend,
    this.onCancel,
    this.reasoningEffort = ReasoningEffort.high,
    this.onReasoningEffortChanged,
    super.key,
  });

  final TextEditingController controller;
  final bool isBusy;
  final bool showDesktopHint;
  final VoidCallback onSend;
  final VoidCallback? onCancel;
  final ReasoningEffort reasoningEffort;
  final ValueChanged<ReasoningEffort>? onReasoningEffortChanged;

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  final FocusNode _focusNode = FocusNode();
  final LayerLink _effortLink = LayerLink();
  final OverlayPortalController _menuController = OverlayPortalController();
  bool _isFocused = false;
  bool _hasText = false;
  bool _menuOpen = false;

  @override
  void initState() {
    super.initState();
    _hasText = widget.controller.text.trim().isNotEmpty;
    _focusNode.addListener(_onFocusChanged);
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant ChatInputBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
      _hasText = widget.controller.text.trim().isNotEmpty;
    }
    if (widget.isBusy && _menuOpen) {
      _closeMenu();
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChanged);
    widget.controller.removeListener(_onTextChanged);
    _focusNode.dispose();
    super.dispose();
  }

  void _toggleMenu() {
    if (widget.isBusy || widget.onReasoningEffortChanged == null) return;
    Tooltip.dismissAllToolTips();
    if (_menuOpen) {
      _closeMenu();
    } else {
      _menuController.show();
      setState(() => _menuOpen = true);
    }
  }

  void _closeMenu() {
    if (!_menuOpen) return;
    _menuController.hide();
    if (mounted) {
      setState(() => _menuOpen = false);
    }
  }

  void _selectEffort(ReasoningEffort selected) {
    _closeMenu();
    widget.onReasoningEffortChanged?.call(selected);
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
    final effort = widget.reasoningEffort;
    final thinkingOn = effort.thinkingEnabled;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 6, 16, widget.showDesktopHint ? 12 : 14),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.fromLTRB(16, 10, 10, 9),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(20),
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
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
                hintText: widget.isBusy
                    ? 'Waiting for reply…'
                    : 'Type a message; press Enter or tap send…',
                hintStyle: TextStyle(
                  color: palette.inkMuted,
                  fontSize: 14.5,
                ),
                border: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.only(top: 2, bottom: 10),
              ),
            ),
            Row(
              children: [
                _buildReasoningMenu(context, palette, effort, thinkingOn),
                if (widget.showDesktopHint) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Enter to send · deepseek-flash',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: palette.inkMuted,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ] else
                  const Spacer(),
                const SizedBox(width: 8),
                SizedBox(
                  width: 36,
                  height: 36,
                  child: widget.isBusy
                      ? Tooltip(
                          message: 'Stop generating',
                          child: FilledButton(
                            key: const Key('chat_stop_button'),
                            onPressed: widget.onCancel,
                            style: FilledButton.styleFrom(
                              padding: EdgeInsets.zero,
                              shape: const CircleBorder(),
                              backgroundColor: palette.ink,
                              foregroundColor: palette.surface,
                            ),
                            child: const Icon(Icons.stop_rounded, size: 18),
                          ),
                        )
                      : FilledButton(
                          key: const Key('chat_send_button'),
                          onPressed: widget.onSend,
                          style: FilledButton.styleFrom(
                            padding: EdgeInsets.zero,
                            shape: const CircleBorder(),
                            backgroundColor: activeSend
                                ? palette.accent
                                : palette.accent.withValues(alpha: 0.72),
                            disabledBackgroundColor: palette.surfaceMuted,
                            foregroundColor: Colors.white,
                          ),
                          child: const Icon(Icons.arrow_upward_rounded, size: 19),
                        ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReasoningMenu(
    BuildContext context,
    AppPalette palette,
    ReasoningEffort effort,
    bool thinkingOn,
  ) {
    final pillBg = thinkingOn ? palette.accentSoft : palette.surface;
    final pillBorder = thinkingOn ? palette.accentBorder : palette.borderStrong;
    final pillFg = thinkingOn ? palette.accentStrong : palette.inkSecondary;
    final enabled = !widget.isBusy && widget.onReasoningEffortChanged != null;

    return OverlayPortal(
      controller: _menuController,
      overlayChildBuilder: (overlayContext) {
        final screenWidth = MediaQuery.sizeOf(overlayContext).width;
        final menuWidth = (screenWidth - 32).clamp(240.0, 292.0);
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _closeMenu,
                child: const SizedBox.expand(),
              ),
            ),
            CompositedTransformFollower(
              link: _effortLink,
              showWhenUnlinked: false,
              targetAnchor: Alignment.topLeft,
              followerAnchor: Alignment.bottomLeft,
              // Lift the popup by 10px so the Think pill stays completely visible below it.
              offset: const Offset(0, -10),
              child: Material(
                color: Colors.transparent,
                child: Container(
                  key: const Key('reasoning_effort_menu'),
                  width: menuWidth,
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: palette.borderStrong),
                    boxShadow: [
                      BoxShadow(
                        color: palette.shadowColor.withValues(alpha: 0.14),
                        blurRadius: 24,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < ReasoningEffort.values.length; i++) ...[
                        if (i > 0) const SizedBox(height: 2),
                        _EffortMenuOption(
                          key: Key(
                            'reasoning_effort_${ReasoningEffort.values[i].name}',
                          ),
                          option: ReasoningEffort.values[i],
                          selected: ReasoningEffort.values[i] == effort,
                          onTap: () => _selectEffort(ReasoningEffort.values[i]),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
      child: CompositedTransformTarget(
        link: _effortLink,
        child: Tooltip(
          message: _menuOpen ? '' : 'Reasoning effort',
          child: Semantics(
            button: true,
            label: 'Reasoning effort ${effort.pillLabel}',
            child: Opacity(
              opacity: widget.isBusy ? 0.55 : 1,
              child: Material(
                color: pillBg,
                borderRadius: BorderRadius.circular(999),
                child: InkWell(
                  key: const Key('reasoning_effort_button'),
                  onTap: enabled ? _toggleMenu : null,
                  borderRadius: BorderRadius.circular(999),
                  hoverColor: palette.interactionHover,
                  splashColor: palette.accent.withValues(alpha: 0.1),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: _menuOpen ? palette.accent : pillBorder,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.psychology_outlined,
                          size: 15,
                          color: pillFg,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          effort.pillLabel,
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(
                                color: pillFg,
                                fontWeight: FontWeight.w600,
                                fontSize: 12,
                              ),
                        ),
                        const SizedBox(width: 3),
                        AnimatedRotation(
                          turns: _menuOpen ? 0.5 : 0,
                          duration: const Duration(milliseconds: 160),
                          child: Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 16,
                            color: pillFg,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EffortMenuOption extends StatelessWidget {
  const _EffortMenuOption({
    required this.option,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final ReasoningEffort option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return Semantics(
      button: true,
      selected: selected,
      label: '${option.label} ${option.description}',
      child: Material(
        color: selected ? palette.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          hoverColor: selected ? palette.accentSoft : palette.interactionHover,
          focusColor: palette.interactionHover,
          highlightColor: palette.interactionPressed,
          splashColor: palette.accent.withValues(alpha: 0.08),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected ? palette.accentBorder : Colors.transparent,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        option.label,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: selected ? palette.accentStrong : palette.ink,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        option.description,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: selected
                              ? palette.inkSecondary
                              : palette.inkMuted,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 8),
                  Icon(
                    Icons.check_rounded,
                    size: 16,
                    color: palette.accent,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
