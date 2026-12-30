import 'package:powersync/powersync.dart' show uuid;

import 'feedback_markup.dart';
import 'outgoing_feedback.dart';

/// What the user adds to feedback they sent earlier. It reopens feedback that
/// was resolved.
class const FeedbackFollowUp({
  @override required final String id,

  /// The id of the feedback it adds to.
  required final String followUpTo,

  /// Empty when the pictures say it all.
  required final String text,
  required final DateTime sentAt,
  final List<MarkedUpScreenshot> pictures = const [],

  /// Whether a session at work on it is to cut off what it runs and read this
  /// now, rather than at its next step.
  final bool isInterrupting = false,
}) implements OutgoingFeedback {
  factory now({
    required String followUpTo,
    required String text,
    List<MarkedUpScreenshot> pictures = const [],
    bool isInterrupting = false,
  }) => FeedbackFollowUp(
    id: uuid.v4(),
    followUpTo: followUpTo,
    text: text,
    sentAt: DateTime.now(),
    pictures: pictures,
    isInterrupting: isInterrupting,
  );

  factory fromJson(Map<String, dynamic> json) => FeedbackFollowUp(
    id: json['id'] as String,
    followUpTo: json['followUpTo'] as String,
    text: json['text'] as String,
    sentAt: DateTime.parse(json['sentAt'] as String),
    pictures: [
      for (final picture in json['pictures'] as List<dynamic>)
        MarkedUpScreenshot.fromJson(picture as Map<String, dynamic>),
    ],
    isInterrupting: json['interrupt'] as bool? ?? false,
  );

  @override
  String get path => '/feedback/$followUpTo/follow-ups/$id';

  @override
  Map<String, Object?> toJson() => {
    'id': id,
    'followUpTo': followUpTo,
    'text': text,
    'sentAt': sentAt.toUtc().toIso8601String(),
    'pictures': [for (final picture in pictures) picture.toJson()],
    'interrupt': isInterrupting,
  };
}
