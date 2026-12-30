import 'dart:async';

import 'package:ethan_ui/ethan_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'attached_picture.dart';
import 'feedback_markup.dart';
import 'outgoing_feedback.dart';
import 'picture_clipboard.dart';

/// What [ClipboardPictureAttacher] gives a composer to place.
class const ClipboardPictures({
  /// A row offering the copied picture, or null when none is on offer.
  required final Widget? offer,

  /// For the message field: its menu's Paste takes pictures too.
  required final EditableTextContextMenuBuilder contextMenuBuilder,
});

/// Lets a picture on the clipboard into a composer. Cmd+V in a text field that
/// [builder] builds attaches it, and pastes text as usual when none is copied.
/// Without a [clipboard], fields paste text only and nothing is offered.
class const ClipboardPictureAttacher({
  super.key,
  required final PictureClipboard? clipboard,
  required final bool hasRoom,
  required final bool isEnabled,
  required final void Function(AttachedPicture picture) onAttached,

  /// Why a paste attached nothing; null as the next one begins.
  required final void Function(String? failure) onFailureChanged,
  required final Widget Function(
    BuildContext context,
    ClipboardPictures clipboardPictures,
  )
  builder,
}) extends StatefulWidget {
  /// The small text and buttons of the composers this serves.
  static TextStyle get noteStyle =>
      EText.body.small.muted.copyWith(fontSize: ELayout.typeSize(13));

  static ButtonStyle get compactAction => ButtonStyle(
    textStyle: WidgetStatePropertyAll(
      EText.label.medium.copyWith(fontSize: ELayout.typeSize(14)),
    ),
    minimumSize: WidgetStatePropertyAll(
      Size(ELayout.typeSize(68), ELayout.typeSize(34)),
    ),
    padding: const WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: ELayout.spaceMd),
    ),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  @override
  State<ClipboardPictureAttacher> createState() =>
      _ClipboardPictureAttacherState();
}

class _ClipboardPictureAttacherState() extends State<ClipboardPictureAttacher> {
  /// What is copied may change while this is open, and nothing says when.
  Timer? _clipboardWatch;

  /// The [PictureClipboard.pictureCopy] offered now.
  int? _offeredCopy;

  /// The offered picture, where reading it asks the user nothing.
  Uint8List? _offeredPicture;

  /// The copy last added, which is not offered again.
  int? _addedCopy;

  @override
  void initState() {
    super.initState();
    if (widget.clipboard == null) return;
    unawaited(_lookAtClipboard());
    _clipboardWatch = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_lookAtClipboard()),
    );
  }

  @override
  void dispose() {
    _clipboardWatch?.cancel();
    super.dispose();
  }

  Future<void> _lookAtClipboard() async {
    final PictureClipboard clipboard = widget.clipboard!;
    final int? copy = await clipboard.pictureCopy();
    if (!mounted || copy == _offeredCopy) return;
    final Uint8List? picture = copy != null && clipboard.readsWithoutAsking
        ? await clipboard.readPicture()
        : null;
    if (!mounted) return;
    setState(() {
      _offeredCopy = copy;
      _offeredPicture = picture;
    });
  }

  /// False when no picture is copied, so that what is can be pasted as text.
  Future<bool> _pastePicture() async {
    final int? copy = await widget.clipboard!.pictureCopy();
    if (copy == null) return false;
    await _attachCopied(copy);
    return true;
  }

  Future<void> _attachCopied(int copy) async {
    if (!mounted || !widget.isEnabled) return;
    if (!widget.hasRoom) {
      widget.onFailureChanged(
        'Only ${OutgoingFeedback.maxPictures} pictures fit.',
      );
      return;
    }
    widget.onFailureChanged(null);
    try {
      final Uint8List? file =
          (copy == _offeredCopy ? _offeredPicture : null) ??
          await widget.clipboard!.readPicture();
      // Refused when the system asked, or gone since.
      if (file == null) return;
      final picture = AttachedPicture(
        screenshot: await FeedbackScreenshot.fromPicture(file),
      );
      if (!mounted) return;
      widget.onAttached(picture);
      setState(() => _addedCopy = copy);
    } catch (error) {
      if (mounted) {
        widget.onFailureChanged('Could not paste the picture: $error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget composer = widget.builder(
      context,
      ClipboardPictures(
        offer:
            _offeredCopy != null && _offeredCopy != _addedCopy && widget.hasRoom
            ? _clipboardOffer(_offeredCopy!)
            : null,
        contextMenuBuilder: _menuThatPastesPictures,
      ),
    );
    if (widget.clipboard == null) return composer;
    return Actions(
      actions: {
        PasteTextIntent: _PastePictureElseText(pastePicture: _pastePicture),
      },
      child: composer,
    );
  }

  Widget _clipboardOffer(int copy) => DecoratedBox(
    decoration: BoxDecoration(
      color: EColors.accentSoft,
      border: Border.all(color: EColors.accent),
      borderRadius: ELayout.borderRadiusSm,
    ),
    child: Padding(
      padding: const EdgeInsets.all(ELayout.spaceSm),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: ELayout.borderRadiusSm,
            child: ColoredBox(
              color: EColors.backgroundLift,
              child: SizedBox(
                width: ELayout.typeSize(52),
                height: ELayout.typeSize(36),
                child: _offeredPicture == null
                    ? const Icon(Icons.image_outlined, color: EColors.textMuted)
                    : Image.memory(
                        _offeredPicture!,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                      ),
              ),
            ),
          ),
          ELayout.hSpace.md,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Picture on the clipboard', style: EText.label.medium),
                Text(
                  widget.clipboard!.readsWithoutAsking
                      ? 'Or press Cmd+V'
                      : 'iOS may ask to allow it',
                  style: ClipboardPictureAttacher.noteStyle,
                ),
              ],
            ),
          ),
          ELayout.hSpace.sm,
          FilledButton(
            style: ClipboardPictureAttacher.compactAction,
            onPressed: widget.isEnabled ? () => _attachCopied(copy) : null,
            child: const Text('Add'),
          ),
        ],
      ),
    ),
  );

  /// The field's own menu offers Paste only for copied text.
  Widget _menuThatPastesPictures(
    BuildContext context,
    EditableTextState field,
  ) {
    if (_offeredCopy == null) {
      return SystemContextMenu.isSupportedByField(field)
          ? SystemContextMenu.editableText(editableTextState: field)
          : AdaptiveTextSelectionToolbar.editableText(editableTextState: field);
    }
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: field.contextMenuAnchors,
      buttonItems: [
        ContextMenuButtonItem(
          type: ContextMenuButtonType.paste,
          onPressed: () async {
            field.hideToolbar();
            if (!await _pastePicture() && field.mounted) {
              await field.pasteText(SelectionChangedCause.toolbar);
            }
          },
        ),
        ...field.contextMenuButtonItems.where(
          (item) => item.type != ContextMenuButtonType.paste,
        ),
      ],
    );
  }
}

/// Attaches a copied picture where paste would otherwise find no text.
class _PastePictureElseText({
  required final Future<bool> Function() _pastePicture,
}) extends Action<PasteTextIntent> {
  @override
  Object? invoke(PasteTextIntent intent) {
    // The focused field's own paste, which is only offered during this call.
    final Action<PasteTextIntent>? pasteText = callingAction;
    unawaited(
      _pastePicture().then((pasted) {
        if (!pasted) pasteText?.invoke(intent);
      }),
    );
    return null;
  }
}
