import 'package:ethan_ui/ethan_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'send_feedback_anywhere.dart';

/// The Mac's top-bar way into the feedback composer. Takes no room on the
/// phone, which has the three-finger hold, or in an app without feedback.
///
/// Screens with an [EAppHeader] have it already; place it in any other top bar.
class const FeedbackButton({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final VoidCallback? openComposer = SendFeedbackAnywhere.composerOpenerOf(
      context,
    );
    if (defaultTargetPlatform != TargetPlatform.macOS || openComposer == null) {
      return const SizedBox.shrink();
    }
    return EIconLabelButton(
      icon: Icons.feedback_outlined,
      label: 'Feedback',
      tooltip: SendFeedbackAnywhere.gestureCaption,
      onPressed: openComposer,
    );
  }
}
