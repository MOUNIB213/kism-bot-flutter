// 3AM3 — splash screen (v3.1).
// The word «مرحباً» in Amiri calligraphy is revealed step by step like
// handwriting (a width reveal, so the Arabic letters keep their correct
// joined shaping), with a blinking writing cursor, then
// «3AM3 — تسيير القسم» fades in and onFinished fires automatically
// (2.5s max). White background in light mode, black in dark mode;
// the aqua wordmark sits over a soft aqua glow that fades in with
// the subtitle. Respects MediaQuery.disableAnimations.
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class SplashScreen extends StatefulWidget {
  final VoidCallback onFinished;

  const SplashScreen({super.key, required this.onFinished});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  static const String _word = 'مرحباً';
  static const Duration _finishAfter = Duration(milliseconds: 2500);
  static const Duration _letterStep = Duration(milliseconds: 200);

  int _shown = 0;
  bool _subtitleVisible = false;
  bool _cursorOn = true;
  bool _finished = false;
  Timer? _letterTimer;
  Timer? _cursorTimer;
  Timer? _finishTimer;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final noAnim = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (noAnim) {
      _shown = _word.length;
      _subtitleVisible = true;
      _finishTimer = Timer(const Duration(milliseconds: 600), _finish);
      return;
    }
    _letterTimer = Timer.periodic(_letterStep, (timer) {
      if (!mounted) return;
      setState(() {
        if (_shown < _word.length) {
          _shown++;
        } else {
          timer.cancel();
          _subtitleVisible = true;
        }
      });
    });
    _cursorTimer = Timer.periodic(const Duration(milliseconds: 450), (_) {
      if (mounted) setState(() => _cursorOn = !_cursorOn);
    });
    _finishTimer = Timer(_finishAfter, _finish);
  }

  void _finish() {
    if (_finished) return;
    _finished = true;
    widget.onFinished();
  }

  @override
  void dispose() {
    _letterTimer?.cancel();
    _cursorTimer?.cancel();
    _finishTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reveal = _shown / _word.length;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: Stack(
        alignment: Alignment.center,
        children: [
          // Soft aqua glow behind the wordmark (decoration: fades
          // only, no movement); appears with the subtitle.
          AnimatedOpacity(
            opacity: _subtitleVisible ? 1.0 : 0.0,
            duration: const Duration(milliseconds: 350),
            child: Container(
              width: 280,
              height: 280,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    scheme.primary.withValues(alpha: 0.12),
                    scheme.primary.withValues(alpha: 0.0),
                  ],
                ),
              ),
            ),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Handwriting reveal: the whole word is one Text (so the
                // letters join correctly) revealed right-to-left step by step.
                Directionality(
                  textDirection: TextDirection.rtl,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Align(
                        alignment: Alignment.centerRight,
                        widthFactor: reveal == 0 ? 0.001 : reveal,
                        child: Text(
                          _word,
                          style: GoogleFonts.amiri(
                            fontSize: 64,
                            fontWeight: FontWeight.w700,
                            color: scheme.primary,
                            height: 1.4,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      AnimatedOpacity(
                        opacity: _cursorOn && !_subtitleVisible ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 150),
                        child: Container(
                          width: 3,
                          height: 56,
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                AnimatedOpacity(
                  opacity: _subtitleVisible ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 220),
                  child: Column(
                    children: [
                      Text(
                        '3AM3',
                        style:
                            Theme.of(context).textTheme.displayMedium?.copyWith(
                                  color: scheme.primary,
                                  letterSpacing: 8,
                                ),
                        textDirection: TextDirection.ltr,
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
              ],
            ),
          ),
        ],
      ),
    );
  }
}
