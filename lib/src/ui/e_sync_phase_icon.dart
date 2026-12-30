import 'package:ethan_ui/ethan_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../riverpod/sync_providers.dart';
import '../status/sync_phase.dart';
import '../status/sync_status_details.dart';
import 'e_sync_connection_panel.dart';

/// PowerSync phase chrome. Tap opens the live [ESyncConnectionPanel]. Errors
/// reach the user once, app-wide, through [postSyncErrorsToErrorBusProvider],
/// not from each mounted icon.
class const ESyncPhaseIcon() extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final SyncStatusDetails details = ref.watch(syncStatusDetailsProvider);
    return IconButton(
      tooltip: details.caption,
      onPressed: () => showDetailsDialog(context),
      icon: _phaseIcon(details),
    );
  }

  static Widget _phaseIcon(SyncStatusDetails details) {
    return switch (details.phase) {
      SyncPhase.synced => const Icon(
        Icons.cloud,
        size: 20,
        color: EColors.success,
      ),
      SyncPhase.downloading => _DownloadPhaseIcon(
        fraction: details.downloadFraction,
      ),
      SyncPhase.uploading => const _TransferSpinner(accent: EColors.warning),
      SyncPhase.connecting => const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      SyncPhase.waitingToUpload => const Icon(
        Icons.cloud_upload_outlined,
        size: 20,
        color: EColors.textMuted,
      ),
      SyncPhase.offline => const Icon(
        Icons.wifi_off,
        size: 20,
        color: EColors.textMuted,
      ),
      SyncPhase.error => const Icon(
        Icons.error_outline,
        size: 20,
        color: EColors.danger,
      ),
    };
  }

  static Future<void> showDetailsDialog(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => const _LiveSyncStatusDialog(),
    );
  }
}

class const _LiveSyncStatusDialog() extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final String? errorMessage = ref.watch(
      syncStatusDetailsProvider.select((details) => details.errorMessage),
    );
    return AlertDialog(
      content: const SizedBox(
        width: _panelWidth,
        child: SingleChildScrollView(child: ESyncConnectionPanel()),
      ),
      actions: [
        if (errorMessage != null)
          TextButton(
            onPressed: () => ErrorReportMail.openCompose(
              subject: 'Sync error',
              body: AppError(
                'Sync',
                errorMessage,
                null,
              ).report(title: 'Sync error'),
            ),
            child: const Text('Email to me'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('OK'),
        ),
      ],
    );
  }

  static const _panelWidth = 420.0;
}

class const _DownloadPhaseIcon({required final double? fraction})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 20,
      height: 20,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              value: fraction,
              color: EColors.accent,
            ),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: 8,
              height: 8,
              decoration: const BoxDecoration(
                color: EColors.accent,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class const _TransferSpinner({required final Color accent})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 20,
      height: 20,
      child: Stack(
        alignment: Alignment.center,
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
            ),
          ),
        ],
      ),
    );
  }
}
