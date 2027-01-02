import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:riverpod/riverpod.dart';

import '../config/sync_config.dart';
import '../connection/configurable_connector.dart';
import '../connection/postgrest_client.dart';
import '../connection/powersync_connection_controller.dart';
import '../database/powersync_database_manager.dart';
import '../host/backend_endpoints.dart';
import '../host/backend_host_resolver.dart';
import '../host/network_path_monitor.dart';
import '../upload/postgrest_crud_uploader.dart';

/// App-overridden source of every app-specific knob the shared layer consumes.
///
/// Apps provide their `SyncConfig` via `syncConfigProvider.overrideWithValue(...)`
/// (or `overrideWith`). The rest of the providers below derive from it.
final syncConfigProvider = Provider<SyncConfig>((ref) {
  throw UnimplementedError(
    'syncConfigProvider must be overridden with the app\'s SyncConfig',
  );
});

/// Owns the active backend host.
///
/// Construction picks the first candidate immediately. [refineByTcpProbe] and
/// [setHost] update the state, which re-emits [backendEndpointsProvider] and
/// triggers a reconnect downstream.
class HostResolverController() extends Notifier<String> {
  late final BackendHostResolver _resolver;

  BackendHostResolver get resolver => _resolver;

  @override
  String build() {
    final settings = ref.watch(syncConfigProvider).hostResolution;
    _resolver = BackendHostResolver(
      candidates: settings.candidates,
      probePort: settings.probePort,
      probeTimeout: settings.probeTimeout,
    );
    final subscription = _resolver.hostChanges.listen((host) => state = host);
    ref.onDispose(subscription.cancel);
    ref.onDispose(_resolver.dispose);
    return _resolver.currentHost;
  }

  /// Probes candidates and switches to the most preferred reachable one.
  Future<HostProbeOutcome> refineByTcpProbe() async {
    final HostProbeOutcome hostProbe = await _resolver.refineByTcpProbe();
    state = _resolver.currentHost;
    return hostProbe;
  }

  /// Manual override (e.g. a settings "use this route" button).
  ///
  /// Updates Riverpod state synchronously so dependent providers (endpoints,
  /// reconnect listeners) react in the same turn — not only via the resolver's
  /// broadcast stream.
  void setHost(String host) {
    _resolver.setHost(host);
    state = _resolver.currentHost;
  }
}

final hostResolverProvider = NotifierProvider<HostResolverController, String>(
  HostResolverController.new,
);

final backendEndpointsProvider = Provider<BackendEndpoints>((ref) {
  final host = ref.watch(hostResolverProvider);
  final ports = ref.watch(syncConfigProvider).ports;
  return BackendEndpoints(host: host, ports: ports);
});

/// Signed in to the app's own PostgREST, at [BackendEndpoints.postgrestUrl],
/// for requests the app makes besides syncing.
final postgrestClientProvider = Provider<PostgrestClient>((ref) {
  final postgrestClient = PostgrestClient(
    token: ref.watch(syncConfigProvider).tokenSigner.sign,
    httpClient: http.Client(),
  );
  ref.onDispose(postgrestClient.close);
  return postgrestClient;
});

final networkPathMonitorProvider = Provider<NetworkPathMonitor>((ref) {
  final networkPathMonitor = NetworkPathMonitor();
  ref.onDispose(networkPathMonitor.dispose);
  return networkPathMonitor;
});

/// Opens the local database. Connection is owned by [syncConnectionProvider].
final powerSyncDatabaseManagerProvider =
    FutureProvider<PowerSyncDatabaseManager>((ref) async {
      final config = ref.watch(syncConfigProvider);
      return PowerSyncDatabaseManager.open(
        schema: config.schema,
        databasePath: config.databasePath,
        startupHooks: config.startupHooks,
        openFactory: config.openFactory,
      );
    });

/// Owns the backend connection lifecycle and reconnects when the host changes.
final syncConnectionProvider = FutureProvider<PowerSyncConnectionController>((
  ref,
) async {
  final config = ref.watch(syncConfigProvider);
  final database = await ref.watch(powerSyncDatabaseManagerProvider.future);
  final NetworkPathMonitor networkPath = ref.watch(networkPathMonitorProvider);
  final HostResolverController hostResolver = ref.read(
    hostResolverProvider.notifier,
  );

  late final PowerSyncConnectionController controller;
  controller = PowerSyncConnectionController(
    database: database,
    networkPath: networkPath,
    recheckBackendHost: hostResolver.refineByTcpProbe,
    connectorFactory: () {
      final endpoints = ref.read(backendEndpointsProvider);
      final uploader = PostgrestCrudUploader(
        postgrestUrl: endpoints.postgrestUrl,
        tokenSigner: config.tokenSigner,
        conflictColumns: config.upload.conflictColumns,
        conflictResolver: config.upload.conflictResolver,
        onError: controller.reportSyncError,
      );
      return ConfigurablePowerSyncConnector(
        currentPowersyncUrl: () =>
            ref.read(backendEndpointsProvider).powersyncUrl,
        recheckBackendHost: hostResolver.refineByTcpProbe,
        tokenSigner: config.tokenSigner,
        uploader: uploader,
        uploadStrategy: config.upload.strategy,
        crudBatchLimit: config.upload.crudBatchLimit,
      );
    },
    connectionSettings: config.connection,
    onError: config.onSyncError,
  );

  controller.start();
  // Host changes (manual switch or probe): connect() disconnects first so a
  // hung TCP to the previous host is aborted instead of waiting on the OS.
  // Subscribed on the resolver, not with ref.listen, which Riverpod pauses
  // while no screen is watching sync.
  final StreamSubscription<String> hostChangeSubscription = hostResolver
      .resolver
      .hostChanges
      .listen((_) => unawaited(controller.connect('host changed')));
  ref.onDispose(hostChangeSubscription.cancel);
  ref.onDispose(controller.dispose);
  return controller;
});
