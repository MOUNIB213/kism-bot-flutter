// 3AM3 — reusable animated success overlay (v3.1).
//
// Same pattern as the ENT clinic app's SuccessOverlay: an expanding
// ring, a circle that scales in, and a checkmark drawn progressively,
// then auto-dismiss after ~1600ms. Aqua on white (light) / black
// (dark), following the current theme. Any screen can call
// `showSuccessOverlay(context, message: '...')` after a
// save / approve / upload / download / notify success.
//
// Motion (one 700ms controller, transform + opacity only):
//   ring   0–70%   scale 0.9 → 1.5, opacity 1 → 0
//   circle 0–35%   scale 0.9 → 1.0, easeOutBack (never from scale 0)
//   check  35–90%  drawn progressively, ease-out
// Reduced motion (MediaQuery.disableAnimations): the final state is
// shown immediately, still auto-dismissing after ~1600ms.
import 'dart:async';

import 'package:flutter/material.dart';

/// Shows the success overlay above the current screen. The overlay
/// is not dismissible by tapping the barrier; it dismisses itself
/// after ~1600ms. Returns when the overlay is gone.
Future<void> showSuccessOverlay(
  BuildContext context, {
  String message = 'تم بنجاح',
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.black.withValues(alpha: 0.45),
    builder: (_) => SuccessOverlay(message: message),
  );
}

/// Centered success card: expanding aqua ring, scaling circle,
/// progressively drawn checkmark, message underneath.
class SuccessOverlay extends StatefulWidget {
  final String message;

  /// How long the overlay stays on screen before auto-dismissing.
  final Duration visibleDuration;

  const SuccessOverlay({
    super.key,
    this.message = 'تم بنجاح',
    this.visibleDuration = const Duration(milliseconds: 1600),
  });

  @override
  State<SuccessOverlay> createState() => _SuccessOverlayState();
}

class _SuccessOverlayState extends State<SuccessOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _ringScale;
  late final Animation<double> _ringOpacity;
  late final Animation<double> _circleScale;
  late final Animation<double> _checkProgress;
  Timer? _dismissTimer;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _ringScale = Tween<double>(begin: 0.9, end: 1.5).animate(
      CurvedAnimation(
        parent: _ctrl,
        curve: const Interval(0.0, 0.7, curve: Curves.easeOut),
      ),
    );
    _ringOpacity = Tween<double>(begin: 0.9, end: 0.0).animate(
      CurvedAnimation(
        parent: _ctrl,
        curve: const Interval(0.0, 0.7, curve: Curves.easeOut),
      ),
    );
    _circleScale = Tween<double>(begin: 0.9, end: 1.0).animate(
      CurvedAnimation(
        parent: _ctrl,
        curve: const Interval(0.0, 0.35, curve: Curves.easeOutBack),
      ),
    );
    _checkProgress = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _ctrl,
        curve: const Interval(0.35, 0.9, curve: Curves.easeOut),
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final noAnim = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (noAnim) {
      _ctrl.value = 1.0;
    } else {
      _ctrl.forward();
    }
    _dismissTimer = Timer(widget.visibleDuration, _dismiss);
  }

  void _dismiss() {
    if (!mounted) return;
    // Only pop if this overlay is still the top route — never pop a
    // screen the user navigated to in the meantime, and never pop
    // the root route when the widget is used without a dialog.
    final route = ModalRoute.of(context);
    if (route != null &&
        route.isCurrent &&
        Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    _dismissTimer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const size = 96.0;
    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 220,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: scheme.outlineVariant, width: 1),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.25),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: size,
                height: size,
                child: AnimatedBuilder(
                  animation: _ctrl,
                  builder: (context, _) {
                    return Stack(
                      alignment: Alignment.center,
                      children: [
                        // Expanding ring.
                        Opacity(
                          opacity: _ringOpacity.value,
                          child: Transform.scale(
                            scale: _ringScale.value,
                            child: Container(
                              width: size * 0.78,
                              height: size * 0.78,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: scheme.primary,
                                  width: 2.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                        // Circle that scales in.
                        Transform.scale(
                          scale: _circleScale.value,
                          child: Container(
                            width: size * 0.78,
                            height: size * 0.78,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: scheme.primary,
                            ),
                            child: CustomPaint(
                              painter: _CheckPainter(
                                progress: _checkProgress.value,
                                color: scheme.onPrimary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              const SizedBox(height: 16),
              Text(
                widget.message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Draws a checkmark progressively: first stroke 0–50% of the
/// progress, second stroke 50–100%.
class _CheckPainter extends CustomPainter {
  final double progress;
  final Color color;

  _CheckPainter({required this.progress, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.09
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final p1 = Offset(size.width * 0.24, size.height * 0.52);
    final p2 = Offset(size.width * 0.44, size.height * 0.72);
    final p3 = Offset(size.width * 0.78, size.height * 0.32);
    if (progress <= 0) return;
    if (progress < 0.5) {
      final t = progress / 0.5;
      canvas.drawLine(
        p1,
        Offset(
          p1.dx + (p2.dx - p1.dx) * t,
          p1.dy + (p2.dy - p1.dy) * t,
        ),
        paint,
      );
    } else {
      canvas.drawLine(p1, p2, paint);
      final t = (progress - 0.5) / 0.5;
      canvas.drawLine(
        p2,
        Offset(
          p2.dx + (p3.dx - p2.dx) * t,
          p2.dy + (p3.dy - p2.dy) * t,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CheckPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}
