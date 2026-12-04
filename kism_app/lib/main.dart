// 3AM3 — تسيير القسم
// Entry point. Session boot runs behind the animated splash; the app then
// shows the login screen or the home shell. API layer untouched:
// lib/services/api_service.dart + lib/config/api_config.dart are frozen.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'screens/dashboard_screens.dart';
import 'screens/login_screen.dart';
import 'screens/splash_screen.dart';
import 'services/api_service.dart';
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
  ThemeMode _themeMode = ThemeMode.dark;
  bool _booted = false;
  bool _splashDone = false;
  bool _loggedIn = false;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    // Load the saved session and keep the splash visible for at least
    // its animation length so the entrance is never cut short.
    await Future.wait([
      _api.loadSavedSession(),
      Future.delayed(const Duration(milliseconds: 1900)),
    ]);
    if (!mounted) return;
    setState(() {
      _loggedIn = _api.token != null && _api.token!.isNotEmpty;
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
