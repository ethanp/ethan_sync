import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../riverpod/sync_connection_providers.dart';

/// Deep entry for "make sync healthy": probe hosts, pick a reachable one, and
/// connect when needed. UI observes status; it does not orchestrate these steps.
class SyncEnsure(final Ref _ref) {
  /// Probe candidates, refine the active host, and connect if still offline
  /// while the selected host is reachable.
  Future<void> ensureConnected() async {
    final controller = await _ref.read(syncConnectionProvider.future);
    await controller.recheckHostThenConnect('ensure connected');
  }

  /// Manual route switch. [syncConnectionProvider] reconnects on the host
  /// change, so connecting here too would tear that connection down again.
  void switchHost(String host) =>
      _ref.read(hostResolverProvider.notifier).setHost(host);

  /// Force a reconnect to the current host (debug / recovery).
  Future<void> reconnect({String reason = 'manual reconnect'}) async {
    final controller = await _ref.read(syncConnectionProvider.future);
    await controller.connect(reason);
  }
}

final syncEnsureProvider = Provider<SyncEnsure>((ref) => SyncEnsure(ref));
