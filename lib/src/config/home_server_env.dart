import 'package:ethan_utils/headless.dart';
import 'package:powersync_core/powersync_core.dart';

import '../connection/powersync_jwt.dart';
import '../host/backend_endpoints.dart';
import 'sync_config.dart';

/// What the loaded env says of the home server, and the [SyncConfig] the synced
/// apps share. Needs no Flutter, so a plain Dart program can sync with it.
abstract final class HomeServerEnv() {
  static String jwtSecret() => envStringOr('POWERSYNC_JWT_SECRET', '');

  /// The feedback service's password; empty when unset.
  static String feedbackPassword() => envStringOr('FEEDBACK_PASSWORD', '');

  /// True when JWT secret and at least one of LAN / Tailscale host are set.
  static bool isConfigured() => jwtSecret().isNotEmpty && _hasHost();

  static bool isFeedbackConfigured() =>
      feedbackPassword().isNotEmpty && _hasHost();

  static bool _hasHost() {
    final lan = envStringOr('SERVER_HOST_LAN', '');
    final tailscale = envStringOr('SERVER_HOST_TAILSCALE', '');
    return lan.isNotEmpty || tailscale.isNotEmpty;
  }

  static List<String> hostCandidates() {
    final lan = envString('SERVER_HOST_LAN');
    final tailscale = envString('SERVER_HOST_TAILSCALE');
    final candidates = [
      if (lan != null) lan,
      if (tailscale != null && tailscale != lan) tailscale,
    ];
    if (candidates.isEmpty) {
      throw StateError(
        'No SERVER_HOST_LAN or SERVER_HOST_TAILSCALE in '
        'ethan_sync/home_server.env',
      );
    }
    return candidates;
  }

  static Map<String, String> hostLabels() {
    final lan = envString('SERVER_HOST_LAN');
    final tailscale = envString('SERVER_HOST_TAILSCALE');
    return {
      if (lan != null) lan: 'Home LAN',
      if (tailscale != null && tailscale != lan) tailscale: 'Tailscale',
    };
  }

  static Future<void> requireJwtSecret(PowerSyncDatabase database) async {
    if (jwtSecret().isEmpty) {
      throw StateError('Missing POWERSYNC_JWT_SECRET in .env');
    }
  }

  /// The standard LAN/Tailscale + JWT [SyncConfig].
  ///
  /// [appName] is snake_case (e.g. `workbench`); the JWT key id is
  /// `{app-name}-dev-key`.
  static SyncConfig syncConfig({
    required Future<String> Function() databasePath,
    required String appName,
    required int powersyncPort,
    required int postgrestPort,
    required Schema schema,
    required UploadSettings upload,
    ConnectionSettings connection = const ConnectionSettings.alwaysOn(),
    int llmProxyPort = 3002,
    List<Future<void> Function(PowerSyncDatabase)> startupHooks = const [],
    void Function(String)? onSyncError,
    PowerSyncOpenFactory Function(String databasePath)? openFactory,
  }) {
    final kebabName = appName.replaceAll('_', '-');
    return SyncConfig(
      hostResolution: HostResolutionSettings(
        candidates: hostCandidates(),
        labels: hostLabels(),
        probePort: postgrestPort,
      ),
      ports: SyncPorts(
        powersync: powersyncPort,
        postgrest: postgrestPort,
        llmProxy: llmProxyPort,
      ),
      jwtCredentials: PowerSyncJwtCredentials(
        secret: jwtSecret(),
        keyId: '$kebabName-dev-key',
      ),
      schema: schema,
      databasePath: databasePath,
      upload: upload,
      connection: connection,
      startupHooks: [requireJwtSecret, ...startupHooks],
      onSyncError: onSyncError,
      openFactory: openFactory,
    );
  }
}
