import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// Calls [onHeld] when three fingers rest on [child] without moving. Three, so
/// a pinch that pauses before it moves is not taken for one.
///
/// Watches pointers instead of joining the gesture arena, where one more
/// contender would make every scroll and drag underneath wait for touch slop.
class const ThreeFingerHold({
  required final VoidCallback onHeld,
  required final Widget child,
}) extends StatefulWidget {
  /// Shorter than [kLongPressTimeout], so a long press underneath never wins.
  static const holdDuration = Duration(milliseconds: 300);

  @override
  State<ThreeFingerHold> createState() => _ThreeFingerHoldState();
}

class _ThreeFingerHoldState() extends State<ThreeFingerHold> {
  final Map<int, Offset> _downPositionByPointer = {};
  bool _anyFingerMoved = false;
  Timer? _holdTimer;

  @override
  void dispose() {
    _holdTimer?.cancel();
    super.dispose();
  }

  void _addFinger(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.touch) return;
    _downPositionByPointer[event.pointer] = event.position;
    _holdTimer?.cancel();
    if (_downPositionByPointer.length != 3 || _anyFingerMoved) return;
    _holdTimer = Timer(ThreeFingerHold.holdDuration, _finishHold);
  }

  void _checkForMovement(PointerMoveEvent event) {
    final Offset? downPosition = _downPositionByPointer[event.pointer];
    if (downPosition == null) return;
    if ((event.position - downPosition).distance <= kTouchSlop) return;
    _anyFingerMoved = true;
    _holdTimer?.cancel();
  }

  void _removeFinger(PointerEvent event) {
    _downPositionByPointer.remove(event.pointer);
    _holdTimer?.cancel();
    if (_downPositionByPointer.isEmpty) _anyFingerMoved = false;
  }

  void _finishHold() {
    // The widgets underneath must not also see three taps when the fingers lift.
    _downPositionByPointer.keys.toList().forEach(
      GestureBinding.instance.cancelPointer,
    );
    widget.onHeld();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _addFinger,
    onPointerMove: _checkForMovement,
    onPointerUp: _removeFinger,
    onPointerCancel: _removeFinger,
    child: widget.child,
  );
}
