import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/ui/chat/widgets/timeline/thinking_node.dart';
import 'package:ai_chat_app/ui/chat/widgets/timeline/tool_node.dart';
import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

/// Vertical node timeline rendering interleaved thinking, tool calls, and interim text.
class AssistantTimeline extends StatelessWidget {
  const AssistantTimeline({
    required this.blocks,
    super.key,
  });

  final List<MessageBlock> blocks;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    var thinkingIndex = 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < blocks.length; i++)
          _TimelineItem(
            isLast: i == blocks.length - 1,
            dot: _buildDot(palette, blocks[i]),
            railColor: palette.borderStrong.withValues(alpha: 0.72),
            child: switch (blocks[i]) {
              final ThinkingBlock block => ThinkingNode(
                  key: ValueKey('think_${block.id}'),
                  block: block,
                  stepNumber: ++thinkingIndex,
                ),
              final ToolCallBlock block => ToolNode(
                  key: ValueKey('tool_${block.trace.id}'),
                  trace: block.trace,
                ),
              final TextBlock block => _InterimTextNode(
                  key: ValueKey('interim_${block.id}'),
                  text: block.content,
                ),
            },
          ),
      ],
    );
  }

  Widget _buildDot(AppPalette palette, MessageBlock block) {
    return switch (block) {
      ThinkingBlock(:final isStreaming) => Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: isStreaming ? palette.accent : palette.surface,
            border: Border.all(
              color: isStreaming ? palette.accent : palette.borderStrong,
              width: 2,
            ),
            boxShadow: isStreaming
                ? [
                    BoxShadow(
                      color: palette.accent.withValues(alpha: 0.3),
                      blurRadius: 6,
                      spreadRadius: 1,
                    ),
                  ]
                : null,
          ),
        ),
      ToolCallBlock(:final trace) => switch (trace.status) {
          ToolCallStatus.running => Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: palette.accent,
                border: Border.all(color: palette.accent, width: 2),
                boxShadow: [
                  BoxShadow(
                    color: palette.accent.withValues(alpha: 0.3),
                    blurRadius: 6,
                    spreadRadius: 1,
                  ),
                ],
              ),
            ),
          ToolCallStatus.completed => Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: palette.successSoft,
                border: Border.all(color: palette.success, width: 2),
              ),
            ),
          ToolCallStatus.failed => Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: palette.dangerSoft,
                border: Border.all(color: palette.danger, width: 2),
              ),
            ),
        },
      TextBlock() => Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: palette.inkMuted.withValues(alpha: 0.5),
          ),
        ),
    };
  }
}

class _TimelineItem extends StatelessWidget {
  const _TimelineItem({
    required this.isLast,
    required this.dot,
    required this.railColor,
    required this.child,
  });

  final bool isLast;
  final Widget dot;
  final Color railColor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        if (!isLast)
          Positioned(
            left: 8.25,
            top: 19,
            bottom: 0,
            child: Container(width: 1.5, color: railColor),
          ),
        Padding(
          padding: EdgeInsets.only(bottom: isLast ? 0 : 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 18,
                child: Padding(
                  padding: const EdgeInsets.only(top: 7),
                  child: Center(child: dot),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(child: child),
            ],
          ),
        ),
      ],
    );
  }
}

class _InterimTextNode extends StatelessWidget {
  const _InterimTextNode({required this.text, super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: palette.inkSecondary,
          fontSize: 13,
          height: 1.5,
        ),
      ),
    );
  }
}
