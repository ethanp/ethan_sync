import 'dart:io';

import 'package:ethan_utils/ethan_utils.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:powersync/powersync.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'home_server_env.dart';
import 'sync_config.dart';

/// Dotenv-backed helpers for the common SyncConfig shape Ethan's apps share.
///
/// [SyncConfig] itself stays pure (no env reads). Apps that load `.env` via
/// ethan_utils can use this instead of copying host/JWT/path boilerplate.
abstract final class DotEnvSyncBootstrap() {
  /// Home-server hosts and feedback password shared by every synced app
  /// (`ethan_sync/home_server.env`).
  static const homeServerEnvAsset = 'packages/ethan_sync/home_server.env';

  /// Loads the app's `.env` over the shared [homeServerEnvAsset]. An app that
  /// talks to its own backend sets the host keys in its `.env`.
  static Future<void> loadEnv() =>
      loadAppDotEnv(defaultsFileName: homeServerEnvAsset);

  static Future<String> resolveDatabasePath(
    SharedPreferences preferences, {
    required String pathKey,
    required String fileName,
  }) async {
    final databaseDirectory = await _databaseDirectory();
    final cachedPath = preferences.getString(pathKey);
    if (cachedPath != null &&
        cachedPath.endsWith(fileName) &&
        p.isWithin(databaseDirectory.path, cachedPath)) {
      return cachedPath;
    }
    final path = p.join(databaseDirectory.path, fileName);
    await preferences.setString(pathKey, path);
    return path;
  }

  /// macOS keeps the database in the app's Application Support folder:
  /// ~/Documents is guarded by Files & Folders privacy, which silently
  /// refuses a rebuilt debug app launched by the workbench daemon (no prompt).
  /// iOS stays in the app's Documents container, where existing installs
  /// already keep it.
  static Future<Directory> _databaseDirectory() async {
    if (!Platform.isMacOS) return getApplicationDocumentsDirectory();
    final supportDirectory = await getApplicationSupportDirectory();
    await supportDirectory.create(recursive: true);
    return supportDirectory;
  }

  /// [HomeServerEnv.syncConfig] with a cached DB path.
  ///
  /// [appName] is snake_case (e.g. `workbench`). Derives:
  /// - DB prefs key / file: `{stem}_powersync_database_path` / `{stem}_powersync.db`
  ///
  /// [localDatabaseStem] defaults to [appName]; pass a different stem only when
  /// an existing install already uses another filename (e.g. Harmonic).
  static SyncConfig build({
    SharedPreferences? preferences,
    Future<String> Function()? databasePath,
    required String appName,
    required int powersyncPort,
    required int postgrestPort,
    required Schema schema,
    required UploadSettings upload,
    String? localDatabaseStem,
    String? pathKey,
    String? fileName,
    ConnectionSettings connection = const ConnectionSettings.alwaysOn(),
    int llmProxyPort = 3002,
    List<Future<void> Function(PowerSyncDatabase)> startupHooks = const [],
    void Function(String)? onSyncError,
    PowerSyncOpenFactory Function(String databasePath)? openFactory,
  }) {
    if (preferences == null && databasePath == null) {
      throw ArgumentError('preferences or databasePath is required');
    }
    final stem = localDatabaseStem ?? appName;
    return HomeServerEnv.syncConfig(
      databasePath:
          databasePath ??
          () => resolveDatabasePath(
            preferences!,
            pathKey: pathKey ?? '${stem}_powersync_database_path',
            fileName: fileName ?? '${stem}_powersync.db',
          ),
      appName: appName,
      powersyncPort: powersyncPort,
      postgrestPort: postgrestPort,
      schema: schema,
      upload: upload,
      connection: connection,
      llmProxyPort: llmProxyPort,
      startupHooks: startupHooks,
      onSyncError: onSyncError,
      openFactory: openFactory,
    );
  }
}
