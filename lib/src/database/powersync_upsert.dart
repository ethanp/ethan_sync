import 'package:powersync_core/sqlite_async.dart';
import 'package:sqlite3/common.dart';

extension PowerSyncUpsert on SqliteConnection {
  /// Inserts a row or updates it in place, in its own write transaction, so
  /// concurrent callers cannot both insert the same id. Inside a transaction,
  /// call [PowerSyncUpsertInTransaction.upsert] on its context instead: this
  /// takes the write lock.
  Future<void> upsert(
    String table,
    Map<String, Object?> values, {
    Map<String, Object?> onlyWhenNew = const {},
  }) => writeTransaction(
    (transaction) =>
        transaction.upsert(table, values, onlyWhenNew: onlyWhenNew),
  );
}

extension PowerSyncUpsertInTransaction on SqliteWriteContext {
  /// Inserts a row or updates it in place if a row with the same `id` already
  /// exists. [onlyWhenNew] holds the columns an update must not touch, such as
  /// `created_at`. A column in neither map keeps what is stored.
  ///
  /// Uses INSERT for new rows and UPDATE for existing rows so that PowerSync's
  /// sync layer records the correct operation type. DELETE + INSERT would
  /// generate separate oplog entries that allow an incoming server sync to
  /// overwrite the local change before it is uploaded.
  Future<void> upsert(
    String table,
    Map<String, Object?> values, {
    Map<String, Object?> onlyWhenNew = const {},
  }) async {
    final Object? id = values['id'];
    final existingRow = await getOptional(
      'SELECT id FROM $table WHERE id = ?',
      [id],
    );
    if (existingRow != null) return _update(table, values);
    final Map<String, Object?> inserted = {...values, ...onlyWhenNew};
    try {
      await execute(
        'INSERT INTO $table (${inserted.keys.join(', ')}) '
        'VALUES (${inserted.keys.map((_) => '?').join(', ')})',
        [...inserted.values],
      );
    } on SqliteException catch (error) {
      if (!error.isPrimaryKeyOrUniqueConstraint) rethrow;
      await _update(table, values);
    }
  }

  Future<void> _update(String table, Map<String, Object?> values) {
    final Map<String, Object?> updated = {...values}..remove('id');
    return execute(
      'UPDATE $table SET '
      '${updated.keys.map((column) => '$column = ?').join(', ')} '
      'WHERE id = ?',
      [...updated.values, values['id']],
    );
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
