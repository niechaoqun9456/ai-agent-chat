import 'package:ai_chat_app/models/reasoning_effort.dart';
import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

class ChatInputBar extends StatefulWidget {
  const ChatInputBar({
    required this.controller,
    required this.isBusy,
    required this.showDesktopHint,
    required this.onSend,
    this.reasoningEffort = ReasoningEffort.high,
    this.onReasoningEffortChanged,
    super.key,
  });

  final TextEditingController controller;
  final bool isBusy;
  final bool showDesktopHint;
  final VoidCallback onSend;
  final ReasoningEffort reasoningEffort;
  final ValueChanged<ReasoningEffort>? onReasoningEffortChanged;

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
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
  void didUpdateWidget(covariant ChatInputBar oldWidget) {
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
                            width: 17,
                            height: 17,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: palette.accent,
                            ),
                          )
                        : const Icon(Icons.arrow_upward_rounded, size: 19),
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
    final pillBg = thinkingOn ? palette.accentSoft : palette.surfaceMuted;
    final pillBorder = thinkingOn ? palette.accentBorder : palette.borderStrong;
    final pillFg = thinkingOn ? palette.accentStrong : palette.inkSecondary;

    return PopupMenuButton<ReasoningEffort>(
      key: const Key('reasoning_effort_button'),
      enabled: !widget.isBusy && widget.onReasoningEffortChanged != null,
      tooltip: 'Reasoning effort',
      initialValue: effort,
      position: PopupMenuPosition.over,
      offset: const Offset(0, -8),
      color: palette.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: palette.borderStrong),
      ),
      constraints: const BoxConstraints(minWidth: 268, maxWidth: 300),
      onSelected: (selected) => widget.onReasoningEffortChanged?.call(selected),
      itemBuilder: (context) => [
        for (final option in ReasoningEffort.values)
          PopupMenuItem<ReasoningEffort>(
            key: Key('reasoning_effort_${option.name}'),
            value: option,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
                          color: option == effort
                              ? palette.accentStrong
                              : palette.ink,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        option.description,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: palette.inkMuted,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                if (option == effort) ...[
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
      ],
      child: Opacity(
        opacity: widget.isBusy ? 0.55 : 1,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: pillBg,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: pillBorder),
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
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: pillFg,
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              ),
              const SizedBox(width: 3),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 16,
                color: pillFg,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
