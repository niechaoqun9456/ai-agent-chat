import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

class ChatInputBar extends StatefulWidget {
  const ChatInputBar({
    required this.controller,
    required this.isBusy,
    required this.showDesktopHint,
    required this.onSend,
    super.key,
  });

  final TextEditingController controller;
  final bool isBusy;
  final bool showDesktopHint;
  final VoidCallback onSend;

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

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 6, 16, widget.showDesktopHint ? 12 : 14),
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
                      hintText: widget.isBusy
                          ? 'Waiting for reply…'
                          : 'Type a message; press Enter or tap send…',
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
              'Enter to send · SSE streaming · live tool-call trace',
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: palette.inkMuted, fontSize: 11.5),
            ),
          ],
        ],
      ),
    );
  }
}
