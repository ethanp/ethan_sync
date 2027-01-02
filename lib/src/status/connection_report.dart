import 'package:ethan_ui/ethan_ui.dart' show EStatusTone;
import 'package:ethan_utils/ethan_utils.dart';

import '../host/route_checks.dart';
import 'sync_phase.dart';
import 'sync_status_details.dart';

/// The one verdict the connection card leads with: is this device's data
/// current, and if not, why not.
///
/// Built from the sync stream and the route checks together, because either
/// alone misleads: a server that answers is not a sync that is connected.
class const ConnectionReport({
  required final String headline,
  required final String explanation,
  required final EStatusTone tone,

  /// The raw failure behind the headline, for copying. Null when nothing
  /// failed, or when the explanation already says it all.
  final String? cause,
}) {
  /// A connect normally takes a second or two. Past this it is a problem to
  /// report, not a wait to sit through. PowerSync flips between connecting and
  /// not connected on every retry, so the elapsed time decides, not the phase.
  static const _patienceWhileConnecting = Duration(seconds: 15);

  factory from({
    required SyncStatusDetails details,
    required RouteChecks routeChecks,
    required String routeLabel,
    required List<String> allRouteLabels,
    required bool isPaused,
    required bool isDeviceOnline,
    required Duration disconnectedFor,
  }) {
    if (isPaused) {
      return ConnectionReport(
        headline: 'Sync paused',
        explanation:
            'Nothing is sent or received until you sync again. '
            '${_dataAge(details)}',
        tone: EStatusTone.muted,
      );
    }
    return switch (details.phase) {
      SyncPhase.error when details.isSignInRefused => ConnectionReport(
        headline: 'Sign-in refused',
        explanation:
            "The server did not accept this app's sign-in. Changes made here "
            'are kept, and upload once it does.'
            '${details.connected ? '' : ' ${_dataAge(details)}'}',
        tone: EStatusTone.danger,
        cause: details.errorMessage,
      ),
      SyncPhase.error => ConnectionReport(
        headline: 'Sync error',
        explanation:
            'The server answered with an error. Sync retries on its own.'
            '${details.connected ? '' : ' ${_dataAge(details)}'}',
        tone: EStatusTone.danger,
        cause: details.errorMessage,
      ),
      SyncPhase.downloading => _downloading(details, routeLabel),
      SyncPhase.uploading => ConnectionReport(
        headline: 'Uploading changes',
        explanation: 'Sending changes made here over $routeLabel.',
        tone: EStatusTone.accent,
      ),
      SyncPhase.waitingToUpload => ConnectionReport(
        headline: 'Waiting to upload',
        explanation:
            'Resting between syncs. They upload at the next one, within a '
            'minute.',
        tone: EStatusTone.pending,
      ),
      SyncPhase.synced => _synced(details, routeLabel),
      SyncPhase.connecting when details.connected => ConnectionReport(
        headline: 'Waiting for the first download',
        explanation: 'Connected over $routeLabel.',
        tone: EStatusTone.accent,
      ),
      SyncPhase.connecting || SyncPhase.offline => _disconnected(
        details: details,
        routeChecks: routeChecks,
        routeLabel: routeLabel,
        allRouteLabels: allRouteLabels,
        isDeviceOnline: isDeviceOnline,
        disconnectedFor: disconnectedFor,
      ),
    };
  }

  static ConnectionReport _downloading(
    SyncStatusDetails details,
    String routeLabel,
  ) {
    final double? fraction = details.downloadFraction;
    final String progress = fraction == null
        ? 'Receiving'
        : '${(fraction * 100).round()}% of ${details.totalOperations} changes';
    return ConnectionReport(
      headline: details.hasSynced
          ? 'Downloading changes'
          : 'Downloading everything for the first time',
      explanation: '$progress over $routeLabel.',
      tone: EStatusTone.accent,
    );
  }

  static ConnectionReport _synced(
    SyncStatusDetails details,
    String routeLabel,
  ) {
    if (!details.connected) {
      return const ConnectionReport(
        headline: 'Up to date',
        explanation: 'Resting between syncs. The next one is within a minute.',
        tone: EStatusTone.success,
      );
    }
    if (details.pendingUploads > 0) {
      return ConnectionReport(
        headline: 'Waiting to upload',
        explanation:
            'Connected over $routeLabel and receiving, but changes made here '
            'have not reached the server yet.',
        tone: EStatusTone.pending,
      );
    }
    return ConnectionReport(
      headline: 'Up to date',
      explanation:
          'Connected over $routeLabel. Changes from other devices arrive '
          'within seconds.',
      tone: EStatusTone.success,
    );
  }

  static ConnectionReport _disconnected({
    required SyncStatusDetails details,
    required RouteChecks routeChecks,
    required String routeLabel,
    required List<String> allRouteLabels,
    required bool isDeviceOnline,
    required Duration disconnectedFor,
  }) {
    if (!isDeviceOnline) {
      return ConnectionReport(
        headline: 'No network',
        explanation:
            'This device is offline. Sync resumes when it is back. '
            '${_dataAge(details)}',
        tone: EStatusTone.warning,
      );
    }
    if (routeChecks.noHostAnswered) {
      final String tailscaleHint = allRouteLabels.contains('Tailscale')
          ? 'Away from home, check that Tailscale is on. '
          : '';
      return ConnectionReport(
        headline: "Can't reach the server",
        explanation:
            '${allRouteLabels.join(' and ')} did not answer. '
            '$tailscaleHint${_dataAge(details)}',
        tone: EStatusTone.warning,
      );
    }
    if (disconnectedFor < _patienceWhileConnecting) {
      return ConnectionReport(
        headline: 'Connecting',
        explanation: 'Opening sync over $routeLabel. ${_dataAge(details)}',
        tone: EStatusTone.accent,
      );
    }
    return ConnectionReport(
      headline: 'Not syncing',
      explanation:
          'The server answers, but sync has not connected for '
          '${_elapsed(disconnectedFor)}. It keeps retrying. '
          '${_dataAge(details)}',
      tone: EStatusTone.warning,
      cause: details.lastConnectFailure,
    );
  }

  static String _dataAge(SyncStatusDetails details) =>
      switch (details.lastSyncedAt) {
        null => 'Nothing has synced to this device yet.',
        final lastSyncedAt =>
          'You are seeing data from ${lastSyncedAt.relativeTimeAgo()}.',
      };

  static String _elapsed(Duration duration) => switch (duration) {
    Duration(inMinutes: 0) => '${duration.inSeconds}s',
    Duration(inHours: 0) => '${duration.inMinutes}m',
    _ => '${duration.inHours}h',
  };
}
