import 'package:ethan_utils/ethan_utils.dart';

/// How quickly a backend host answers a TCP connect.
enum RouteSpeed() {
  fast,
  fair,
  slow;

  factory fromLatency(Duration latency) => switch (latency.inMilliseconds) {
    <= 80 => fast,
    <= 250 => fair,
    _ => slow,
  };
}

/// Result of the latest check of one backend host.
///
/// [latency] is null when the host did not answer. An answer means a TCP
/// connect succeeded; it does not mean sync is connected over this host.
class const HostCandidateHealth({
  required final String host,
  required final DateTime checkedAt,
  required final Duration? latency,

  /// What the connect failed with, when it said.
  final Object? failure,
}) {
  bool get reachable => latency != null;
}

/// The latest check of every backend host, whatever triggered it (launch,
/// resume, network change, backoff, or the Check button).
class const RouteChecks({
  required final int _candidateCount,
  final Map<String, HostCandidateHealth> _healthByHost = const {},
  final bool isChecking = false,
}) {
  HostCandidateHealth? forHost(String host) => _healthByHost[host];

  /// Every host was checked and none answered. False before the first check,
  /// so launch reads "Connecting" until a check says otherwise.
  bool get noHostAnswered =>
      _healthByHost.length == _candidateCount &&
      _healthByHost.values.every((health) => !health.reachable);

  DateTime? get lastCheckedAt => _healthByHost.isEmpty
      ? null
      : _healthByHost.values.mapL((health) => health.checkedAt).max;

  RouteChecks withCheckStarted() => RouteChecks(
    candidateCount: _candidateCount,
    healthByHost: _healthByHost,
    isChecking: true,
  );

  RouteChecks withResult(
    HostCandidateHealth health, {
    required bool isStillChecking,
  }) => RouteChecks(
    candidateCount: _candidateCount,
    healthByHost: {..._healthByHost, health.host: health},
    isChecking: isStillChecking,
  );
}
