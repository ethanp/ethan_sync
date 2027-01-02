// ignore_for_file: invalid_use_of_internal_member

import 'dart:io';
import 'dart:ui' as ui;

import 'package:clock/clock.dart';
import 'package:ethan_sync/ethan_sync.dart';
import 'package:ethan_ui/ethan_ui.dart';
import 'package:ethan_ui/testing.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:powersync/powersync.dart' hide Column;

/// Set to an absolute directory to also write a PNG sheet of the situations:
/// `flutter test test/e_sync_connection_panel_test.dart --dart-define=RENDER_DIR=/dir`
const _renderDirectory = String.fromEnvironment('RENDER_DIR');

const _homeLan = '203.0.113.10';
const _tailscale = '198.51.100.20';

class _FixedRouteChecks(final RouteChecks _routeChecks)
    extends LatestRouteChecks {
  @override
  RouteChecks build() => _routeChecks;
}

class _FixedHost(final String _host) extends HostResolverController {
  @override
  String build() => _host;
}

class _RecordingSyncEnsure() implements SyncEnsure {
  int checkCount = 0;
  final List<String> hostsSwitchedTo = [];

  @override
  Future<void> ensureConnected() async => checkCount++;

  @override
  void switchHost(String host) => hostsSwitchedTo.add(host);

  @override
  Future<void> reconnect({String reason = ''}) async {}
}

class _EmptyOutbox() implements FeedbackOutbox {
  @override
  Future<FeedbackDelivery> send(OutgoingFeedback feedback) async =>
      FeedbackDelivery.delivered;

  @override
  Future<void> deliverWaiting() async {}
}

/// One state of the world the card has to explain.
class _Situation({
  required final String name,
  required final String headline,
  required final SyncStatus status,
  final int? homeLanMs = 11,
  final int? tailscaleMs = 14,
  final bool isChecked = true,
  final bool isTailscaleActive = false,
  final int pendingUploads = 0,
  final bool isBetweenSyncWindows = false,
  final bool isPaused = false,
  final bool isDeviceOnline = true,
  final Duration disconnectedFor = Duration.zero,
}) {
  Widget panel({SyncEnsure? syncEnsure, Widget? child}) => ProviderScope(
    overrides: [
      syncConfigProvider.overrideWithValue(
        SyncConfig(
          hostResolution: HostResolutionSettings(
            candidates: const [_homeLan, _tailscale],
            probePort: 1,
            labels: const {_homeLan: 'Home LAN', _tailscale: 'Tailscale'},
          ),
          ports: const SyncPorts(powersync: 1, postgrest: 2, llmProxy: 3),
          tokenSigner: const SyncTokenSigner(
            secret: 'secret',
            appName: 'workouts',
          ),
          schema: const Schema([]),
          databasePath: () async => '',
          upload: UploadSettings(
            strategy: TieredBatchUploadStrategy(dependencies: {}),
          ),
        ),
      ),
      syncStatusDetailsProvider.overrideWithValue(
        SyncStatusDetails.fromStatus(
          status,
          phase: SyncPhase.handshakeCountsAsConnecting(
            status,
            isBetweenSyncWindows: isBetweenSyncWindows,
            pendingUploads: pendingUploads,
          ),
          caption: '',
          isBetweenSyncWindows: isBetweenSyncWindows,
          pendingUploads: pendingUploads,
        ),
      ),
      hostResolverProvider.overrideWith(
        () => _FixedHost(isTailscaleActive ? _tailscale : _homeLan),
      ),
      routeChecksProvider.overrideWith(() => _FixedRouteChecks(_routeChecks)),
      disconnectedSinceProvider.overrideWithValue(
        status.connected ? null : clock.now().subtract(disconnectedFor),
      ),
      isSyncPausedProvider.overrideWith((ref) => Stream.value(isPaused)),
      isDeviceOnlineProvider.overrideWith(
        (ref) => Stream.value(isDeviceOnline),
      ),
      syncEnsureProvider.overrideWithValue(
        syncEnsure ?? _RecordingSyncEnsure(),
      ),
    ],
    child: child ?? const ESettingsCard(child: ESyncConnectionPanel()),
  );

  RouteChecks get _routeChecks {
    if (!isChecked) return const RouteChecks(candidateCount: 2);
    final checkedAt = clock.now().subtract(const Duration(seconds: 12));
    return RouteChecks(
      candidateCount: 2,
      healthByHost: {
        for (final (host, milliseconds) in [
          (_homeLan, homeLanMs),
          (_tailscale, tailscaleMs),
        ])
          host: HostCandidateHealth(
            host: host,
            checkedAt: checkedAt,
            latency: milliseconds == null
                ? null
                : Duration(milliseconds: milliseconds),
          ),
      },
    );
  }
}

DateTime _ago(Duration duration) => clock.now().subtract(duration);

SyncStatus _disconnected({
  Duration lastSynced = const Duration(minutes: 24),
  bool connecting = false,
  Object? downloadError,
}) => SyncStatus(
  connecting: connecting,
  hasSynced: true,
  lastSyncedAt: _ago(lastSynced),
  downloadError: downloadError,
);

SyncStatus _connected({Object? uploadError}) => SyncStatus(
  connected: true,
  hasSynced: true,
  lastSyncedAt: _ago(const Duration(minutes: 4)),
  uploadError: uploadError,
);

final _situations = <_Situation>[
  _Situation(
    name: 'Connected at home',
    headline: 'Up to date',
    status: _connected(),
  ),
  _Situation(
    name: 'Just opened the app',
    headline: 'Connecting',
    status: _disconnected(connecting: true),
    disconnectedFor: const Duration(seconds: 1),
  ),
  _Situation(
    name: 'Server answers but sync will not connect',
    headline: 'Not syncing',
    status: _disconnected(
      downloadError: const SocketException('Connection refused'),
    ),
    disconnectedFor: const Duration(minutes: 3),
  ),
  _Situation(
    name: 'Away from home, Tailscale off',
    headline: "Can't reach the server",
    status: _disconnected(lastSynced: const Duration(hours: 3)),
    homeLanMs: null,
    tailscaleMs: null,
    pendingUploads: 2,
    disconnectedFor: const Duration(minutes: 3),
  ),
  _Situation(
    name: 'Away from home over a slow Tailscale',
    headline: 'Up to date',
    status: _connected(),
    homeLanMs: null,
    tailscaleMs: 412,
    isTailscaleActive: true,
  ),
  _Situation(
    name: 'Airplane mode',
    headline: 'No network',
    status: _disconnected(lastSynced: const Duration(hours: 3)),
    homeLanMs: null,
    tailscaleMs: null,
    isDeviceOnline: false,
    disconnectedFor: const Duration(minutes: 3),
  ),
  _Situation(
    name: 'Changes made here not sent yet',
    headline: 'Waiting to upload',
    status: _connected(),
    pendingUploads: 3,
  ),
  _Situation(
    name: 'Server rejected a change',
    headline: 'Sync error',
    status: _connected(uploadError: 'PostgREST conflict: 409'),
    pendingUploads: 1,
  ),
  _Situation(
    name: 'Server refused the sign-in',
    headline: 'Sign-in refused',
    status: _connected(
      uploadError: const SignInRefusedException(
        statusCode: 401,
        responseBody: '{"message":"JWT expired"}',
      ),
    ),
    pendingUploads: 2,
  ),
  _Situation(
    name: 'Resting between sync windows',
    headline: 'Up to date',
    status: _disconnected(lastSynced: const Duration(minutes: 1)),
    isBetweenSyncWindows: true,
    disconnectedFor: const Duration(seconds: 40),
  ),
  _Situation(
    name: 'Sync paused',
    headline: 'Sync paused',
    status: _disconnected(),
    isPaused: true,
  ),
  _Situation(
    name: 'First launch, nothing downloaded',
    headline: 'Connecting',
    status: const SyncStatus(connecting: true),
    isChecked: false,
  ),
];

/// Pumps [child] on [screen] in the real app shell, then runs [body].
Future<void> _show(
  WidgetTester tester,
  Widget child, {
  required EScreenFixture screen,
  required Future<void> Function() body,
  Widget Function(Widget app) inScope = _unscoped,
}) async {
  await tester.runAsync(ETheme.loadAssetsForWidgetTests);
  screen.apply(tester);
  try {
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('sheet'),
        child: inScope(
          EApp(
            displayName: 'Workouts',
            home: Scaffold(body: SingleChildScrollView(child: child)),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await body();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

Widget _unscoped(Widget app) => app;

Future<void> _writePng(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('sheet')),
  );
  await tester.runAsync(() async {
    final ui.Image image = await boundary.toImage(pixelRatio: 2);
    final ByteData? png = await image.toByteData(
      format: ui.ImageByteFormat.png,
    );
    final file = File('$_renderDirectory/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(png!.buffer.asUint8List());
  });
}

Widget _titled(_Situation situation) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    Text(situation.name, style: EText.cardTitle),
    ELayout.vSpace.sm,
    situation.panel(),
  ],
);

void main() {
  for (final screen in [
    EScreenFixture.ethansIphone,
    EScreenFixture.macWindow(width: 720, height: 700),
  ]) {
    for (final situation in _situations) {
      testWidgets('${situation.name} on ${screen.name}', (tester) async {
        await _show(
          tester,
          Padding(padding: ELayout.pagePadding, child: situation.panel()),
          screen: screen,
          body: () async {
            expect(find.text(situation.headline), findsWidgets);
            expect(find.text('Sync now'), findsOneWidget);
            // A route may only read as connected while sync is.
            expect(
              find.text('Connected'),
              situation.status.connected ? findsOneWidget : findsNothing,
            );
          },
        );
      });
    }
  }

  testWidgets('switches to a route that answers, not to one that does not', (
    tester,
  ) async {
    final syncEnsure = _RecordingSyncEnsure();
    await _show(
      tester,
      _situations.first.panel(syncEnsure: syncEnsure),
      screen: EScreenFixture.ethansIphone,
      body: () async {
        expect(syncEnsure.checkCount, 1);
        await tester.tap(find.text('Use'));
        expect(syncEnsure.hostsSwitchedTo, [_tailscale]);
        await tester.tap(find.text('Check'));
        expect(syncEnsure.checkCount, 2);
      },
    );

    final awaySyncEnsure = _RecordingSyncEnsure();
    await tester.pumpWidget(const SizedBox());
    await _show(
      tester,
      _situations[3].panel(syncEnsure: awaySyncEnsure),
      screen: EScreenFixture.ethansIphone,
      body: () async {
        await tester.tap(find.text('Use'), warnIfMissed: false);
        expect(awaySyncEnsure.hostsSwitchedTo, isEmpty);
      },
    );
  });

  testWidgets('render sheets', skip: _renderDirectory.isEmpty, (tester) async {
    for (final (sheetIndex, sheet) in [
      _situations.sublist(0, 4),
      _situations.sublist(4, 8),
      _situations.sublist(8),
    ].indexed) {
      await _show(
        tester,
        Padding(
          padding: ELayout.pagePadding,
          child: Wrap(
            spacing: ELayout.spaceXl,
            runSpacing: ELayout.spaceXl,
            children: [
              for (final situation in sheet)
                SizedBox(width: 398, child: _titled(situation)),
            ],
          ),
        ),
        screen: const EScreenFixture(
          name: 'sheet',
          logicalSize: Size(852, 920),
          pixelRatio: 2,
          platform: TargetPlatform.iOS,
          textScale: 21 / 17,
        ),
        body: () => _writePng(tester, 'connection_card_${sheetIndex + 1}'),
      );
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a sync icon opens the same card in a dialog', (tester) async {
    await _show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => ESyncPhaseIcon.showDetailsDialog(context),
          child: const Text('Open status'),
        ),
      ),
      screen: EScreenFixture.ethansIphone,
      inScope: (app) => _situations[2].panel(child: app),
      body: () async {
        await tester.tap(find.text('Open status'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(ESyncConnectionPanel), findsOneWidget);
        expect(find.text('Not syncing'), findsOneWidget);
        if (_renderDirectory.isNotEmpty) await _writePng(tester, 'dialog');
      },
    );
  });

  testWidgets('the dialog makes a sync error selectable and emailable', (
    tester,
  ) async {
    await _show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => ESyncPhaseIcon.showDetailsDialog(context),
          child: const Text('Open status'),
        ),
      ),
      screen: EScreenFixture.ethansIphone,
      inScope: (app) => _situations
          .firstWhere((situation) => situation.headline == 'Sync error')
          .panel(child: app),
      body: () async {
        await tester.tap(find.text('Open status'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          find.widgetWithText(SelectableText, 'PostgREST conflict: 409'),
          findsOneWidget,
        );
        expect(find.text('Email to me'), findsOneWidget);
      },
    );
  });

  testWidgets('render mac', skip: _renderDirectory.isEmpty, (tester) async {
    await _show(
      tester,
      Padding(padding: ELayout.pagePadding, child: _titled(_situations[2])),
      screen: EScreenFixture.macWindow(width: 720, height: 440),
      body: () => _writePng(tester, 'mac'),
    );
  });

  testWidgets('Write opens the feedback composer', (tester) async {
    await tester.runAsync(ETheme.loadAssetsForWidgetTests);
    tester.view.physicalSize = const Size(430, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('feedback sheet'),
        child: EApp(
          displayName: 'Workouts',
          navigatorKey: navigatorKey,
          aroundRoutes: (routes) => SendFeedbackAnywhere(
            appName: 'Workouts',
            outbox: _EmptyOutbox(),
            navigatorKey: navigatorKey,
            routes: routes,
          ),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(12),
              child: _situations.first.panel(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    if (_renderDirectory.isNotEmpty) {
      await tester.runAsync(() async {
        final ui.Image image = await tester
            .renderObject<RenderRepaintBoundary>(
              find.byKey(const ValueKey('feedback sheet')),
            )
            .toImage(pixelRatio: 2);
        final ByteData? png = await image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        await File('$_renderDirectory/panel_feedback_row.png')
            .writeAsBytes(png!.buffer.asUint8List());
      });
    }

    await tester.tap(find.text('Write'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Feedback on Workouts'), findsOneWidget);
  });
}
