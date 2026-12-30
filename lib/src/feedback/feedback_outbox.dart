import 'dart:convert';
import 'dart:io';

import 'package:ethan_utils/ethan_utils.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'feedback_service.dart';
import 'outgoing_feedback.dart';

const _log = ELogger('FeedbackOutbox');

enum FeedbackDelivery() {
  delivered,

  /// Kept on this device until [FeedbackOutbox.deliverWaiting] gets through.
  waitingForServer,
}

/// Feedback on its way out, kept on disk so none is lost to a dead network or
/// a closed app: one JSON file each, deleted once the service has it.
class FeedbackOutbox({
  required final FeedbackService _service,
  required final Future<Directory> Function() _directory,
}) {
  factory inAppSupport(FeedbackService service) => FeedbackOutbox(
    service: service,
    directory: () async => Directory(
      p.join((await getApplicationSupportDirectory()).path, 'feedback_outbox'),
    ),
  );

  Future<void>? _deliveringWaiting;

  /// Throws [FeedbackRefused] when the service will not take it; nothing is
  /// kept then, so the caller still has the only copy.
  Future<FeedbackDelivery> send(OutgoingFeedback feedback) async {
    final file = File(p.join((await _directory()).path, '${feedback.id}.json'));
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(feedback.toJson()), flush: true);
    try {
      await _service.deliver(feedback);
    } on FeedbackServiceUnreachable {
      return FeedbackDelivery.waitingForServer;
    } on FeedbackRefused {
      await _deleteIfPresent(file);
      rethrow;
    }
    await _deleteIfPresent(file);
    return FeedbackDelivery.delivered;
  }

  /// Tries everything still waiting; stops at the first sign that the service
  /// cannot be reached. Overlapping calls share one pass.
  Future<void> deliverWaiting() => _deliveringWaiting ??= _deliverEachWaiting()
      .whenComplete(() => _deliveringWaiting = null);

  Future<void> _deliverEachWaiting() async {
    final Directory directory = await _directory();
    if (!await directory.exists()) return;
    await for (final entry in directory.list()) {
      if (entry is! File || p.extension(entry.path) != '.json') continue;
      try {
        final Object? json = jsonDecode(await entry.readAsString());
        await _service.deliver(
          OutgoingFeedback.fromJson(json as Map<String, dynamic>),
        );
        await _deleteIfPresent(entry);
      } on FeedbackServiceUnreachable {
        return;
      } catch (error, stackTrace) {
        // Kept: a refusal can be this build's fault, and a newer one fix it.
        _log.warn('Could not send ${entry.path}', error, stackTrace);
      }
    }
  }

  /// [send] and [deliverWaiting] can both deliver the same file.
  Future<void> _deleteIfPresent(File file) async {
    try {
      await file.delete();
    } on PathNotFoundException {
      return;
    }
  }
}
