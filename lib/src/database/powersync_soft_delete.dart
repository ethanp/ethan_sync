import 'package:powersync_core/sqlite_async.dart';

/// Removal that keeps the row and sets `is_deleted`, so it reaches every
/// device. The table needs `is_deleted` and `updated_at` columns, and its reads
/// must leave out rows whose `is_deleted` is not 0.
extension PowerSyncSoftDelete on SqliteWriteContext {
  Future<void> softDelete(String table, String id) =>
      softDeleteWhere(table, 'id = ?', [id]);

  /// Rows already removed are not written again.
  Future<void> softDeleteWhere(
    String table,
    String condition,
    List<Object?> parameters,
  ) => execute(
    'UPDATE $table SET is_deleted = 1, updated_at = ? '
    'WHERE ($condition) AND is_deleted = 0',
    [DateTime.now().toUtc().toIso8601String(), ...parameters],
  );
}
