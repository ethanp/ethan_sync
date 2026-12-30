import 'package:ethan_ui/ethan_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'feedback_markup.dart';
import 'feedback_markup_editor.dart';
import 'marked_screenshot_view.dart';

/// A picture the user is about to send, with what they marked on it.
class const AttachedPicture({
  required final FeedbackScreenshot screenshot,
  final FeedbackMarkup markup = const FeedbackMarkup(),
}) {
  AttachedPicture markedUp(FeedbackMarkup markup) =>
      AttachedPicture(screenshot: screenshot, markup: markup);
}

/// The attached pictures, under the words they go with. Selecting one crops it
/// or marks it up.
class const AttachedPictureTiles({
  super.key,
  required final List<AttachedPicture> pictures,
  required final bool isEnabled,
  required final void Function(int index, FeedbackMarkup markup)
  onPictureMarkedUp,
  required final void Function(int index) onPictureRemoved,
}) extends StatelessWidget {
  static double get _tileHeight => ELayout.typeSize(96);

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: ELayout.spaceSm,
        runSpacing: ELayout.spaceSm,
        children: [
          for (var index = 0; index < pictures.length; index++)
            _tile(context, index),
        ],
      ),
      ELayout.vSpace.xs,
      Text(
        'Select a picture to crop it or mark it up.',
        style: EText.body.small.muted.copyWith(fontSize: ELayout.typeSize(13)),
      ),
    ],
  );

  Widget _tile(BuildContext context, int index) {
    final AttachedPicture picture = pictures[index];
    final Rect kept = picture.markup.keptRegion(picture.screenshot.pixelSize);
    return SizedBox(
      height: _tileHeight,
      child: AspectRatio(
        aspectRatio: kept.size.aspectRatio.clamp(0.45, 2.2),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Tooltip(
              message: 'Mark up picture ${index + 1}',
              child: GestureDetector(
                onTap: isEnabled ? () => _markUp(context, index) : null,
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    border: Border.all(color: EColors.borderStrong),
                    borderRadius: ELayout.borderRadiusSm,
                  ),
                  child: ClipRRect(
                    borderRadius: ELayout.borderRadiusSm,
                    child: ColoredBox(
                      color: EColors.backgroundLift,
                      child: Center(
                        child: AspectRatio(
                          aspectRatio: kept.size.aspectRatio,
                          child: MarkedScreenshotView(
                            screenshot: picture.screenshot,
                            markup: picture.markup,
                            shownRegion: kept,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(top: 2, right: 2, child: _removeButton(index)),
          ],
        ),
      ),
    );
  }

  Future<void> _markUp(BuildContext context, int index) async {
    final FeedbackMarkup? markup = await showDialog<FeedbackMarkup>(
      context: context,
      barrierDismissible: false,
      builder: (_) => Dialog.fullscreen(
        child: FeedbackMarkupEditor(
          screenshot: pictures[index].screenshot,
          markup: pictures[index].markup,
        ),
      ),
    );
    if (markup != null && context.mounted) onPictureMarkedUp(index, markup);
  }

  Widget _removeButton(int index) => Tooltip(
    message: 'Remove picture ${index + 1}',
    child: Material(
      color: EColors.surfaceRaised,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: isEnabled ? () => onPictureRemoved(index) : null,
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Icon(
            Icons.close,
            size: ELayout.typeSize(12),
            color: EColors.textPrimary,
          ),
        ),
      ),
    ),
  );
}
