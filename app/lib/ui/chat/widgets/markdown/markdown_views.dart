part of 'markdown_message.dart';

// ---------------------------------------------------------------------------
// Inline Markdown Renderer
// ---------------------------------------------------------------------------

class _InlineMarkdownText extends StatelessWidget {
  const _InlineMarkdownText({required this.text, required this.baseStyle});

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

    return SelectableText.rich(TextSpan(style: baseStyle, children: spans));
  }
}

// ---------------------------------------------------------------------------
// Fenced Code Block Widget (with Language Header & One-Tap Copy)
// ---------------------------------------------------------------------------

class _CodeBlockView extends StatefulWidget {
  const _CodeBlockView({required this.language, required this.code});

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
                Icon(Icons.code_rounded, size: 14, color: palette.inkMuted),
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
                          _copied ? 'Copied' : 'Copy code',
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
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
