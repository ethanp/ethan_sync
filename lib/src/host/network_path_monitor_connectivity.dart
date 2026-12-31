import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

/// Reports when the device's network path changes (Wi-Fi → cellular, VPN up,
/// offline → online), not just online/offline.
///
/// A path change is when the reachable backend host can change: leaving home
/// Wi-Fi kills the LAN host while Tailscale keeps working, yet the device was
/// "online" the whole time.
///
/// In debug builds (notably the iOS Simulator) `connectivity_plus` often
/// wrongly reports "no network", so debug always counts as online and lets
/// real connection attempts decide.
class NetworkPathMonitor() {
  final _connectivity = Connectivity();
  final _pathChangesController = StreamController<void>.broadcast();
  StreamSubscription<List<ConnectivityResult>>? _subscription;
  Set<ConnectivityResult>? _currentPath;

  /// Emits whenever the set of active network interfaces changes.
  Stream<void> get pathChanges => _pathChangesController.stream;

  bool get isOnline =>
      kDebugMode ||
      (_currentPath?.any((interface) => interface != ConnectivityResult.none) ??
          true);

  void startListeningForPathChanges() {
    _subscription = _connectivity.onConnectivityChanged.listen(_recordPath);
    _connectivity.checkConnectivity().then(_recordPath);
  }

  void _recordPath(List<ConnectivityResult> interfaces) {
    final path = interfaces.toSet();
    final previousPath = _currentPath;
    _currentPath = path;
    if (previousPath == null || setEquals(previousPath, path)) return;
    _pathChangesController.add(null);
  }

  void dispose() {
    _subscription?.cancel();
    _pathChangesController.close();
  }
}
