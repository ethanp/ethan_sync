import 'package:material_ui/material_ui.dart';

import 'feedback_markup.dart';

/// Part of a screenshot with its marks, filling whatever box it is given. The
/// box must have the shape of [shownRegion].
class const MarkedScreenshotView({
  super.key,
  required final FeedbackScreenshot screenshot,
  required final FeedbackMarkup markup,

  /// In screenshot pixels. Anything shown outside the crop is dimmed.
  required final Rect shownRegion,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final double scale = constraints.maxWidth / shownRegion.width;
      return ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned(
              left: -shownRegion.left * scale,
              top: -shownRegion.top * scale,
              width: screenshot.pixelSize.width * scale,
              height: screenshot.pixelSize.height * scale,
              child: Image.memory(
                screenshot.png,
                fit: BoxFit.fill,
                gaplessPlayback: true,
              ),
            ),
            CustomPaint(
              painter: _MarksPainter(
                markup: markup,
                pixelSize: screenshot.pixelSize,
                shownRegion: shownRegion,
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _MarksPainter({
  required final FeedbackMarkup markup,
  required final Size pixelSize,
  required final Rect shownRegion,
}) extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final double scale = size.width / shownRegion.width;
    canvas
      ..scale(scale)
      ..translate(-shownRegion.left, -shownRegion.top);
    final Rect kept = markup.keptRegion(pixelSize);
    canvas.drawPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(shownRegion),
        Path()..addRect(kept),
      ),
      Paint()..color = const Color(0xA0000000),
    );
    markup.paintMarks(canvas, pixelSize, unit: 1 / scale);
  }

  @override
  bool shouldRepaint(_MarksPainter previous) =>
      previous.markup != markup || previous.shownRegion != shownRegion;
}
