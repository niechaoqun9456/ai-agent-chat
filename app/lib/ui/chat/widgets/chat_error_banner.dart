import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

class ChatErrorBanner extends StatelessWidget {
  const ChatErrorBanner({
    required this.message,
    required this.onDismiss,
    this.onRetry,
    super.key,
  });

  final String message;
  final VoidCallback onDismiss;
  final VoidCallback? onRetry;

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
              if (onRetry != null)
                IconButton(
                  key: const Key('chat_error_retry'),
                  tooltip: 'Retry',
                  icon: Icon(
                    Icons.refresh_rounded,
                    size: 18,
                    color: palette.danger,
                  ),
                  visualDensity: VisualDensity.compact,
                  onPressed: onRetry,
                ),
              IconButton(
                tooltip: 'Dismiss',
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
