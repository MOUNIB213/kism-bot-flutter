// 3AM3 — animated splash screen.
// Logo scales in with an elastic bounce + glow pulse, the "3AM3" letters
// fade in one by one, then the whole screen calls onFinished.
// Shown while the saved session loads (main.dart).
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import '../widgets/clay_widgets.dart';

class SplashScreen extends StatefulWidget {
  final VoidCallback onFinished;

  const SplashScreen({super.key, required this.onFinished});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _logoScale;
  late final Animation<double> _glow;
  late final Animation<double> _wordOpacity;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
    _logoScale = Tween<double>(begin: 0.6, end: 1.0).animate(
      CurvedAnimation(
        parent: _ctrl,
        curve: const Interval(0.0, 0.55, curve: Curves.elasticOut),
      ),
    );
    _glow = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _ctrl,
        curve: const Interval(0.25, 0.8, curve: Curves.easeOut),
      ),
    );
    _wordOpacity = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _ctrl,
        curve: const Interval(0.45, 0.9, curve: Curves.easeIn),
      ),
    );
    _ctrl.forward();
    Future.delayed(const Duration(milliseconds: 1900), () {
      if (mounted) widget.onFinished();
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: isDark
                ? const [Color(0xFF12102B), Color(0xFF1E1B4B)]
                : const [Color(0xFFEEF2FF), Color(0xFFE0E7FF)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedBuilder(
                animation: _ctrl,
                builder: (context, child) {
                  return Transform.scale(
                    scale: _logoScale.value,
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(28),
                        boxShadow: [
                          BoxShadow(
                            color: AppTokens.primary.withValues(
                              alpha: 0.35 * _glow.value,
                            ),
                            blurRadius: 40 * _glow.value + 8,
                            spreadRadius: 4 * _glow.value,
                          ),
                        ],
                      ),
                      child: const AppLogo(size: 128, showWordmark: false),
                    ),
                  );
                },
              ),
              const SizedBox(height: 28),
              AnimatedBuilder(
                animation: _wordOpacity,
                builder: (context, child) {
                  return Opacity(
                    opacity: _wordOpacity.value,
                    child: child,
                  );
                },
                child: Column(
                  children: [
                    Text(
                      '3AM3',
                      style: Theme.of(context)
                          .textTheme
                          .displayLarge
                          ?.copyWith(
                            color: scheme.primary,
                            letterSpacing: 8,
                            fontSize: 44,
                          ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'تسيير القسم',
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 48),
              SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(
                  strokeWidth: 3,
                  color: scheme.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
