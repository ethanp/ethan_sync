import 'package:powersync_core/powersync_core.dart';

import 'postgrest_crud_uploader.dart';

/// Counts from uploading one [CrudBatch].
class const BatchUploadResult({
  required final int uploaded,
  required final int discarded,
});

/// How a batch of CRUD ops is ordered and dispatched to the [PostgrestCrudUploader].
///
/// Apps differ only here. `TieredBatchUploadStrategy` uploads parent rows before
/// the rows that refer to them, with PUTs sent as arrays.
/// `CoalescingBatchUploadStrategy` merges repeated PATCHes of a row and reports
/// progress as it uploads one op at a time. The connector is otherwise
/// identical, so this is the single polymorphic seam.
abstract class const CrudBatchUploadStrategy() {
  Future<BatchUploadResult> upload(
    CrudBatch batch,
    PostgrestCrudUploader uploader,
  );
}
