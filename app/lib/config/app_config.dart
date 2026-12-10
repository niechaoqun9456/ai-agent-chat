/// Application configuration supporting compile-time `--dart-define` and runtime API URL overrides.
///
/// Common local URLs:
/// - macOS / Linux / Web / iOS Simulator: http://127.0.0.1:8000
/// - Android Emulator (host loopback): http://10.0.2.2:8000
/// - Cloud Box / production: https://your-box-domain.example.com
class AppConfig {
  const AppConfig._();

  static const String defaultBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://127.0.0.1:8000',
  );

  /// Trims whitespace and strips a trailing slash to avoid double-slash URLs.
  static String normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return defaultBaseUrl;
    }
    return trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }
}
