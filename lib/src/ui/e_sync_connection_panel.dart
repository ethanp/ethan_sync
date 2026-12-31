import 'dart:async';

import 'package:clock/clock.dart';
import 'package:ethan_ui/ethan_ui.dart';
import 'package:ethan_utils/ethan_utils.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../config/sync_config.dart';
import '../connection/powersync_connection_controller.dart';
import '../feedback/send_feedback_anywhere.dart';
import '../host/route_checks.dart';
import '../riverpod/sync_ensure.dart';
import '../riverpod/sync_providers.dart';
import '../status/connection_report.dart';
import '../status/sync_status_details.dart';
import 'e_sync_route_row.dart';
import '../riverpod/sync_connection_providers.dart';

/// Whether this device's data is current, and what to do when it is not. Shown
/// on settings screens and in the dialog behind every sync icon.
///
/// Leads with one verdict ([ConnectionReport]) and Sync now, then when data
/// last arrived and what is waiting to leave, then each route to the server
/// with its latest check, Check, and a switch to the other route. Last, how to
/// send feedback about the app.
///
/// Opening it checks every route and reconnects if sync is down. [accent]
/// tints the controls.
class const ESyncConnectionPanel({final Color accent = EColors.accentGlow})
    extends ConsumerStatefulWidget {
  @override
  ConsumerState<ESyncConnectionPanel> createState() =>
      _ESyncConnectionPanelState();
}

class _ESyncConnectionPanelState() extends ConsumerState<ESyncConnectionPanel> {
  static const _agesRefreshInterval = Duration(seconds: 5);

  late final Timer _agesRefresh;
  bool _isSyncingNow = false;
  String? _syncNowFailure;

  @override
  void initState() {
    super.initState();
    _agesRefresh = Timer.periodic(_agesRefreshInterval, (_) => setState(() {}));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _checkRoutes();
    });
  }

  @override
  void dispose() {
    _agesRefresh.cancel();
    super.dispose();
  }

  void _checkRoutes() =>
      unawaited(ref.read(syncEnsureProvider).ensureConnected());

  Future<void> _syncNow() async {
    final Future<PowerSyncConnectionController> connection = ref.read(
      syncConnectionProvider.future,
    );
    setState(() {
      _isSyncingNow = true;
      _syncNowFailure = null;
    });
    String? failure;
    try {
      await (await connection).syncNow();
    } on NoReachableBackendHost {
      failure = 'Sync now could not reach the server.';
    } on TimeoutException {
      failure = 'Sync now did not finish within 2 minutes.';
    } catch (error) {
      failure = 'Sync now failed: $error';
    }
    if (!mounted) return;
    setState(() {
      _isSyncingNow = false;
      _syncNowFailure = failure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final SyncStatusDetails details = ref.watch(syncStatusDetailsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _verdict(_report(details)),
        const _SectionDivider(),
        _fact('Last update received', details.lastSyncedCaption),
        ELayout.vSpace.xs,
        _fact('Waiting to upload', details.waitingToUploadCaption),
        const _SectionDivider(),
        ..._routes(details),
        ..._feedback(),
      ],
    );
  }

  ConnectionReport _report(SyncStatusDetails details) {
    final HostResolutionSettings hostResolution = ref
        .watch(syncConfigProvider)
        .hostResolution;
    final DateTime? disconnectedSince = ref.watch(disconnectedSinceProvider);
    return ConnectionReport.from(
      details: details,
      routeChecks: ref.watch(routeChecksProvider),
      routeLabel: hostResolution.labelFor(ref.watch(hostResolverProvider)),
      allRouteLabels: hostResolution.candidates.mapL(hostResolution.labelFor),
      isPaused: ref.watch(isSyncPausedProvider).value ?? false,
      isDeviceOnline: ref.watch(isDeviceOnlineProvider).value ?? true,
      disconnectedFor: disconnectedSince == null
          ? Duration.zero
          : clock.now().difference(disconnectedSince),
    );
  }

  Widget _verdict(ConnectionReport report) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          ESyncStatusDot(color: report.tone.foreground),
          ELayout.hSpace.sm,
          Expanded(child: Text(report.headline, style: EText.section)),
          ELayout.hSpace.sm,
          ESyncPanelButton(
            label: _isSyncingNow ? 'Syncing' : 'Sync now',
            accent: widget.accent,
            onActivated: _isSyncingNow ? null : _syncNow,
          ),
        ],
      ),
      ELayout.vSpace.xs,
      Text(report.explanation, style: EText.caption),
      if (report.cause != null) ...[
        ELayout.vSpace.sm,
        SelectableText(
          report.cause!,
          style: EText.label.small.withColor(report.tone.foreground),
        ),
      ],
      if (_syncNowFailure != null) ...[
        ELayout.vSpace.sm,
        SelectableText(_syncNowFailure!, style: EText.error),
      ],
    ],
  );

  Widget _fact(String label, String value) => Row(
    children: [
      Expanded(child: Text(label, style: EText.caption.muted)),
      ELayout.hSpace.sm,
      Text(value, style: EText.caption.secondary),
    ],
  );

  List<Widget> _routes(SyncStatusDetails details) {
    final HostResolutionSettings hostResolution = ref
        .watch(syncConfigProvider)
        .hostResolution;
    final RouteChecks routeChecks = ref.watch(routeChecksProvider);
    final String activeHost = ref.watch(hostResolverProvider);
    return [
      Row(
        children: [
          Expanded(
            child: Text(
              'Routes · ${_checkedCaption(routeChecks)}',
              style: EText.caption.muted,
            ),
          ),
          ELayout.hSpace.sm,
          ESyncPanelButton(
            label: 'Check',
            accent: widget.accent,
            onActivated: routeChecks.isChecking ? null : _checkRoutes,
          ),
        ],
      ),
      for (final host in hostResolution.candidates) ...[
        ELayout.vSpace.sm,
        ESyncRouteRow(
          label: hostResolution.labelFor(host),
          host: host,
          latestCheck: routeChecks.forHost(host),
          use: switch (host == activeHost) {
            false => ESyncRouteUse.available,
            true when details.connected => ESyncRouteUse.connected,
            true => ESyncRouteUse.selected,
          },
          accent: widget.accent,
          onSelected: () => ref.read(syncEnsureProvider).switchHost(host),
        ),
      ],
    ];
  }

  /// Every synced app shows this panel somewhere, so it is where each one says
  /// how to send feedback.
  List<Widget> _feedback() {
    final VoidCallback? openComposer = SendFeedbackAnywhere.composerOpenerOf(
      context,
    );
    if (openComposer == null) return const [];
    return [
      const _SectionDivider(),
      Row(
        children: [
          Expanded(
            child: Text(
              'Feedback · ${SendFeedbackAnywhere.gestureCaption}',
              style: EText.caption.muted,
            ),
          ),
          ELayout.hSpace.sm,
          ESyncPanelButton(
            label: 'Write',
            accent: widget.accent,
            onActivated: openComposer,
          ),
        ],
      ),
    ];
  }

  String _checkedCaption(RouteChecks routeChecks) {
    if (routeChecks.isChecking) return 'checking';
    final DateTime? lastCheckedAt = routeChecks.lastCheckedAt;
    if (lastCheckedAt == null) return 'not checked yet';
    final int secondsAgo = clock.now().difference(lastCheckedAt).inSeconds;
    if (secondsAgo < _agesRefreshInterval.inSeconds) return 'checked just now';
    if (secondsAgo < 60) return 'checked ${secondsAgo}s ago';
    return 'checked ${lastCheckedAt.relativeTimeAgo()}';
  }
}

class const _SectionDivider() extends StatelessWidget {
  @override
  Widget build(BuildContext context) => const Divider(
    height: ELayout.spaceXl,
    thickness: 0.5,
    color: EColors.border,
  );
}
