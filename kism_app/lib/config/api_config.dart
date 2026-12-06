class ApiConfig {
  ApiConfig._();

  static const String baseUrl = 'https://kism-bot-flutter.onrender.com';

  /// Central FastAPI backend (ecosystem v4, REST `/api/v1/...` with
  /// Firebase ID-token auth). Defaults to the bot API host so the app
  /// keeps working when no dedicated backend is deployed — the
  /// `/api/v1` writes then fail with a clear offline/degraded error
  /// instead of pretending success. Point it at the Render backend
  /// URL (BACKEND_URL) once the backend is deployed.
  static const String backendUrl = baseUrl;

  static const Duration requestTimeout = Duration(seconds: 25);
  static const Duration pollInterval = Duration(seconds: 2);
}
