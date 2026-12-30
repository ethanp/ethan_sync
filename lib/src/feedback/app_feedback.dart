import 'dart:convert';
import 'dart:typed_data';

import 'package:powersync/powersync.dart' show uuid;

import 'feedback_markup.dart';
import 'outgoing_feedback.dart';

/// What the user wants changed in the app they are using.
/// `FeedbackService.deliver` adds which app that is, unless [app] names another.
class const AppFeedback({
  @override required final String id,
  required final String message,
  required final DateTime sentAt,

  /// Where it was seen, such as `iOS 430x932`.
  required final String platform,

  /// Cropped as the user cropped it, with nothing drawn on it.
  final Uint8List? screenshotPng,

  /// [screenshotPng] with the user's numbered marks drawn on it.
  final Uint8List? markedScreenshotPng,

  /// The crop and each mark with its note, as `FeedbackMarkup` writes them.
  final Map<String, dynamic>? screenshotMarkup,

  /// Pictures the user attached to the [message], at most
  /// [OutgoingFeedback.maxPictures].
  final List<MarkedUpScreenshot> pictures = const [],

  /// The app it is about when that is not the one it is sent from, as the sync
  /// app is named (`workouts`).
  final String? app,

  /// Whether the user wants to pick from several designs before anything is
  /// built, and to approve the build before it ships.
  final bool designFirst = false,
}) implements OutgoingFeedback {
  factory now({
    required String message,
    required String platform,
    Uint8List? screenshotPng,
    Uint8List? markedScreenshotPng,
    Map<String, dynamic>? screenshotMarkup,
    List<MarkedUpScreenshot> pictures = const [],
    String? app,
    bool designFirst = false,
  }) => AppFeedback(
    id: uuid.v4(),
    message: message,
    sentAt: DateTime.now(),
    platform: platform,
    screenshotPng: screenshotPng,
    markedScreenshotPng: markedScreenshotPng,
    screenshotMarkup: screenshotMarkup,
    pictures: pictures,
    app: app,
    designFirst: designFirst,
  );

  factory fromJson(Map<String, dynamic> json) {
    final String? screenshotBase64 = json['screenshotPngBase64'] as String?;
    final String? markedBase64 = json['markedScreenshotPngBase64'] as String?;
    return AppFeedback(
      id: json['id'] as String,
      message: json['message'] as String,
      sentAt: DateTime.parse(json['sentAt'] as String),
      platform: json['platform'] as String,
      screenshotPng: screenshotBase64 == null
          ? null
          : base64Decode(screenshotBase64),
      markedScreenshotPng: markedBase64 == null
          ? null
          : base64Decode(markedBase64),
      screenshotMarkup: json['screenshotMarkup'] as Map<String, dynamic>?,
      pictures: [
        for (final picture in json['pictures'] as List<dynamic>? ?? const [])
          MarkedUpScreenshot.fromJson(picture as Map<String, dynamic>),
      ],
      app: json['app'] as String?,
      designFirst: json['designFirst'] as bool? ?? false,
    );
  }

  @override
  String get path => '/feedback/$id';

  @override
  Map<String, Object?> toJson() => {
    'id': id,
    'message': message,
    'sentAt': sentAt.toUtc().toIso8601String(),
    'platform': platform,
    if (screenshotPng != null)
      'screenshotPngBase64': base64Encode(screenshotPng!),
    if (markedScreenshotPng != null)
      'markedScreenshotPngBase64': base64Encode(markedScreenshotPng!),
    'screenshotMarkup': ?screenshotMarkup,
    if (pictures.isNotEmpty)
      'pictures': [for (final picture in pictures) picture.toJson()],
    'app': ?app,
    if (designFirst) 'designFirst': true,
  };
}
