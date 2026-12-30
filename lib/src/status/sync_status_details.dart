import 'package:ethan_utils/ethan_utils.dart';
import 'package:powersync/powersync.dart';

import '../connection/unreachable_backend.dart';
import 'sync_phase.dart';

/// Structured PowerSync status for the phase icon dialog.
class SyncStatusDetails({
  required final SyncPhase phase,
  required final String caption,
  required final bool connected,
  final bool hasSynced = true,
  final bool isBetweenSyncWindows = false,
  final DateTime? lastSyncedAt,
  final int? downloadedOperations,
  final int? totalOperations,
  final int pendingUploads = 0,
  final String? errorMessage,

  /// Why the last attempt failed when that only means the server could not be
  /// reached. Kept apart from [errorMessage], which needs the user's attention.
  final String? lastConnectFailure,
  final String? routeLabel,
}) {
  factory fromStatus(
    SyncStatus? status, {
    required SyncPhase phase,
    required String caption,
    bool isBetweenSyncWindows = false,
    int pendingUploads = 0,
    String? errorMessage,
    String? routeLabel,
  }) {
    if (status == null) {
      return SyncStatusDetails(
        phase: phase,
        caption: caption,
        connected: false,
        hasSynced: false,
        isBetweenSyncWindows: isBetweenSyncWindows,
        pendingUploads: pendingUploads,
        errorMessage: errorMessage.userFacingSyncMessage,
        routeLabel: routeLabel,
      );
    }
    final progress = status.downloadProgress;
    return SyncStatusDetails(
      phase: phase,
      caption: caption,
      connected: status.connected,
      hasSynced: status.hasSynced == true,
      isBetweenSyncWindows: isBetweenSyncWindows,
      lastSyncedAt: status.lastSyncedAt,
      downloadedOperations: progress?.downloadedOperations,
      totalOperations: progress?.totalOperations,
      pendingUploads: pendingUploads,
      errorMessage:
          errorMessage.userFacingSyncMessage ??
          status.anyError.userFacingSyncMessage,
      lastConnectFailure: status.anyError.isUnreachableBackend
          ? status.anyError.toString()
          : null,
      routeLabel: routeLabel,
    );
  }

  double? get downloadFraction {
    if (downloadedOperations == null ||
        totalOperations == null ||
        totalOperations == 0) {
      return null;
    }
    return downloadedOperations! / totalOperations!;
  }

  String get lastSyncedCaption {
    if (lastSyncedAt == null) return 'Never';
    return lastSyncedAt!.relativeTimeAgo(includeClock: true);
  }

  String get waitingToUploadCaption {
    if (pendingUploads == 0) return 'None';
    return pendingUploads == 1 ? '1 change' : '$pendingUploads changes';
  }
}
