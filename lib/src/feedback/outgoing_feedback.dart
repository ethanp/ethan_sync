import 'app_feedback.dart';
import 'feedback_follow_up.dart';

/// Something the user has to say that goes to the feedback service and waits in
/// the outbox until it is there.
abstract interface class const OutgoingFeedback() {
  /// How many attached pictures the service takes with one.
  static const maxPictures = 6;

  /// Sending the same id twice stores it once.
  String get id;

  /// Where the service takes it.
  String get path;

  Map<String, Object?> toJson();

  /// Reads what [toJson] of any kind wrote.
  static OutgoingFeedback fromJson(Map<String, dynamic> json) =>
      json.containsKey('followUpTo')
      ? FeedbackFollowUp.fromJson(json)
      : AppFeedback.fromJson(json);
}
