import 'package:ethan_utils/headless.dart';
import 'package:powersync_core/powersync_core.dart';

import '../upload/postgrest_crud_uploader.dart';
import '../upload/upload_strategy.dart';
import 'sync_token_signer.dart';

const _log = ELogger('PowerSyncUpload');

/// The single [PowerSyncBackendConnector] for every app.
///
/// Its two responsibilities — minting credentials and flushing the CRUD queue —
/// are fully delegated: [tokenSigner] signs the token, [uploadStrategy] orders and
/// dispatches the batch through [uploader]. App differences live entirely in the
/// injected strategy/uploader, so there is no app-specific branching here.
///
/// PowerSync re-fetches credentials before retrying after every sync error.
/// Each re-fetch first runs [recheckBackendHost], so the SDK's own retry loop
/// fails over (home LAN → Tailscale) instead of retrying a dead host forever.
class ConfigurablePowerSyncConnector({
  required final String Function() currentPowersyncUrl,
  required final Future<void> Function() recheckBackendHost,
  required final SyncTokenSigner tokenSigner,
  required final PostgrestCrudUploader uploader,
  required final CrudBatchUploadStrategy uploadStrategy,

  /// Max ops fetched per CRUD batch. Null uses the PowerSync default.
  final int? crudBatchLimit,
}) extends PowerSyncBackendConnector {
  bool _hasFetchedCredentials = false;

  @override
  Future<PowerSyncCredentials?> fetchCredentials() async {
    // The first fetch follows a connect that already picked the host.
    if (_hasFetchedCredentials) await recheckBackendHost();
    _hasFetchedCredentials = true;
    return PowerSyncCredentials(
      endpoint: currentPowersyncUrl(),
      token: tokenSigner.sign(),
      userId: tokenSigner.userId,
    );
  }

  /// Leaves the batch queued when any of it fails, a refused sign-in included:
  /// PowerSync calls this again with the same changes after its retry delay.
  @override
  Future<void> uploadData(PowerSyncDatabase database) async {
    final batch = await database.getCrudBatch(limit: crudBatchLimit ?? 100);
    if (batch == null) return;

    try {
      await uploadStrategy.upload(batch, uploader);
      await batch.complete();
    } catch (error, stackTrace) {
      // SDK status only says "Data upload error" — log the real cause here.
      _log.error(
        'uploadData failed (${batch.crud.length} ops)',
        error,
        stackTrace,
      );
      rethrow;
    }
  }
}
