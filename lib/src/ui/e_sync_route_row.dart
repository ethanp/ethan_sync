import 'package:ethan_ui/ethan_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../host/route_checks.dart';

/// How sync is using a route right now. Separate from whether the route
/// answers: a selected route can answer while sync is not connected over it.
enum ESyncRouteUse() {
  connected,
  selected,
  available,
}

/// One route to the server: what the latest check found, and either how sync
/// is using it or a Use button to switch to it.
class const ESyncRouteRow({
  required final String label,
  required final String host,
  required final HostCandidateHealth? latestCheck,
  required final ESyncRouteUse use,
  required final Color accent,
  required final VoidCallback onSelected,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        ESyncStatusDot(color: _answerColor),
        ELayout.hSpace.sm,
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: EText.label.medium),
              Text('$_answerCaption · $host', style: EText.label.small.muted),
            ],
          ),
        ),
        ELayout.hSpace.sm,
        _useOrSwitch(),
      ],
    );
  }

  Widget _useOrSwitch() => switch (use) {
    ESyncRouteUse.connected => const EStatusChip(
      label: 'Connected',
      tone: EStatusTone.success,
    ),
    ESyncRouteUse.selected => const EStatusChip(
      label: 'Selected',
      tone: EStatusTone.muted,
    ),
    ESyncRouteUse.available => ESyncPanelButton(
      label: 'Use',
      accent: accent,
      onActivated: latestCheck?.reachable == false ? null : onSelected,
    ),
  };

  Color get _answerColor => switch (latestCheck?.latency) {
    null => EColors.textMuted,
    final latency when RouteSpeed.fromLatency(latency) == RouteSpeed.slow =>
      EColors.warning,
    _ => EColors.success,
  };

  String get _answerCaption {
    if (latestCheck == null) return 'Not checked yet';
    final Duration? latency = latestCheck!.latency;
    if (latency == null) return 'No answer';
    return '${latency.inMilliseconds} ms, '
        '${RouteSpeed.fromLatency(latency).name}';
  }
}

class const ESyncStatusDot({required final Color color})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(shape: BoxShape.circle, color: color),
  );
}

/// Compact outlined button for the connection panel. Null [onActivated]
/// disables it.
class const ESyncPanelButton({
  required final String label,
  required final Color accent,
  required final VoidCallback? onActivated,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => OutlinedButton(
    onPressed: onActivated,
    style: OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(
        horizontal: ELayout.spaceMd,
        vertical: ELayout.spaceXs,
      ),
      minimumSize: Size.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
      backgroundColor: EColors.backgroundLift,
      foregroundColor: accent,
      disabledForegroundColor: EColors.textMuted,
      side: const BorderSide(color: EColors.border),
      textStyle: EText.label.medium.semibold,
    ),
    child: Text(label),
  );
}
