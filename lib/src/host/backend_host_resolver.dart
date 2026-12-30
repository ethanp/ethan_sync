import 'dart:async';
import 'dart:io';

import 'package:ethan_utils/ethan_utils.dart';

import 'route_checks.dart';

const _log = ELogger('BackendHostResolver');

/// What one [BackendHostResolver.refineByTcpProbe] pass found.
class const HostProbeOutcome({
  required final bool hostChanged,
  required final bool anyHostReachable,
}) {
  /// A connect should target the current host. When the host changed, the
  /// host-change listener reconnects instead.
  bool get stayedOnReachableHost => anyHostReachable && !hostChanged;
}

/// Checks whether a TCP port on a host accepts connections. Injectable so the
/// resolver can be exercised without real sockets in tests.
abstract class const TcpProbe() {
  /// May throw why [host] could not be reached.
  Future<bool> isReachable(String host, int port, Duration timeout);

  /// Times one [isReachable] check. A probe that throws counts as no answer.
  /// Logs nothing: one host not answering is expected while another does.
  Future<HostCandidateHealth> probeHost({
    required String host,
    required int port,
    required Duration timeout,
  }) async {
    final stopwatch = Stopwatch()..start();
    bool answered = false;
    Object? failure;
    try {
      answered = await isReachable(host, port, timeout);
    } catch (error) {
      failure = error;
    }
    return HostCandidateHealth(
      host: host,
      checkedAt: DateTime.now(),
      latency: answered ? stopwatch.elapsed : null,
      failure: failure,
    );
  }
}

/// Default [TcpProbe] backed by `dart:io` sockets.
class const SocketTcpProbe() extends TcpProbe {
  @override
  Future<bool> isReachable(String host, int port, Duration timeout) async {
    final socket = await Socket.connect(host, port, timeout: timeout);
    socket.destroy();
    return true;
  }
}

/// Owns which backend host the app routes to.
///
/// Construction picks the first candidate immediately (no network I/O), so the
/// rest of the app has a usable host before any probe runs. [refineByTcpProbe]
/// then switches to the most preferred reachable candidate, or stays put when
/// none answer. Preference is declared order (home LAN before Tailscale),
/// except that a route picked with [setHost] wins for the session whenever it
/// answers.
///
/// Listeners observe host changes via [hostChanges]; the current value is
/// always available synchronously through [currentHost].
class BackendHostResolver({
  required List<String> candidates,
  required final int _probePort,
  final Duration probeTimeout = const Duration(seconds: 1),
  final TcpProbe probe = const SocketTcpProbe(),
}) {
  final List<String> _candidates = List.unmodifiable(
    _requireCandidates(candidates),
  );
  final _changes = StreamController<String>.broadcast();
  final _routeChecksChanges = StreamController<RouteChecks>.broadcast();
  late RouteChecks _routeChecks = RouteChecks(
    candidateCount: _candidates.length,
  );
  int _hostProbesRunning = 0;
  String _currentHost = candidates.first;
  String? _manuallyPickedHost;
  Future<HostProbeOutcome>? _probeInFlight;

  /// Set from a pass that no candidate answers until one does, so that an outage
  /// is logged when it begins and ends, not on every probe of it.
  bool _isInOutage = false;

  String get currentHost => _currentHost;

  List<String> get candidates => _candidates;

  /// Emits the new host whenever it changes (probe refinement or manual set).
  Stream<String> get hostChanges => _changes.stream;

  /// The latest check of every candidate, updated by every probe pass.
  RouteChecks get routeChecks => _routeChecks;

  Stream<RouteChecks> get routeChecksChanges => _routeChecksChanges.stream;

  /// Manual route pick. Probes keep this host while it answers and only fall
  /// back to another candidate while it does not.
  void setHost(String host) {
    _manuallyPickedHost = host;
    if (host == _currentHost) return;
    _log.log('Manual host override: $_currentHost -> $host');
    _emit(host);
  }

  /// Probes every candidate at once and selects the most preferred one that
  /// answers, so a dead home LAN costs one timeout, not one per candidate.
  /// Overlapping callers share the probe already running. Returns once the
  /// choice is settled; [routeChecks] keeps updating until every candidate has
  /// answered or timed out.
  Future<HostProbeOutcome> refineByTcpProbe() => _probeInFlight ??=
      _probeAndSelectPreferredHost().whenComplete(() => _probeInFlight = null);

  Future<HostProbeOutcome> _probeAndSelectPreferredHost() async {
    final hostBeforeProbe = _currentHost;
    final Map<String, Future<HostCandidateHealth>> healthByHost = {
      for (final candidate in _hostsInPreferenceOrder)
        candidate: _checkAndRecord(candidate),
    };

    for (final MapEntry(key: candidate, value: health)
        in healthByHost.entries) {
      if (!(await health).reachable) continue;
      if (_isInOutage) {
        _isInOutage = false;
        _log.log('$candidate answers on port $_probePort again');
      }
      if (candidate != _currentHost) {
        _log.log('Probe selected $candidate');
        _emit(candidate);
      }
      return HostProbeOutcome(
        hostChanged: _currentHost != hostBeforeProbe,
        anyHostReachable: true,
      );
    }

    if (!_isInOutage) {
      _isInOutage = true;
      final failures = [
        for (final health in await Future.wait(healthByHost.values))
          '${health.host}: ${health.failure ?? 'no answer'}',
      ];
      _log.warn(
        'No candidate reachable on port $_probePort; staying on $_currentHost '
        '(${failures.join('; ')})',
      );
    }
    return const HostProbeOutcome(hostChanged: false, anyHostReachable: false);
  }

  Future<HostCandidateHealth> _checkAndRecord(String host) async {
    _hostProbesRunning++;
    _publishRouteChecks(_routeChecks.withCheckStarted());
    final HostCandidateHealth health = await probe.probeHost(
      host: host,
      port: _probePort,
      timeout: probeTimeout,
    );
    _hostProbesRunning--;
    _publishRouteChecks(
      _routeChecks.withResult(health, isStillChecking: _hostProbesRunning > 0),
    );
    return health;
  }

  void _publishRouteChecks(RouteChecks routeChecks) {
    _routeChecks = routeChecks;
    if (!_routeChecksChanges.isClosed) _routeChecksChanges.add(routeChecks);
  }

  List<String> get _hostsInPreferenceOrder => [
    ?_manuallyPickedHost,
    for (final candidate in _candidates)
      if (candidate != _manuallyPickedHost) candidate,
  ];

  void _emit(String host) {
    _currentHost = host;
    _changes.add(host);
  }

  void dispose() {
    _changes.close();
    _routeChecksChanges.close();
  }

  static List<String> _requireCandidates(List<String> candidates) {
    if (candidates.isEmpty) {
      throw StateError(
        'BackendHostResolver requires at least one candidate host',
      );
    }
    return candidates;
  }
}
