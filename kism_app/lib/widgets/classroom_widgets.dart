// 3AM3 — shared «3AM3 Aqua» widgets (v3.1).
// White/black + aqua cards radius 12 + 1px outline-variant border +
// soft aqua-tinted shadow; buttons/fields radius 8; pills full
// radius; 120ms state changes / 220ms entrances / ~350ms list
// entrances. Press feedback: aqua InkWell splash + 0.98 scale.
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// A classroom card: surface-lowest background, radius 12, 1px
/// outline-variant border, soft shadow. Optional tap with 120ms press.
class ClassroomCard extends StatefulWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? color;

  const ClassroomCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
    this.color,
  });

  @override
  State<ClassroomCard> createState() => _ClassroomCardState();
}

class _ClassroomCardState extends State<ClassroomCard> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final decoration = BoxDecoration(
      color: widget.color ?? scheme.surfaceContainerLowest,
      borderRadius: BorderRadius.circular(AppTokens.radiusCard),
      border: Border.all(color: scheme.outlineVariant, width: 1),
      boxShadow: AppTokens.cardShadow(scheme),
    );
    final content = Container(
      padding: widget.padding,
      decoration: decoration,
      child: widget.child,
    );
    if (widget.onTap == null) return content;
    // InkWell gives the aqua splash; AnimatedScale gives the 0.98
    // press. Both are transform/opacity-only feedback, 120ms.
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(AppTokens.radiusCard),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        splashColor: scheme.primary.withValues(alpha: 0.10),
        highlightColor: scheme.primary.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(AppTokens.radiusCard),
        child: AnimatedScale(
          scale: _pressed ? 0.98 : 1.0,
          duration: AppTokens.stateChange,
          curve: Curves.easeOut,
          child: content,
        ),
      ),
    );
  }
}

/// Primary button: deep aqua fill, radius 8, icon + label.
class PrimaryButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool isLoading;
  final double height;

  const PrimaryButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.isLoading = false,
    this.height = 52,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null && !isLoading;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: enabled ? onPressed : null,
        style: FilledButton.styleFrom(
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          disabledBackgroundColor: scheme.primary.withValues(alpha: 0.45),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusButton),
          ),
        ),
        icon: isLoading
            ? SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: scheme.onPrimary,
                ),
              )
            : (icon != null ? Icon(icon, size: 20) : const SizedBox.shrink()),
        label: Text(label),
      ),
    );
  }
}

/// Secondary button: bright aqua fill, radius 8, icon + label.
class SecondaryButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool isLoading;
  final double height;

  const SecondaryButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.isLoading = false,
    this.height = 52,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null && !isLoading;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: enabled ? onPressed : null,
        style: FilledButton.styleFrom(
          backgroundColor: scheme.secondary,
          foregroundColor: scheme.onSecondary,
          disabledBackgroundColor: scheme.secondary.withValues(alpha: 0.45),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusButton),
          ),
        ),
        icon: isLoading
            ? SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: scheme.onSecondary,
                ),
              )
            : (icon != null ? Icon(icon, size: 20) : const SizedBox.shrink()),
        label: Text(label),
      ),
    );
  }
}

/// Small tonal button for use inside cards / list rows.
class MiniButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final Color? color;

  const MiniButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = color ?? scheme.secondary;
    return FilledButton.tonalIcon(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: c.withValues(alpha: 0.14),
        foregroundColor: c,
        minimumSize: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusField),
        ),
      ),
      icon: icon != null ? Icon(icon, size: 18) : const SizedBox.shrink(),
      label: Text(label),
    );
  }
}

/// Filter / status pill chip (full pill radius).
class PillChip extends StatelessWidget {
  final String label;
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final Color? color;

  const PillChip({
    super.key,
    required this.label,
    this.selected = false,
    this.onSelected,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = color ?? scheme.primary;
    final bg = selected ? c : scheme.surfaceContainerLowest;
    final fg = selected ? scheme.onPrimary : scheme.onSurface;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: onSelected,
      backgroundColor: bg,
      selectedColor: c,
      labelStyle: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: selected ? scheme.onPrimary : fg,
          ),
      side: BorderSide(
        color: selected ? c : scheme.outlineVariant,
        width: 1,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusChip),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    );
  }
}

/// Role pill: colored dot + role label (التلميذ / الأستاذ / الأدمن).
class RolePill extends StatelessWidget {
  final String role;

  const RolePill({super.key, required this.role});

  static String roleLabel(String role) {
    switch (role) {
      case 'teacher':
        return 'الأستاذ';
      case 'admin':
        return 'الأدمن';
      default:
        return 'التلميذ';
    }
  }

  static Color roleColor(String role, ColorScheme scheme) {
    switch (role) {
      case 'teacher':
        return scheme.secondary;
      case 'admin':
        return scheme.tertiary;
      default:
        return scheme.primary;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = roleColor(role, scheme);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppTokens.radiusChip),
        border: Border.all(color: c.withValues(alpha: 0.4), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: c, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            roleLabel(role),
            style: Theme.of(context)
                .textTheme
                .labelSmall
                ?.copyWith(color: c, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

/// Section title row with an optional trailing action.
class SectionHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? action;

  const SectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: textTheme.titleMedium),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle!,
                  style: textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (action != null) action!,
      ],
    );
  }
}

/// Circular score ring for grades (score / max with mono number in
/// the middle, as in the student mockup).
class ScoreRing extends StatelessWidget {
  final double score;
  final double maxScore;

  const ScoreRing({
    super.key,
    required this.score,
    required this.maxScore,
  });

  @override
  Widget build(BuildContext context) {
    final ratio = (score / (maxScore == 0 ? 20 : maxScore)).clamp(0.0, 1.0);
    final scheme = Theme.of(context).colorScheme;
    final color = AppTokens.scoreColor(ratio, scheme.brightness);
    return SizedBox(
      width: 64,
      height: 64,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            width: 64,
            height: 64,
            child: CircularProgressIndicator(
              value: ratio,
              strokeWidth: 6,
              color: color,
              backgroundColor: scheme.outlineVariant,
            ),
          ),
          Text(
            score % 1 == 0 ? score.toInt().toString() : score.toString(),
            style: AppTheme.monoMetric(color),
            textDirection: TextDirection.ltr,
          ),
        ],
      ),
    );
  }
}

/// Avatar bubble: circle with the first letter(s) of the name,
/// aqua fill (secondary for teachers in lists via [color]).
class AvatarBubble extends StatelessWidget {
  final String name;
  final double size;
  final Color? color;

  const AvatarBubble(
      {super.key, required this.name, this.size = 48, this.color});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final initials = name.trim().isEmpty
        ? '?'
        : name
            .trim()
            .split(RegExp(r'\s+'))
            .take(2)
            .map((w) => w.isNotEmpty ? w[0] : '')
            .join();
    final bg = color ?? scheme.primary;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        shape: BoxShape.circle,
      ),
      child: Text(
        initials,
        style: TextStyle(
          color: scheme.onPrimary,
          fontWeight: FontWeight.w800,
          fontSize: size * 0.36,
        ),
      ),
    );
  }
}

/// Staggered entrance: fades + slides in with a per-index delay (220ms).
class Entrance extends StatefulWidget {
  final Widget child;
  final int index;
  final int delayMs;

  const Entrance({
    super.key,
    required this.child,
    this.index = 0,
    this.delayMs = 55,
  });

  @override
  State<Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<Entrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: AppTokens.surfaceEnter,
    );
    _opacity = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _ctrl, curve: Curves.easeOut),
    );
    _slide = Tween<Offset>(
      begin: const Offset(0, 0.12),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(parent: _ctrl, curve: AppTokens.surfaceCurve),
    );
    final delay = Duration(milliseconds: widget.index * widget.delayMs);
    Future.delayed(delay, () {
      if (mounted) _ctrl.forward();
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Respect reduced-motion: show content immediately, no stagger.
    if (MediaQuery.of(context).disableAnimations) {
      return widget.child;
    }
    return FadeTransition(
      opacity: _opacity,
      child: SlideTransition(position: _slide, child: widget.child),
    );
  }
}

/// Toast: dark inverse-surface pill with an icon + message,
/// as in the login mockup's role toast.
class ClassroomToast {
  ClassroomToast._();

  static void show(
    BuildContext context,
    String message, {
    IconData icon = Icons.check_circle_rounded,
    bool isError = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              icon,
              size: 18,
              color: isError ? scheme.error : scheme.inversePrimary,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(message)),
          ],
        ),
        backgroundColor: scheme.inverseSurface,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusCard),
        ),
      ),
    );
  }
}

/// Empty state: icon tile + title + subtitle inside a classroom card.
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;

  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ClassroomCard(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppTokens.radiusCard),
            ),
            child: Icon(icon, size: 30, color: scheme.primary),
          ),
          const SizedBox(height: 14),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle!,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
            ),
          ],
        ],
      ),
    );
  }
}

/// App logo tile (PNG asset) + optional 3AM3 wordmark.
/// The wordmark is real text — the logo image itself contains no text.
class AppLogo extends StatelessWidget {
  final double size;
  final bool showWordmark;

  const AppLogo({super.key, this.size = 96, this.showWordmark = true});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(size * 0.28),
            border: Border.all(color: scheme.outlineVariant, width: 1),
            boxShadow: AppTokens.cardShadow(scheme),
          ),
          clipBehavior: Clip.antiAlias,
          child: Image.asset(
            'assets/icon/app_icon.png',
            width: size,
            height: size,
            fit: BoxFit.cover,
          ),
        ),
        if (showWordmark) ...[
          SizedBox(height: size * 0.14),
          Text(
            '3AM3',
            style: AppTheme.monoMetric(scheme.primary).copyWith(
              fontSize: 24,
              letterSpacing: 4,
            ),
            textDirection: TextDirection.ltr,
          ),
          Text(
            'تسيير القسم',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
          ),
        ],
      ],
    );
  }
}

/// Google «G» mark drawn with vector paths in the four official brand
/// colors (blue #4285F4, red #EA4335, yellow #FBBC05, green #34A853).
/// Used for the «المتابعة عبر Google» button. This is a vector drawing,
/// not a text letter: the official G logo PNG asset could not be
/// generated in this stage, so Stage 2 may drop in `assets/icon/
/// google_g.png` and replace this widget with an Image.asset.
class GoogleGIcon extends StatelessWidget {
  final double size;

  const GoogleGIcon({super.key, this.size = 20});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _GoogleGPainter()),
    );
  }
}

class _GoogleGPainter extends CustomPainter {
  static const _blue = Color(0xFF4285F4);
  static const _red = Color(0xFFEA4335);
  static const _yellow = Color(0xFFFBBC05);
  static const _green = Color(0xFF34A853);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final stroke = w * 0.17;
    final center = Offset(w / 2, w / 2);
    final radius = w / 2 - stroke / 2;

    // Blue arc: from ~-35° around the left to ~225° (top-right gap).
    final bluePaint = Paint()
      ..color = _blue
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      math.pi * 0.78,
      math.pi * 1.55,
      false,
      bluePaint,
    );
    // Red arc: top-right segment.
    final redPaint = Paint()
      ..color = _red
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi * 0.32,
      math.pi * 0.42,
      false,
      redPaint,
    );
    // Yellow arc: bottom-right segment.
    final yellowPaint = Paint()
      ..color = _yellow
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      math.pi * 0.10,
      math.pi * 0.38,
      false,
      yellowPaint,
    );
    // Green horizontal bar: from center to the right edge.
    final greenPaint = Paint()
      ..color = _green
      ..style = PaintingStyle.fill;
    final barH = stroke * 0.98;
    canvas.drawRect(
      Rect.fromLTWH(center.dx - stroke * 0.1, center.dy - barH / 2,
          w / 2 - stroke * 0.1, barH),
      greenPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
