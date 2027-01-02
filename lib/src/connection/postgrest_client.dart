import 'package:http/http.dart' as http;

/// Sends requests to one PostgREST, each signed in with a token.
///
/// The only place that attaches one: whatever calls PostgREST does it through
/// this client and sets no `Authorization` itself. Use it for nothing else, or
/// another server is handed the token.
class PostgrestClient({
  /// Asked before every request, so a token can be signed as it is needed.
  required final String Function() _token,
  required final http.Client _httpClient,
}) extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers['Authorization'] = 'Bearer ${_token()}';
    return _httpClient.send(request);
  }

  @override
  void close() => _httpClient.close();
}
