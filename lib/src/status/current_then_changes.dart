import 'dart:async';

extension CurrentThenChanges<T> on Stream<T> {
  /// Emits [currentValue], read at the moment of listening, then every change
  /// on this broadcast stream.
  ///
  /// Use it for providers over a broadcast source. Riverpod pauses a provider
  /// nobody is watching, and an `async*` body of `yield current` followed by
  /// `yield* changes` that is paused on the `yield` has not subscribed to
  /// [this] yet, so changes made meanwhile are lost and the stale value stays
  /// until the next change. Here the subscription starts together with the
  /// first value and is never paused; the newest change made during a pause is
  /// emitted on resume, older ones are dropped.
  Stream<T> precededByCurrent(T Function() currentValue) {
    late final StreamController<T> followed;
    StreamSubscription<T>? changes;
    void Function()? emitNewestMissedChange;
    followed = StreamController<T>(
      onListen: () {
        followed.add(currentValue());
        changes = listen(
          (change) {
            if (followed.isPaused) {
              emitNewestMissedChange = () => followed.add(change);
            } else {
              followed.add(change);
            }
          },
          onError: followed.addError,
          onDone: followed.close,
        );
      },
      onResume: () {
        emitNewestMissedChange?.call();
        emitNewestMissedChange = null;
      },
      onCancel: () => changes?.cancel(),
    );
    return followed.stream;
  }
}
