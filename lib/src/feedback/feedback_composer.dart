import 'dart:async';

import 'package:ethan_ui/ethan_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_feedback.dart';
import 'attached_picture.dart';
import 'feedback_markup.dart';
import 'feedback_markup_editor.dart';
import 'feedback_outbox.dart';
import 'feedback_service.dart';
import 'marked_screenshot_view.dart';
import 'outgoing_feedback.dart';
import 'picture_clipboard.dart';
import 'requestable_app.dart';

/// Dialog that writes and sends one piece of feedback. Closes itself once the
/// service has it; says so when it has to wait on this device instead.
class const FeedbackComposer({
  super.key,
  required final String appName,
  required final FeedbackOutbox outbox,
  required final FeedbackScreenshot? screenshot,
  required final bool startsWithScreenshot,

  /// Set to ask for a new feature of any of these apps, designed first, rather
  /// than for a change to the app this is in.
  final List<RequestableApp>? requestableApps,

  /// Set to let the user paste pictures into the message, and to offer them
  /// the one already copied.
  final PictureClipboard? clipboard,
}) extends StatefulWidget {
  @override
  State<FeedbackComposer> createState() => _FeedbackComposerState();
}

class _FeedbackComposerState() extends State<FeedbackComposer> {
  static const _dialogWidth = 460.0;
  static const _portraitPreviewWidth = 96.0;
  static const _landscapePreviewMaxHeight = 200.0;
  static const _designFirstCaption =
      'Pick one of five designs, then approve the build.';

  static TextStyle get _note =>
      EText.body.small.muted.copyWith(fontSize: ELayout.typeSize(13));

  final _message = TextEditingController();
  late bool _includesScreenshot =
      widget.startsWithScreenshot && widget.screenshot != null;
  FeedbackMarkup _markup = const FeedbackMarkup();
  late bool _designFirst = widget.requestableApps != null;
  String? _requestedApp;
  bool _isSending = false;
  bool _isWaitingForServer = false;
  String? _failure;
  final List<AttachedPicture> _pictures = [];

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
    _message.dispose();
    super.dispose();
  }

  bool get _canSend =>
      !_isSending &&
      (widget.requestableApps == null || _requestedApp != null) &&
      (_message.text.trim().isNotEmpty ||
          _includesScreenshot ||
          _pictures.isNotEmpty);

  bool get _hasRoomForPicture =>
      _pictures.length < OutgoingFeedback.maxPictures;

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
    if (!mounted || _isSending) return;
    if (!_hasRoomForPicture) {
      setState(
        () => _failure = 'Only ${OutgoingFeedback.maxPictures} pictures fit.',
      );
      return;
    }
    setState(() => _failure = null);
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
      setState(() {
        _pictures.add(picture);
        _addedCopy = copy;
      });
    } catch (error) {
      if (mounted) {
        setState(() => _failure = 'Could not paste the picture: $error');
      }
    }
  }

  Future<void> _send() async {
    if (!_canSend) return;
    final Size screenSize = MediaQuery.sizeOf(context);
    setState(() {
      _isSending = true;
      _failure = null;
    });
    FeedbackDelivery? delivery;
    String? failure;
    try {
      final MarkedUpScreenshot? picture = _includesScreenshot
          ? await _markup.applyTo(widget.screenshot!)
          : null;
      delivery = await widget.outbox.send(
        AppFeedback.now(
          message: _message.text.trim(),
          // Where it was asked says nothing about another app's screen.
          platform: _requestedApp != null
              ? widget.appName
              : '${defaultTargetPlatform.name} '
                    '${screenSize.width.round()}x${screenSize.height.round()}',
          app: _requestedApp,
          designFirst: _designFirst,
          screenshotPng: picture?.png,
          markedScreenshotPng: picture?.markedPng,
          screenshotMarkup: picture?.markupJson,
          pictures: [
            for (final attached in _pictures)
              await attached.markup.applyTo(attached.screenshot),
          ],
        ),
      );
    } on FeedbackRefused catch (refusal) {
      failure = refusal.message;
    } catch (error) {
      failure = 'Could not send: $error';
    }
    if (!mounted) return;
    if (delivery == FeedbackDelivery.delivered) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _isSending = false;
      _failure = failure;
      _isWaitingForServer = delivery == FeedbackDelivery.waitingForServer;
    });
  }

  @override
  Widget build(BuildContext context) => _isWaitingForServer
      ? _waitingForServerNotice()
      : CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.enter, meta: true): _send,
          },
          child: _composer(),
        );

  Widget _waitingForServerNotice() => AlertDialog(
    title: Text('Feedback saved', style: EText.sectionTitle),
    content: Text(
      'The server did not answer. ${widget.appName} will send this the next '
      'time it opens with a connection.',
      style: EText.body.medium,
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('OK'),
      ),
    ],
  );

  Widget _composer() => widget.clipboard == null
      ? _composerDialog()
      : Actions(
          actions: {
            PasteTextIntent: _PastePictureElseText(pastePicture: _pastePicture),
          },
          child: _composerDialog(),
        );

  /// Send, and why it did not, stay in view however much is above them.
  Widget _composerDialog() => Dialog(
    insetPadding: const EdgeInsets.all(ELayout.spaceLg),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: _dialogWidth),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                ELayout.spaceLg,
                ELayout.spaceLg,
                ELayout.spaceLg,
                0,
              ),
              child: _whatToSend(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              ELayout.spaceLg,
              ELayout.spaceMd,
              ELayout.spaceLg,
              ELayout.spaceLg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_failure != null) ...[
                  SelectableText(_failure!, style: EText.error),
                  ELayout.vSpace.sm,
                ],
                _screenshotChoiceAndActions(),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  Widget _whatToSend() => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _heading(),
      ELayout.vSpace.md,
      if (_offeredCopy != null &&
          _offeredCopy != _addedCopy &&
          _hasRoomForPicture) ...[
        _clipboardOffer(_offeredCopy!),
        ELayout.vSpace.md,
      ],
      if (widget.requestableApps != null) ...[
        RequestableAppGrid(
          apps: widget.requestableApps!,
          chosenName: _requestedApp,
          onAppChosen: _isSending
              ? null
              : (app) => setState(() => _requestedApp = app),
        ),
        ELayout.vSpace.md,
      ],
      _messageWithPreview(),
      if (_pictures.isNotEmpty) ...[
        ELayout.vSpace.md,
        AttachedPictureTiles(
          pictures: _pictures,
          isEnabled: !_isSending,
          onPictureMarkedUp: (index, markup) => setState(
            () => _pictures[index] = _pictures[index].markedUp(markup),
          ),
          onPictureRemoved: (index) =>
              setState(() => _pictures.removeAt(index)),
        ),
      ],
      if (widget.requestableApps == null) ...[
        ELayout.vSpace.sm,
        _designFirstChoice(),
      ],
    ],
  );

  Widget _heading() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        widget.requestableApps == null
            ? 'Feedback on ${widget.appName}'
            : 'Design a feature',
        style: EText.sectionTitle,
      ),
      // It can only be designed first, so this says so instead of offering it.
      if (widget.requestableApps != null)
        Text(_designFirstCaption, style: _note),
    ],
  );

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
                  style: _note,
                ),
              ],
            ),
          ),
          ELayout.hSpace.sm,
          FilledButton(
            style: _compactAction,
            onPressed: _isSending ? null : () => _attachCopied(copy),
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

  Widget _designFirstChoice() => _choice(
    label: 'Design first',
    caption: _designFirstCaption,
    isChosen: _designFirst,
    onToggled: () => setState(() => _designFirst = !_designFirst),
  );

  /// A phone's tall picture fits beside the message; a window's wide one would
  /// squeeze it, so that goes below.
  Widget _messageWithPreview() {
    final TextStyle written = EText.body.small.copyWith(
      color: EColors.textPrimary,
    );
    final messageField = TextField(
      controller: _message,
      // A Mac click outside a field unfocuses it; choosing an app or ticking a
      // box should leave the user ready to type.
      onTapOutside: (_) {},
      style: written,
      // Darker than the dialog, so it reads as the place to write.
      decoration: EInput.filled(
        hintText: widget.requestableApps == null
            ? 'What should change?'
            : 'What should it let you do, and why does that matter?',
        hintStyle: written.muted,
        fillColor: EColors.backgroundLift,
      ),
      autofocus: true,
      maxLines: 6,
      enabled: !_isSending,
      onChanged: (_) => setState(() {}),
      contextMenuBuilder: _menuThatPastesPictures,
    );
    final FeedbackScreenshot? screenshot = widget.screenshot;
    if (screenshot == null) return messageField;
    if (_markup.keptRegion(screenshot.pixelSize).size.aspectRatio < 1) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: messageField),
          ELayout.hSpace.md,
          SizedBox(width: _portraitPreviewWidth, child: _preview(screenshot)),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        messageField,
        ELayout.vSpace.md,
        ConstrainedBox(
          constraints: const BoxConstraints(
            maxHeight: _landscapePreviewMaxHeight,
          ),
          child: Center(child: _preview(screenshot)),
        ),
      ],
    );
  }

  Widget _preview(FeedbackScreenshot screenshot) {
    final Rect kept = _markup.keptRegion(screenshot.pixelSize);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Opacity(
            opacity: _includesScreenshot ? 1 : 0.25,
            child: AspectRatio(
              aspectRatio: kept.size.aspectRatio,
              child: GestureDetector(
                onTap: _isSending ? null : () => _markUp(screenshot),
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    border: Border.all(color: EColors.borderStrong),
                    borderRadius: ELayout.borderRadiusSm,
                  ),
                  child: ClipRRect(
                    borderRadius: ELayout.borderRadiusSm,
                    child: MarkedScreenshotView(
                      screenshot: screenshot,
                      markup: _markup,
                      shownRegion: kept,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        TextButton(
          onPressed: _isSending ? null : () => _markUp(screenshot),
          child: const Text('Mark up', maxLines: 1, softWrap: false),
        ),
      ],
    );
  }

  /// Marking the screenshot says it should be sent, so it ticks it.
  Future<void> _markUp(FeedbackScreenshot screenshot) async {
    final FeedbackMarkup? markup = await showDialog<FeedbackMarkup>(
      context: context,
      barrierDismissible: false,
      builder: (_) => Dialog.fullscreen(
        child: FeedbackMarkupEditor(screenshot: screenshot, markup: _markup),
      ),
    );
    if (markup == null || !mounted) return;
    setState(() {
      _markup = markup;
      if (!markup.isEmpty) _includesScreenshot = true;
    });
  }

  static ButtonStyle get _compactAction => ButtonStyle(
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

  Widget _screenshotChoiceAndActions() => Row(
    children: [
      if (widget.screenshot != null)
        Expanded(child: _screenshotChoice())
      else
        const Spacer(),
      TextButton(
        style: _compactAction.merge(
          TextButton.styleFrom(foregroundColor: EColors.textTertiary),
        ),
        onPressed: _isSending ? null : () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      ELayout.hSpace.xs,
      FilledButton(
        style: _compactAction,
        onPressed: _canSend ? _send : null,
        child: Text(_isSending ? 'Sending' : 'Send'),
      ),
    ],
  );

  Widget _screenshotChoice() => _choice(
    label: 'Screenshot',
    isChosen: _includesScreenshot,
    onToggled: () => setState(() => _includesScreenshot = !_includesScreenshot),
  );

  Widget _choice({
    required String label,
    String? caption,
    required bool isChosen,
    required VoidCallback onToggled,
  }) => InkWell(
    borderRadius: ELayout.borderRadiusSm,
    onTap: _isSending ? null : onToggled,
    child: Row(
      crossAxisAlignment: caption == null
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        IgnorePointer(
          child: Checkbox(
            value: isChosen,
            onChanged: _isSending ? null : (_) {},
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        ELayout.hSpace.xs,
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: EText.label.medium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (caption != null) Text(caption, style: _note),
            ],
          ),
        ),
      ],
    ),
  );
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
