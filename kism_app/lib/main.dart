import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:google_fonts/google_fonts.dart';
import 'screens/dashboard_screens.dart';
import 'screens/login_screen.dart';
import 'services/api_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const KismApp());
}

class KismApp extends StatefulWidget {
  const KismApp({super.key});

  @override
  State<KismApp> createState() => _KismAppState();
}

class _KismAppState extends State<KismApp> {
  final KismApiService _api = KismApiService();
  ThemeMode _themeMode = ThemeMode.dark;
  bool _ready = false;
  bool _loggedIn = false;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    await _api.loadSavedSession();
    setState(() {
      _loggedIn = _api.token != null && _api.token!.isNotEmpty;
      _ready = true;
    });
  }

  void _toggleTheme() {
    setState(() {
      _themeMode = _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    });
  }

  Future<void> _logout() async {
    await _api.clearSession();
    setState(() => _loggedIn = false);
  }

  @override
  Widget build(BuildContext context) {
    final darkTheme = ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: const Color(0xFF090D16),
      cardColor: const Color(0xFF111827),
      colorScheme: const ColorScheme.dark(
        primary: Color(0xFF2563EB),
        secondary: Color(0xFF10B981),
        error: Color(0xFFEF4444),
      ),
      textTheme: GoogleFonts.ibmPlexSansArabicTextTheme(ThemeData.dark().textTheme),
      useMaterial3: true,
    );

    final lightTheme = ThemeData(
      brightness: Brightness.light,
      scaffoldBackgroundColor: const Color(0xFFF8FAFC),
      cardColor: Colors.white,
      colorScheme: const ColorScheme.light(
        primary: Color(0xFF2563EB),
        secondary: Color(0xFF10B981),
        error: Color(0xFFEF4444),
      ),
      textTheme: GoogleFonts.ibmPlexSansArabicTextTheme(ThemeData.light().textTheme),
      useMaterial3: true,
    );

    return MaterialApp(
      title: 'Kism App — تسيير القسم',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: lightTheme,
      darkTheme: darkTheme,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: !_ready
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : _loggedIn
              ? HomeShell(api: _api, onLogout: _logout, onToggleTheme: _toggleTheme)
              : LoginScreen(
                  api: _api,
                  onAuthenticated: () => setState(() => _loggedIn = true),
                  onToggleTheme: _toggleTheme,
                ),
    );
  }
}
