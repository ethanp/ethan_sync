import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ethan_ui/ethan_ui.dart';
import 'package:flutter/rendering.dart';

/// A picture to send with feedback, usually the app as it looked when the user
/// asked to send some.
class const FeedbackScreenshot({
  required final Uint8List png,

  /// In logical pixels.
  required final Size screenSize,

  /// The size of [png].
  required final Size pixelSize,
}) {
  /// Claude reads images at about this size, so more pixels only cost upload.
  static const longestSide = 2000.0;

  /// From a picture file of any kind Flutter reads, made no larger than
  /// [longestSide]. Throws when [bytes] are not a picture.
  static Future<FeedbackScreenshot> fromPicture(Uint8List bytes) async {
    final ui.ImageDescriptor file = await ui.ImageDescriptor.encoded(
      await ui.ImmutableBuffer.fromUint8List(bytes),
    );
    final double scale = math.min(
      1,
      longestSide / math.max(file.width, file.height),
    );
    final ui.Codec codec = await file.instantiateCodec(
      targetWidth: math.max(1, (file.width * scale).round()),
      targetHeight: math.max(1, (file.height * scale).round()),
    );
    final ui.Image picture = (await codec.getNextFrame()).image;
    final ByteData? png = await picture.toByteData(
      format: ui.ImageByteFormat.png,
    );
    final size = Size(picture.width.toDouble(), picture.height.toDouble());
    picture.dispose();
    codec.dispose();
    file.dispose();
    return FeedbackScreenshot(
      png: png!.buffer.asUint8List(),
      screenSize: size,
      pixelSize: size,
    );
  }
}

enum FeedbackMarkKind() {
  box,
  point,
  arrow,
}

/// One thing the user pointed out, in pixels of the uncropped screenshot.
class const FeedbackMark({
  required final FeedbackMarkKind kind,

  /// The tail of an arrow, the spot of a point, a corner of a box.
  required final Offset start,

  /// The head of an arrow, the opposite corner of a box, [start] for a point.
  required final Offset end,
  final String note = '',
}) {
  Rect get bounds => Rect.fromPoints(start, end);

  FeedbackMark withNote(String note) =>
      FeedbackMark(kind: kind, start: start, end: end, note: note);

  /// As sent, with coordinates measured from [origin].
  Map<String, Object?> _toJson(int number, Offset origin) {
    final Offset from = start - origin;
    final Offset to = end - origin;
    return {
      'number': number,
      'kind': kind.name,
      ...switch (kind) {
        FeedbackMarkKind.point => {'x': from.dx.round(), 'y': from.dy.round()},
        FeedbackMarkKind.box => {
          'x': math.min(from.dx, to.dx).round(),
          'y': math.min(from.dy, to.dy).round(),
          'width': (to.dx - from.dx).abs().round(),
          'height': (to.dy - from.dy).abs().round(),
        },
        FeedbackMarkKind.arrow => {
          'fromX': from.dx.round(),
          'fromY': from.dy.round(),
          'toX': to.dx.round(),
          'toY': to.dy.round(),
        },
      },
      if (note.trim().isNotEmpty) 'note': note.trim(),
    };
  }
}

/// What actually gets sent: the cropped picture, and when anything was marked,
/// a second copy with the numbered marks drawn on it.
class const MarkedUpScreenshot({
  required final Uint8List png,
  final Uint8List? markedPng,

  /// Null when nothing was cropped or marked.
  final Map<String, Object?>? markupJson,
}) {
  factory fromJson(Map<String, dynamic> json) {
    final String? markedBase64 = json['markedPngBase64'] as String?;
    return MarkedUpScreenshot(
      png: base64Decode(json['pngBase64'] as String),
      markedPng: markedBase64 == null ? null : base64Decode(markedBase64),
      markupJson: json['markup'] as Map<String, dynamic>?,
    );
  }

  /// As one of the pictures attached to feedback or to a follow-up.
  Map<String, Object?> toJson() => {
    'pngBase64': base64Encode(png),
    'markedPngBase64': markedPng == null ? null : base64Encode(markedPng!),
    'markup': markupJson,
  };
}

/// The crop and the marks on one screenshot. Every mark lies inside the crop:
/// a crop grows to keep the marks, and marks are placed within the crop.
class const FeedbackMarkup({
  /// In screenshot pixels; null keeps the whole picture.
  final Rect? crop,

  /// Numbered from 1 in this order.
  final List<FeedbackMark> marks = const [],
}) {
  /// What the marks and their numbers are drawn in.
  static const markColor = Color(0xFFFF2D95);

  bool get isEmpty => crop == null && marks.isEmpty;

  Rect keptRegion(Size pixelSize) => crop ?? Offset.zero & pixelSize;

  /// [dragged] is snapped to whole pixels of the screenshot and widened to hold
  /// every mark.
  FeedbackMarkup croppedTo(Rect dragged, Size pixelSize) {
    Rect kept = dragged.intersect(Offset.zero & pixelSize);
    for (final mark in marks) {
      kept = kept.expandToInclude(mark.bounds);
    }
    kept = Rect.fromLTRB(
      kept.left.floorToDouble(),
      kept.top.floorToDouble(),
      kept.right.ceilToDouble(),
      kept.bottom.ceilToDouble(),
    );
    return FeedbackMarkup(
      crop: kept == Offset.zero & pixelSize ? null : kept,
      marks: marks,
    );
  }

  FeedbackMarkup uncropped() => FeedbackMarkup(marks: marks);

  FeedbackMarkup adding(FeedbackMark mark) =>
      FeedbackMarkup(crop: crop, marks: [...marks, mark]);

  FeedbackMarkup removingAt(int index) =>
      FeedbackMarkup(crop: crop, marks: [...marks]..removeAt(index));

  FeedbackMarkup notingAt(int index, String note) => FeedbackMarkup(
    crop: crop,
    marks: [...marks]..[index] = marks[index].withNote(note),
  );

  /// Draws the numbered marks in screenshot coordinates. [unit] is how many
  /// screenshot pixels make one pixel of line at the size it will be seen.
  void paintMarks(Canvas canvas, Size pixelSize, {required double unit}) {
    final Rect kept = keptRegion(pixelSize);
    final Paint stroke = Paint()
      ..color = markColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 * unit;
    final Paint fill = Paint()..color = markColor;
    for (final (index, mark) in marks.indexed) {
      switch (mark.kind) {
        case FeedbackMarkKind.box:
          canvas.drawRect(mark.bounds, stroke);
        case FeedbackMarkKind.arrow:
          canvas.drawLine(mark.start, mark.end, stroke);
          final double heading = (mark.end - mark.start).direction;
          canvas.drawPath(
            Path()..addPolygon([
              mark.end,
              mark.end - Offset.fromDirection(heading - 0.45, 12 * unit),
              mark.end - Offset.fromDirection(heading + 0.45, 12 * unit),
            ], true),
            fill,
          );
        case FeedbackMarkKind.point:
          break;
      }
      _paintNumber(canvas, index + 1, mark.start, kept, unit);
    }
  }

  void _paintNumber(
    Canvas canvas,
    int number,
    Offset spot,
    Rect kept,
    double unit,
  ) {
    final double radius = 9 * unit;
    // Pulled inside the picture so a mark at its edge keeps a readable number.
    final Offset center = Offset(
      math.max(kept.left + radius, math.min(spot.dx, kept.right - radius)),
      math.max(kept.top + radius, math.min(spot.dy, kept.bottom - radius)),
    );
    canvas.drawCircle(center, radius, Paint()..color = markColor);
    final label = TextPainter(
      text: TextSpan(
        text: '$number',
        style: EText.label.small.copyWith(
          color: const Color(0xFFFFFFFF),
          fontSize: 11 * unit,
          fontWeight: FontWeight.w700,
          height: 1,
          letterSpacing: 0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    label.paint(canvas, center - label.size.center(Offset.zero));
    label.dispose();
  }

  Future<MarkedUpScreenshot> applyTo(FeedbackScreenshot screenshot) async {
    if (isEmpty) return MarkedUpScreenshot(png: screenshot.png);
    final ui.Codec codec = await ui.instantiateImageCodec(screenshot.png);
    final ui.Image picture = (await codec.getNextFrame()).image;
    final Rect kept = keptRegion(screenshot.pixelSize);
    final MarkedUpScreenshot markedUp = MarkedUpScreenshot(
      png: crop == null
          ? screenshot.png
          : await _renderKept(picture, kept, withMarks: false),
      markedPng: marks.isEmpty
          ? null
          : await _renderKept(picture, kept, withMarks: true),
      markupJson: {
        'imageWidth': kept.width.round(),
        'imageHeight': kept.height.round(),
        if (crop != null)
          'croppedFrom': {
            'x': kept.left.round(),
            'y': kept.top.round(),
            'width': screenshot.pixelSize.width.round(),
            'height': screenshot.pixelSize.height.round(),
          },
        'marks': [
          for (final (index, mark) in marks.indexed)
            mark._toJson(index + 1, kept.topLeft),
        ],
      },
    );
    picture.dispose();
    codec.dispose();
    return markedUp;
  }

  Future<Uint8List> _renderKept(
    ui.Image picture,
    Rect kept, {
    required bool withMarks,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..translate(-kept.left, -kept.top);
    canvas.drawImageRect(picture, kept, kept, Paint());
    if (withMarks) {
      paintMarks(
        canvas,
        Size(picture.width.toDouble(), picture.height.toDouble()),
        unit: math.max(1, kept.longestSide / 800),
      );
    }
    final ui.Picture drawing = recorder.endRecording();
    final ui.Image rendered = await drawing.toImage(
      kept.width.round(),
      kept.height.round(),
    );
    final ByteData? png = await rendered.toByteData(
      format: ui.ImageByteFormat.png,
    );
    drawing.dispose();
    rendered.dispose();
    return png!.buffer.asUint8List();
  }
}
