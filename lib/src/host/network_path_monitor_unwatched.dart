/// The network path of a program that cannot watch it: it never reports a
/// change, and always counts as online.
class NetworkPathMonitor() {
  Stream<void> get pathChanges => const Stream.empty();

  bool get isOnline => true;

  void startListeningForPathChanges() {}

  void dispose() {}
}
