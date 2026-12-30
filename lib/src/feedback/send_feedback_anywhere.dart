import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:ethan_utils/ethan_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'feedback_composer.dart';
import 'feedback_markup.dart';
import 'feedback_outbox.dart';
import 'picture_clipboard.dart';
import 'requestable_app.dart';
import 'three_finger_hold.dart';

const _log = ELogger('SendFeedbackAnywhere');

/// Lets the user send feedback from whatever screen they are on: three fingers
/// held on the phone, ⌘⇧F on the Mac. Takes a picture of [routes] first, then
/// opens the composer over them.
///
/// Feedback still waiting from earlier goes out at launch and each time the
/// app comes back to the front.
class const SendFeedbackAnywhere({
  super.key,
  required final String appName,
  required final FeedbackOutbox outbox,

  /// The navigator inside [routes], which shows the composer.
  required final GlobalKey<NavigatorState> navigatorKey,

  /// Whether the composer opens with the screenshot ticked.
  final bool startsWithScreenshot = true,
  required final Widget routes,
}) extends StatefulWidget {
  /// How to open the composer without a button, for the platform this is on.
  static String get gestureCaption =>
      defaultTargetPlatform == TargetPlatform.macOS
      ? '⌘⇧F on any screen'
      : 'Hold three fingers on any screen';

  /// Opens the composer from a button; null in an app without feedback.
  static VoidCallback? composerOpenerOf(BuildContext context) => context
      .findAncestorStateOfType<_SendFeedbackAnywhereState>()
      ?._captureAndCompose;

  /// Opens the composer to ask for a new feature of any of the given apps, to be
  /// designed first, with pictures pasted from [clipboard]; null in an app
  /// without feedback.
  static void Function(
    List<RequestableApp> apps, {
    required PictureClipboard clipboard,
  })?
  designRequesterOf(BuildContext context) => context
      .findAncestorStateOfType<_SendFeedbackAnywhereState>()
      ?._composeDesignRequest;

  /// Where to send more about earlier feedback; null in an app without
  /// feedback.
  static FeedbackOutbox? outboxOf(BuildContext context) => context
      .findAncestorStateOfType<_SendFeedbackAnywhereState>()
      ?.widget
      .outbox;

  @override
  State<SendFeedbackAnywhere> createState() => _SendFeedbackAnywhereState();
}

class _SendFeedbackAnywhereState() extends State<SendFeedbackAnywhere> {
  final _screenshotBoundary = GlobalKey();
  late final AppLifecycleListener _lifecycle;
  bool _isComposing = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _deliverWaiting);
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      // Early, so a screen with its own F shortcut does not also act on it.
      FocusManager.instance.addEarlyKeyEventHandler(_composeOnShortcut);
    }
    _deliverWaiting();
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_composeOnShortcut);
    _lifecycle.dispose();
    super.dispose();
  }

  void _deliverWaiting() => unawaited(widget.outbox.deliverWaiting());

  KeyEventResult _composeOnShortcut(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.keyF ||
        !HardwareKeyboard.instance.isMetaPressed ||
        !HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) unawaited(_captureAndCompose());
    return KeyEventResult.handled;
  }

  Future<void> _captureAndCompose() => _compose(screenshotOf: _captureRoutes);

  Future<void> _composeDesignRequest(
    List<RequestableApp> apps, {
    required PictureClipboard clipboard,
  }) => _compose(requestableApps: apps, clipboard: clipboard);

  Future<void> _compose({
    Future<FeedbackScreenshot?> Function()? screenshotOf,
    List<RequestableApp>? requestableApps,
    PictureClipboard? clipboard,
  }) async {
    if (_isComposing) return;
    _isComposing = true;
    try {
      final FeedbackScreenshot? screenshot = await screenshotOf?.call();
      final BuildContext? navigatorContext = widget.navigatorKey.currentContext;
      if (navigatorContext == null || !navigatorContext.mounted) return;
      await showDialog<void>(
        context: navigatorContext,
        // A stray click must not throw away what was typed.
        barrierDismissible: false,
        builder: (_) => FeedbackComposer(
          appName: widget.appName,
          outbox: widget.outbox,
          screenshot: screenshot,
          startsWithScreenshot: widget.startsWithScreenshot,
          requestableApps: requestableApps,
          clipboard: clipboard,
        ),
      );
    } finally {
      _isComposing = false;
    }
  }

  /// Null when the screen cannot be drawn to an image; the message can still
  /// be sent.
  Future<FeedbackScreenshot?> _captureRoutes() async {
    try {
      final boundary =
          _screenshotBoundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final ui.Image image = await boundary.toImage(
        pixelRatio: math.min(
          MediaQuery.devicePixelRatioOf(context),
          FeedbackScreenshot.longestSide / boundary.size.longestSide,
        ),
      );
      final ByteData? png = await image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      final screenshot = FeedbackScreenshot(
        png: png!.buffer.asUint8List(),
        screenSize: boundary.size,
        pixelSize: Size(image.width.toDouble(), image.height.toDouble()),
      );
      image.dispose();
      return screenshot;
    } catch (error, stackTrace) {
      _log.warn('Could not take a screenshot', error, stackTrace);
      return null;
    }
  }

  @override
  Widget build(BuildContext context) => ThreeFingerHold(
    onHeld: _captureAndCompose,
    child: RepaintBoundary(key: _screenshotBoundary, child: widget.routes),
  );
}
