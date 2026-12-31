import 'package:ethan_utils/headless.dart';
import 'package:http/http.dart' as http;
import 'package:powersync_core/powersync_core.dart';

import 'postgrest_crud_uploader.dart';
import 'upload_strategy.dart';

/// Uploads a [CrudBatch] in foreign-key-safe tier order.
///
/// Puts run parent-first as PostgREST array POSTs (one HTTP call per table
/// chunk) so a Health-kit series does not open dozens of connections. Patches
/// then run parent-first one row at a time. Deletes run child-first so parents
/// are only removed after children release them.
///
/// Ops on tables outside the dependency graph upload last within each phase.
///
/// The FK [dependencies] map (table -> tables it references) is app-supplied,
/// so the same tiering machinery serves any schema.
class TieredBatchUploadStrategy({
  required Map<String, Set<String>> dependencies,
}) extends CrudBatchUploadStrategy {
  final _ForeignKeyUploadTiers _foreignKeyTiers = _ForeignKeyUploadTiers(
    dependencies,
  );

  @override
  Future<BatchUploadResult> upload(
    CrudBatch batch,
    PostgrestCrudUploader uploader,
  ) async {
    var uploaded = 0;
    var discarded = 0;
    final client = http.Client();
    try {
      final ops = _netOpsOfRowsDeletedInThisBatch(batch.crud);
      final putDiscarded = await _uploadPutsParentFirst(ops, uploader, client);
      discarded += putDiscarded;
      uploaded +=
          ops.whereL((op) => op.op == UpdateType.put).length - putDiscarded;

      await _uploadPatchesParentFirst(ops, uploader, client, (wasDiscarded) {
        if (wasDiscarded) {
          discarded++;
        } else {
          uploaded++;
        }
      });
      await _uploadDeletesChildFirst(ops, uploader, client, (wasDiscarded) {
        if (wasDiscarded) {
          discarded++;
        } else {
          uploaded++;
        }
      });
    } finally {
      client.close();
    }
    return BatchUploadResult(uploaded: uploaded, discarded: discarded);
  }

  Future<int> _uploadPutsParentFirst(
    List<CrudEntry> ops,
    PostgrestCrudUploader uploader,
    http.Client client,
  ) async {
    var discarded = 0;
    final putOps = ops.whereL((op) => op.op == UpdateType.put);
    for (final tier in _foreignKeyTiers.tiers) {
      discarded += await uploader.uploadPuts(
        putOps.whereL((op) => tier.contains(op.table)),
        client,
      );
    }
    discarded += await uploader.uploadPuts(
      putOps.whereL((op) => !_foreignKeyTiers.allTables.contains(op.table)),
      client,
    );
    return discarded;
  }

  Future<void> _uploadPatchesParentFirst(
    List<CrudEntry> ops,
    PostgrestCrudUploader uploader,
    http.Client client,
    void Function(bool) countDiscardedOrUploaded,
  ) async {
    final patchOps = ops.whereL((op) => op.op == UpdateType.patch);
    for (final tier in _foreignKeyTiers.tiers) {
      await _uploadOneByOne(
        patchOps.whereL((op) => tier.contains(op.table)),
        uploader,
        client,
        countDiscardedOrUploaded,
      );
    }
    await _uploadOneByOne(
      patchOps.whereL((op) => !_foreignKeyTiers.allTables.contains(op.table)),
      uploader,
      client,
      countDiscardedOrUploaded,
    );
  }

  Future<void> _uploadDeletesChildFirst(
    List<CrudEntry> ops,
    PostgrestCrudUploader uploader,
    http.Client client,
    void Function(bool) countDiscardedOrUploaded,
  ) async {
    final deleteOps = ops.whereL((op) => op.op == UpdateType.delete);
    for (final tier in _foreignKeyTiers.tiers.reversed) {
      await _uploadOneByOne(
        deleteOps.whereL((op) => tier.contains(op.table)),
        uploader,
        client,
        countDiscardedOrUploaded,
      );
    }
    await _uploadOneByOne(
      deleteOps.whereL((op) => !_foreignKeyTiers.allTables.contains(op.table)),
      uploader,
      client,
      countDiscardedOrUploaded,
    );
  }

  /// Only a row's ops after its last DELETE in this batch count. Writes before
  /// that delete must not upload: sending them first can rewrite a live server
  /// PK (PostgREST `on_conflict` merge) and trip child FKs. A PUT after the
  /// delete re-creates the row, so the delete is dropped instead — deletes
  /// upload after puts and would remove the re-created row.
  static List<CrudEntry> _netOpsOfRowsDeletedInThisBatch(List<CrudEntry> ops) {
    final lastDeleteIndexByRow = <String, int>{
      for (final (index, op) in ops.indexed)
        if (op.op == UpdateType.delete) _rowKey(op): index,
    };
    if (lastDeleteIndexByRow.isEmpty) return ops;
    final recreatedRows = {
      for (final (index, op) in ops.indexed)
        if (op.op == UpdateType.put &&
            index > (lastDeleteIndexByRow[_rowKey(op)] ?? ops.length))
          _rowKey(op),
    };
    return [
      for (final (index, op) in ops.indexed)
        if (_survivesDeleteInThisBatch(
          op,
          index: index,
          lastDeleteIndex: lastDeleteIndexByRow[_rowKey(op)],
          recreatedRows: recreatedRows,
        ))
          op,
    ];
  }

  static bool _survivesDeleteInThisBatch(
    CrudEntry op, {
    required int index,
    required int? lastDeleteIndex,
    required Set<String> recreatedRows,
  }) {
    if (lastDeleteIndex == null) return true;
    if (op.op != UpdateType.delete) return index > lastDeleteIndex;
    return index == lastDeleteIndex && !recreatedRows.contains(_rowKey(op));
  }

  static String _rowKey(CrudEntry op) => '${op.table}:${op.id}';

  Future<void> _uploadOneByOne(
    List<CrudEntry> ops,
    PostgrestCrudUploader uploader,
    http.Client client,
    void Function(bool) countDiscardedOrUploaded,
  ) async {
    for (final op in ops) {
      countDiscardedOrUploaded(await uploader.upload(op, client));
    }
  }
}

/// FK dependency graph for upload ordering.
///
/// [tiers] is a topological sort of the supplied dependency map: every table in
/// tier N references only tables in tiers 0..N-1.
class _ForeignKeyUploadTiers(Map<String, Set<String>> dependencies) {
  final List<Set<String>> tiers = _topologicalTiers(dependencies);
  final Set<String> allTables = dependencies.keys.toSet();

  static List<Set<String>> _topologicalTiers(
    Map<String, Set<String>> dependencies,
  ) {
    final remaining = Map.of(dependencies);
    final placed = <String>{};
    final uploadTiers = <Set<String>>[];

    while (remaining.isNotEmpty) {
      final tier = remaining.entries
          .where((tableEntry) => tableEntry.value.every(placed.contains))
          .map((tableEntry) => tableEntry.key)
          .toSet();
      if (tier.isEmpty) {
        throw StateError('Circular FK dependency in: ${remaining.keys}');
      }
      uploadTiers.add(tier);
      placed.addAll(tier);
      tier.forEach(remaining.remove);
    }

    return uploadTiers;
  }
}
