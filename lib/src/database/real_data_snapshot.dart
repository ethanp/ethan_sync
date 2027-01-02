import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:powersync/powersync.dart';
import 'package:powersync/sqlite_async.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;

/// The app's real rows, exported from the home-server Postgres by
/// `ethan_sync/scripts/export_real_data_snapshot.sh` into `<app>/.real_data/`.
///
/// [openWith] loads them into an in-memory SQLite database shaped by the app's
/// PowerSync [Schema], so DAOs that take a [SqliteConnection] read real data
/// in host `flutter test` runs exactly as they read the phone's database.
class RealDataSnapshot(final Directory snapshotDirectory) {
  /// The snapshot of the package that `flutter test` is running in.
  factory ofPackageUnderTest() =>
      RealDataSnapshot(Directory(p.join(Directory.current.path, '.real_data')));

  /// Pass as a test's `skip:` so real-data tests skip until exported.
  String? get skipReasonUntilExported =>
      File(p.join(snapshotDirectory.path, 'exported_at')).existsSync()
      ? null
      : 'No real-data snapshot in ${snapshotDirectory.path}. Export one with '
            '../ethan_sync/scripts/export_real_data_snapshot.sh';

  /// Pass as the `skip:` of a test that needs rows of [tableNames]. A snapshot
  /// exported before a table existed has no file for it, and [openWith] would
  /// leave that table empty.
  String? skipReasonUntilTablesExported(List<String> tableNames) {
    if (skipReasonUntilExported case final String reason) return reason;
    final List<String> missingTables = [
      for (final tableName in tableNames)
        if (!_exportFileOf(tableName).existsSync()) tableName,
    ];
    if (missingTables.isEmpty) return null;
    return 'The real-data snapshot in ${snapshotDirectory.path} has no '
        '${missingTables.join(', ')}. Export with '
        '../ethan_sync/scripts/export_real_data_snapshot.sh '
        '${missingTables.join(' ')}';
  }

  DateTime get exportedAt => DateTime.parse(
    File(p.join(snapshotDirectory.path, 'exported_at'))
        .readAsStringSync()
        .trim(),
  );

  /// Tables in [schema] without an exported file stay empty.
  /// Close the returned database when the test is done. It lives in memory, so
  /// no copy of the rows is left on disk, also when a test run is killed.
  Future<SqliteDatabase> openWith(Schema schema) async {
    final sqlite = SqliteDatabase.singleConnection(
      SqliteConnection.synchronousWrapper(sqlite3.openInMemory()),
    );
    await sqlite.writeTransaction((transaction) async {
      for (final table in schema.tables) {
        await transaction.execute(_createTableSql(table));
        await transaction.executeBatch(
          'INSERT INTO ${table.viewName} (id, '
          '${table.columns.map((column) => column.name).join(', ')}) '
          'VALUES (?${', ?' * table.columns.length})',
          [
            for (final exportedRow in _exportedRows(table))
              [
                exportedRow['id']?.toString(),
                ...table.columns.map(
                  (column) =>
                      _asLocalValue(exportedRow[column.name], column.type),
                ),
              ],
          ],
        );
      }
    });
    return sqlite;
  }

  String _createTableSql(Table table) =>
      'CREATE TABLE ${table.viewName} (id TEXT PRIMARY KEY'
      '${table.columns.map((column) => ', ${column.name} ${column.type.sqlite}').join()})';

  File _exportFileOf(String tableName) =>
      File(p.join(snapshotDirectory.path, '$tableName.json'));

  List<Map<String, Object?>> _exportedRows(Table table) {
    final File exportFile = _exportFileOf(table.name);
    if (!exportFile.existsSync()) return const [];
    return (jsonDecode(exportFile.readAsStringSync()) as List)
        .cast<Map<String, Object?>>();
  }

  /// Postgres columns typed tighter than the local schema arrive as JSON
  /// values; PowerSync stores them as text or 0/1 integers.
  Object? _asLocalValue(Object? exportedValue, ColumnType columnType) =>
      switch ((exportedValue, columnType)) {
        (null, _) => null,
        (final bool flag, _) => flag ? 1 : 0,
        (final Map<String, Object?> jsonObject, _) => jsonEncode(jsonObject),
        (final List<Object?> jsonList, _) => jsonEncode(jsonList),
        (final num number, ColumnType.text) => number.toString(),
        _ => exportedValue,
      };
}
