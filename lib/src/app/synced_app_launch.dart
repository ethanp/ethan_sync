import 'dart:async';

import 'package:ethan_ui/ethan_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/dotenv_sync_bootstrap.dart';
import '../config/home_server_env.dart';
import '../config/sync_config.dart';
import '../connection/sync_lifecycle.dart';
import '../connection/unreachable_backend.dart';
import '../feedback/e_app_with_feedback.dart';
import '../riverpod/sync_providers.dart';
import '../riverpod/sync_connection_providers.dart';

/// Launches an app built on ethan_sync.
///
/// Runs under [AppErrorCapture], loads `.env` and the shared home-server
/// hosts, opens the local PowerSync database before the first frame, then
/// connects to the backend in the background so first paint never waits on
/// the network. A sync start failure lands on [errorBus], except an
/// unreachable backend, which retries on its own; once started, each new sync
/// error lands there too. [home] is the first route of the [EAppWithFeedback]
/// shell, which carries [appName] as the window title and error-report subject.
class const SyncedAppLaunch({
  required final String appName,
  required final SyncConfig Function(SharedPreferences preferences) syncConfig,
  required final Widget home,
  final String? unlockPin,
  final ThemeData? theme,
  final List<Override> overrides = const [],

  /// App-specific startup that runs once the local database is open, before
  /// the first frame.
  final Future<void> Function(ProviderContainer container)? beforeRunApp,

  /// When false, a missing sync `.env` runs the app without sync instead of
  /// showing the startup failure screen.
  final bool syncRequired = true,
  final bool Function(FlutterErrorDetails details)? shouldCaptureFlutterError,

  /// Whether feedback starts with its screenshot ticked. False for an app that
  /// shows private pictures.
  final bool feedbackStartsWithScreenshot = true,
}) {
  void launch() {
    AppErrorCapture(
      appName: appName,
      shouldShowError: (error) => !error.isUnreachableBackend,
      shouldCaptureFlutterError: shouldCaptureFlutterError,
    ).launch(_bootstrap);
  }

  Future<void> _bootstrap() async {
    await DotEnvSyncBootstrap.loadEnv();
    final bool syncConfigured = HomeServerEnv.isConfigured();
    if (syncRequired && !syncConfigured) {
      throw StateError(
        'Set POWERSYNC_JWT_SECRET in .env and a host in '
        'ethan_sync/home_server.env '
        '(ethan_sync is required for local storage).',
      );
    }

    final preferences = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        if (syncConfigured)
          syncConfigProvider.overrideWith((ref) => syncConfig(preferences)),
        ...overrides,
      ],
    );
    if (syncConfigured) {
      await container.read(powerSyncDatabaseProvider.future);
    }
    await beforeRunApp?.call(container);

    runApp(
      UncontrolledProviderScope(
        container: container,
        child: EAppWithFeedback(
          displayName: appName,
          startsWithScreenshot: feedbackStartsWithScreenshot,
          home: home,
          unlockPin: unlockPin,
          theme: theme,
        ),
      ),
    );
    if (syncConfigured) unawaited(_connectInBackground(container));
  }

  Future<void> _connectInBackground(ProviderContainer container) async {
    try {
      await SyncLifecycle.start(container);
    } catch (error, stackTrace) {
      if (error.isUnreachableBackend) return;
      errorBus.add(AppError('Sync start', error, stackTrace));
      return;
    }
    container.listen(postSyncErrorsToErrorBusProvider, (_, _) {});
  }
}
