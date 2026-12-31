import 'dart:async';

import 'package:ethan_ui/ethan_ui.dart' show AppError, errorBus;
import 'package:ethan_utils/ethan_utils.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:powersync/powersync.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/sync_config.dart';
import '../connection/powersync_connection_controller.dart';
import '../connection/sync_while_app_foreground.dart';
import '../connection/unreachable_backend.dart';
import '../host/backend_host_resolver.dart';
import '../host/network_path_monitor.dart';
import '../host/route_checks.dart';
import '../status/current_then_changes.dart';
import '../status/sync_phase.dart';
import '../status/sync_status_caption.dart';
import '../status/sync_status_details.dart';
import 'sync_connection_providers.dart';

const _log = ELogger('LocalData');

/// The app's loaded [SharedPreferences], overridden by [SyncedAppLaunch].
final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError(
    'sharedPreferencesProvider is overridden by SyncedAppLaunch',
  );
});

/// The latest check of every backend host, whatever triggered it.
class LatestRouteChecks() extends Notifier<RouteChecks> {
  @override
  RouteChecks build() {
    ref.watch(syncConfigProvider);
    final BackendHostResolver resolver = ref
        .watch(hostResolverProvider.notifier)
        .resolver;
    final StreamSubscription<RouteChecks> subscription = resolver
        .routeChecksChanges
        .listen((routeChecks) => state = routeChecks);
    ref.onDispose(subscription.cancel);
    return resolver.routeChecks;
  }
}

final routeChecksProvider = NotifierProvider<LatestRouteChecks, RouteChecks>(
  LatestRouteChecks.new,
);

/// Live PowerSync status. Seeds with the current value, then follows the stream.
final syncStatusProvider = StreamProvider<SyncStatus>((ref) async* {
  final controller = await ref.watch(syncConnectionProvider.future);
  yield* controller.statusStream.precededByCurrent(
    () => controller.currentStatus,
  );
});

/// Null while connected. See [PowerSyncConnectionController.disconnectedSince].
final disconnectedSinceProvider = Provider<DateTime?>((ref) {
  ref.watch(syncStatusProvider);
  ref.watch(isSyncPausedProvider);
  return ref.watch(syncConnectionProvider).value?.disconnectedSince;
});

/// Whether the user paused sync.
final isSyncPausedProvider = StreamProvider<bool>((ref) async* {
  final controller = await ref.watch(syncConnectionProvider.future);
  yield* controller.pausedChanges.precededByCurrent(() => controller.isPaused);
});

/// Whether the device has any network at all.
final isDeviceOnlineProvider = StreamProvider<bool>((ref) {
  final NetworkPathMonitor networkPath = ref.watch(networkPathMonitorProvider);
  return networkPath.pathChanges
      .map((_) => networkPath.isOnline)
      .precededByCurrent(() => networkPath.isOnline);
});

/// Number of CRUD ops queued for upload, streamed so UI reacts as it drains.
final pendingUploadCountProvider = StreamProvider<int>((ref) async* {
  final database = await ref.watch(powerSyncDatabaseManagerProvider.future);
  yield* database.database
      .watch('SELECT COUNT(*) AS cnt FROM ps_crud')
      .map((rows) => (rows.first['cnt'] as int?) ?? 0);
});

/// Whether periodic sync is deliberately disconnected until its next window.
final isBetweenSyncWindowsProvider = StreamProvider<bool>((ref) async* {
  final controller = await ref.watch(syncConnectionProvider.future);
  yield* controller.betweenSyncWindowsChanges.precededByCurrent(
    () => controller.isBetweenSyncWindows,
  );
});

final isOfflineProvider = Provider<bool>((ref) {
  final status = ref.watch(syncStatusProvider).value;
  return status == null || !status.connected;
});

final syncPhaseProvider = Provider<SyncPhase>((ref) {
  final statusAsync = ref.watch(syncStatusProvider);
  if (statusAsync.hasError && statusAsync.error.shouldSurfaceAsSyncError) {
    return SyncPhase.error;
  }
  final status = statusAsync.value;
  if (status == null) return SyncPhase.connecting;
  return SyncPhase.handshakeCountsAsConnecting(
    status,
    isBetweenSyncWindows:
        ref.watch(isBetweenSyncWindowsProvider).value ?? false,
    pendingUploads: ref.watch(pendingUploadCountProvider).value ?? 0,
  );
});

/// Open local PowerSync database. Watching this activates the connection.
final powerSyncDatabaseProvider = FutureProvider<PowerSyncDatabase>((
  ref,
) async {
  await ref.watch(syncConnectionProvider.future);
  final manager = await ref.watch(powerSyncDatabaseManagerProvider.future);
  return manager.database;
});

/// Increments whenever a local schema table changes (downloads and local writes).
///
/// One-shot `getAll` providers watch this so the first PowerSync download
/// paints without a quit/reopen or pull-to-refresh.
final localDataRevisionProvider = StreamProvider<int>((ref) async* {
  final database = await ref.watch(powerSyncDatabaseProvider.future);
  final tableNames = database.schema.tables.mapL((table) => table.name);
  var revision = 0;
  yield* database
      .onChange(
        tableNames,
        throttle: const Duration(milliseconds: 120),
        triggerImmediately: false,
      )
      .map((change) {
        revision++;
        _log.log(
          'Local data revision $revision: ${change.tables.join(', ')} changed',
        );
        return revision;
      })
      .precededByCurrent(() => revision);
});

/// Increments whenever [tableName] changes (downloads and local writes).
///
/// Prefer this over [localDataRevisionProvider] so a write to one table does
/// not re-read and rebuild every provider that reads some other table.
final localTableRevisionProvider = StreamProvider.family<int, String>((
  ref,
  tableName,
) async* {
  final database = await ref.watch(powerSyncDatabaseProvider.future);
  var revision = 0;
  yield* database
      .onChange(
        [tableName],
        throttle: const Duration(milliseconds: 120),
        triggerImmediately: false,
      )
      .map((_) => ++revision)
      .precededByCurrent(() => revision);
});

final hasCompletedFirstDownloadProvider = Provider<bool>((ref) {
  return ref.watch(syncStatusProvider).value?.hasSynced == true;
});

final syncStatusCaptionProvider = Provider<String>((ref) {
  final host = ref.watch(hostResolverProvider);
  final HostResolutionSettings hostResolution = ref
      .watch(syncConfigProvider)
      .hostResolution;
  final routeLabel = hostResolution.labels[host];
  final List<String> unreachableRouteLabels =
      ref.watch(routeChecksProvider.select((checks) => checks.noHostAnswered))
      ? hostResolution.candidates.mapL(hostResolution.labelFor)
      : const [];
  final connectingCaption = routeLabel == null
      ? 'Connecting...'
      : 'Connecting to $routeLabel...';
  return ref
      .watch(syncStatusProvider)
      .when(
        data: (status) => SyncStatusCaption.fromStatus(
          status,
          routeLabel: routeLabel,
          unreachableRouteLabels: unreachableRouteLabels,
          isBetweenSyncWindows:
              ref.watch(isBetweenSyncWindowsProvider).value ?? false,
          pendingUploads: ref.watch(pendingUploadCountProvider).value ?? 0,
        ),
        loading: () => connectingCaption,
        error: (error, _) =>
            error.shouldSurfaceAsSyncError ? 'Sync error' : connectingCaption,
      );
});

final syncStatusDetailsProvider = Provider<SyncStatusDetails>((ref) {
  final statusAsync = ref.watch(syncStatusProvider);
  final host = ref.watch(hostResolverProvider);
  final routeLabel = ref.watch(syncConfigProvider).hostResolution.labels[host];
  return SyncStatusDetails.fromStatus(
    statusAsync.value,
    phase: ref.watch(syncPhaseProvider),
    caption: ref.watch(syncStatusCaptionProvider),
    isBetweenSyncWindows:
        ref.watch(isBetweenSyncWindowsProvider).value ?? false,
    pendingUploads: ref.watch(pendingUploadCountProvider).value ?? 0,
    errorMessage: statusAsync.hasError
        ? statusAsync.error.userFacingSyncMessage
        : null,
    routeLabel: routeLabel,
  );
});

/// Posts each new user-facing sync error to [errorBus] once, so the app's
/// error banner shows it however many sync icons are mounted (tabs keep
/// several alive). The same message is not posted again until it clears.
/// `SyncedAppLaunch` listens to this once sync has started. It must be
/// listened to, not read: Riverpod pauses it while it has no listener.
final postSyncErrorsToErrorBusProvider = Provider<void>((ref) {
  ref.listen<String?>(
    syncStatusDetailsProvider.select((details) => details.errorMessage),
    (previousErrorMessage, errorMessage) {
      if (errorMessage == null) return;
      errorBus.add(AppError('Sync', errorMessage, null));
    },
    fireImmediately: true,
  );
});

final syncWhileAppForegroundProvider = Provider<SyncWhileAppForeground>((ref) {
  final binding = SyncWhileAppForeground(
    onAppBackgrounded: () async {
      final controller = await ref.read(syncConnectionProvider.future);
      await controller.disconnectForBackground();
    },
    onAppForegrounded: () async {
      final controller = await ref.read(syncConnectionProvider.future);
      await controller.connectAfterResume();
    },
    onAppExitRequested: () async {
      final controller = await ref.read(syncConnectionProvider.future);
      if (controller.isPaused) return;
      await controller.syncNow(timeout: const Duration(seconds: 15));
    },
  );
  binding.start();
  ref.onDispose(binding.dispose);
  return binding;
});
