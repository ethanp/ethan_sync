import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:powersync_core/powersync_core.dart';

const _unreachableBackendPhrases = [
  'Connection refused',
  'Network is unreachable',
  'No route to host',
  'Connection failed',
  'ClientException',
  'SocketException',
  'Failed host lookup',
  'Connection reset',
  'Connection closed',
];

/// A connect/upload/stream failure that only means the backend is not
/// reachable right now, or the connection was cut: the idle `/sync/stream`
/// closed (app backgrounded, NAT/proxy timeout), or the server gave up on a
/// request that stalled before it fully arrived (408). PowerSync retries
/// these; they must not become a user-visible error.
extension UnreachableBackend on Object? {
  bool get isUnreachableBackend {
    if (this == null) return false;
    if (this is SocketException ||
        this is TimeoutException ||
        this is HttpException ||
        this is http.ClientException) {
      return true;
    }
    // The PowerSync service answers 408 "Client Timeout" when a request it was
    // still receiving goes quiet, then closes the socket. The app reads that
    // answer only once it runs again, typically on resume after iOS suspended
    // it mid-request, and PowerSync's retry reconnects within a second or two.
    if (this case SyncResponseException(
      statusCode: HttpStatus.requestTimeout,
    )) {
      return true;
    }
    final message = toString();
    return _unreachableBackendPhrases.any(message.contains);
  }

  bool get shouldSurfaceAsSyncError => this != null && !isUnreachableBackend;

  String? get userFacingSyncMessage {
    if (!shouldSurfaceAsSyncError) return null;
    return toString();
  }
}
