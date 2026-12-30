import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ethan_ui/ethan_ui.dart';
import 'package:ethan_utils/ethan_utils.dart';
import 'package:material_ui/material_ui.dart';

/// An app a feature can be asked for, by the name feedback is filed under
/// (`workouts`).
class const RequestableApp({
  required final String name,

  /// Null when this device does not know it.
  final Uint8List? iconPng,
});

/// Every app at once, by icon and name, to choose one with a single press.
class const RequestableAppGrid({
  super.key,
  required final List<RequestableApp> apps,
  required final String? chosenName,

  /// Null while a choice cannot be made.
  required final ValueChanged<String>? onAppChosen,
}) extends StatelessWidget {
  static const _gap = ELayout.spaceXs;
  static const _iconGap = 6.0;

  static double get _iconSize => ELayout.typeSize(20);
  static TextStyle get _nameStyle =>
      EText.label.medium.copyWith(fontSize: ELayout.typeSize(13));

  /// Room for the longest name, so none is cut off.
  double _leastTileWidth(BuildContext context) {
    final TextScaler textScaler = MediaQuery.textScalerOf(context);
    final double longestName = apps
        .map((app) => app.name.laidOutWidth(_nameStyle, textScaler: textScaler))
        .fold(0, math.max);
    return (longestName + _iconSize + _iconGap + ELayout.spaceSm * 2)
        .ceilToDouble();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final int perRow = math.max(
        1,
        (constraints.maxWidth + _gap) ~/ (_leastTileWidth(context) + _gap),
      );
      return Wrap(
        spacing: _gap,
        runSpacing: _gap,
        children: [
          for (final app in apps)
            SizedBox(
              // Rounded down, or a row could come out a hair too wide.
              width: ((constraints.maxWidth - _gap * (perRow - 1)) / perRow)
                  .floorToDouble(),
              child: _tile(app),
            ),
        ],
      );
    },
  );

  Widget _tile(RequestableApp app) {
    final bool isChosen = app.name == chosenName;
    return Semantics(
      selected: isChosen,
      button: true,
      child: Material(
        color: isChosen ? EColors.accentSoft : EColors.backgroundLift,
        shape: RoundedRectangleBorder(
          borderRadius: ELayout.borderRadiusSm,
          side: BorderSide(
            color: isChosen ? EColors.accentGlow : EColors.border,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onAppChosen == null ? null : () => onAppChosen!(app.name),
          child: Padding(
            padding: const EdgeInsets.all(ELayout.spaceSm),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(_iconSize * 0.22),
                  child: app.iconPng == null
                      ? Icon(
                          Icons.apps_rounded,
                          size: _iconSize,
                          color: EColors.textMuted,
                        )
                      : Image.memory(
                          app.iconPng!,
                          width: _iconSize,
                          height: _iconSize,
                          gaplessPlayback: true,
                        ),
                ),
                const SizedBox(width: _iconGap),
                Expanded(
                  child: Text(
                    app.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _nameStyle,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
