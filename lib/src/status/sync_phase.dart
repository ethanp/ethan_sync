import 'package:ethan_utils/ethan_utils.dart';
import 'package:powersync/powersync.dart';

import '../connection/unreachable_backend.dart';

/// Connection/transfer state derivable from a PowerSync [SyncStatus].
enum SyncPhase() {
  connecting,
  downloading,
  uploading,
  synced,

  /// Between sync windows with local changes that upload when the next opens.
  waitingToUpload,
  offline,
  error;

  String get label => nameAsCapitalizedWords;

  factory handshakeCountsAsConnecting(
    SyncStatus status, {
    bool? isOnline,
    String? errorMessage,
    bool isBetweenSyncWindows = false,
    int pendingUploads = 0,
  }) {
    if (errorMessage.shouldSurfaceAsSyncError ||
        status.anyError.shouldSurfaceAsSyncError) {
      return SyncPhase.error;
    }
    if (!status.connected) {
      if (isBetweenSyncWindows &&
          !status.connecting &&
          status.hasSynced == true) {
        return pendingUploads > 0
            ? SyncPhase.waitingToUpload
            : SyncPhase.synced;
      }
      final treatAsOnline = isOnline ?? status.connecting;
      if (status.connecting || treatAsOnline) return SyncPhase.connecting;
      return SyncPhase.offline;
    }
    if (status.downloading) return SyncPhase.downloading;
    if (status.uploading) return SyncPhase.uploading;
    if (status.hasSynced == true) return SyncPhase.synced;
    return SyncPhase.connecting;
  }
}
