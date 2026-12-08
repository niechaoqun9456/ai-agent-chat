part of 'markdown_message.dart';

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
        final isClosing =
            closeTrimmed.length >= fenceLen &&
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
