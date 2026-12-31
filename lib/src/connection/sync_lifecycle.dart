import 'package:ethan_utils/ethan_utils.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../riverpod/sync_providers.dart';
import '../riverpod/sync_connection_providers.dart';

const _log = ELogger('SyncLifecycle');

/// Boots shared sync for an app: one deep call instead of probe / pre-warm
/// choreography in `main`.
class const SyncLifecycle._() {
  /// Opens the DB and starts the connection controller, whose
  /// [ConnectionSettings.initialConnect] policy owns the launch connect.
  /// Networking still settling at launch is picked up by the controller's
  /// disconnected backoff, which rechecks hosts until one answers.
  static Future<void> start(
    ProviderContainer container, {
    bool followAppForeground = true,
  }) async {
    try {
      await container.read(syncConnectionProvider.future);
    } catch (error, stackTrace) {
      _log.error('Sync bootstrap failed', error, stackTrace);
      rethrow;
    } finally {
      if (followAppForeground) {
        container.read(syncWhileAppForegroundProvider);
      }
    }
  }
}
