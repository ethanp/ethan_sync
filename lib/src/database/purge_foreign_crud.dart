import 'package:ethan_utils/headless.dart';
import 'package:powersync_core/powersync_core.dart';

const _log = ELogger('PurgeForeignCrud');

/// Deletes [ps_crud] rows whose table is not in [schema].
///
/// Leftover upload ops from a previously shared local DB (or another app's
/// tables) otherwise block the whole queue — PostgREST 404s on unknown tables
/// and PowerSync retries forever.
Future<int> purgeForeignCrudEntries(
  PowerSyncDatabase database,
  Schema schema,
) async {
  final allowedTables = {for (final table in schema.tables) table.name};
  try {
    final crudRows = await database.getAll(
      "SELECT id, json_extract(data, '\$.type') AS table_name FROM ps_crud",
    );
    final foreignIds = <Object?>[];
    for (final row in crudRows) {
      final tableName = row['table_name'] as String?;
      if (tableName == null || !allowedTables.contains(tableName)) {
        foreignIds.add(row['id']);
      }
    }
    if (foreignIds.isEmpty) return 0;

    final placeholders = List.filled(foreignIds.length, '?').join(', ');
    await database.execute(
      'DELETE FROM ps_crud WHERE id IN ($placeholders)',
      foreignIds,
    );
    _log.warn(
      'Removed ${foreignIds.length} foreign PowerSync upload entries '
      '(not in app schema)',
    );
    return foreignIds.length;
  } catch (error) {
    _log.warn('Could not purge foreign CRUD entries: $error');
    return 0;
  }
}
