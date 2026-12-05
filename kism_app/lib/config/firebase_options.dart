// 3AM3 — Firebase configuration placeholders (v3.0, Stage 1).
//
// Paste the real values from the Firebase console (project settings →
// «Your apps» → Web app) in Stage 2. Until then every value starts
// with `PASTE_YOUR_` and [FirebaseOptionsConfig.isConfigured] is false,
// so [FirebaseAuthService] stays in stub mode and the app keeps working
// with Telegram login only. Never commit real keys here.
class FirebaseOptionsConfig {
  FirebaseOptionsConfig._();

  static const apiKey = 'PASTE_YOUR_API_KEY';
  static const authDomain = 'PASTE_YOUR_AUTH_DOMAIN';
  static const projectId = 'PASTE_YOUR_PROJECT_ID';
  static const storageBucket = 'PASTE_YOUR_STORAGE_BUCKET';
  static const messagingSenderId = 'PASTE_YOUR_SENDER_ID';
  static const appId = 'PASTE_YOUR_APP_ID';

  static bool get isConfigured => !apiKey.startsWith('PASTE_YOUR');
}
