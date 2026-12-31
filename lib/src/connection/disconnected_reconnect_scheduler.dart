import 'dart:async';
import 'dart:math' as math;

import 'package:ethan_utils/headless.dart';
import 'package:powersync_core/powersync_core.dart';

const _log = ELogger('DisconnectedReconnect');

/// Drives reconnect attempts while PowerSync is disconnected, with exponential
/// backoff.
///
/// PowerSync itself retries on a *fixed* [retryDelay] (default 5s) and does not
/// re-evaluate which host to use. A long hang is usually an OS TCP timeout to an
/// unreachable candidate (often 30–75s), after which PowerSync waits
/// [retryDelay] and tries the *same* host again.
///
/// This scheduler fills that gap:
/// - While not connected, it invokes [recheckHostThenShouldConnect] (host probe) on a
///   backoff timer, then [connect] when idle and the probe kept a reachable
///   host. Delays grow from [initialDelay] toward [maxDelay] (or
///   [noReachableHostMaxDelay] while no host answers), and reset on success.
///   PowerSync's own retry flips `connecting` every [retryDelay]; that does not
///   cancel the timer, or the probe would never run once backoff exceeds it.
/// - When [connecting] longer than [connectingTimeout], it aborts the hung
///   handshake (via [disconnect] when an attempt is already in flight, otherwise
///   a full reconnect) so a newly reachable host is not blocked behind an OS
///   TCP hang to a dead candidate.
class DisconnectedReconnectScheduler({
  required final Future<void> Function(String reason) connect,
  required final Future<void> Function() disconnect,
  required final Stream<SyncStatus> _statusStream,
  required final SyncStatus Function() _currentStatus,

  /// Re-probes hosts before connect. `false` skips connect this round (no
  /// reachable host, or the host changed and the host-change listener
  /// reconnects) while backoff keeps running.
  final Future<bool> Function()? recheckHostThenShouldConnect,

  /// True while a connect started outside this scheduler (launch, resume,
  /// network or host change, sync window) has not finished. PowerSync only
  /// reports `connecting` after that connect returns, so checking status
  /// alone let backoff, waking on the same shared host probe, start a second
  /// connect that tore down the first.
  final bool Function()? isOtherConnectInFlight,
  final Duration initialDelay = const Duration(seconds: 1),
  final Duration maxDelay = const Duration(seconds: 30),

  /// Backoff cap while [recheckHostThenShouldConnect] skips connect, so a Tailscale tunnel
  /// that comes up a few seconds after a network change is found promptly.
  final Duration noReachableHostMaxDelay = const Duration(seconds: 5),

  /// How long PowerSync may stay mid-handshake before we abort and re-probe.
  final Duration connectingTimeout = const Duration(seconds: 8),
  final bool enabled = true,
}) {
  StreamSubscription<SyncStatus>? _statusSubscription;
  Timer? _timer;
  Timer? _connectingWatchdog;
  Duration _nextDelay = Duration.zero;
  bool _attemptInFlight = false;
  bool _disposed = false;
  bool _wasConnected = false;
  bool _paused = false;
  bool _lastRecheckKeptReachableHost = true;

  void start() {
    if (!enabled) return;
    _nextDelay = initialDelay;
    _statusSubscription = _statusStream.listen(_scheduleReconnectFromStatus);
    _scheduleReconnectFromStatus(_currentStatus());
  }

  /// Stops timers so a user pause or app-background disconnect is not undone.
  void pause() {
    _paused = true;
    _cancelTimers();
  }

  /// Restarts backoff from [initialDelay] against the current status.
  void resume() {
    if (_disposed || !enabled || !_paused) return;
    _paused = false;
    _nextDelay = initialDelay;
    _scheduleReconnectFromStatus(_currentStatus());
  }

  void _scheduleReconnectFromStatus(SyncStatus status) {
    if (_disposed || !enabled || _paused) return;
    if (status.connected) {
      if (!_wasConnected) {
        _log.log('Connected to PowerSync.');
      }
      _wasConnected = true;
      _nextDelay = initialDelay;
      _cancelTimers();
      return;
    }
    _wasConnected = false;
    if (status.connecting) {
      _armConnectingWatchdog();
    } else {
      _connectingWatchdog?.cancel();
      _connectingWatchdog = null;
    }
    if (_attemptInFlight || _timer != null) return;
    _timer = Timer(
      _nextDelay,
      () => unawaited(_probeHostThenConnect(abortHungHandshake: false)),
    );
  }

  void _armConnectingWatchdog() {
    if (_connectingWatchdog != null) return;
    _connectingWatchdog = Timer(connectingTimeout, () {
      _connectingWatchdog = null;
      if (_disposed || !enabled || _paused) return;
      final status = _currentStatus();
      if (!status.connecting || status.connected) return;
      _log.warn(
        'Connecting hung past ${connectingTimeout.inSeconds}s; aborting',
      );
      // An in-flight _attempt already owns connect(); disconnect unblocks it
      // instead of nesting another attempt (which used to leave the OS TCP
      // hang running for 30–75s with no watchdog).
      if (_attemptInFlight) {
        unawaited(_abortInFlightHandshake());
        return;
      }
      unawaited(_probeHostThenConnect(abortHungHandshake: true));
    });
  }

  Future<void> _abortInFlightHandshake() async {
    try {
      await disconnect();
    } catch (error) {
      _log.warn('Abort disconnect failed: $error');
    }
  }

  Future<void> _probeHostThenConnect({required bool abortHungHandshake}) async {
    // The watchdog gets here with a backoff timer still pending, which dispose
    // could no longer cancel once forgotten.
    _timer?.cancel();
    _timer = null;
    if (_disposed || !enabled || _paused || _attemptInFlight) return;
    if (_currentStatus().connected) return;

    _attemptInFlight = true;
    try {
      await _recheckHostThenConnect(abortHungHandshake: abortHungHandshake);
    } catch (error) {
      _log.warn('Reconnect failed: $error');
    } finally {
      _attemptInFlight = false;
    }

    if (_disposed || _paused) return;
    if (_currentStatus().connected) {
      // Logs once on the disconnected→connected edge (stream may already have).
      _scheduleReconnectFromStatus(_currentStatus());
      return;
    }
    _nextDelay = _doubleBackoffCappedAt(
      _lastRecheckKeptReachableHost ? maxDelay : noReachableHostMaxDelay,
    );
    _log.fine(
      'Still disconnected; next host check in ${_nextDelay.inMilliseconds}ms.',
    );
    _scheduleReconnectFromStatus(_currentStatus());
  }

  Future<void> _recheckHostThenConnect({
    required bool abortHungHandshake,
  }) async {
    _log.log(
      abortHungHandshake
          ? 'Connect handshake hung; aborting and retrying.'
          : 'Disconnected from PowerSync; rechecking host '
                '(waited ${_nextDelay.inMilliseconds}ms).',
    );
    _lastRecheckKeptReachableHost =
        await recheckHostThenShouldConnect?.call() ?? true;
    if (!_lastRecheckKeptReachableHost) {
      _log.log('Host check did not keep a reachable host; deferring connect.');
      return;
    }
    if (_disposed || _paused || _currentStatus().connected) return;
    // PowerSync's own retry, or a connect started elsewhere, is already
    // targeting the rechecked host.
    if (!abortHungHandshake &&
        (_currentStatus().connecting ||
            (isOtherConnectInFlight?.call() ?? false))) {
      return;
    }
    await connect(
      abortHungHandshake ? 'connecting timeout' : 'disconnected backoff',
    );
  }

  Duration _doubleBackoffCappedAt(Duration cap) {
    final nextMs = math.min(
      cap.inMilliseconds,
      math.max(initialDelay.inMilliseconds, _nextDelay.inMilliseconds) * 2,
    );
    return Duration(milliseconds: nextMs);
  }

  void _cancelTimers() {
    _timer?.cancel();
    _timer = null;
    _connectingWatchdog?.cancel();
    _connectingWatchdog = null;
  }

  void dispose() {
    _disposed = true;
    _cancelTimers();
    _statusSubscription?.cancel();
  }
}
