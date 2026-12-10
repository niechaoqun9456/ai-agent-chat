import 'dart:async';

import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

/// Collapsible chain-of-thought step rendered inside [AssistantTimeline].
class ThinkingNode extends StatefulWidget {
  const ThinkingNode({
    required this.block,
    required this.stepNumber,
    super.key,
  });

  final ThinkingBlock block;
  final int stepNumber;

  @override
  State<ThinkingNode> createState() => _ThinkingNodeState();
}

class _ThinkingNodeState extends State<ThinkingNode> {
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
  void didUpdateWidget(covariant ThinkingNode oldWidget) {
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
              color: block.isStreaming ? palette.accentSoft : palette.surfaceMuted,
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
