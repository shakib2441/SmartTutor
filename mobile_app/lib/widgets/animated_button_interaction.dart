import 'package:flutter/material.dart';

class AnimatedButtonInteraction extends StatefulWidget {
  const AnimatedButtonInteraction({
    super.key,
    required this.child,
    this.enabled = true,
  });

  final Widget child;
  final bool enabled;

  @override
  State<AnimatedButtonInteraction> createState() =>
      _AnimatedButtonInteractionState();
}

class _AnimatedButtonInteractionState
    extends State<AnimatedButtonInteraction> {
  static const _duration = Duration(milliseconds: 120);
  static const _pressedScale = 0.97;
  bool _pressed = false;

  void _setPressed(bool pressed) {
    if (_pressed == pressed) return;
    setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.of(context).disableAnimations;
    return Listener(
      onPointerDown: widget.enabled ? (_) => _setPressed(true) : null,
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: widget.enabled && !reduceMotion && _pressed
            ? _pressedScale
            : 1,
        duration: reduceMotion ? Duration.zero : _duration,
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}
