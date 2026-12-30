// ignore_for_file: invalid_use_of_internal_member

import 'dart:async';

import 'package:ethan_sync/ethan_sync.dart';
import 'package:ethan_ui/ethan_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart';

SyncStatusDetails _detailsWithError(String? errorMessage) => SyncStatusDetails(
  phase: errorMessage == null ? SyncPhase.synced : SyncPhase.error,
  caption: errorMessage == null ? 'Synced' : 'Sync error',
  connected: true,
  errorMessage: errorMessage,
);

class _SyncDetailsSource() extends Notifier<SyncStatusDetails> {
  @override
  SyncStatusDetails build() => _detailsWithError(null);

  void showError(String? errorMessage) =>
      state = _detailsWithError(errorMessage);
}

final _syncDetailsSourceProvider =
    NotifierProvider<_SyncDetailsSource, SyncStatusDetails>(
      _SyncDetailsSource.new,
    );

void main() {
  testWidgets('upload error shows the error icon instead of a spinner', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          syncStatusDetailsProvider.overrideWithValue(
            SyncStatusDetails(
              phase: SyncPhase.error,
              caption: 'Sync error',
              connected: true,
              errorMessage: 'PostgREST conflict: 409',
            ),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: ESyncPhaseIcon())),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('idle stream close does not show the error icon', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          syncStatusDetailsProvider.overrideWithValue(
            SyncStatusDetails.fromStatus(
              const SyncStatus(
                connecting: true,
                downloadError:
                    'ClientException: Connection closed while receiving data, '
                    'uri=http://localhost:8081/sync/stream',
              ),
              phase: SyncPhase.connecting,
              caption: 'Connecting...',
            ),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: ESyncPhaseIcon())),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byIcon(Icons.error_outline), findsNothing);
  });

  testWidgets('a sync error shows once however many sync icons are mounted', (
    tester,
  ) async {
    final List<String> postedErrors = [];
    final StreamSubscription<AppError> errorBusSubscription = errorBus.stream
        .listen((error) => postedErrors.add(error.message));
    addTearDown(errorBusSubscription.cancel);
    final container = ProviderContainer(
      overrides: [
        syncStatusDetailsProvider.overrideWith(
          (ref) => ref.watch(_syncDetailsSourceProvider),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(postSyncErrorsToErrorBusProvider);
    final _SyncDetailsSource syncDetailsSource = container.read(
      _syncDetailsSourceProvider.notifier,
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const EApp(
          displayName: 'Workouts',
          home: Scaffold(
            body: Row(
              children: [ESyncPhaseIcon(), ESyncPhaseIcon(), ESyncPhaseIcon()],
            ),
          ),
        ),
      ),
    );

    syncDetailsSource.showError('PostgREST conflict: 409');
    await tester.pump();
    await tester.pump();
    expect(postedErrors, ['Sync: PostgREST conflict: 409']);
    expect(find.byType(ErrorSnackBar), findsOneWidget);

    syncDetailsSource.showError('PostgREST conflict: 409');
    await tester.pump();
    expect(postedErrors, hasLength(1));

    syncDetailsSource.showError(null);
    await tester.pump();
    syncDetailsSource.showError('PostgREST conflict: 409');
    await tester.pump();
    expect(postedErrors, hasLength(2));
  });
}
