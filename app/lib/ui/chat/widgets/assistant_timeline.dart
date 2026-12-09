import 'dart:async';
import 'dart:convert';

import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

/// 时间线版 1（竖向节点轴）：按真实到达顺序把交错思考、工具调用与过渡文本串成因果链路。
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
              final ThinkingBlock block => _ThinkingNode(
                  key: ValueKey('think_${block.id}'),
                  block: block,
                  stepNumber: ++thinkingIndex,
                ),
              final ToolCallBlock block => _ToolNode(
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

class _ThinkingNode extends StatefulWidget {
  const _ThinkingNode({
    required this.block,
    required this.stepNumber,
    super.key,
  });

  final ThinkingBlock block;
  final int stepNumber;

  @override
  State<_ThinkingNode> createState() => _ThinkingNodeState();
}

class _ThinkingNodeState extends State<_ThinkingNode> {
  final ScrollController _scrollController = ScrollController();
  late bool _expanded;
  bool _userToggled = false;
  Timer? _elapsedTimer;
  late DateTime _startedAt;
  int _liveElapsedMs = 0;

  @override
  void initState() {
    super.initState();
    _expanded = widget.block.isStreaming;
    _startedAt = DateTime.now();
    if (widget.block.isStreaming) {
      _startTicker();
    }
  }

  @override
  void didUpdateWidget(covariant _ThinkingNode oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasStreaming = oldWidget.block.isStreaming;
    final isStreaming = widget.block.isStreaming;

    if (wasStreaming && !isStreaming) {
      _stopTicker();
      if (!_userToggled) {
        _expanded = false;
      }
    } else if (!wasStreaming && isStreaming) {
      _startedAt = DateTime.now();
      _liveElapsedMs = 0;
      _startTicker();
      if (!_userToggled) {
        _expanded = true;
      }
    }

    if (isStreaming &&
        _expanded &&
        widget.block.content != oldWidget.block.content) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        }
      });
    }
  }

  void _startTicker() {
    _elapsedTimer?.cancel();
    _elapsedTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!mounted) return;
      setState(() {
        _liveElapsedMs = DateTime.now().difference(_startedAt).inMilliseconds;
      });
    });
  }

  void _stopTicker() {
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
  }

  @override
  void dispose() {
    _stopTicker();
    _scrollController.dispose();
    super.dispose();
  }

  String _formatSeconds(int ms) {
    final seconds = (ms / 1000).clamp(0.1, 9999.9);
    return '${seconds.toStringAsFixed(1)}s';
  }

  String _headerTitle() {
    final block = widget.block;
    if (block.isStreaming) {
      if (_liveElapsedMs < 100) return 'Thinking…';
      return 'Thinking… ${_formatSeconds(_liveElapsedMs)}';
    }
    if (block.durationMs != null) {
      return 'Thought · ${_formatSeconds(block.durationMs!)}';
    }
    return 'Thought process';
  }

  String? _previewLine() {
    for (final line in widget.block.content.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final block = widget.block;
    final preview = !_expanded ? _previewLine() : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => setState(() {
            _userToggled = true;
            _expanded = !_expanded;
          }),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: Row(
              children: [
                if (block.isStreaming)
                  SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: palette.accent,
                    ),
                  )
                else
                  Icon(
                    Icons.psychology_outlined,
                    size: 15,
                    color: palette.inkMuted,
                  ),
                const SizedBox(width: 6),
                Text(
                  _headerTitle(),
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: block.isStreaming
                        ? palette.accentStrong
                        : palette.inkSecondary,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.1,
                  ),
                ),
                if (preview != null) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: palette.inkMuted,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ] else
                  const Spacer(),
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
        AnimatedCrossFade(
          duration: const Duration(milliseconds: 180),
          sizeCurve: Curves.easeOutCubic,
          crossFadeState: _expanded
              ? CrossFadeState.showFirst
              : CrossFadeState.showSecond,
          firstChild: Container(
            width: double.infinity,
            margin: const EdgeInsets.only(top: 5, bottom: 2),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(
              color: block.isStreaming
                  ? palette.accentSoft.withValues(alpha: 0.6)
                  : palette.surfaceMuted,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: block.isStreaming ? palette.accentBorder : palette.border,
              ),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 180),
              child: SingleChildScrollView(
                controller: _scrollController,
                child: SelectableText(
                  block.isStreaming ? '${block.content}▍' : block.content,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: palette.inkSecondary,
                    fontSize: 13,
                    height: 1.55,
                  ),
                ),
              ),
            ),
          ),
          secondChild: const SizedBox.shrink(),
        ),
      ],
    );
  }
}

class _ToolNode extends StatefulWidget {
  const _ToolNode({required this.trace, super.key});

  final ToolCallTrace trace;

  @override
  State<_ToolNode> createState() => _ToolNodeState();
}

class _ToolNodeState extends State<_ToolNode> {
  bool _expanded = false;
  bool _userToggled = false;

  @override
  void initState() {
    super.initState();
    _expanded = widget.trace.status == ToolCallStatus.failed;
  }

  @override
  void didUpdateWidget(covariant _ToolNode oldWidget) {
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
