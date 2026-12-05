// 3AM3 — entrance + stagger motion primitives (v3.1).
//
// Follows the emil animation skills: entrances ~350ms on the design
// system curve (cubic-bezier(0.2, 0, 0, 1)), fade + slight rise
// (transform + opacity only, never from scale 0), stagger 60–80ms
// between items with the total capped — only the first 8 items are
// staggered, the rest arrive with the last one. Reduced motion
// (MediaQuery.disableAnimations) collapses the choreography: content
// appears together, no movement, no delays.
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Fade + slight rise on first build. One entrance per container:
/// when a panel already animates, its children should already be
/// there — do not nest [EntranceFade] inside another entrance.
class EntranceFade extends StatefulWidget {
  final Widget child;

  /// Delay before the entrance starts (used by [StaggeredList] /
  /// [StaggeredColumn]; normally left at zero for a single element).
  final Duration delay;

  /// Entrance duration; defaults to the design-system entrance
  /// (~350ms). Keep UI motion under ~300–350ms.
  final Duration duration;

  /// Rise distance as a fraction of the child's own height.
  final Offset offset;

  const EntranceFade({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.duration = AppTokens.entrance,
    this.offset = const Offset(0, 0.08),
  });

  @override
  State<EntranceFade> createState() => _EntranceFadeState();
}

class _EntranceFadeState extends State<EntranceFade>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration);
    _opacity = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _ctrl, curve: Curves.easeOut),
    );
    _slide = Tween<Offset>(begin: widget.offset, end: Offset.zero).animate(
      CurvedAnimation(parent: _ctrl, curve: AppTokens.surfaceCurve),
    );
    if (widget.delay == Duration.zero) {
      _ctrl.forward();
    } else {
      Future.delayed(widget.delay, () {
        if (mounted) _ctrl.forward();
      });
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Reduced motion: show the final state immediately.
    if (MediaQuery.of(context).disableAnimations) {
      return widget.child;
    }
    return FadeTransition(
      opacity: _opacity,
      child: SlideTransition(position: _slide, child: widget.child),
    );
  }
}

/// A scrollable list whose children enter one after another with a
/// 60–80ms stagger (first 8 items only; later items arrive with the
/// last staggered one, so long lists never keep the user waiting).
class StaggeredList extends StatelessWidget {
  final List<Widget> children;
  final Duration stagger;
  final EdgeInsetsGeometry? padding;
  final ScrollController? controller;
  final Axis scrollDirection;

  const StaggeredList({
    super.key,
    required this.children,
    this.stagger = AppTokens.staggerStep,
    this.padding,
    this.controller,
    this.scrollDirection = Axis.vertical,
  });

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      controller: controller,
      scrollDirection: scrollDirection,
      padding: padding,
      itemCount: children.length,
      itemBuilder: (context, i) => EntranceFade(
        delay: Duration(
          milliseconds: math.min(i, 7) * stagger.inMilliseconds,
        ),
        child: children[i],
      ),
    );
  }
}

/// A non-scrollable column whose children enter with the same
/// stagger as [StaggeredList]. For content inside an already
/// scrollable parent (e.g. a screen's ListView), prefer wrapping
/// each child in [EntranceFade] directly instead.
class StaggeredColumn extends StatelessWidget {
  final List<Widget> children;
  final Duration stagger;
  final CrossAxisAlignment crossAxisAlignment;
  final MainAxisSize mainAxisSize;

  const StaggeredColumn({
    super.key,
    required this.children,
    this.stagger = AppTokens.staggerStep,
    this.crossAxisAlignment = CrossAxisAlignment.stretch,
    this.mainAxisSize = MainAxisSize.min,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: crossAxisAlignment,
      mainAxisSize: mainAxisSize,
      children: [
        for (var i = 0; i < children.length; i++)
          EntranceFade(
            delay: Duration(
              milliseconds: math.min(i, 7) * stagger.inMilliseconds,
            ),
            child: children[i],
          ),
      ],
    );
  }
}
