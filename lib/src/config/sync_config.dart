import 'package:powersync_core/powersync_core.dart';

import '../connection/initial_connect_policy.dart';
import '../connection/powersync_jwt.dart';
import '../host/backend_endpoints.dart';
import '../upload/postgrest_crud_uploader.dart';
import '../upload/upload_strategy.dart';

/// How the backend host is discovered and refined. Groups the candidate list
/// with its probe parameters so callers configure intent, not loose knobs.
class const HostResolutionSettings({
  required final List<String> candidates,
  required final int probePort,

  /// Optional display labels keyed by host (e.g. LAN / Tailscale).
  final Map<String, String> labels = const {},
  final Duration probeTimeout = const Duration(seconds: 1),
}) {
  /// What the app calls the route to [host]; the host itself when unnamed.
  String labelFor(String host) => labels[host] ?? host;
}

/// How the CRUD queue is written back to PostgREST: the batch ordering strategy
/// plus the per-table conflict configuration the uploader needs.
class const UploadSettings({
  required final CrudBatchUploadStrategy strategy,
  final Map<String, String> conflictColumns = const {},
  final ConflictResolver conflictResolver = const ThrowingConflictResolver(),
  final int? crudBatchLimit,
});

/// Connection lifecycle behavior. Prefer a preset over assembling knobs.
class const ConnectionSettings._({
  required final bool recheckHostOnNetworkChange,
  required final bool periodicReconnect,
  required final InitialConnectPolicy initialConnect,
  required final Duration retryDelay,
  required final bool reconnectBackoff,
  required final Duration reconnectInitialDelay,
  required final Duration reconnectMaxDelay,
  required final Duration connectingTimeout,
}) {
  /// Stay connected with backoff reconnect and hung-handshake abort.
  const new alwaysOn()
    : this._(
        recheckHostOnNetworkChange: true,
        periodicReconnect: false,
        initialConnect: const ImmediateInitialConnect(),
        retryDelay: const Duration(seconds: 2),
        reconnectBackoff: true,
        reconnectInitialDelay: const Duration(seconds: 1),
        reconnectMaxDelay: const Duration(seconds: 30),
        connectingTimeout: const Duration(seconds: 8),
      );

  /// One unattended run on a server (the scheduled bank pull): no network
  /// path changes to follow, so no connectivity plugin is needed.
  const new oneShotRun()
    : this._(
        recheckHostOnNetworkChange: false,
        periodicReconnect: false,
        initialConnect: const ImmediateInitialConnect(),
        retryDelay: const Duration(seconds: 2),
        reconnectBackoff: true,
        reconnectInitialDelay: const Duration(seconds: 1),
        reconnectMaxDelay: const Duration(seconds: 30),
        connectingTimeout: const Duration(seconds: 8),
      );

  /// Connect in short windows on an interval after the first sync completes.
  const new periodicWindows()
    : this._(
        recheckHostOnNetworkChange: true,
        periodicReconnect: true,
        initialConnect: const ImmediateInitialConnect(),
        retryDelay: const Duration(seconds: 2),
        reconnectBackoff: true,
        reconnectInitialDelay: const Duration(seconds: 1),
        reconnectMaxDelay: const Duration(seconds: 30),
        connectingTimeout: const Duration(seconds: 8),
      );
}

/// The single value object an app supplies to drive the shared sync layer.
///
/// Apps build one and override `syncConfigProvider`; the shared providers wire
/// host resolution, endpoints, the database, the connector, and status from it.
/// Secrets, ports, candidates, and schema stay app-owned. Prefer
/// [DotEnvSyncBootstrap] when loading hosts/JWT from `.env` via ethan_utils.
class const SyncConfig({
  required final HostResolutionSettings hostResolution,
  required final SyncPorts ports,
  required final PowerSyncJwtCredentials jwtCredentials,
  required final Schema schema,
  required final Future<String> Function() databasePath,
  required final UploadSettings upload,
  final ConnectionSettings connection = const ConnectionSettings.alwaysOn(),
  final List<Future<void> Function(PowerSyncDatabase)> startupHooks = const [],
  final void Function(String message)? onSyncError,

  /// Opens SQLite connections when the host process does not link SQLite and
  /// the PowerSync core (e.g. a daemon hosted by `flutter test`). Null keeps
  /// PowerSync's default loading.
  final PowerSyncOpenFactory Function(String databasePath)? openFactory,
});
