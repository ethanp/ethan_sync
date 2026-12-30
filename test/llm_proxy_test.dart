import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ethan_sync/ethan_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'a JSON request identifies the app and returns the reply text',
    () async {
      late http.Request sent;
      final proxy = _proxy(
        MockClient((request) async {
          sent = request;
          return _reply('{"title":"Café"}');
        }),
      );

      expect(await _ask(proxy), '{"title":"Café"}');
      expect(sent.url.toString(), 'http://proxy.test:3002/v1/chat/completions');
      expect(sent.headers['X-App-Name'], 'sample');
      expect(sent.headers['X-App-Token'], 'secret');
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body['response_format'], {'type': 'json_object'});
      expect(body.containsKey('stream'), isFalse);
    },
  );

  test('a JSON request says JSON whatever the prompts say', () async {
    final bodies = <Map<String, dynamic>>[];
    final proxy = _proxy(
      MockClient((request) async {
        bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        return _reply('{}');
      }),
    );

    await proxy.askForJson(systemPrompt: 'Extract a cue.', userPrompt: 'Hi');
    await proxy
        .streamReply(
          messages: [
            {'role': 'user', 'content': 'Hi'},
          ],
          maxCompletionTokens: 100,
          repliesInJson: true,
        )
        .drain<void>();
    await _stream(proxy).drain<void>();

    bool saysJson(Map<String, dynamic> body) => (body['messages'] as List).any(
      (message) => (message['content'] as String).contains('JSON'),
    );
    expect(bodies.map(saysJson), [true, true, false]);
  });

  test('each way of getting no reply has its own error', () async {
    Future<void> expectFailure(http.Client client, Matcher failure) =>
        expectLater(_ask(_proxy(client)), throwsA(failure));

    await expectFailure(
      MockClient((_) async => http.Response('', 429)),
      isA<LlmRateLimitedException>(),
    );
    await expectFailure(
      MockClient((_) async => http.Response('', 401)),
      isA<LlmRequestException>().having(
        (error) => error.message,
        'message',
        contains('LLM_APP_SECRET'),
      ),
    );
    await expectFailure(
      MockClient((_) async => throw const SocketException('down')),
      isA<LlmUnreachableException>(),
    );
  });

  test('a reply without text is unusable, not a failed request', () async {
    for (final body in [
      '{"choices":[]}',
      '{"choices":"bad"}',
      '{"choices":[{"message":{"content":""}}]}',
      'not json',
    ]) {
      await expectLater(
        _ask(_proxy(MockClient((_) async => http.Response(body, 200)))),
        throwsA(allOf(isA<LlmException>(), isNot(isA<LlmRequestException>()))),
        reason: body,
      );
    }
  });

  test('without a secret nothing is sent', () async {
    var requestCount = 0;
    final proxy = _proxy(
      MockClient((_) async {
        requestCount++;
        return _reply('{}');
      }),
      appSecret: '',
    );
    await expectLater(_ask(proxy), throwsA(isA<LlmRequestException>()));
    expect(requestCount, 0);
  });

  test('a streamed reply arrives in pieces', () async {
    final proxy = _proxy(
      MockClient.streaming(
        (request, bodyStream) async => http.StreamedResponse(
          Stream.fromIterable([
            _chunk('Keep '),
            _chunk('going'),
            utf8.encode('data: [DONE]\n\n'),
          ]),
          200,
        ),
      ),
    );
    expect(await _stream(proxy).toList(), ['Keep ', 'going']);
  });

  test('a stream that breaks off or is refused fails', () async {
    final breaksOff = _proxy(
      MockClient.streaming(
        (request, bodyStream) async => http.StreamedResponse(() async* {
          yield _chunk('Keep ');
          throw http.ClientException('Connection closed');
        }(), 200),
      ),
    );
    await expectLater(
      _stream(breaksOff),
      emitsInOrder(['Keep ', emitsError(isA<LlmUnreachableException>())]),
    );

    final refused = _proxy(MockClient((_) async => http.Response('no', 429)));
    await expectLater(
      _stream(refused),
      emitsError(isA<LlmRateLimitedException>()),
    );
  });
}

LlmProxy _proxy(http.Client client, {String appSecret = 'secret'}) => LlmProxy(
  resolveBaseUrl: () async => 'http://proxy.test:3002',
  appName: 'sample',
  appSecret: appSecret,
  httpClient: client,
);

Future<String> _ask(LlmProxy proxy) =>
    proxy.askForJson(systemPrompt: 'Return JSON.', userPrompt: 'Hello');

Stream<String> _stream(LlmProxy proxy) => proxy.streamReply(
  messages: [
    {'role': 'user', 'content': 'Hello'},
  ],
  maxCompletionTokens: 100,
);

http.Response _reply(String content) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'choices': [
        {
          'message': {'content': content},
        },
      ],
    }),
  ),
  200,
);

List<int> _chunk(String content) => utf8.encode(
  'data: ${jsonEncode({
    'choices': [
      {
        'delta': {'content': content},
      },
    ],
  })}\n\n',
);
