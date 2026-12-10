import 'dart:convert';

import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

/// Expandable tool invocation step rendered inside [AssistantTimeline].
class ToolNode extends StatefulWidget {
  const ToolNode({required this.trace, super.key});

  final ToolCallTrace trace;

  @override
  State<ToolNode> createState() => _ToolNodeState();
}

class _ToolNodeState extends State<ToolNode> {
  bool _expanded = false;
  bool _userToggled = false;

  @override
  void initState() {
    super.initState();
    _expanded = widget.trace.status == ToolCallStatus.failed;
  }

  @override
  void didUpdateWidget(covariant ToolNode oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_userToggled &&
        oldWidget.trace.status != widget.trace.status &&
        widget.trace.status == ToolCallStatus.failed) {
      _expanded = true;
    }
  }

  IconData _toolIcon(String name) {
    final lower = name.toLowerCase();
    if (lower.contains('weather')) return Icons.cloud_outlined;
    if (lower.contains('calc') || lower.contains('math')) {
      return Icons.calculate_outlined;
    }
    if (lower.contains('search') || lower.contains('web')) {
      return Icons.search_rounded;
    }
    return Icons.build_outlined;
  }

  String _formatPayload(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    try {
      final decoded = jsonDecode(trimmed);
      return const JsonEncoder.withIndent('  ').convert(decoded);
    } catch (_) {
      return trimmed;
    }
  }

  String? _compactSummary(ToolCallTrace trace) {
    final parts = <String>[];
    final argMap = _tryDecodeMap(trace.arguments);
    if (argMap != null && argMap.isNotEmpty) {
      parts.add('${argMap.entries.first.value}');
    }
    final resMap = trace.result != null ? _tryDecodeMap(trace.result!) : null;
    if (resMap != null && resMap.isNotEmpty) {
      if (resMap.containsKey('temperature') &&
          resMap.containsKey('condition')) {
        final unit = resMap['unit'] ?? '°C';
        parts.add('${resMap['temperature']}$unit · ${resMap['condition']}');
      } else if (resMap.containsKey('result')) {
        parts.add('= ${resMap['result']}');
      } else if (resMap.containsKey('error')) {
        parts.add('${resMap['error']}');
      }
    }
    if (parts.isEmpty) return null;
    return parts.join(' → ');
  }

  Map<String, dynamic>? _tryDecodeMap(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      return null;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final trace = widget.trace;
    final hasDetails =
        trace.arguments.isNotEmpty ||
        (trace.result != null && trace.result!.isNotEmpty);
    final summary = !_expanded ? _compactSummary(trace) : null;

    final (statusIcon, label, labelColor) = switch (trace.status) {
      ToolCallStatus.running => (
          SizedBox(
            width: 13,
            height: 13,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: palette.accent,
            ),
          ),
          'Calling ${trace.name}…',
          palette.accentStrong,
        ),
      ToolCallStatus.completed => (
          Icon(Icons.check_rounded, size: 14, color: palette.success),
          'Called ${trace.name}',
          palette.ink,
        ),
      ToolCallStatus.failed => (
          Icon(Icons.priority_high_rounded, size: 14, color: palette.danger),
          'Tool call failed: ${trace.name}',
          palette.danger,
        ),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: hasDetails
              ? () => setState(() {
                  _userToggled = true;
                  _expanded = !_expanded;
                })
              : null,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: Row(
              children: [
                statusIcon,
                const SizedBox(width: 6),
                Icon(
                  _toolIcon(trace.name),
                  size: 14,
                  color: palette.inkSecondary,
                ),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: labelColor,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.1,
                  ),
                ),
                if (summary != null) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      summary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: palette.inkMuted,
                        fontFamily: 'monospace',
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ] else
                  const Spacer(),
                if (hasDetails)
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 17,
                      color: palette.inkMuted,
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (hasDetails)
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 180),
            sizeCurve: Curves.easeOutCubic,
            crossFadeState: _expanded
                ? CrossFadeState.showFirst
                : CrossFadeState.showSecond,
            firstChild: Padding(
              padding: const EdgeInsets.only(top: 5, bottom: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (trace.arguments.isNotEmpty)
                    _TimelinePayloadBlock(
                      label: 'Arguments',
                      content: _formatPayload(trace.arguments),
                      isError: false,
                    ),
                  if (trace.result != null && trace.result!.isNotEmpty) ...[
                    if (trace.arguments.isNotEmpty) const SizedBox(height: 6),
                    _TimelinePayloadBlock(
                      label: 'Result',
                      content: _formatPayload(trace.result!),
                      isError: trace.status == ToolCallStatus.failed,
                      maxLines: 6,
                    ),
                  ],
                ],
              ),
            ),
            secondChild: const SizedBox.shrink(),
          ),
      ],
    );
  }
}

class _TimelinePayloadBlock extends StatelessWidget {
  const _TimelinePayloadBlock({
    required this.label,
    required this.content,
    required this.isError,
    this.maxLines,
  });

  final String label;
  final String content;
  final bool isError;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: isError
            ? palette.dangerSoft.withValues(alpha: 0.5)
            : palette.codeBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isError
              ? palette.dangerBorder.withValues(alpha: 0.7)
              : palette.border.withValues(alpha: 0.75),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: isError ? palette.danger : palette.inkMuted,
              fontWeight: FontWeight.w600,
              fontSize: 10.5,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            content,
            maxLines: maxLines,
            overflow: maxLines == null ? null : TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: isError ? palette.danger : palette.inkSecondary,
              fontFamily: 'monospace',
              fontSize: 12,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }
}
