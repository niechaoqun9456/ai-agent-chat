import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  // Dark surfaces over-tint easily: `accentSoft` already carries low alpha
  // there, so replacing that alpha turns a hover into a saturated indigo block
  // that competes with the selected row. Hover must stay a faint lift above the
  // surface, and selection must remain the strongest of the three.
  test('dark interaction tints stay near the surface and below selection', () {
    const palette = AppPalette.dark;
    final surface = palette.surface.computeLuminance();
    final hover = Color.alphaBlend(
      palette.interactionHover,
      palette.surface,
    ).computeLuminance();
    final selected = Color.alphaBlend(
      palette.accentSoft,
      palette.surface,
    ).computeLuminance();
    final pressed = Color.alphaBlend(
      palette.interactionPressed,
      palette.surface,
    ).computeLuminance();

    expect((hover - surface).abs(), lessThan(0.02));
    expect(selected, greaterThan(hover));
    expect(pressed, greaterThan(hover));
  });
}
