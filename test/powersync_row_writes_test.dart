import 'dart:io';

import 'package:ethan_sync/ethan_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/sqlite_async.dart';

void main() {
  late Directory directory;
  late SqliteDatabase database;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('row_writes');
    database = SqliteDatabase(path: '${directory.path}/test.db');
    await database.execute(
      'CREATE TABLE plants (id TEXT PRIMARY KEY, name TEXT, bed TEXT, '
      'created_at TEXT, updated_at TEXT, is_deleted INTEGER)',
    );
  });
  tearDown(() async {
    await database.close();
    await directory.delete(recursive: true);
  });

  Future<void> plant(String id, {String bed = 'north', int isDeleted = 0}) =>
      database.upsert('plants', {
        'id': id,
        'name': id,
        'bed': bed,
        'updated_at': 'before',
        'is_deleted': isDeleted,
      });

  Future<Map<String, Object?>> stored(String id) =>
      database.get('SELECT * FROM plants WHERE id = ?', [id]);

  test('an update keeps the insert-only columns and those not given', () async {
    for (final (name, createdAt) in [('Fern', 'first'), ('Moss', 'second')]) {
      await database.upsert(
        'plants',
        {'id': 'a', 'name': name, if (name == 'Fern') 'bed': 'north'},
        onlyWhenNew: {'created_at': createdAt},
      );
    }
    final Map<String, Object?> row = await stored('a');
    expect(row['name'], 'Moss');
    expect(row['bed'], 'north');
    expect(row['created_at'], 'first');
  });

  test('upserts in a transaction are undone together', () async {
    await plant('a');
    await expectLater(
      database.writeTransaction((transaction) async {
        await transaction.upsert('plants', {'id': 'a', 'name': 'changed'});
        await transaction.upsert('plants', {'id': 'b', 'name': 'added'});
        throw StateError('stop');
      }),
      throwsStateError,
    );
    expect((await stored('a'))['name'], 'a');
    expect(await database.getAll('SELECT id FROM plants'), hasLength(1));
  });

  test('a soft delete marks only the row it names', () async {
    await plant('a');
    await plant('b');
    await database.softDelete('plants', 'a');
    final Map<String, Object?> removed = await stored('a');
    expect(removed['is_deleted'], 1);
    expect(DateTime.parse(removed['updated_at']! as String).isUtc, isTrue);
    expect((await stored('b'))['is_deleted'], 0);
  });

  test('a soft delete by condition skips rows already removed', () async {
    await plant('a');
    await plant('b', bed: 'south');
    await plant('gone', isDeleted: 1);
    await plant('c', bed: 'west');
    await database.writeTransaction(
      (transaction) => transaction.softDeleteWhere(
        'plants',
        'bed = ? OR bed = ?',
        ['north', 'south'],
      ),
    );
    expect((await stored('a'))['is_deleted'], 1);
    expect((await stored('b'))['is_deleted'], 1);
    expect((await stored('gone'))['updated_at'], 'before');
    expect((await stored('c'))['is_deleted'], 0);
  });
}
