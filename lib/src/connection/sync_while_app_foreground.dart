import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:ethan_utils/ethan_utils.dart';
import 'package:flutter/widgets.dart';

const _log = ELogger('SyncWhileAppForeground');

/// Closes the sync stream when the app is backgrounded so a dead socket is
/// not read on the next foreground, and syncs once more before the app quits.
///
/// Only [AppLifecycleState.paused] counts as backgrounded. A macOS window that
/// is hidden or occluded reports `hidden` but keeps running, so treating that
/// as background churned disconnect/connect on every window switch.
///
/// Each transition is handed over at once, never queued behind the previous
/// one: a resume still probing hosts must not delay the background disconnect
/// past iOS suspending the app. The controller orders a background against a
/// connect already in flight.
class SyncWhileAppForeground({
  required final Future<void> Function() onAppBackgrounded,
  required final Future<void> Function() onAppForegrounded,

  /// Runs when the OS asks the app to quit (macOS window close or Cmd-Q); the
  /// quit waits for it. A failure is logged and the app quits anyway.
  required final Future<void> Function() onAppExitRequested,
}) with WidgetsBindingObserver {
  bool _observing = false;
  bool _backgrounded = false;

  void start() {
    if (_observing) return;
    _observing = true;
    WidgetsBinding.instance.addObserver(this);
  }

  void dispose() {
    if (!_observing) return;
    _observing = false;
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        unawaited(_foreground());
      case AppLifecycleState.paused:
        unawaited(_background());
      case AppLifecycleState.hidden:
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    try {
      await onAppExitRequested();
    } catch (error) {
      _log.warn('Could not sync before quitting: $error');
    }
    return AppExitResponse.exit;
  }

  Future<void> _background() async {
    if (_backgrounded) return;
    _backgrounded = true;
    try {
      await onAppBackgrounded();
    } catch (error) {
      _log.warn('Could not disconnect sync when backgrounded: $error');
    }
  }

  Future<void> _foreground() async {
    if (!_backgrounded) return;
    _backgrounded = false;
    try {
      await onAppForegrounded();
    } catch (error) {
      _log.warn('Could not reconnect sync when foregrounded: $error');
    }
  }
}
