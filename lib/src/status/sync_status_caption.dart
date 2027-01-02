import 'package:ethan_utils/ethan_utils.dart';
import 'package:powersync/powersync.dart';

import '../connection/sign_in_refused.dart';
import '../connection/unreachable_backend.dart';

/// Human-readable PowerSync status for settings tiles and the status dialog.
abstract final class SyncStatusCaption() {
  /// [unreachableRouteLabels] names every route when the latest host check
  /// found none answering, so a down server or tunnel reads differently from a
  /// sync stream that is not open.
  static String fromStatus(
    SyncStatus status, {
    String? routeLabel,
    List<String> unreachableRouteLabels = const [],
    bool isBetweenSyncWindows = false,
    int pendingUploads = 0,
  }) {
    if (status.anyError.shouldSurfaceAsSyncError) {
      return status.anyError.isSignInRefused ? 'Sign-in refused' : 'Sync error';
    }

    if (!status.connected) {
      if (isBetweenSyncWindows &&
          !status.connecting &&
          status.hasSynced == true) {
        if (pendingUploads > 0) {
          return '${pendingUploads == 1 ? '1 change uploads' : '$pendingUploads changes upload'} '
              'at the next sync window';
        }
        return '${_syncedCaption(status)} · idle between sync windows';
      }
      if (status.connecting) {
        return routeLabel == null
            ? 'Connecting...'
            : 'Connecting to $routeLabel...';
      }
      final String offlineReason = unreachableRouteLabels.isEmpty
          ? 'Not connected'
          : "Can't reach ${unreachableRouteLabels.join(' or ')}";
      if (status.hasSynced == true && status.lastSyncedAt != null) {
        return '$offlineReason · last synced '
            '${status.lastSyncedAt!.relativeTimeAgo()}';
      }
      return offlineReason;
    }

    if (status.downloading) {
      final progress = status.downloadProgress;
      if (progress != null && progress.totalOperations > 0) {
        final percent = (progress.downloadedFraction * 100).round();
        return 'Downloading $percent% '
            '(${progress.downloadedOperations}/${progress.totalOperations})';
      }
      return status.hasSynced == true
          ? 'Downloading updates...'
          : 'Downloading library...';
    }

    if (status.uploading) return 'Uploading changes...';

    if (status.hasSynced == true) {
      return routeLabel == null
          ? _syncedCaption(status)
          : '${_syncedCaption(status)} · $routeLabel';
    }

    return 'Connected · waiting for first download';
  }

  static String _syncedCaption(SyncStatus status) {
    final lastSyncedAt = status.lastSyncedAt;
    return lastSyncedAt != null
        ? 'Synced ${lastSyncedAt.relativeTimeAgo()}'
        : 'Synced';
  }
}
