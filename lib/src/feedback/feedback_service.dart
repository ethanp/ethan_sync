import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ethan_utils/ethan_utils.dart';
import 'package:http/http.dart' as http;

import '../config/dotenv_sync_bootstrap.dart';
import '../host/backend_host_resolver.dart';
import 'outgoing_feedback.dart';

const _log = ELogger('FeedbackService');

/// No answer from the nucbox; trying again later can work.
class const FeedbackServiceUnreachable() implements Exception;

/// The service answered and would not take it. [message] is plain enough to
/// show.
class const FeedbackRefused(final String message) implements Exception {
  @override
  String toString() => message;
}

/// The home server's feedback inbox (`feedback_service/` in the Workbench repo),
/// which Claude Code on the Mac works through over MCP. Apps [deliver].
class FeedbackService({
  /// Base URL to call, or null when no host answers. Asked on every delivery.
  required final Future<String?> Function() _resolveBaseUrl,

  /// Who the feedback is from, as the sync app is named (`workouts`).
  required final String _app,

  /// The service's one password, shared by every app.
  required final String _password,
  http.Client? httpClient,
}) {
  static const _port = 3005;
  static const _requestTimeout = Duration(seconds: 30);

  final http.Client _httpClient = httpClient ?? http.Client();
  final _delivered = StreamController<void>.broadcast();

  /// Fires each time [deliver] on this instance gets feedback to the server, so
  /// a screen that lists it can fetch again.
  Stream<void> get delivered => _delivered.stream;

  factory fromEnv({required String app}) {
    final hostResolver = BackendHostResolver(
      candidates: DotEnvSyncBootstrap.hostCandidates(),
      probePort: _port,
    );
    return FeedbackService(
      app: app,
      password: DotEnvSyncBootstrap.feedbackPassword(),
      resolveBaseUrl: () async {
        final HostProbeOutcome probe = await hostResolver.refineByTcpProbe();
        if (!probe.anyHostReachable) return null;
        return 'http://${hostResolver.currentHost}:$_port';
      },
    );
  }

  /// Safe to repeat for the same feedback. Throws [FeedbackServiceUnreachable]
  /// or [FeedbackRefused].
  Future<void> deliver(OutgoingFeedback feedback) async {
    await request(
      'PUT',
      feedback.path,
      body: jsonEncode({'app': _app, ...feedback.toJson()}),
    );
    _delivered.add(null);
  }

  /// Anything else asked of the service; Workbench reads what arrived with it.
  /// [path] starts with a slash. Resolves only for a 200, and throws like
  /// [deliver].
  Future<http.Response> request(
    String method,
    String path, {
    String? body,
  }) async {
    final String? baseUrl = await _resolveBaseUrl();
    if (baseUrl == null) throw const FeedbackServiceUnreachable();
    final http.Response response;
    try {
      final request = http.Request(method, Uri.parse('$baseUrl$path'))
        ..headers['Authorization'] = 'Bearer $_password';
      if (body != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = body;
      }
      response = await _httpClient
          .send(request)
          .then(http.Response.fromStream)
          .timeout(_requestTimeout);
    } on Exception catch (error) {
      if (error is! SocketException &&
          error is! http.ClientException &&
          error is! TimeoutException) {
        rethrow;
      }
      _log.warn('$method $path got no answer: $error');
      throw const FeedbackServiceUnreachable();
    }
    if (response.statusCode == 200) return response;
    _log.warn('Feedback service: ${response.statusCode} ${response.body}');
    if (response.statusCode >= 500) throw const FeedbackServiceUnreachable();
    throw FeedbackRefused(
      'The feedback service refused it (${response.statusCode}).',
    );
  }
}
