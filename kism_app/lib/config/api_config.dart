class ApiConfig {
  ApiConfig._();

  static const String baseUrl = 'https://kism-bot-flutter.onrender.com';
  static const Duration requestTimeout = Duration(seconds: 25);
  static const Duration pollInterval = Duration(seconds: 2);
}
