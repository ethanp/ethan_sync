import 'dart:async';
import 'dart:io';

import 'package:ethan_utils/ethan_utils.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

import 'agent_api_json.dart';

const _logger = ELogger('AgentApi');

/// Loopback HTTP API so a local agent can drive an app through the same
/// repositories its UI uses. Each app supplies only its routes; the server
/// owns binding, auth, the port file and JSON error mapping, so every app in
/// the suite behaves the same to the agent tooling.
///
/// Runs only while the macOS app is open. Every route except `/health`
/// requires `Authorization: Bearer $AGENT_API_TOKEN`.
///
/// A hot restart can leave the previous run's listening socket open with no
/// Dart code behind it, so connections to it hang. When the preferred port is
/// taken, the server binds any free port. Either way it writes the port it
/// serves on to [portFileName] in Application Support (or the directory the
/// app passes, for a sandboxed app whose own Application Support is hidden in
/// a container), which the app's MCP proxy reads.
class AgentApiServer({
  required final String token,
  required final int preferredPort,
  required final void Function(Router router) mountRoutes,
}) {
  static const tokenEnvKey = 'AGENT_API_TOKEN';
  static const portEnvKey = 'AGENT_API_PORT';
  static const portFileName = 'agent_api_port';

  HttpServer? _httpServer;

  /// Starts on macOS when [tokenEnvKey] is set; otherwise logs and skips. A
  /// failure to start is logged and returns null instead of throwing.
  /// [defaultPort] applies when [portEnvKey] is unset; [mountRoutes] adds the
  /// app's routes beside `/health`. [portFileDirectory] replaces the app's
  /// Application Support directory as the place the port file is written.
  static Future<AgentApiServer?> startFromEnv({
    required int defaultPort,
    required void Function(Router router) mountRoutes,
    Directory? portFileDirectory,
  }) async {
    if (!Platform.isMacOS) return null;
    final token = envString(tokenEnvKey);
    if (token == null) {
      _logger.log('Agent API off: set $tokenEnvKey in .env to enable');
      return null;
    }
    final server = AgentApiServer(
      token: token,
      preferredPort: envIntOr(portEnvKey, defaultPort),
      mountRoutes: mountRoutes,
    );
    try {
      final int boundPort = await server._bindPreferredOrFreePort();
      final Directory directory =
          portFileDirectory ?? await getApplicationSupportDirectory();
      await directory.create(recursive: true);
      await File(p.join(directory.path, portFileName))
          .writeAsString('$boundPort');
      _logger.log('Agent API listening on http://127.0.0.1:$boundPort');
      return server;
    } catch (error, stackTrace) {
      // A developer convenience must never stop the app from launching.
      _logger.error('Agent API failed to start', error, stackTrace);
      await server.stop();
      return null;
    }
  }

  Future<int> _bindPreferredOrFreePort() async {
    try {
      return await _bind(preferredPort);
    } on SocketException catch (error) {
      _logger.log(
        'Agent API port $preferredPort taken ($error); using a free port',
      );
      return _bind(0);
    }
  }

  Future<int> _bind(int port) async {
    final router = Router()
      ..get('/health', (Request request) => jsonOk({'ok': true}));
    mountRoutes(router);
    _httpServer = await shelf_io.serve(
      const Pipeline()
          .addMiddleware(_requireBearerToken)
          .addMiddleware(_errorsAsJson)
          .addHandler(router.call),
      InternetAddress.loopbackIPv4,
      port,
    );
    return _httpServer!.port;
  }

  Future<void> stop() async {
    final server = _httpServer;
    _httpServer = null;
    await server?.close(force: true);
  }

  Handler _requireBearerToken(Handler innerHandler) {
    return (Request request) {
      if (request.requestedUri.path == '/health') return innerHandler(request);
      if (request.headers['authorization'] != 'Bearer $token') {
        return jsonError(
          'Unauthorized: send Bearer \$$tokenEnvKey',
          status: 401,
        );
      }
      return innerHandler(request);
    };
  }

  Handler _errorsAsJson(Handler innerHandler) {
    return (Request request) async {
      try {
        return await innerHandler(request);
      } on ArgumentError catch (error) {
        return jsonError('${error.message}', status: 400);
      } on FormatException catch (error) {
        return jsonError(error.message, status: 400);
      } on StateError catch (error) {
        return jsonError(error.message, status: 409);
      } catch (error, stackTrace) {
        _logger.error(
          '${request.method} ${request.url} failed',
          error,
          stackTrace,
        );
        return jsonError('$error', status: 500);
      }
    };
  }
}
