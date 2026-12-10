import 'dart:async';

import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/ui/chat/widgets/assistant_timeline.dart';
import 'package:ai_chat_app/ui/chat/widgets/markdown_message.dart';
import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class MessageBubble extends StatefulWidget {
  const MessageBubble({required this.message, super.key});

  final ChatMessage message;

  @override
  State<MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends State<MessageBubble> {
  bool _copied = false;
  Timer? _copyResetTimer;

  @override
  void dispose() {
    _copyResetTimer?.cancel();
    super.dispose();
  }

  Future<void> _copyContent() async {
    final text = widget.message.content;
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _copyResetTimer?.cancel();
    setState(() => _copied = true);
    _copyResetTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) {
        setState(() => _copied = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final isUser = widget.message.role == MessageRole.user;

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      builder: (context, value, child) {
        return Opacity(
          opacity: value,
          child: Transform.translate(
            offset: Offset(0, (1 - value) * 8),
            child: child,
          ),
        );
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        child: isUser ? _buildUserBubble(context) : _buildAssistantRow(context),
      ),
    );
  }

  Widget _buildUserBubble(BuildContext context) {
    final palette = AppPalette.of(context);
    final message = widget.message;

    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [palette.userGradientStart, palette.userGradientEnd],
            ),
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(20),
              topRight: Radius.circular(20),
              bottomLeft: Radius.circular(20),
              bottomRight: Radius.circular(6),
            ),
            boxShadow: [
              BoxShadow(
                color: palette.accent.withValues(alpha: 0.22),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: SelectableText(
            message.content,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: palette.userOnBubble,
              fontSize: 15,
              height: 1.5,
              letterSpacing: 0.1,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAssistantRow(BuildContext context) {
    final palette = AppPalette.of(context);
    final message = widget.message;
    final canCopy = !message.isStreaming && message.content.isNotEmpty;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 32,
          height: 32,
          margin: const EdgeInsets.only(top: 2),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                palette.accentSoft,
                palette.accent.withValues(alpha: 0.18),
              ],
            ),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: palette.accentBorder),
          ),
          alignment: Alignment.center,
          child: Icon(
            Icons.auto_awesome_rounded,
            size: 17,
            color: palette.accent,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 2, bottom: 5),
                child: Row(
                  children: [
                    Text(
                      'AI Agent',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: palette.inkSecondary,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.1,
                      ),
                    ),
                    if (message.isStreaming) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: palette.accentSoft,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          message.isActivelyThinking ? 'Thinking' : 'Streaming',
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                color: palette.accent,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    ],
                    if (!message.isStreaming && message.isCancelled) ...[
                      const SizedBox(width: 8),
                      Container(
                        key: const Key('chat_cancelled_badge'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: palette.surfaceMuted,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: palette.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.stop_circle_outlined,
                              size: 11,
                              color: palette.inkMuted,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              'Stopped',
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: palette.inkMuted,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const Spacer(),
                    if (canCopy)
                      InkWell(
                        onTap: _copyContent,
                        borderRadius: BorderRadius.circular(8),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _copied
                                    ? Icons.check_rounded
                                    : Icons.content_copy_rounded,
                                size: 13,
                                color: _copied
                                    ? palette.success
                                    : palette.inkMuted,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                _copied ? 'Copied' : 'Copy',
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(
                                      color: _copied
                                          ? palette.success
                                          : palette.inkMuted,
                                      fontSize: 11.5,
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(15, 13, 15, 13),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(6),
                    topRight: Radius.circular(18),
                    bottomLeft: Radius.circular(18),
                    bottomRight: Radius.circular(18),
                  ),
                  border: Border.all(color: palette.border),
                  boxShadow: [
                    BoxShadow(
                      color: palette.shadowColor,
                      blurRadius: 12,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: _buildAssistantBody(context, palette, message),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAssistantBody(
    BuildContext context,
    AppPalette palette,
    ChatMessage message,
  ) {
    final blocks = message.blocks;
    final lastTimelineIndex = blocks.lastIndexWhere(
      (b) => b is ThinkingBlock || b is ToolCallBlock,
    );

    if (lastTimelineIndex == -1) {
      if (message.content.isNotEmpty) {
        return MarkdownMessage(
          content: message.content,
          isStreaming: message.isStreaming,
        );
      }
      if (message.isStreaming) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ThinkingDots(color: palette.accent),
            const SizedBox(width: 10),
            Text(
              'Thinking…',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: palette.inkSecondary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        );
      }
      return const SizedBox.shrink();
    }

    final timelineBlocks = blocks.sublist(0, lastTimelineIndex + 1);
    final trailingText = blocks
        .sublist(lastTimelineIndex + 1)
        .whereType<TextBlock>()
        .map((b) => b.content)
        .where((s) => s.isNotEmpty)
        .join('\n\n');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AssistantTimeline(blocks: timelineBlocks),
        if (trailingText.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Divider(height: 1, thickness: 1, color: palette.border),
          ),
          MarkdownMessage(
            content: trailingText,
            isStreaming: message.isStreaming,
          ),
        ],
      ],
    );
  }
}

/// Three-dot pulsing indicator mounted only while awaiting the first streamed chunk.
class _ThinkingDots extends StatefulWidget {
  const _ThinkingDots({required this.color});

  final Color color;

  @override
  State<_ThinkingDots> createState() => _ThinkingDotsState();
}

class _ThinkingDotsState extends State<_ThinkingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (index) {
            final phase = (_controller.value - index * 0.18) % 1.0;
            final distance = (phase - 0.35).abs();
            final intensity = (1.0 - (distance / 0.35)).clamp(0.0, 1.0);
            final scale = 0.72 + intensity * 0.42;
            final opacity = 0.32 + intensity * 0.68;
            return Container(
              margin: EdgeInsets.only(right: index < 2 ? 4 : 0),
              child: Transform.scale(
                scale: scale,
                child: Opacity(
                  opacity: opacity,
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: widget.color,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            );
          }),
        );
      },
    );
  }
}
