import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:dart_jsonwebtoken/dart_jsonwebtoken.dart';
import 'package:ethan_sync/ethan_sync.dart';
import 'package:ethan_sync/src/database/launched_sqlite_open_factory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart';

const _installedApp = '/Applications/workbench.app';
const _secret = 'shh';

/// A test host has no PowerSync core linked, so this names an installed app's.
class _InstalledAppOpenFactory({required super.path})
    extends LaunchedSqliteOpenFactory {
  @override
  String getLibraryForPlatform({String? path}) =>
      '$_installedApp/Contents/Frameworks/'
      'powersync-sqlite-core.framework/powersync-sqlite-core';
}

/// Stands in for PostgREST: takes rows only with a valid token, unless told to
/// refuse every request.
class _TokenCheckingServer._(final HttpServer _server) {
  int? refuseWith;
  final List<String> acceptedRequests = [];
  final List<String> problems = [];

  static Future<_TokenCheckingServer> start() async {
    final server = _TokenCheckingServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    server._server.listen(server._answer);
    return server;
  }

  String get url => 'http://127.0.0.1:${_server.port}';

  Future<void> close() => _server.close(force: true);

  Future<void> _answer(HttpRequest request) async {
    await utf8.decodeStream(request);
    final List<String>? authorization = request.headers['authorization'];
    final int? refusal = refuseWith;
    if (refusal != null) {
      request.response
        ..statusCode = refusal
        ..write('{"message":"JWT expired"}');
    } else {
      try {
        final token = JWT.verify(
          authorization!.single.replaceFirst('Bearer ', ''),
          SecretKey(_secret),
        );
        expect(token.payload['role'], 'garden_with_token');
        acceptedRequests.add('${request.method} ${request.uri}');
        request.response.statusCode = HttpStatus.created;
      } catch (error) {
        problems.add('${request.method} ${request.uri}: $error');
        request.response.statusCode = HttpStatus.unauthorized;
      }
    }
    await request.response.close();
  }
}

void main() {
  late Directory directory;
  late PowerSyncDatabase database;
  late _TokenCheckingServer server;

  // What launching the app does: its connections look SQLite up by the name it
  // was loaded under.
  setUpAll(() {
    if (!Directory(_installedApp).existsSync()) return;
    DynamicLibrary.open(
      '$_installedApp/Contents/Frameworks/CSQLite.framework/CSQLite',
    );
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('refused_upload');
    database = PowerSyncDatabase.withFactory(
      _InstalledAppOpenFactory(path: '${directory.path}/garden.db'),
      schema: const Schema([
        Table('plants', [Column.text('name')]),
      ]),
    );
    await database.initialize();
    server = await _TokenCheckingServer.start();
  });
  tearDown(() async {
    await server.close();
    await database.close();
    await directory.delete(recursive: true);
  });

  ConfigurablePowerSyncConnector connector(CrudBatchUploadStrategy strategy) {
    const tokenSigner = SyncTokenSigner(secret: _secret, appName: 'garden');
    return ConfigurablePowerSyncConnector(
      currentPowersyncUrl: () => 'http://unused',
      recheckBackendHost: () async {},
      tokenSigner: tokenSigner,
      uploader: PostgrestCrudUploader(
        postgrestUrl: server.url,
        tokenSigner: tokenSigner,
      ),
      uploadStrategy: strategy,
    );
  }

  Future<List<Object?>> queuedChanges() async => [
    for (final row in await database.getAll(
      'SELECT data FROM ps_crud ORDER BY id',
    ))
      row['data'],
  ];

  /// Two rows that upload as one array, one that uploads alone, an edit and a
  /// delete: every kind of request the uploader makes.
  Future<void> makeChanges() async {
    for (final id in ['fern', 'rose']) {
      await database.execute('INSERT INTO plants (id, name) VALUES (?, ?)', [
        id,
        id,
      ]);
    }
    await database.execute("UPDATE plants SET name = 'moss' WHERE id = 'fern'");
    await database.execute("DELETE FROM plants WHERE id = 'rose'");
  }

  for (final MapEntry(key: name, value: strategy) in {
    'tiered': TieredBatchUploadStrategy(dependencies: const {'plants': {}}),
    'coalescing': CoalescingBatchUploadStrategy(),
  }.entries) {
    for (final refusal in [HttpStatus.unauthorized, HttpStatus.forbidden]) {
      test(
        '$name upload: changes refused with $refusal stay queued, unchanged, '
        'and upload once accepted',
        () async {
          await makeChanges();
          final List<Object?> changesBefore = await queuedChanges();
          expect(changesBefore, hasLength(4));

          server.refuseWith = refusal;
          for (var attempt = 0; attempt < 2; attempt++) {
            await expectLater(
              connector(strategy).uploadData(database),
              throwsA(
                isA<SignInRefusedException>().having(
                  (refused) => refused.statusCode,
                  'statusCode',
                  refusal,
                ),
              ),
            );
            expect(await queuedChanges(), changesBefore);
          }

          server.refuseWith = null;
          await connector(strategy).uploadData(database);
          expect(server.problems, isEmpty);
          expect(
            server.acceptedRequests,
            containsAll(['POST /plants', 'DELETE /plants?id=eq.rose']),
          );
          expect(await queuedChanges(), isEmpty);
        },
        skip: Directory(_installedApp).existsSync()
            ? false
            : 'needs the SQLite libraries of an installed app',
      );
    }
  }
}
