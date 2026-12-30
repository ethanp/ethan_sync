import 'package:powersync/sqlite_async.dart';
import 'package:sqlite3/common.dart';

extension PowerSyncUpsert on SqliteConnection {
  /// Inserts a row or updates it in place if a row with the same [idColumn]
  /// already exists.
  ///
  /// Uses INSERT for new rows and UPDATE for existing rows so that PowerSync's
  /// sync layer records the correct operation type. DELETE + INSERT would
  /// generate separate oplog entries that allow an incoming server sync to
  /// overwrite the local change before it is uploaded.
  ///
  /// The check and write run in one write transaction so concurrent callers
  /// cannot both INSERT the same id. Do not call from an existing
  /// writeTransaction — this takes the write lock.
  Future<void> upsert(
    String table,
    Map<String, Object?> values, {
    String idColumn = 'id',
  }) async {
    final updateColumns = values.keys
        .where((column) => column != idColumn)
        .toList();
    final setClause = updateColumns.map((column) => '$column = ?').join(', ');
    final updateSql = 'UPDATE $table SET $setClause WHERE $idColumn = ?';
    final updateParams = [
      ...updateColumns.map((column) => values[column]),
      values[idColumn],
    ];
    final columns = values.keys.toList();
    final insertSql =
        'INSERT INTO $table (${columns.join(', ')}) VALUES (${columns.map((_) => '?').join(', ')})';

    await writeTransaction((tx) async {
      final existingRow = await tx.getOptional(
        'SELECT $idColumn FROM $table WHERE $idColumn = ?',
        [values[idColumn]],
      );
      if (existingRow != null) {
        await tx.execute(updateSql, updateParams);
        return;
      }
      try {
        await tx.execute(insertSql, values.values.toList());
      } on SqliteException catch (error) {
        if (!error.isPrimaryKeyOrUniqueConstraint) rethrow;
        await tx.execute(updateSql, updateParams);
      }
    });
  }
}

extension SqliteConstraintKind on SqliteException {
  static const primaryKey = 1555;
  static const unique = 2067;
  static const rowid = 2579;

  bool get isPrimaryKeyOrUniqueConstraint =>
      extendedResultCode == primaryKey ||
      extendedResultCode == unique ||
      extendedResultCode == rowid;
}
