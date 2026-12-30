import 'dart:ui';

import 'package:ethan_sync/src/feedback/feedback_markup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const pixelSize = Size(400, 800);
  const marked = FeedbackMarkup(
    marks: [
      FeedbackMark(
        kind: FeedbackMarkKind.box,
        start: Offset(300, 700),
        end: Offset(350, 750),
      ),
    ],
  );

  test('a crop grows to keep every mark and stays on the screenshot', () {
    final cropped = marked.croppedTo(
      const Rect.fromLTRB(-50, 10.4, 100, 100),
      pixelSize,
    );
    expect(cropped.crop, const Rect.fromLTRB(0, 10, 350, 750));
  });

  test('cropping to the whole screenshot is no crop', () {
    final cropped = marked.croppedTo(Offset.zero & pixelSize, pixelSize);
    expect(cropped.crop, isNull);
  });
}
