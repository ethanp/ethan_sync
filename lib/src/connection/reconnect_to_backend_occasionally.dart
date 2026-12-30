import 'dart:async';

import 'package:ethan_utils/ethan_utils.dart';

const _log = ELogger('SyncSchedule');

/// The connection surface periodic reconnection drives. Implemented by
/// `PowerSyncConnectionController`; kept as a narrow interface so scheduling
/// logic does not depend on the controller's full API.
abstract class PeriodicSyncTarget() {
  /// Lets the connection reconnect again, then rechecks the host and connects.
  Future<void> openSyncWindow();

  /// Disconnects and stops reconnecting until the next [openSyncWindow].
  Future<void> closeSyncWindow();

  /// True while the connection must stay closed (user pause or app in the
  /// background); sync windows neither open nor close then.
  bool get mustStayDisconnected;
  bool get isOnline;
  Stream<void> get downloadCompletedStream;
}

/// Switches a [PeriodicSyncTarget] to periodic sync windows once the initial
/// sync completes.
///
/// After the first download completes it closes the window, then reopens it on
/// a timer for a short window each interval. This batches CRUD uploads and
/// server pulls instead of keeping a permanent connection that round-trips on
/// every local write.
class ReconnectToBackendOccasionally({
  required final PeriodicSyncTarget _target,
  final Duration interval = const Duration(minutes: 1),
  final Duration windowDuration = const Duration(seconds: 10),
}) {
  Timer? _syncWindowTimer;
  Timer? _closeWindowTimer;
  bool _initialSyncDone = false;
  StreamSubscription<void>? _downloadCompletedSubscription;

  void start() {
    _downloadCompletedSubscription = _target.downloadCompletedStream.listen((
      _,
    ) {
      if (_initialSyncDone) return;
      _initialSyncDone = true;
      _schedulePeriodicSync();
    });
  }

  void _schedulePeriodicSync() {
    _log.log('Initial sync done, switching to periodic sync');
    _closeWindowAfterDuration();
    _syncWindowTimer = Timer.periodic(interval, (_) => _openSyncWindow());
  }

  void _closeWindowAfterDuration() {
    _closeWindowTimer?.cancel();
    _closeWindowTimer = Timer(windowDuration, () {
      if (_target.mustStayDisconnected) return;
      _log.log('Disconnected until next sync window');
      unawaited(
        _target.closeSyncWindow().catchError(
          (Object error) => _log.warn('Closing sync window failed: $error'),
        ),
      );
    });
  }

  Future<void> _openSyncWindow() async {
    if (_target.mustStayDisconnected || !_target.isOnline) return;
    _log.log('Opening sync window');
    _closeWindowAfterDuration();
    try {
      await _target.openSyncWindow();
    } catch (error) {
      _log.warn('Opening sync window failed: $error');
    }
  }

  void dispose() {
    _syncWindowTimer?.cancel();
    _closeWindowTimer?.cancel();
    _downloadCompletedSubscription?.cancel();
  }
}
