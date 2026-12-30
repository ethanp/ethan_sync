import 'dart:async';

/// When the first backend connection is attempted after startup.
///
/// Replaces the old `PowersyncManager(deferInitialConnect: bool)` flag with an
/// explicit policy object: an empty local store connects immediately, while a
/// populated one can defer to avoid sync locking the DB during first-frame work.
abstract class const InitialConnectPolicy() {
  /// Invokes [connect] (with a debug reason) when the policy decides it is time.
  void scheduleInitialConnect(Future<void> Function(String reason) connect);
}

/// Connects right away. Used when there is nothing cached locally yet.
class const ImmediateInitialConnect() extends InitialConnectPolicy {
  @override
  void scheduleInitialConnect(Future<void> Function(String reason) connect) {
    unawaited(connect('app launch'));
  }
}

/// Connects after [delay], letting the UI settle first. Used when a populated
/// local store means the user already has data to look at.
class const DeferredInitialConnect({
  final Duration delay = const Duration(seconds: 10),
}) extends InitialConnectPolicy {
  @override
  void scheduleInitialConnect(Future<void> Function(String reason) connect) {
    Timer(delay, () => unawaited(connect('app launch (deferred)')));
  }
}
