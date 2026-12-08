import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// Assistant message body: [GptMarkdown] themed with [AppPalette].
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
    final bodyStyle = _bodyStyle(context, palette);

    if (content.isEmpty) {
      if (!isStreaming) return const SizedBox.shrink();
      return SelectableText('▍', style: bodyStyle);
    }

    final display = isStreaming ? '$content▍' : content;

    return GptMarkdown(
      display,
      style: bodyStyle,
      isStreaming: isStreaming,
      animation: GptMarkdownAnimation.none,
      blockAnimation: GptMarkdownBlockAnimation.none,
      styleSheet: _styleSheet(palette, bodyStyle),
      onLinkTap: _onLinkTap,
    );
  }

  static TextStyle _bodyStyle(BuildContext context, AppPalette palette) {
    return (Theme.of(context).textTheme.bodyLarge ?? const TextStyle()).copyWith(
      color: palette.ink,
      fontSize: 15,
      height: 1.6,
      letterSpacing: 0.1,
    );
  }

  static GptMarkdownStyleSheet _styleSheet(
    AppPalette palette,
    TextStyle bodyStyle,
  ) {
    return GptMarkdownStyleSheet(
      blockSpacing: 8,
      link: LinkStyle(
        color: palette.accent,
        decoration: TextDecoration.underline,
        decorationThickness: 1,
      ),
      inlineCode: InlineCodeStyle(
        color: palette.accentStrong,
        backgroundColor: palette.accentSoft,
        fontSizeFactor: 0.88,
      ),
      codeBlock: CodeBlockStyle(
        backgroundColor: palette.codeBg,
        borderColor: palette.border,
        borderRadius: const Radius.circular(12),
        textColor: palette.ink,
        copyLabel: 'Copy code',
        copiedLabel: 'Copied',
        languageStyle: bodyStyle.copyWith(
          color: palette.inkSecondary,
          fontWeight: FontWeight.w600,
          fontSize: 11.5,
        ),
      ),
      blockQuote: BlockQuoteStyle(
        barWidth: 3,
        barColor: palette.accent,
        backgroundColor: palette.surfaceMuted,
        padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
        textStyle: bodyStyle.copyWith(color: palette.inkSecondary),
      ),
      list: ListStyle(
        bulletColor: palette.accent,
        markerTextStyle: bodyStyle.copyWith(
          color: palette.accent,
          fontWeight: FontWeight.w700,
        ),
      ),
      table: TableStyle(
        borderColor: palette.border,
        borderRadius: const Radius.circular(10),
        headerBackground: palette.surfaceMuted,
      ),
      hr: HrStyle(color: palette.border),
    );
  }

  static Future<void> _onLinkTap(String url, String title) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      await launchUrl(uri, mode: LaunchMode.platformDefault);
    }
  }
}