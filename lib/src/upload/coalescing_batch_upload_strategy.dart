import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:powersync/powersync.dart';

import 'postgrest_crud_uploader.dart';
import 'upload_strategy.dart';

/// Progress through a single coalesced upload batch. `null` (on the notifier)
/// means idle.
class const UploadProgress({
  required final int completed,
  required final int totalCrudOperations,
}) {
  double get fraction =>
      totalCrudOperations > 0 ? completed / totalCrudOperations : 0;

  bool get isComplete => completed >= totalCrudOperations;
}

/// Optional hooks for surfacing per-batch / per-op detail (e.g. semantic upload
/// logging). Defaults to no-ops so the strategy stays usable without it.
abstract class const CoalescingUploadObserver() {
  void onUploadBatchPrepared({
    required List<CrudEntry> queueEntries,
    required List<CrudEntry> uploadOps,
  }) {}

  Future<void> onUploadOperationStarting(CrudEntry op) async {}

  Future<void> onUploadOperationFailed(
    CrudEntry op,
    Object error,
    StackTrace stack,
  ) async {}
}

class const _NoopObserver() extends CoalescingUploadObserver;

/// Uploads a [CrudBatch] sequentially after coalescing successive PATCHes to the
/// same row into one HTTP call, reporting progress through [progress].
///
/// Quick repeated writes (e.g. reorder + toggle on the same row) collapse
/// into a single PATCH so the network sees one op instead of several. Order is
/// preserved otherwise; mixed put/patch/delete runs on the same row are left
/// untouched. Progress is published on [progress] (idle = `null`) so a UI layer
/// can render an upload bar.
class CoalescingBatchUploadStrategy({
  ValueNotifier<UploadProgress?>? progress,
  final CoalescingUploadObserver _observer = const _NoopObserver(),
}) extends CrudBatchUploadStrategy {
  /// Upload progress for the current batch; `null` when idle.
  final ValueNotifier<UploadProgress?> progress =
      progress ?? ValueNotifier<UploadProgress?>(null);

  @override
  Future<BatchUploadResult> upload(
    CrudBatch batch,
    PostgrestCrudUploader uploader,
  ) async {
    final uploadOps = _coalesceDuplicateRowPatches(batch.crud);
    _observer.onUploadBatchPrepared(
      queueEntries: batch.crud,
      uploadOps: uploadOps,
    );

    progress.value = UploadProgress(
      completed: 0,
      totalCrudOperations: uploadOps.length,
    );

    final client = http.Client();
    var uploaded = 0;
    var discarded = 0;
    try {
      for (final (index, op) in uploadOps.indexed) {
        await _observer.onUploadOperationStarting(op);
        try {
          if (await uploader.upload(op, client)) {
            discarded++;
          } else {
            uploaded++;
          }
        } catch (error, stack) {
          await _observer.onUploadOperationFailed(op, error, stack);
          rethrow;
        }
        progress.value = UploadProgress(
          completed: index + 1,
          totalCrudOperations: uploadOps.length,
        );
      }
      return BatchUploadResult(uploaded: uploaded, discarded: discarded);
    } finally {
      client.close();
      progress.value = null;
    }
  }

  /// Combines multiple PATCH [CrudEntry] rows for the same table/id into one
  /// upload. Runs of mixed op types for a row are left as-is.
  static List<CrudEntry> _coalesceDuplicateRowPatches(List<CrudEntry> crud) {
    if (crud.isEmpty) return crud;
    final processedKeys = <String>{};
    final coalescedOps = <CrudEntry>[];
    for (final op in crud) {
      final key = '${op.table}\x1e${op.id}';
      if (processedKeys.contains(key)) continue;
      processedKeys.add(key);
      final sameRowOps = crud
          .where((other) => other.table == op.table && other.id == op.id)
          .toList();
      if (sameRowOps.length == 1) {
        coalescedOps.add(op);
        continue;
      }
      final allPatch = sameRowOps.every(
        (other) => other.op == UpdateType.patch,
      );
      if (allPatch) {
        coalescedOps.add(_mergePatchesLastWriteWins(sameRowOps));
      } else {
        coalescedOps.addAll(sameRowOps);
      }
    }
    return coalescedOps;
  }

  static CrudEntry _mergePatchesLastWriteWins(List<CrudEntry> patches) {
    assert(patches.isNotEmpty);
    final first = patches.first;
    final mergedOpData = <String, dynamic>{};
    for (final patch in patches) {
      if (patch.opData != null) {
        mergedOpData.addAll(Map<String, dynamic>.from(patch.opData!));
      }
    }
    final last = patches.last;
    return CrudEntry(
      first.clientId,
      UpdateType.patch,
      first.table,
      first.id,
      first.transactionId,
      mergedOpData.isEmpty ? null : mergedOpData,
      previousValues: last.previousValues,
      metadata: last.metadata,
    );
  }
}
