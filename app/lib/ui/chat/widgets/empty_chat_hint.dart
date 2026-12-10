import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

class _PromptSuggestion {
  const _PromptSuggestion({
    required this.category,
    required this.prompt,
    required this.icon,
    required this.tint,
    required this.bgTint,
  });

  final String category;
  final String prompt;
  final IconData icon;
  final Color tint;
  final Color bgTint;
}

class EmptyChatHint extends StatelessWidget {
  const EmptyChatHint({
    required this.baseUrl,
    required this.onOpenSettings,
    required this.onPromptTap,
    super.key,
  });

  final String baseUrl;
  final VoidCallback onOpenSettings;
  final ValueChanged<String>? onPromptTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final suggestions = [
      _PromptSuggestion(
        category: 'Live weather',
        prompt: "What's the weather in Beijing today?",
        icon: Icons.wb_sunny_outlined,
        tint: palette.warning,
        bgTint: palette.warningSoft,
      ),
      _PromptSuggestion(
        category: 'Math',
        prompt: 'Calculate (128 + 372) * 15',
        icon: Icons.calculate_outlined,
        tint: palette.accent,
        bgTint: palette.accentSoft,
      ),
      _PromptSuggestion(
        category: 'Multi-tool',
        prompt: 'Check Shanghai weather and compute 14 * 9 / 5 + 32',
        icon: Icons.bolt_rounded,
        tint: palette.success,
        bgTint: palette.successSoft,
      ),
    ];

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Brand badge
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      palette.userGradientStart,
                      palette.userGradientEnd,
                    ],
                  ),
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: palette.accent.withValues(alpha: 0.28),
                      blurRadius: 24,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: const Icon(
                  Icons.auto_awesome_rounded,
                  size: 30,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'How can I help?',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  color: palette.ink,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Hand-rolled agent loop + SSE streaming with live tool calls',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: palette.inkSecondary, height: 1.45),
              ),
              const SizedBox(height: 14),
              // Backend endpoint status pill
              Material(
                color: palette.surface,
                borderRadius: BorderRadius.circular(999),
                child: InkWell(
                  onTap: onOpenSettings,
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: palette.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: palette.success,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'Backend: $baseUrl',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: palette.inkSecondary,
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.edit_outlined,
                          size: 13,
                          color: palette.inkMuted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 28),
              LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 600;
                  if (wide) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var i = 0; i < suggestions.length; i++) ...[
                          if (i > 0) const SizedBox(width: 12),
                          Expanded(
                            child: _PromptSuggestionCard(
                              suggestion: suggestions[i],
                              onTap: onPromptTap == null
                                  ? null
                                  : () => onPromptTap!(suggestions[i].prompt),
                            ),
                          ),
                        ],
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < suggestions.length; i++) ...[
                        if (i > 0) const SizedBox(height: 10),
                        _PromptSuggestionCard(
                          suggestion: suggestions[i],
                          compact: true,
                          onTap: onPromptTap == null
                              ? null
                              : () => onPromptTap!(suggestions[i].prompt),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PromptSuggestionCard extends StatefulWidget {
  const _PromptSuggestionCard({
    required this.suggestion,
    required this.onTap,
    this.compact = false,
  });

  final _PromptSuggestion suggestion;
  final VoidCallback? onTap;
  final bool compact;

  @override
  State<_PromptSuggestionCard> createState() => _PromptSuggestionCardState();
}

class _PromptSuggestionCardState extends State<_PromptSuggestionCard> {
  bool _hovered = false;
  bool _focused = false;

  bool get _active => _hovered || _focused;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final suggestion = widget.suggestion;

    return Semantics(
      button: true,
      label: suggestion.prompt,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          constraints: widget.compact
              ? null
              : const BoxConstraints(minHeight: 138),
          transform: Matrix4.translationValues(0, _active ? -2 : 0, 0),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: _active
                  ? palette.accent.withValues(alpha: 0.65)
                  : palette.border,
              width: _active ? 1.5 : 1,
            ),
            boxShadow: [
              BoxShadow(
                color: _active
                    ? palette.accent.withValues(alpha: 0.14)
                    : palette.shadowColor,
                blurRadius: _active ? 22 : 10,
                offset: Offset(0, _active ? 8 : 2),
              ),
            ],
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              onTap: widget.onTap,
              onFocusChange: (focused) => setState(() => _focused = focused),
              borderRadius: BorderRadius.circular(16),
              // Keep a crisp surface fill with an accent border on hover/focus without a gray wash.
              hoverColor: Colors.transparent,
              focusColor: Colors.transparent,
              highlightColor: palette.interactionPressed,
              splashColor: palette.accent.withValues(alpha: 0.08),
              child: Padding(
                padding: EdgeInsets.all(widget.compact ? 14 : 16),
                child: widget.compact
                    ? Row(
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: suggestion.bgTint,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              suggestion.icon,
                              size: 19,
                              color: suggestion.tint,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  suggestion.category,
                                  style: Theme.of(context).textTheme.labelSmall
                                      ?.copyWith(
                                        color: palette.inkMuted,
                                        fontWeight: FontWeight.w600,
                                      ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  suggestion.prompt,
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(
                                        color: palette.ink,
                                        fontWeight: FontWeight.w500,
                                        fontSize: 13.5,
                                      ),
                                ),
                              ],
                            ),
                          ),
                          Icon(
                            Icons.arrow_forward_rounded,
                            size: 16,
                            color: _active ? palette.accent : palette.inkMuted,
                          ),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: suggestion.bgTint,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  suggestion.icon,
                                  size: 18,
                                  color: suggestion.tint,
                                ),
                              ),
                              const Spacer(),
                              Icon(
                                Icons.arrow_outward_rounded,
                                size: 16,
                                color: _active
                                    ? palette.accent
                                    : palette.inkMuted.withValues(alpha: 0.7),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            suggestion.category,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: palette.inkMuted,
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            suggestion.prompt,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  color: palette.ink,
                                  fontWeight: FontWeight.w500,
                                  height: 1.45,
                                  fontSize: 13.5,
                                ),
                          ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
