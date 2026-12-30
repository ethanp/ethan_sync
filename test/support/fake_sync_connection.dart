// ignore_for_file: invalid_use_of_internal_member

import 'dart:async';

import 'package:ethan_sync/ethan_sync.dart';
import 'package:ethan_sync/src/host/network_path_monitor.dart';
import 'package:powersync/powersync.dart';

/// Stands in for PowerSync: tracks whether a sync stream is open, and reports
/// connecting, then connected, only after connect returns, as PowerSync's
/// sync isolate does.
class FakeSyncDatabase() implements PowerSyncDatabaseManager {
  final StreamController<SyncStatus> _statusController =
      StreamController<SyncStatus>.broadcast();
  SyncStatus _status = const SyncStatus();
  int _streamGeneration = 0;
  int connectCount = 0;
  bool isStreamOpen = false;

  /// When set, the next connect waits on it before opening the stream.
  Completer<void>? holdNextConnect;

  @override
  Future<void> connect(
    PowerSyncBackendConnector connector, {
    Duration? retryDelay,
  }) async {
    connectCount++;
    final Completer<void>? hold = holdNextConnect;
    holdNextConnect = null;
    if (hold != null) await hold.future;
    isStreamOpen = true;
    final int generation = ++_streamGeneration;
    Timer(Duration.zero, () {
      if (generation == _streamGeneration) {
        report(const SyncStatus(connecting: true));
      }
    });
    Timer(const Duration(milliseconds: 20), () {
      if (generation == _streamGeneration) {
        report(const SyncStatus(connected: true));
      }
    });
  }

  @override
  Future<void> disconnect() async {
    _streamGeneration++;
    isStreamOpen = false;
    report(const SyncStatus());
  }

  void report(SyncStatus status) {
    if (status == _status) return;
    _status = status;
    _statusController.add(status);
  }

  @override
  Stream<SyncStatus> get statusStream => _statusController.stream;

  @override
  SyncStatus get currentStatus => _status;

  @override
  Stream<void> get downloadCompletedStream => const Stream.empty();

  @override
  PowerSyncDatabase get database => throw UnimplementedError();

  @override
  Future<CrudBatch?> getCrudBatch({int? limit}) => throw UnimplementedError();
}

class FakeNetworkPath() implements NetworkPathMonitor {
  final StreamController<void> _pathChangesController =
      StreamController<void>.broadcast();

  void changePath() => _pathChangesController.add(null);

  @override
  Stream<void> get pathChanges => _pathChangesController.stream;

  @override
  bool get isOnline => true;

  @override
  void startListeningForPathChanges() {}

  @override
  void dispose() {}
}

class UnusedConnector() extends PowerSyncBackendConnector {
  @override
  Future<PowerSyncCredentials?> fetchCredentials() async => null;

  @override
  Future<void> uploadData(PowerSyncDatabase database) async {}
}

/// Shares one in-flight probe among concurrent callers, as
/// [BackendHostResolver] does, and takes as long as a LAN probe that times
/// out away from home.
class SharedHostProbe() {
  Future<HostProbeOutcome>? _probeInFlight;

  Future<HostProbeOutcome> recheckBackendHost() =>
      _probeInFlight ??= Future<HostProbeOutcome>.delayed(
        const Duration(seconds: 1),
        () =>
            const HostProbeOutcome(hostChanged: false, anyHostReachable: true),
      ).whenComplete(() => _probeInFlight = null);
}

PowerSyncConnectionController alwaysOnController(
  FakeSyncDatabase syncDatabase, {
  FakeNetworkPath? networkPath,
}) => PowerSyncConnectionController(
  database: syncDatabase,
  networkPath: networkPath ?? FakeNetworkPath(),
  connectorFactory: UnusedConnector.new,
  recheckBackendHost: SharedHostProbe().recheckBackendHost,
);
