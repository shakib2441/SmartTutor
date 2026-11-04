/// Single place for all backend settings.
///
/// To change the server address you can either edit [_defaultBaseUrl] below,
/// or override it per run without touching code:
///   flutter run --dart-define=API_BASE_URL=http://192.168.0.12:3000
class ApiConfig {
  ApiConfig._();

  /// Development machine address. Change this when your network/IP changes.
  static const String _defaultBaseUrl = 'http://127.0.0.1:3000';

  static const String baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: _defaultBaseUrl,
  );

  /// Maximum time to wait for one request.
  static const Duration requestTimeout = Duration(seconds: 12);

  /// Largest page size the app will ask for.
  static const int maxPageSize = 50;

  /// Builds a URL with safely encoded query parameters.
  static Uri uri(String path, [Map<String, String>? query]) {
    final base = Uri.parse(baseUrl);
    return base.replace(
      path: path,
      queryParameters: (query == null || query.isEmpty) ? null : query,
    );
  }
}
