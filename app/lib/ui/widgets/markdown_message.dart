import 'dart:async';

import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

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
            border: Border(
              left: BorderSide(color: palette.accent, width: 3),
            ),
          ),
          child: _InlineMarkdownText(
            text: withCursor(text),
            baseStyle: _bodyStyle(context, palette).copyWith(
              color: palette.inkSecondary,
            ),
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

  TextStyle _headingStyle(
    BuildContext context,
    AppPalette palette,
    int level,
  ) {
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

// ---------------------------------------------------------------------------
// Block AST & Parser
// ---------------------------------------------------------------------------

sealed class _MdBlock {
  const _MdBlock();
}

final class _HeadingBlock extends _MdBlock {
  const _HeadingBlock({required this.level, required this.text});

  final int level;
  final String text;
}

final class _ParagraphBlock extends _MdBlock {
  const _ParagraphBlock(this.text);

  final String text;
}

final class _CodeBlock extends _MdBlock {
  const _CodeBlock({required this.language, required this.code});

  final String language;
  final String code;
}

final class _ListItem {
  const _ListItem({
    required this.marker,
    required this.text,
    required this.indent,
    required this.ordered,
  });

  final String marker;
  final String text;
  final int indent;
  final bool ordered;
}

final class _ListBlock extends _MdBlock {
  const _ListBlock(this.items);

  final List<_ListItem> items;
}

final class _BlockquoteBlock extends _MdBlock {
  const _BlockquoteBlock(this.text);

  final String text;
}

final class _TableBlock extends _MdBlock {
  const _TableBlock({required this.headers, required this.rows});

  final List<String> headers;
  final List<List<String>> rows;
}

final class _DividerBlock extends _MdBlock {
  const _DividerBlock();
}

final RegExp _fenceOpenPattern = RegExp(r'^(`{3,}|~{3,})\s*([^\s`~]*)\s*$');
final RegExp _headingPattern = RegExp(r'^(#{1,6})\s+(.+)$');
final RegExp _dividerPattern = RegExp(r'^\s*([-*_])(?:\s*\1){2,}\s*$');
final RegExp _blockquotePattern = RegExp(r'^\s*>\s?(.*)$');
final RegExp _unorderedListPattern = RegExp(r'^(\s*)[-*+•]\s+(.+)$');
final RegExp _orderedListPattern = RegExp(r'^(\s*)(\d+[.)])\s+(.+)$');
final RegExp _tableSepPattern = RegExp(
  r'^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)+\|?\s*$',
);

/// 将 Markdown 原文拆解为结构化块列表（对流式未闭合代码块安全兼容）。
List<_MdBlock> _parseMarkdownBlocks(String input) {
  final normalized = input.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = normalized.split('\n');
  final blocks = <_MdBlock>[];

  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    final trimmed = line.trim();

    if (trimmed.isEmpty) {
      i++;
      continue;
    }

    // 1. 围栏代码块（支持未闭合流式代码块）
    final fenceMatch = _fenceOpenPattern.firstMatch(trimmed);
    if (fenceMatch != null) {
      final fence = fenceMatch.group(1)!;
      final fenceChar = fence[0];
      final fenceLen = fence.length;
      final language = fenceMatch.group(2) ?? '';
      final codeLines = <String>[];
      i++;
      while (i < lines.length) {
        final closeTrimmed = lines[i].trim();
        final isClosing = closeTrimmed.length >= fenceLen &&
            closeTrimmed.split('').every((ch) => ch == fenceChar);
        if (isClosing) {
          i++;
          break;
        }
        codeLines.add(lines[i]);
        i++;
      }
      blocks.add(_CodeBlock(language: language, code: codeLines.join('\n')));
      continue;
    }

    // 2. 分隔线
    if (_dividerPattern.hasMatch(line)) {
      blocks.add(const _DividerBlock());
      i++;
      continue;
    }

    // 3. 标题
    final headingMatch = _headingPattern.firstMatch(trimmed);
    if (headingMatch != null) {
      blocks.add(
        _HeadingBlock(
          level: headingMatch.group(1)!.length,
          text: headingMatch.group(2)!.trim(),
        ),
      );
      i++;
      continue;
    }

    // 4. GFM 表格（当前行含 | 且下一行是分隔符行）
    if (line.contains('|') &&
        i + 1 < lines.length &&
        _tableSepPattern.hasMatch(lines[i + 1])) {
      final headers = _splitTableRow(line);
      i += 2;
      final rows = <List<String>>[];
      while (i < lines.length &&
          lines[i].trim().isNotEmpty &&
          lines[i].contains('|')) {
        rows.add(_splitTableRow(lines[i]));
        i++;
      }
      blocks.add(_TableBlock(headers: headers, rows: rows));
      continue;
    }

    // 5. 引用块
    if (_blockquotePattern.hasMatch(line)) {
      final quoteLines = <String>[];
      while (i < lines.length) {
        final qMatch = _blockquotePattern.firstMatch(lines[i]);
        if (qMatch == null) break;
        quoteLines.add(qMatch.group(1)!);
        i++;
      }
      blocks.add(_BlockquoteBlock(quoteLines.join('\n').trim()));
      continue;
    }

    // 6. 有序/无序列表
    if (_isListLine(line)) {
      final items = <_ListItem>[];
      while (i < lines.length) {
        final current = lines[i];
        final uMatch = _unorderedListPattern.firstMatch(current);
        if (uMatch != null) {
          final indentSpaces = uMatch.group(1)!.length;
          items.add(
            _ListItem(
              marker: '•',
              text: uMatch.group(2)!,
              indent: indentSpaces ~/ 2,
              ordered: false,
            ),
          );
          i++;
          continue;
        }
        final oMatch = _orderedListPattern.firstMatch(current);
        if (oMatch != null) {
          final indentSpaces = oMatch.group(1)!.length;
          items.add(
            _ListItem(
              marker: oMatch.group(2)!,
              text: oMatch.group(3)!,
              indent: indentSpaces ~/ 2,
              ordered: true,
            ),
          );
          i++;
          continue;
        }
        // 续行（缩进文本归属到上一条列表项）
        if (items.isNotEmpty &&
            current.trim().isNotEmpty &&
            current.startsWith('  ') &&
            !_startsSpecialBlock(lines, i)) {
          final prev = items.removeLast();
          items.add(
            _ListItem(
              marker: prev.marker,
              text: '${prev.text}\n${current.trim()}',
              indent: prev.indent,
              ordered: prev.ordered,
            ),
          );
          i++;
          continue;
        }
        break;
      }
      blocks.add(_ListBlock(items));
      continue;
    }

    // 7. 普通段落：收集连续非空且非特殊块的行
    final paraLines = <String>[line];
    i++;
    while (i < lines.length &&
        lines[i].trim().isNotEmpty &&
        !_startsSpecialBlock(lines, i)) {
      paraLines.add(lines[i]);
      i++;
    }
    blocks.add(_ParagraphBlock(paraLines.join('\n')));
  }

  return blocks;
}

bool _isListLine(String line) {
  return _unorderedListPattern.hasMatch(line) ||
      _orderedListPattern.hasMatch(line);
}

bool _startsSpecialBlock(List<String> lines, int index) {
  final line = lines[index];
  final trimmed = line.trim();
  if (_fenceOpenPattern.hasMatch(trimmed)) return true;
  if (_dividerPattern.hasMatch(line)) return true;
  if (_headingPattern.hasMatch(trimmed)) return true;
  if (_blockquotePattern.hasMatch(line)) return true;
  if (_isListLine(line)) return true;
  if (line.contains('|') &&
      index + 1 < lines.length &&
      _tableSepPattern.hasMatch(lines[index + 1])) {
    return true;
  }
  return false;
}

List<String> _splitTableRow(String line) {
  var trimmed = line.trim();
  if (trimmed.startsWith('|')) trimmed = trimmed.substring(1);
  if (trimmed.endsWith('|')) {
    trimmed = trimmed.substring(0, trimmed.length - 1);
  }
  return trimmed.split('|').map((cell) => cell.trim()).toList();
}

// ---------------------------------------------------------------------------
// Inline Markdown Renderer
// ---------------------------------------------------------------------------

class _InlineMarkdownText extends StatelessWidget {
  const _InlineMarkdownText({
    required this.text,
    required this.baseStyle,
  });

  final String text;
  final TextStyle baseStyle;

  static final RegExp _inlinePattern = RegExp(
    r'`([^`\n]+)`' // 1: inline code
    r'|\*\*\*(.+?)\*\*\*' // 2: bold italic
    r'|\*\*(.+?)\*\*' // 3: bold (**)
    r'|__(.+?)__' // 4: bold (__)
    r'|~~(.+?)~~' // 5: strikethrough
    r'|\*([^*\n]+?)\*' // 6: italic (*)
    r'|\[([^\]]+)\]\((https?://[^\s)]+)\)', // 7, 8: markdown link
  );

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final matches = _inlinePattern.allMatches(text);
    if (matches.isEmpty) {
      return SelectableText(text, style: baseStyle);
    }

    final spans = <InlineSpan>[];
    var cursor = 0;

    for (final match in matches) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }

      final code = match.group(1);
      final boldItalic = match.group(2);
      final boldStar = match.group(3);
      final boldUnder = match.group(4);
      final strike = match.group(5);
      final italic = match.group(6);
      final linkLabel = match.group(7);

      if (code != null) {
        spans.add(
          TextSpan(
            text: ' $code ',
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: (baseStyle.fontSize ?? 15) * 0.88,
              color: palette.accentStrong,
              backgroundColor: palette.accentSoft,
            ),
          ),
        );
      } else if (boldItalic != null) {
        spans.add(
          TextSpan(
            text: boldItalic,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontStyle: FontStyle.italic,
            ),
          ),
        );
      } else if (boldStar != null || boldUnder != null) {
        spans.add(
          TextSpan(
            text: boldStar ?? boldUnder,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        );
      } else if (strike != null) {
        spans.add(
          TextSpan(
            text: strike,
            style: TextStyle(
              decoration: TextDecoration.lineThrough,
              color: palette.inkMuted,
            ),
          ),
        );
      } else if (italic != null) {
        spans.add(
          TextSpan(
            text: italic,
            style: const TextStyle(fontStyle: FontStyle.italic),
          ),
        );
      } else if (linkLabel != null) {
        spans.add(
          TextSpan(
            text: linkLabel,
            style: TextStyle(
              color: palette.accent,
              decoration: TextDecoration.underline,
              decorationColor: palette.accent.withValues(alpha: 0.5),
            ),
          ),
        );
      }
      cursor = match.end;
    }

    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }

    return SelectableText.rich(
      TextSpan(style: baseStyle, children: spans),
    );
  }
}

// ---------------------------------------------------------------------------
// Fenced Code Block Widget (with Language Header & One-Tap Copy)
// ---------------------------------------------------------------------------

class _CodeBlockView extends StatefulWidget {
  const _CodeBlockView({
    required this.language,
    required this.code,
  });

  final String language;
  final String code;

  @override
  State<_CodeBlockView> createState() => _CodeBlockViewState();
}

class _CodeBlockViewState extends State<_CodeBlockView> {
  bool _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  Future<void> _copyCode() async {
    final cleanCode = widget.code.endsWith('▍')
        ? widget.code.substring(0, widget.code.length - 1)
        : widget.code;
    await Clipboard.setData(ClipboardData(text: cleanCode));
    if (!mounted) return;
    _resetTimer?.cancel();
    setState(() => _copied = true);
    _resetTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final label = widget.language.isEmpty ? 'code' : widget.language;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: palette.codeBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
            decoration: BoxDecoration(
              color: palette.surfaceMuted,
              border: Border(bottom: BorderSide(color: palette.border)),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.code_rounded,
                  size: 14,
                  color: palette.inkMuted,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: palette.inkSecondary,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w600,
                        fontSize: 11.5,
                      ),
                ),
                const Spacer(),
                InkWell(
                  onTap: _copyCode,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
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
                          color: _copied ? palette.success : palette.inkMuted,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _copied ? '已复制' : '复制代码',
                          style:
                              Theme.of(context).textTheme.labelSmall?.copyWith(
                                    color: _copied
                                        ? palette.success
                                        : palette.inkMuted,
                                    fontSize: 11,
                                  ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(12),
            child: SelectableText(
              widget.code,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 13,
                height: 1.55,
                color: palette.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// List Block Widget
// ---------------------------------------------------------------------------

class _ListBlockView extends StatelessWidget {
  const _ListBlockView({
    required this.items,
    required this.bodyStyle,
    this.showCursorOnLast = false,
  });

  final List<_ListItem> items;
  final TextStyle bodyStyle;
  final bool showCursorOnLast;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(height: 5),
          Padding(
            padding: EdgeInsets.only(left: items[i].indent * 16.0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: items[i].ordered ? 26 : 18,
                  child: Padding(
                    padding: EdgeInsets.only(top: items[i].ordered ? 0 : 1),
                    child: Text(
                      items[i].marker,
                      style: bodyStyle.copyWith(
                        color: palette.accent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: _InlineMarkdownText(
                    text: (showCursorOnLast && i == items.length - 1)
                        ? '${items[i].text}▍'
                        : items[i].text,
                    baseStyle: bodyStyle,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// GFM Table Widget
// ---------------------------------------------------------------------------

class _TableBlockView extends StatelessWidget {
  const _TableBlockView({
    required this.headers,
    required this.rows,
    required this.bodyStyle,
  });

  final List<String> headers;
  final List<List<String>> rows;
  final TextStyle bodyStyle;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final colCount = headers.length;
    if (colCount == 0) return const SizedBox.shrink();

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.symmetric(
            inside: BorderSide(color: palette.border),
          ),
          children: [
            TableRow(
              decoration: BoxDecoration(color: palette.surfaceMuted),
              children: [
                for (final header in headers)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: _InlineMarkdownText(
                      text: header,
                      baseStyle: bodyStyle.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        height: 1.4,
                      ),
                    ),
                  ),
              ],
            ),
            for (final row in rows)
              TableRow(
                children: [
                  for (var c = 0; c < colCount; c++)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: _InlineMarkdownText(
                        text: c < row.length ? row[c] : '',
                        baseStyle: bodyStyle.copyWith(
                          fontSize: 13.5,
                          height: 1.4,
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
