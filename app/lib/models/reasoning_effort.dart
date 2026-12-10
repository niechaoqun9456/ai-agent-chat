/// Reasoning depth presets exposed in the composer (maps to thinking + reasoning_effort).
enum ReasoningEffort {
  off(
    label: 'Off',
    pillLabel: 'Thinking: Off',
    description: 'Disable chain-of-thought · fastest direct reply',
    thinkingEnabled: false,
    apiValue: null,
  ),
  low(
    label: 'Low',
    pillLabel: 'Think · Low',
    description: 'Light reasoning · quick answers & simple tool lookups',
    thinkingEnabled: true,
    apiValue: 'low',
  ),
  high(
    label: 'High',
    pillLabel: 'Think · High',
    description: 'Default deep reasoning · balanced depth & latency',
    thinkingEnabled: true,
    apiValue: 'high',
  ),
  max(
    label: 'Max',
    pillLabel: 'Think · Max',
    description: 'Maximum depth · complex math & multi-step debugging',
    thinkingEnabled: true,
    apiValue: 'max',
  );

  const ReasoningEffort({
    required this.label,
    required this.pillLabel,
    required this.description,
    required this.thinkingEnabled,
    required this.apiValue,
  });

  final String label;
  final String pillLabel;
  final String description;
  final bool thinkingEnabled;
  final String? apiValue;
}
