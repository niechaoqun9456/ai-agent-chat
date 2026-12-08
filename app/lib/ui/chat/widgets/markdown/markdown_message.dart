import 'dart:async';

import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

part 'markdown_parser.dart';
part 'markdown_views.dart';

/// 面向 LLM 流式输出的完整 Markdown 渲染器：
/// 支持标题、有序/无序列表、围栏代码块（含未闭合流式代码块与一键复制）、
/// 引用块、表格、分隔线，以及行内粗体/斜体/删除线/行内代码/链接。
class MarkdownMessage extends StatelessWidget {
  const MarkdownMessage({
    required this.content,
    this.isStreaming = false,
    super.key,
  });

  final String content;
  final bool isStreaming;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final blocks = _parseMarkdownBlocks(content);

    if (blocks.isEmpty) {
      if (!isStreaming) return const SizedBox.shrink();
      return SelectableText('▍', style: _bodyStyle(context, palette));
    }

    // 单段纯文本快速路径，保持零额外布局开销。
    if (blocks.length == 1 && blocks.first is _ParagraphBlock) {
      final raw = (blocks.first as _ParagraphBlock).text;
      return _InlineMarkdownText(
        text: isStreaming ? '$raw▍' : raw,
        baseStyle: _bodyStyle(context, palette),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < blocks.length; i++) ...[
          if (i > 0) SizedBox(height: _spacingBefore(blocks[i])),
          _buildBlock(
            context,
            palette,
            blocks[i],
            showCursor: isStreaming && i == blocks.length - 1,
          ),
        ],
      ],
    );
  }

  double _spacingBefore(_MdBlock block) => switch (block) {
    _HeadingBlock() => 14,
    _CodeBlock() => 10,
    _TableBlock() => 10,
    _BlockquoteBlock() => 10,
    _DividerBlock() => 12,
    _ListBlock() => 8,
    _ParagraphBlock() => 8,
  };

  TextStyle _bodyStyle(BuildContext context, AppPalette palette) {
    return (Theme.of(context).textTheme.bodyLarge ?? const TextStyle())
        .copyWith(
          color: palette.ink,
          fontSize: 15,
          height: 1.6,
          letterSpacing: 0.1,
        );
  }

  Widget _buildBlock(
    BuildContext context,
    AppPalette palette,
    _MdBlock block, {
    required bool showCursor,
  }) {
    String withCursor(String text) => showCursor ? '$text▍' : text;

    return switch (block) {
      _HeadingBlock(:final level, :final text) => _InlineMarkdownText(
        text: withCursor(text),
        baseStyle: _headingStyle(context, palette, level),
      ),
      _ParagraphBlock(:final text) => _InlineMarkdownText(
        text: withCursor(text),
        baseStyle: _bodyStyle(context, palette),
      ),
      _CodeBlock(:final language, :final code) => _CodeBlockView(
        language: language,
        code: withCursor(code),
      ),
      _ListBlock(:final items) => _ListBlockView(
        items: items,
        bodyStyle: _bodyStyle(context, palette),
        showCursorOnLast: showCursor,
      ),
      _BlockquoteBlock(:final text) => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
        decoration: BoxDecoration(
          color: palette.surfaceMuted,
          borderRadius: const BorderRadius.only(
            topRight: Radius.circular(10),
            bottomRight: Radius.circular(10),
          ),
          border: Border(left: BorderSide(color: palette.accent, width: 3)),
        ),
        child: _InlineMarkdownText(
          text: withCursor(text),
          baseStyle: _bodyStyle(
            context,
            palette,
          ).copyWith(color: palette.inkSecondary),
        ),
      ),
      _TableBlock(:final headers, :final rows) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _TableBlockView(
            headers: headers,
            rows: rows,
            bodyStyle: _bodyStyle(context, palette),
          ),
          if (showCursor)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('▍', style: _bodyStyle(context, palette)),
            ),
        ],
      ),
      _DividerBlock() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Divider(height: 1, color: palette.border),
          ),
          if (showCursor) Text('▍', style: _bodyStyle(context, palette)),
        ],
      ),
    };
  }

  TextStyle _headingStyle(BuildContext context, AppPalette palette, int level) {
    final (size, weight) = switch (level) {
      1 => (20.0, FontWeight.w700),
      2 => (18.0, FontWeight.w700),
      3 => (16.5, FontWeight.w600),
      _ => (15.5, FontWeight.w600),
    };
    return (Theme.of(context).textTheme.titleMedium ?? const TextStyle())
        .copyWith(
          color: palette.ink,
          fontSize: size,
          fontWeight: weight,
          height: 1.35,
          letterSpacing: -0.2,
        );
  }
}
