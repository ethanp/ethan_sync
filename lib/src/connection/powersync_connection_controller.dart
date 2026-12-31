import 'dart:async';

import 'package:clock/clock.dart';
import 'package:ethan_utils/headless.dart';
import 'package:powersync_core/powersync_core.dart';

import '../config/sync_config.dart';
import '../database/powersync_database_manager.dart';
import '../host/backend_host_resolver.dart';
import '../host/network_path_monitor.dart';
import 'disconnected_reconnect_scheduler.dart';
import 'reconnect_to_backend_occasionally.dart';

const _log = ELogger('PowerSyncConnection');

/// [PowerSyncConnectionController.syncNow] found no backend host answering.
class const NoReachableBackendHost() implements Exception {
  @override
  String toString() => 'No backend host is reachable';
}

/// Orchestrates the backend connection lifecycle on top of a
/// [PowerSyncDatabaseManager].
///
/// Hides initial-connect timing, network-change host rechecks, optional
/// periodic sync windows, idle-disconnected backoff reconnect, pause/resume,
/// and error tracking behind a small surface. The connector is rebuilt for each
/// connect via [connectorFactory] so a host change is picked up without tearing
/// down the database.
///
/// Periodic sync is off with [ConnectionSettings.alwaysOn], the default: the
/// connection then stays open instead of closing between sync windows.
class PowerSyncConnectionController({
  required final PowerSyncDatabaseManager _database,
  required final NetworkPathMonitor _networkPath,
  required final PowerSyncBackendConnector Function() _connectorFactory,

  /// Re-probes host candidates. Runs before every resume, network-change,
  /// periodic, and backoff connect so a host that died while the app was away
  /// (home LAN at the gym) is never reused blindly.
  required final Future<HostProbeOutcome> Function() _recheckBackendHost,
  final ConnectionSettings _connectionSettings =
      const ConnectionSettings.alwaysOn(),

  /// Called for *real* sync errors surfaced by the uploader (see
  /// [reportSyncError]). Distinct from [errorStream], which broadcasts the same
  /// messages to multiple listeners.
  final void Function(String message)? onError,
}) implements PeriodicSyncTarget {
  final _errorController = StreamController<String>.broadcast();
  final _betweenSyncWindowsController = StreamController<bool>.broadcast();
  bool _isBetweenSyncWindows = false;
  StreamSubscription<SyncStatus>? _statusSubscription;
  StreamSubscription<void>? _networkPathSubscription;
  ReconnectToBackendOccasionally? _periodicReconnect;
  DisconnectedReconnectScheduler? _disconnectedReconnect;

  final _pausedController = StreamController<bool>.broadcast();
  bool _isPaused = false;

  /// When the current stretch of trying without a connection began. Null
  /// while connected.
  DateTime? _disconnectedSince = clock.now();

  /// Set by [disconnectForBackground] until [connectAfterResume].
  bool _isBackgrounded = false;
  String? _lastError;
  bool _started = false;

  /// Serializes [connect] so overlapping disconnect+connect cannot race
  /// PowerSync's isolate SharedMutex (TimeoutException after retryDelay).
  Future<void> _serializedConnect = Future<void>.value();

  /// [connect] calls queued or running. PowerSync only reports `connecting`
  /// after its connect returns, so status alone cannot tell backoff that a
  /// connect just started.
  int _connectsInFlight = 0;

  /// The probe-then-connect that concurrent [recheckHostThenConnect] callers
  /// join. Each [connect] tears down the previous sync isolate, and a torn-down
  /// isolate keeps PowerSync's sync lock until it exits, so a burst of
  /// independent connects at launch left the last one waiting ~30s.
  Future<void>? _recheckThenConnectInFlight;

  Future<void>? _syncNowInFlight;

  /// Begins lifecycle management: listens for network changes, clears errors on
  /// successful sync, starts periodic sync windows if enabled, and triggers the
  /// initial connect per [ConnectionSettings.initialConnect]. Idempotent.
  void start() {
    if (_started) return;
    _started = true;

    _statusSubscription = statusStream.listen((status) {
      _disconnectedSince = status.connected
          ? null
          : _disconnectedSince ?? clock.now();
      if (status.connected && (status.downloading || status.uploading)) {
        _lastError = null;
      }
    });

    if (_connectionSettings.recheckHostOnNetworkChange) {
      _networkPath.startListeningForPathChanges();
      _networkPathSubscription = _networkPath.pathChanges.listen((_) {
        _setBetweenSyncWindows(false);
        if (!_networkPath.isOnline || mustStayDisconnected) return;
        unawaited(
          recheckHostThenConnect('network changed').catchError(
            (Object error) =>
                _log.warn('Reconnect after network change failed: $error'),
          ),
        );
      });
    }

    if (_connectionSettings.periodicReconnect) {
      _periodicReconnect = ReconnectToBackendOccasionally(target: this)
        ..start();
    }

    if (_connectionSettings.reconnectBackoff) {
      _disconnectedReconnect = DisconnectedReconnectScheduler(
        connect: connect,
        disconnect: disconnect,
        statusStream: statusStream,
        currentStatus: () => currentStatus,
        recheckHostThenShouldConnect: () async =>
            (await _recheckBackendHost()).stayedOnReachableHost,
        isOtherConnectInFlight: () =>
            _recheckThenConnectInFlight != null || _connectsInFlight > 0,
        initialDelay: _connectionSettings.reconnectInitialDelay,
        maxDelay: _connectionSettings.reconnectMaxDelay,
        connectingTimeout: _connectionSettings.connectingTimeout,
      )..start();
    }

    _connectionSettings.initialConnect.scheduleInitialConnect(
      recheckHostThenConnect,
    );
  }

  /// Connects to the current host without re-probing. Prefer
  /// [recheckHostThenConnect] unless the host was just chosen.
  ///
  /// Every reconnect path (launch, resume, network or host change, backoff,
  /// sync window, sync now) ends here, so this is where
  /// [mustStayDisconnected] is enforced: a connect requested or still queued
  /// while it holds does nothing.
  Future<void> connect(String reason) {
    _connectsInFlight++;
    final scheduled = _serializedConnect
        .catchError((_) {})
        .then((_) => _abortHungHandshakeThenConnect(reason))
        .whenComplete(() => _connectsInFlight--);
    _serializedConnect = scheduled;
    return scheduled;
  }

  Future<void> _abortHungHandshakeThenConnect(String reason) async {
    if (mustStayDisconnected) {
      _log.fine('Connect ($reason): skipped while paused or backgrounded');
      return;
    }
    _lastError = null;
    _setBetweenSyncWindows(false);
    final stopwatch = Stopwatch()..start();
    // Abort any in-flight TCP/WebSocket to a dead host (OS timeouts are 30–75s).
    // PowerSync's connect() alone does not cancel a hung handshake promptly.
    await _database.disconnect();
    final disconnectMs = stopwatch.elapsedMilliseconds;
    await _database.connect(
      _connectorFactory(),
      retryDelay: _connectionSettings.retryDelay,
    );
    _log.log(
      'Connect ($reason): disconnect took ${disconnectMs}ms, '
      'connect started after ${stopwatch.elapsedMilliseconds}ms',
    );
    // A pause or background that landed mid-connect disconnected without
    // waiting for this queue, so PowerSync may have opened the stream after
    // that disconnect ran.
    if (!mustStayDisconnected) return;
    _log.log('Connect ($reason): paused or backgrounded meanwhile; closing');
    await _database.disconnect();
  }

  Future<void> disconnect() => _database.disconnect();

  /// Syncs immediately, whatever the periodic schedule says: reconnects, then
  /// completes once every queued local change is uploaded and a fresh
  /// download checkpoint has been applied. Clears a user [pause]. Callers that
  /// join a sync already running share its result.
  ///
  /// Periodic sync windows do not close the connection while this runs.
  /// Throws [NoReachableBackendHost] when no backend host answers and [TimeoutException]
  /// when the sync does not settle within [timeout] (e.g. uploads failing).
  Future<void> syncNow({Duration timeout = const Duration(minutes: 2)}) {
    return _syncNowInFlight ??= _syncUntilSettled(timeout)
        .whenComplete(() => _syncNowInFlight = null);
  }

  Future<void> _syncUntilSettled(Duration timeout) async {
    resume();
    final DateTime startedAt = DateTime.now();
    final HostProbeOutcome hostProbe = await _recheckBackendHost();
    if (!hostProbe.anyHostReachable) {
      throw const NoReachableBackendHost();
    }
    // Reconnect even when already connected: a fresh connection guarantees a
    // new checkpoint (and so a new lastSyncedAt) that proves the sync is
    // current.
    await connect('sync now');
    await statusStream
        .asyncMap(
          (status) async =>
              status.connected &&
              !status.uploading &&
              !status.downloading &&
              (status.lastSyncedAt?.isAfter(startedAt) ?? false) &&
              await _pendingUploadCount() == 0,
        )
        .firstWhere((isSettled) => isSettled)
        .timeout(timeout);
  }

  Future<int> _pendingUploadCount() async {
    final row = await _database.database.get(
      'SELECT COUNT(*) AS cnt FROM ps_crud',
    );
    return row['cnt'] as int;
  }

  /// Disconnected backoff stays paused between sync windows; otherwise it
  /// treats the window's disconnect as a dropped connection and reconnects.
  @override
  Future<void> openSyncWindow() async {
    _setBetweenSyncWindows(false);
    _disconnectedReconnect?.resume();
    await recheckHostThenConnect('periodic sync');
  }

  @override
  Future<void> closeSyncWindow() async {
    if (_syncNowInFlight != null) return;
    _disconnectedReconnect?.pause();
    await disconnect();
    _setBetweenSyncWindows(true);
  }

  void _setBetweenSyncWindows(bool isBetweenSyncWindows) {
    if (_isBetweenSyncWindows == isBetweenSyncWindows) return;
    _isBetweenSyncWindows = isBetweenSyncWindows;
    _betweenSyncWindowsController.add(isBetweenSyncWindows);
  }

  /// Re-probes hosts, then connects when still offline and the current host
  /// answered. A host switch is left to the host-change listener; no reachable
  /// host is left to the disconnected backoff.
  Future<void> recheckHostThenConnect(String reason) {
    final Future<void>? inFlight = _recheckThenConnectInFlight;
    if (inFlight != null) {
      _log.fine('Recheck ($reason): joining one already in flight');
      return inFlight;
    }
    return _recheckThenConnectInFlight = _recheckThenConnectIfIdle(reason)
        .whenComplete(() => _recheckThenConnectInFlight = null);
  }

  Future<void> _recheckThenConnectIfIdle(String reason) async {
    final HostProbeOutcome hostProbe = await _recheckBackendHost();
    if (mustStayDisconnected || isConnected || currentStatus.connecting) {
      _log.fine(
        'Recheck ($reason): paused, backgrounded, or already connecting',
      );
      return;
    }
    if (!hostProbe.stayedOnReachableHost) {
      _log.log(
        'Recheck ($reason): ${hostProbe.hostChanged ? 'host changed' : 'no reachable host'}; not connecting here',
      );
      return;
    }
    await connect(reason);
  }

  /// Records a real sync error and broadcasts it. Wired to the uploader's
  /// `onError` by the connector factory.
  void reportSyncError(String message) {
    _lastError = message;
    _errorController.add(message);
    onError?.call(message);
  }

  /// Disconnects and stops retrying until [resume].
  Future<void> pause() async {
    if (_isPaused) return;
    _isPaused = true;
    _pausedController.add(true);
    _setBetweenSyncWindows(false);
    _disconnectedReconnect?.pause();
    await disconnect();
  }

  /// Re-enables retries and network-change reconnection.
  void resume() {
    if (!_isPaused) return;
    _isPaused = false;
    _disconnectedSince = clock.now();
    _pausedController.add(false);
    if (!_isBackgrounded) _disconnectedReconnect?.resume();
  }

  /// Closes the sync stream and keeps it closed until [connectAfterResume],
  /// including against a connect already queued or in flight. A request left
  /// half-sent when iOS suspends the app is answered with a 408 by the time
  /// the app resumes.
  Future<void> disconnectForBackground() async {
    _isBackgrounded = true;
    _disconnectedReconnect?.pause();
    await disconnect();
  }

  /// Reopens the stream after [disconnectForBackground], unless the user
  /// [pause]d sync.
  Future<void> connectAfterResume() async {
    _isBackgrounded = false;
    if (_isPaused) return;
    if (!isConnected) _disconnectedSince = clock.now();
    _setBetweenSyncWindows(false);
    _disconnectedReconnect?.resume();
    await recheckHostThenConnect('app resumed');
  }

  /// Whether the user [pause]d sync. Backgrounding does not count.
  bool get isPaused => _isPaused;

  Stream<bool> get pausedChanges => _pausedController.stream;

  /// When this controller last began trying to connect without success; null
  /// while connected. Time spent paused or in the background does not count.
  DateTime? get disconnectedSince => _disconnectedSince;

  /// True while the user [pause]d sync or the app is in the background.
  @override
  bool get mustStayDisconnected => _isPaused || _isBackgrounded;

  @override
  bool get isOnline => _networkPath.isOnline;

  bool get isConnected => _database.currentStatus.connected;

  @override
  Stream<void> get downloadCompletedStream => _database.downloadCompletedStream;

  Stream<SyncStatus> get statusStream => _database.statusStream;

  SyncStatus get currentStatus => _database.currentStatus;

  /// True while periodic sync deliberately holds the connection closed until
  /// the next sync window. Cleared as soon as anything reconnects, pauses, or
  /// the network path changes, so a real outage never reads as resting.
  bool get isBetweenSyncWindows => _isBetweenSyncWindows;

  Stream<bool> get betweenSyncWindowsChanges =>
      _betweenSyncWindowsController.stream;

  /// Broadcasts real sync errors as they occur.
  Stream<String> get errorStream => _errorController.stream;

  String? get errorMessage => _lastError;

  void dispose() {
    _statusSubscription?.cancel();
    _networkPathSubscription?.cancel();
    _periodicReconnect?.dispose();
    _disconnectedReconnect?.dispose();
    _errorController.close();
    _betweenSyncWindowsController.close();
    _pausedController.close();
  }
}
