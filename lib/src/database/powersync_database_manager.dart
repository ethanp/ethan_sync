import 'dart:io';

import 'package:ethan_utils/ethan_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:powersync/powersync.dart';

import 'launched_sqlite_open_factory.dart';
import 'purge_foreign_crud.dart';
import 'rewrite_powersync_sdk_jargon.dart';

const _log = ELogger('PowerSyncDatabaseManager');

/// Owns the local [PowerSyncDatabase] lifecycle.
///
/// Hides opening (path resolution, parent-directory creation, schema, log
/// wiring, startup hooks), connector (re)attachment, and status derivation
/// behind a small surface. Query access is via [database]: this manager owns
/// the connection, not the query API, so apps read/write through the database
/// directly while never touching open/connect/retry plumbing.
class PowerSyncDatabaseManager._(
  /// The opened local database, for reads and writes.
  final PowerSyncDatabase database,
) {
  /// Opens and initializes the local database. [databasePath] is injected so
  /// apps keep their own path policy (e.g. a SharedPreferences cache vs. the
  /// documents directory). After initialize, foreign [ps_crud] rows (tables
  /// not in [schema]) are purged, then [startupHooks] run (e.g. JWT checks or
  /// app-specific orphan cleanup).
  static Future<PowerSyncDatabaseManager> open({
    required Schema schema,
    required Future<String> Function() databasePath,
    Level? logLevel,
    List<Future<void> Function(PowerSyncDatabase)> startupHooks = const [],
    PowerSyncOpenFactory Function(String databasePath)? openFactory,
  }) async {
    final path = await databasePath();
    _ensureParentDirectory(path);

    final PowerSyncOpenFactory? databaseOpenFactory =
        openFactory?.call(path) ??
        (Platform.isMacOS && !Platform.environment.containsKey('FLUTTER_TEST')
            ? LaunchedSqliteOpenFactory(path: path)
            : null);
    final database = databaseOpenFactory == null
        ? PowerSyncDatabase(
            schema: schema,
            path: path,
            logger: _loggerThatRewritesSdkJargon(logLevel),
          )
        : PowerSyncDatabase.withFactory(
            databaseOpenFactory,
            schema: schema,
            logger: _loggerThatRewritesSdkJargon(logLevel),
          );

    try {
      await database.initialize();
      // Drop upload ops for tables this schema does not own (e.g. leftover
      // rows after apps shared a local DB filename).
      await purgeForeignCrudEntries(database, schema);
      for (final hook in startupHooks) {
        await hook(database);
      }
      return PowerSyncDatabaseManager._(database);
    } catch (error, stackTrace) {
      _log.error('PowerSync initialization failed at $path', error, stackTrace);
      rethrow;
    }
  }

  /// (Re)attaches [connector]. Calling again with a connector built for a new
  /// host swaps it; PowerSync's retry timer then targets the new endpoint.
  Future<void> connect(
    PowerSyncBackendConnector connector, {
    Duration? retryDelay,
  }) => database.connect(
    connector: connector,
    options: SyncOptions(retryDelay: retryDelay),
  );

  Future<void> disconnect() => database.disconnect();

  Future<CrudBatch?> getCrudBatch({int? limit}) =>
      database.getCrudBatch(limit: limit ?? 100);

  Stream<SyncStatus> get statusStream => database.statusStream;

  SyncStatus get currentStatus => database.currentStatus;

  /// Emits once each time a download phase finishes while connected.
  Stream<void> get downloadCompletedStream {
    var wasDownloading = false;
    return database.statusStream
        .where((status) {
          final completed =
              wasDownloading && !status.downloading && status.connected;
          wasDownloading = status.downloading;
          return completed;
        })
        .map((_) {});
  }

  static void _ensureParentDirectory(String path) {
    final parent = Directory(p.dirname(path));
    if (parent.existsSync()) return;
    _log.log('Creating database directory: ${parent.path}');
    parent.createSync(recursive: true);
  }

  static Logger _loggerThatRewritesSdkJargon(Level? level) {
    final internal = ELogger('PowerSync');
    final logger = Logger.detached('PowerSync')
      ..level = level ?? (kDebugMode ? Level.INFO : Level.WARNING);
    logger.onRecord.listen((record) {
      final plainEnglish = rewritePowerSyncSdkJargon(record.message);
      if (record.level >= Level.SEVERE) {
        internal.error(plainEnglish, record.error, record.stackTrace);
      } else if (record.level >= Level.WARNING) {
        // SDK attaches the real failure on warning records (upload errors,
        // etc.). Fold it into this line so the cause is visible without
        // hunting a prior PowerSyncUpload / PostgREST log. Skip the stack —
        // retries would otherwise spam frames.
        final message = record.error == null
            ? plainEnglish
            : '$plainEnglish Cause: ${record.error}';
        internal.warn(message);
      } else {
        // SDK info (connect/checkpoint chatter) is diagnostic noise by default.
        internal.fine(plainEnglish);
      }
    });
    return logger;
  }
}
