import 'package:ethan_ui/ethan_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../config/dotenv_sync_bootstrap.dart';
import '../config/home_server_env.dart';
import 'feedback_outbox.dart';
import 'feedback_service.dart';
import 'picture_clipboard.dart';
import 'send_feedback_anywhere.dart';

/// [EApp] plus [SendFeedbackAnywhere] around its routes, under the PIN pad.
///
/// Without a server host or a feedback password there is nowhere to send, so
/// this is then a plain [EApp]. Load `.env` first
/// ([DotEnvSyncBootstrap.loadEnv]).
class const EAppWithFeedback({
  super.key,

  /// Lowercased, it is also the name feedback is sent under, so it must differ
  /// from the sync app's name only in case.
  required final String displayName,
  required final Widget home,
  final String? unlockPin,
  final ThemeData? theme,

  /// Whether feedback starts with its screenshot ticked. False for an app that
  /// shows private pictures.
  final bool startsWithScreenshot = true,

  /// Pass the app's own to hear of deliveries ([FeedbackService.delivered]).
  /// Built from `.env` otherwise.
  final FeedbackService? feedbackService,

  /// Set to let feedback carry pasted pictures.
  final PictureClipboard? clipboard,
}) extends StatefulWidget {
  @override
  State<EAppWithFeedback> createState() => _EAppWithFeedbackState();
}

class _EAppWithFeedbackState() extends State<EAppWithFeedback> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  late final FeedbackOutbox? _outbox = HomeServerEnv.isFeedbackConfigured()
      ? FeedbackOutbox.inAppSupport(
          widget.feedbackService ??
              FeedbackService.fromEnv(app: widget.displayName.toLowerCase()),
        )
      : null;

  @override
  Widget build(BuildContext context) => EApp(
    displayName: widget.displayName,
    home: widget.home,
    unlockPin: widget.unlockPin,
    theme: widget.theme,
    navigatorKey: _navigatorKey,
    aroundRoutes: _outbox == null ? null : _withFeedback,
  );

  Widget _withFeedback(Widget routes) => SendFeedbackAnywhere(
    appName: widget.displayName,
    outbox: _outbox!,
    navigatorKey: _navigatorKey,
    startsWithScreenshot: widget.startsWithScreenshot,
    clipboard: widget.clipboard,
    routes: routes,
  );
}
