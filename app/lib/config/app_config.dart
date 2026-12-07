/// 应用配置：支持编译期 --dart-define 注入，也支持运行时在界面里切换后端地址。
///
/// 本地开发常见地址参考：
/// - macOS / Linux / Web / iOS 模拟器：http://127.0.0.1:8000
/// - Android 模拟器访问宿主机：http://10.0.2.2:8000
/// - 云端 Box / 线上环境：https://your-box-domain.example.com
class AppConfig {
  const AppConfig._();

  static const String defaultBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://127.0.0.1:8000',
  );

  /// 规范化地址，去掉末尾多余的斜杠，避免拼接出双斜杠路径。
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
