// ignore_for_file: invalid_use_of_internal_member

import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:ethan_sync/ethan_sync.dart';
import 'package:ethan_sync/src/status/current_then_changes.dart';
import 'package:ethan_ui/ethan_ui.dart' show AppError, errorBus;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart';

import 'support/fake_sync_connection.dart';

/// Returns once [reached] holds. The host probe behind sync uses real sockets,
/// so a fake clock cannot drive it, and a fixed wait fails on a busy machine.
Future<void> _waitUntil(bool Function() reached) async {
  final waited = Stopwatch()..start();
  while (!reached()) {
    if (waited.elapsed > const Duration(seconds: 20)) {
      fail('Sync did not get there within 20 seconds');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

ProviderContainer _containerOver(
  FakeSyncDatabase syncDatabase, {
  required int probePort,
}) {
  final container = ProviderContainer(
    overrides: [
      syncConfigProvider.overrideWithValue(
        SyncConfig(
          hostResolution: HostResolutionSettings(
            candidates: const ['127.0.0.1', 'localhost'],
            probePort: probePort,
          ),
          ports: const SyncPorts(powersync: 1, postgrest: 2, llmProxy: 3),
          jwtCredentials: const PowerSyncJwtCredentials(
            secret: 'secret',
            keyId: 'key',
          ),
          schema: const Schema([]),
          databasePath: () async => '',
          upload: UploadSettings(
            strategy: TieredBatchUploadStrategy(dependencies: {}),
          ),
        ),
      ),
      powerSyncDatabaseManagerProvider.overrideWith((ref) => syncDatabase),
      networkPathMonitorProvider.overrideWithValue(FakeNetworkPath()),
      pendingUploadCountProvider.overrideWith((ref) => Stream.value(0)),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  late ServerSocket server;
  setUp(() async {
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((socket) => socket.destroy());
  });
  tearDown(() => server.close());

  test(
    'a screen opened after sync connected unwatched shows connected',
    () async {
      final syncDatabase = FakeSyncDatabase();
      final container = _containerOver(syncDatabase, probePort: server.port);
      // Reads the status while disconnected, then nothing watches it.
      container.read(syncStatusDetailsProvider);
      await _waitUntil(() => syncDatabase.currentStatus.connected);

      final openedScreen = container.listen(
        syncStatusDetailsProvider,
        (_, _) {},
      );

      await _waitUntil(() => openedScreen.read().connected);
    },
  );

  test('a screen returned to shows what changed while it was hidden', () async {
    final syncDatabase = FakeSyncDatabase();
    final container = _containerOver(syncDatabase, probePort: server.port);
    final screen = container.listen(syncStatusDetailsProvider, (_, _) {});
    await _waitUntil(() => screen.read().connected);

    screen.pause();
    final lastSyncedAt = clock.now();
    syncDatabase
      ..report(const SyncStatus(connected: true, downloading: true))
      ..report(
        SyncStatus(
          connected: true,
          hasSynced: true,
          lastSyncedAt: lastSyncedAt,
        ),
      );
    await pumpEventQueue();
    screen.resume();

    await _waitUntil(() => screen.read().phase == SyncPhase.synced);
    expect(screen.read().lastSyncedAt, lastSyncedAt);
  });

  test(
    'switching route reconnects once with no screen watching sync',
    () async {
      final syncDatabase = FakeSyncDatabase();
      final container = _containerOver(syncDatabase, probePort: server.port);
      await container.read(syncConnectionProvider.future);
      await _waitUntil(() => syncDatabase.currentStatus.connected);
      final int connectsBeforeSwitch = syncDatabase.connectCount;

      container.read(syncEnsureProvider).switchHost('localhost');
      await _waitUntil(
        () =>
            syncDatabase.connectCount > connectsBeforeSwitch &&
            syncDatabase.currentStatus.connected,
      );
      // Room for a second, unwanted reconnect to show itself.
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(syncDatabase.connectCount, connectsBeforeSwitch + 1);
    },
  );

  test(
    'a sync error reaches the error banner with no sync icon on screen',
    () async {
      final List<String> postedErrors = [];
      final StreamSubscription<AppError> errorBusSubscription = errorBus.stream
          .listen((error) => postedErrors.add(error.message));
      addTearDown(errorBusSubscription.cancel);
      final syncDatabase = FakeSyncDatabase();
      final container = _containerOver(syncDatabase, probePort: server.port);
      container.listen(postSyncErrorsToErrorBusProvider, (_, _) {});
      await _waitUntil(() => syncDatabase.currentStatus.connected);

      syncDatabase.report(
        const SyncStatus(connected: true, uploadError: 'conflict 409'),
      );
      await _waitUntil(() => postedErrors.isNotEmpty);

      expect(postedErrors, ['Sync: conflict 409']);
    },
  );

  test('a paused listener gets only the newest change, on resume', () async {
    final changes = StreamController<int>.broadcast();
    var current = 0;
    void change(int value) => changes.add(current = value);
    final received = <int>[];
    final subscription = changes.stream
        .precededByCurrent(() => current)
        .listen(received.add);
    addTearDown(subscription.cancel);
    await pumpEventQueue();
    change(1);
    await pumpEventQueue();
    subscription.pause();
    change(2);
    change(3);
    await pumpEventQueue();
    expect(received, [0, 1]);
    subscription.resume();
    await pumpEventQueue();
    expect(received, [0, 1, 3]);
  });
}
