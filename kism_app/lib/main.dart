// 3AM3 — تسيير القسم
// Entry point. Session boot runs behind the animated splash; the app then
// shows the login screen or the home shell. v3.1: all data lives in
// Firestore; the bot is only a login tool and a file pipe (its calls
// carry the Firebase ID token — see KismApiService).
import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'screens/dashboard_screens.dart';
import 'screens/login_screen.dart';
import 'screens/splash_screen.dart';
import 'services/api_service.dart';
import 'services/firebase_auth_service.dart';
import 'theme/app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ThreeAmThreeApp());
}

class ThreeAmThreeApp extends StatefulWidget {
  const ThreeAmThreeApp({super.key});

  @override
  State<ThreeAmThreeApp> createState() => _ThreeAmThreeAppState();
}

class _ThreeAmThreeAppState extends State<ThreeAmThreeApp> {
  final KismApiService _api = KismApiService();
  final FirebaseAuthService _firebase = FirebaseAuthService();
  ThemeMode _themeMode = ThemeMode.light;
  bool _booted = false;
  bool _splashDone = false;
  bool _loggedIn = false;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    // File bytes go through the bot pipe; Firebase users authenticate
    // with their Firebase ID token (Telegram sessions keep their
    // Telegram token as fallback — see KismApiService).
    _api.setFirebaseTokenProvider(() async {
      try {
        return await FirebaseAuth.instance.currentUser?.getIdToken();
      } catch (_) {
        return null;
      }
    });
    // Load the saved session and keep the splash visible for at least
    // its animation length so the entrance is never cut short.
    await Future.wait([
      _api.loadSavedSession(),
      Future.delayed(const Duration(milliseconds: 1900)),
    ]);
    await _firebase.init();
    if (!mounted) return;
    final telegramLoggedIn = _api.token != null && _api.token!.isNotEmpty;
    final emailLoggedIn = _firebase.hasNonAnonymousUser;
    if (telegramLoggedIn && !emailLoggedIn) {
      // Telegram-only session: anonymous Firebase auth so Firestore
      // rules (request.auth != null) pass. Fire-and-forget: it never
      // delays or breaks login.
      // NOTE: registerIdentity is skipped — the Telegram token is an
      // opaque random string (secrets.token_urlsafe), so no Telegram
      // ID can be derived from it, and api_service.dart is frozen.
      unawaited(_firebase.ensureAnonymousAuth());
    }
    setState(() {
      _loggedIn = telegramLoggedIn || emailLoggedIn;
      _booted = true;
    });
  }

  void _toggleTheme() {
    setState(() {
      _themeMode =
          _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    });
  }

  Future<void> _logout() async {
    await _api.clearSession();
    await _firebase.signOut();
    setState(() => _loggedIn = false);
  }

  @override
  Widget build(BuildContext context) {
    final showSplash = !_booted || !_splashDone;
    return MaterialApp(
      title: '3AM3 — تسيير القسم',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: AnimatedSwitcher(
        duration: const Duration(milliseconds: 450),
        child: showSplash
            ? SplashScreen(
                key: const ValueKey('splash'),
                onFinished: () {
                  if (mounted) setState(() => _splashDone = true);
                },
              )
            : _loggedIn
                ? HomeShell(
                    key: const ValueKey('home'),
                    api: _api,
                    onLogout: _logout,
                    onToggleTheme: _toggleTheme,
                  )
                : LoginScreen(
                    key: const ValueKey('login'),
                    api: _api,
                    onAuthenticated: () => setState(() => _loggedIn = true),
                    onToggleTheme: _toggleTheme,
                  ),
      ),
    );
  }
}
