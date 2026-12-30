import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ethan_utils/ethan_utils.dart';
import 'package:http/http.dart' as http;

import '../config/dotenv_sync_bootstrap.dart';
import '../host/backend_host_resolver.dart';
import 'llm_errors.dart';
import 'sse_content_transformer.dart';

const _log = ELogger('LlmProxy');

/// The home server's shared OpenAI proxy (`infra/llm-proxy`), which holds the
/// API key and knows each app by its own secret. Apps own their prompts and
/// the reading of replies.
///
/// Every request takes an optional `httpClient`; closing that client abandons
/// the request. Requests fail with [LlmRequestException].
class LlmProxy({
  /// Base URL to call, such as `http://<host>:3002`. Asked on every request.
  required final Future<String> Function() _resolveBaseUrl,

  /// The app's key in the proxy's `APP_SECRETS`.
  required final String appName,
  required final String appSecret,
  http.Client? httpClient,
  final void Function()? _onClose,
}) {
  static const _port = 3002;
  static const _model = 'gpt-6-luna';
  static const _replyTimeout = Duration(seconds: 60);

  /// The proxy rejects request bodies over 100 kB (Express's default).
  static const maxRequestBytes = 100 * 1000;

  final http.Client _httpClient = httpClient ?? http.Client();

  /// Reads `LLM_APP_SECRET`, and `LLM_APP_NAME` when it overrides [appName],
  /// from `.env`. An app that syncs passes its backend endpoint's URL as
  /// [resolveBaseUrl]; without one, each request probes the home-server hosts.
  factory fromEnv({
    required String appName,
    Future<String> Function()? resolveBaseUrl,
  }) {
    final String envAppName = dotenv.env['LLM_APP_NAME'].trimmedOrEmpty;
    BackendHostResolver? hostResolver;
    Future<String> probeForBaseUrl() async {
      final BackendHostResolver resolver = hostResolver ??= BackendHostResolver(
        candidates: DotEnvSyncBootstrap.hostCandidates(),
        probePort: _port,
      );
      await resolver.refineByTcpProbe();
      return 'http://${resolver.currentHost}:$_port';
    }

    return LlmProxy(
      appName: envAppName.isEmpty ? appName : envAppName,
      appSecret: dotenv.env['LLM_APP_SECRET'].trimmedOrEmpty,
      resolveBaseUrl: resolveBaseUrl ?? probeForBaseUrl,
      onClose: () => hostResolver?.dispose(),
    );
  }

  /// The reply's text, which is a JSON object unless [maxCompletionTokens] cut
  /// it off.
  Future<String> askForJson({
    required String systemPrompt,
    required String userPrompt,
    int maxCompletionTokens = 2000,
    http.Client? httpClient,
  }) async {
    final http.Response response;
    try {
      final http.Request request = await _request(
        messages: [
          {'role': 'system', 'content': systemPrompt},
          {'role': 'user', 'content': userPrompt},
        ],
        maxCompletionTokens: maxCompletionTokens,
        repliesInJson: true,
      );
      response = await (httpClient ?? _httpClient)
          .send(request)
          .then(http.Response.fromStream)
          .timeout(_replyTimeout);
    } catch (error) {
      throw _asLlmException(error);
    }
    final String body = utf8.decode(response.bodyBytes, allowMalformed: true);
    _requireOkStatus(response.statusCode, body: body);
    return _replyText(body);
  }

  /// The reply's text in pieces, as it is written. How long a silence to allow
  /// between pieces is the caller's to decide.
  Stream<String> streamReply({
    required List<Map<String, String>> messages,
    required int maxCompletionTokens,
    bool repliesInJson = false,
    http.Client? httpClient,
  }) async* {
    try {
      final http.Request request = await _request(
        messages: messages,
        maxCompletionTokens: maxCompletionTokens,
        repliesInJson: repliesInJson,
        streams: true,
      );
      final http.StreamedResponse response = await (httpClient ?? _httpClient)
          .send(request);
      if (response.statusCode != 200) {
        _requireOkStatus(
          response.statusCode,
          body: await response.stream.bytesToString(),
        );
      }
      yield* response.stream
          .transform(SseContentTransformer())
          .handleError((Object error) => throw _asLlmException(error));
    } catch (error) {
      throw _asLlmException(error);
    }
  }

  void close() {
    _httpClient.close();
    _onClose?.call();
  }

  Future<http.Request> _request({
    required List<Map<String, String>> messages,
    required int maxCompletionTokens,
    required bool repliesInJson,
    bool streams = false,
  }) async {
    if (appSecret.isEmpty) {
      throw LlmRequestException('LLM_APP_SECRET is not set in .env.');
    }
    final url = Uri.parse('${await _resolveBaseUrl()}/v1/chat/completions');
    _log.log('Calling LLM proxy at $url');
    return http.Request('POST', url)
      ..headers.addAll({
        'Content-Type': 'application/json',
        'X-App-Name': appName,
        'X-App-Token': appSecret,
        // The proxy limits requests per app and client.
        'X-Client-ID': '$appName-${Platform.operatingSystem}',
      })
      ..body = jsonEncode({
        'model': _model,
        'reasoning_effort': 'none',
        'messages': [
          // OpenAI rejects a JSON reply format unless some message says
          // "JSON", so no caller's prompt is relied on for it.
          if (repliesInJson)
            {'role': 'system', 'content': 'Reply with a JSON object.'},
          ...messages,
        ],
        'max_completion_tokens': maxCompletionTokens,
        if (repliesInJson) 'response_format': {'type': 'json_object'},
        if (streams) 'stream': true,
      });
  }

  static Object _asLlmException(Object error) {
    if (error is! SocketException &&
        error is! http.ClientException &&
        error is! TimeoutException) {
      return error;
    }
    _log.warn('LLM proxy request failed: $error');
    return LlmUnreachableException();
  }

  static void _requireOkStatus(int statusCode, {required String body}) {
    if (statusCode == 200) return;
    _log.warn('LLM proxy replied $statusCode: $body');
    throw switch (statusCode) {
      401 => LlmRequestException(
        "The LLM proxy does not accept this app's LLM_APP_SECRET.",
      ),
      429 => LlmRateLimitedException(),
      _ => LlmRequestException('The LLM proxy failed ($statusCode).'),
    };
  }

  static String _replyText(String body) {
    try {
      final Object? content = jsonDecode(
        body,
      )['choices'][0]['message']['content'];
      if (content is String && content.isNotEmpty) return content;
    } catch (error) {
      _log.warn('Unreadable LLM reply: $body', error);
    }
    throw LlmException('The LLM reply was empty or could not be read.');
  }
}
