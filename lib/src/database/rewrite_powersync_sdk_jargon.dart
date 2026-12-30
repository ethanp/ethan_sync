/// Rewrites opaque PowerSync SDK / Rust log lines into actionable English.
///
/// Callers should forward [Logger] `error` / `stackTrace` on the same log
/// record — upload failures carry the real cause there, not in the message.
String rewritePowerSyncSdkJargon(String message) {
  final lower = message.toLowerCase();

  if (lower.contains('starting rust sync iteration')) {
    return 'Connecting to PowerSync to pull/push changes.';
  }

  if (lower.contains('ending rust sync iteration')) {
    final restarting = lower.contains('immediate restart: true');
    return restarting
        ? 'Sync stream ended; reconnecting immediately.'
        : 'Sync stream ended.';
  }

  if (lower.contains('could not apply checkpoint due to local data')) {
    return 'Waiting to pull remote changes: local edits are still uploading. '
        'Normal — retries after upload finishes.';
  }

  if (lower.contains('could not apply pending checkpoint even after')) {
    return 'Still waiting to pull remote changes after upload; '
        'will retry on the next sync checkpoint.';
  }

  if (lower.contains('could not apply checkpoint') &&
      lower.contains('waiting for next sync')) {
    return 'Deferred applying remote sync until the next checkpoint.';
  }

  if (lower.contains('applied pending checkpoint after completed upload')) {
    return 'Caught up: applied remote changes after local upload finished.';
  }

  // The SDK logs this for any failed `/sync/stream` request: a dropped
  // connection or a 408 as well as a real rejection. The cause follows on the
  // same record.
  if (lower == 'sync service error' || lower.contains('sync service error')) {
    return 'Sync stream request failed; PowerSync retries it. A 4xx/5xx cause '
        'has PSYNC_* details in the PowerSync server log.';
  }

  if (lower == 'data upload error' || lower.startsWith('data upload error')) {
    return 'Local change upload failed.';
  }

  if (lower.contains('caught exception when uploading')) {
    return 'Local upload will retry after a delay.';
  }

  return message;
}
