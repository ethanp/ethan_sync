import 'dart:math' as math;

import 'package:ethan_ui/ethan_ui.dart';
import 'package:ethan_utils/ethan_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'feedback_markup.dart';
import 'marked_screenshot_view.dart';

enum _MarkupTool({required final IconData icon, required final String hint}) {
  box(icon: Icons.crop_square, hint: 'Drag a box, or tap a spot.'),
  arrow(icon: Icons.north_east, hint: 'Drag from the tail to the head.'),
  crop(icon: Icons.crop, hint: 'Drag around the part to keep.'),
}

/// Full-screen cropping and marking of a screenshot. Pops the new
/// [FeedbackMarkup] on Done, nothing on Cancel.
class const FeedbackMarkupEditor({
  super.key,
  required final FeedbackScreenshot screenshot,
  required final FeedbackMarkup markup,
}) extends StatefulWidget {
  @override
  State<FeedbackMarkupEditor> createState() => _FeedbackMarkupEditorState();
}

class _FeedbackMarkupEditorState() extends State<FeedbackMarkupEditor> {
  static const _notesBesideFromWidth = 720.0;
  static const _notesWidth = 300.0;

  /// A drag shorter than this, in logical pixels, is a tap.
  static const _tapSlop = 8.0;

  late FeedbackMarkup _markup = widget.markup;
  _MarkupTool _tool = _MarkupTool.box;

  /// Both in screenshot pixels, while a finger or button is down.
  Offset? _dragStart;
  Offset? _dragEnd;

  Size get _pixelSize => widget.screenshot.pixelSize;

  void _done() => Navigator.of(context).pop(_markup);

  /// The mark or crop the drag so far would make; null while it is too short to
  /// be one.
  FeedbackMarkup? _afterDrag(double scale) {
    final Offset? start = _dragStart;
    if (start == null) return null;
    final Offset end = _dragEnd!;
    final bool isTap = (end - start).distance * scale < _tapSlop;
    return switch (_tool) {
      _MarkupTool.crop =>
        isTap
            ? null
            : _markup.croppedTo(Rect.fromPoints(start, end), _pixelSize),
      _MarkupTool.box => _markup.adding(
        FeedbackMark(
          kind: isTap ? FeedbackMarkKind.point : FeedbackMarkKind.box,
          start: start,
          end: isTap ? start : end,
        ),
      ),
      _MarkupTool.arrow =>
        isTap
            ? null
            : _markup.adding(
                FeedbackMark(
                  kind: FeedbackMarkKind.arrow,
                  start: start,
                  end: end,
                ),
              ),
    };
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.enter, meta: true): _done,
    },
    child: Focus(
      autofocus: true,
      child: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(ELayout.spaceMd),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _cancelTitleDone(),
                ELayout.vSpace.sm,
                _toolChoice(),
                ELayout.vSpace.md,
                Expanded(child: _pictureWithNotes()),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _cancelTitleDone() => Row(
    children: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      Expanded(
        child: Text(
          'Mark up screenshot',
          textAlign: TextAlign.center,
          style: EText.sectionTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      FilledButton(onPressed: _done, child: const Text('Done')),
    ],
  );

  Widget _toolChoice() => Wrap(
    alignment: WrapAlignment.center,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: ELayout.spaceSm,
    children: [
      ESegmentedControl(
        expand: false,
        segments: [
          for (final tool in _MarkupTool.values)
            ESegment(icon: tool.icon, label: tool.name.capitalize),
        ],
        selectedIndex: _tool.index,
        onSelected: (index) =>
            setState(() => _tool = _MarkupTool.values[index]),
      ),
      if (_markup.crop != null)
        TextButton(
          onPressed: () => setState(() => _markup = _markup.uncropped()),
          child: const Text('Uncrop'),
        ),
    ],
  );

  Widget _pictureWithNotes() => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth >= _notesBesideFromWidth) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: _picture()),
            ELayout.hSpace.md,
            SizedBox(width: _notesWidth, child: _notes()),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _picture()),
          ELayout.vSpace.md,
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: constraints.maxHeight * 0.35,
            ),
            child: _notes(),
          ),
        ],
      );
    },
  );

  /// The kept part alone while marking, so it is as large as it can be; the
  /// whole screenshot while cropping, so the crop can be widened again.
  Widget _picture() => LayoutBuilder(
    builder: (context, constraints) {
      final Rect shown = _tool == _MarkupTool.crop
          ? Offset.zero & _pixelSize
          : _markup.keptRegion(_pixelSize);
      final double scale = math.min(
        constraints.maxWidth / shown.width,
        constraints.maxHeight / shown.height,
      );
      final Rect reachable = _tool == _MarkupTool.crop
          ? shown
          : _markup.keptRegion(_pixelSize);
      Offset inScreenshot(Offset local) {
        final Offset spot = shown.topLeft + local / scale;
        return Offset(
          spot.dx.clamp(reachable.left, reachable.right).roundToDouble(),
          spot.dy.clamp(reachable.top, reachable.bottom).roundToDouble(),
        );
      }

      return Align(
        alignment: Alignment.topCenter,
        child: SizedBox.fromSize(
          size: shown.size * scale,
          child: MouseRegion(
            cursor: SystemMouseCursors.precise,
            child: GestureDetector(
              key: const ValueKey('markup canvas'),
              dragStartBehavior: DragStartBehavior.down,
              onTapUp: (tap) {
                _dragStart = _dragEnd = inScreenshot(tap.localPosition);
                _commitDrag(scale);
              },
              onPanStart: (drag) => setState(
                () => _dragStart = _dragEnd = inScreenshot(drag.localPosition),
              ),
              onPanUpdate: (drag) =>
                  setState(() => _dragEnd = inScreenshot(drag.localPosition)),
              onPanEnd: (_) => _commitDrag(scale),
              onPanCancel: () => setState(() => _dragStart = _dragEnd = null),
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  border: Border.all(color: EColors.borderStrong),
                ),
                child: MarkedScreenshotView(
                  screenshot: widget.screenshot,
                  markup: _afterDrag(scale) ?? _markup,
                  shownRegion: shown,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  void _commitDrag(double scale) => setState(() {
    _markup = _afterDrag(scale) ?? _markup;
    _dragStart = _dragEnd = null;
  });

  Widget _notes() {
    if (_markup.marks.isEmpty) {
      return Align(
        alignment: Alignment.topCenter,
        child: Text(_tool.hint, style: EText.caption),
      );
    }
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(_tool.hint, style: EText.caption),
          for (final (index, mark) in _markup.marks.indexed)
            Padding(
              // Removing a mark renumbers the rest; the key moves each field's
              // text along with its own mark.
              key: ObjectKey(mark.start),
              padding: const EdgeInsets.only(top: ELayout.spaceSm),
              child: _noteRow(index, mark),
            ),
        ],
      ),
    );
  }

  Widget _noteRow(int index, FeedbackMark mark) => Row(
    children: [
      SizedBox(
        width: ELayout.spaceXl,
        child: Text('${index + 1}', style: EText.label.medium),
      ),
      Expanded(
        child: TextFormField(
          initialValue: mark.note,
          // On a phone this would raise the keyboard over the picture after
          // every mark.
          autofocus:
              defaultTargetPlatform == TargetPlatform.macOS &&
              mark.note.isEmpty &&
              index == _markup.marks.length - 1,
          style: EText.body.medium,
          decoration: EInput.filled(hintText: 'Note'),
          onChanged: (note) =>
              setState(() => _markup = _markup.notingAt(index, note)),
        ),
      ),
      IconButton(
        tooltip: 'Remove mark ${index + 1}',
        visualDensity: VisualDensity.compact,
        onPressed: () => setState(() => _markup = _markup.removingAt(index)),
        icon: const Icon(Icons.close, size: 18),
      ),
    ],
  );
}
