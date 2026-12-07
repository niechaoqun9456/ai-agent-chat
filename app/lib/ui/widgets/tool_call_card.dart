import 'package:ai_chat_app/models/chat_message.dart';
import 'package:material_ui/material_ui.dart';

/// 工具调用中间态卡片：直观展示 Agent 正在调用哪个工具、传了什么参数、拿到了什么结果。
class ToolCallCard extends StatelessWidget {
  const ToolCallCard({
    required this.trace,
    super.key,
  });

  final ToolCallTrace trace;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final (iconWidget, label, tint) = switch (trace.status) {
      ToolCallStatus.running => (
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: colorScheme.primary,
            ),
          ),
          '正在调用 ${trace.name}…',
          colorScheme.primaryContainer.withValues(alpha: 0.45),
        ),
      ToolCallStatus.completed => (
          Icon(Icons.check_circle_outline, size: 16, color: colorScheme.primary),
          '已调用 ${trace.name}',
          colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        ),
      ToolCallStatus.failed => (
          Icon(Icons.error_outline, size: 16, color: colorScheme.error),
          '工具调用失败：${trace.name}',
          colorScheme.errorContainer.withValues(alpha: 0.55),
        ),
    };

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: tint,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: trace.status == ToolCallStatus.failed
              ? colorScheme.error.withValues(alpha: 0.35)
              : colorScheme.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              iconWidget,
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
            ],
          ),
          if (trace.arguments.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '参数：${trace.arguments}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontFamily: 'monospace',
                  ),
            ),
          ],
          if (trace.result != null && trace.result!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '返回：${trace.result}',
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: trace.status == ToolCallStatus.failed
                        ? colorScheme.error
                        : colorScheme.onSurfaceVariant,
                    fontFamily: 'monospace',
                  ),
            ),
          ],
        ],
      ),
    );
  }
}
