import 'dart:io';

import 'package:ethan_sync/ethan_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory snapshotDirectory;
  late RealDataSnapshot snapshot;

  setUp(() {
    snapshotDirectory = Directory.systemTemp.createTempSync('real_data_');
    snapshot = RealDataSnapshot(snapshotDirectory);
  });

  tearDown(() => snapshotDirectory.deleteSync(recursive: true));

  void writeSnapshotFile(String name, String contents) =>
      File(p.join(snapshotDirectory.path, name)).writeAsStringSync(contents);

  test('without a snapshot, a test that needs a table skips', () {
    expect(snapshot.skipReasonUntilTablesExported(['notes']), isNotNull);
  });

  test('a snapshot older than a table skips, naming only that table', () {
    writeSnapshotFile('exported_at', '2026-12-05T17:46:00Z');
    writeSnapshotFile('notes.json', '[]');

    final String? reason = snapshot.skipReasonUntilTablesExported([
      'notes',
      'tags',
    ]);
    expect(reason, endsWith('export_real_data_snapshot.sh tags'));
  });

  test('a snapshot with every table it needs runs the test', () {
    writeSnapshotFile('exported_at', '2026-12-05T17:46:00Z');
    writeSnapshotFile('notes.json', '[]');

    expect(snapshot.skipReasonUntilTablesExported(['notes']), isNull);
  });
}
