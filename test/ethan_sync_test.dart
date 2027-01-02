import 'dart:ui' show AppExitResponse;

// ignore_for_file: invalid_use_of_internal_member

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:dart_jsonwebtoken/dart_jsonwebtoken.dart';
import 'package:ethan_sync/ethan_sync.dart';
import 'package:ethan_sync/src/connection/disconnected_reconnect_scheduler.dart';
import 'package:ethan_sync/src/connection/sync_while_app_foreground.dart';
import 'package:ethan_sync/src/database/rewrite_powersync_sdk_jargon.dart';
import 'package:ethan_utils/ethan_utils.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:powersync/powersync.dart';
import 'package:sqlite3/common.dart';

import 'support/fake_sync_connection.dart';

/// Records the ops it is asked to upload, without any real HTTP, so strategy
/// ordering and coalescing can be asserted.
const _tokenSigner = SyncTokenSigner(secret: 'shh', appName: 'spend_trends');

class _RecordingUploader() extends PostgrestCrudUploader {
  this : super(postgrestUrl: 'http://test', tokenSigner: _tokenSigner);

  final List<CrudEntry> recorded = [];

  @override
  Future<bool> upload(CrudEntry op, http.Client client) async {
    recorded.add(op);
    return false;
  }

  @override
  Future<int> uploadPuts(List<CrudEntry> putOps, http.Client client) async {
    recorded.addAll(putOps);
    return 0;
  }
}

class _CountingProbe() extends TcpProbe {
  int probeCount = 0;

  @override
  Future<bool> isReachable(String host, int port, Duration timeout) async {
    probeCount++;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    return true;
  }
}

class const _FakeProbe(final Set<String> reachableHosts) extends TcpProbe {
  @override
  Future<bool> isReachable(String host, int port, Duration timeout) async =>
      reachableHosts.contains(host);
}

CrudEntry _entry(
  int clientId,
  UpdateType op,
  String table,
  String id, [
  Map<String, dynamic>? data,
]) => CrudEntry(clientId, op, table, id, null, data);

CrudBatch _batch(List<CrudEntry> crud) => CrudBatch(
  crud: crud,
  haveMore: false,
  complete: ({String? writeCheckpoint}) async {},
);

void main() {
  group('SyncTokenSigner', () {
    test('signs a verifiable HS256 token naming its role and key', () {
      final jwt = JWT.verify(_tokenSigner.sign(), SecretKey('shh'));

      expect(jwt.payload['sub'], 'default');
      expect(jwt.payload['aud'], 'powersync');
      expect(jwt.payload['role'], 'spend_trends_with_token');
      expect(jwt.header?['kid'], 'spend-trends-dev-key');
      expect(jwt.header?['alg'], 'HS256');
      expect(
        (jwt.payload['exp'] as int) - (jwt.payload['iat'] as int),
        const Duration(hours: 24).inSeconds,
      );
    });

    test('token does not verify under a different secret', () {
      final token = _tokenSigner.sign();

      expect(
        () => JWT.verify(token, SecretKey('wrong')),
        throwsA(isA<JWTException>()),
      );
    });

    test(
      'an app left open for days signs a token that is still valid',
      () async {
        final List<int> expiries = [];
        final launchedAt = DateTime(2026, 3, 2, 9);
        for (final daysOpen in [0, 3]) {
          final now = launchedAt.add(Duration(days: daysOpen));
          final token = withClock(Clock.fixed(now), _tokenSigner.sign);
          final int expiry = JWT.decode(token).payload['exp'] as int;
          expect(expiry, greaterThan(now.millisecondsSinceEpoch ~/ 1000));
          expiries.add(expiry);
        }
        expect(expiries.last - expiries.first, 3 * 24 * 60 * 60);
      },
    );
  });

  group('BackendHostResolver', () {
    test('selects the first reachable candidate', () async {
      final resolver = BackendHostResolver(
        candidates: ['lan', 'tailscale'],
        probePort: 3000,
        probe: const _FakeProbe({'tailscale'}),
      );

      final hostProbe = await resolver.refineByTcpProbe();

      expect(resolver.currentHost, 'tailscale');
      expect(hostProbe.hostChanged, isTrue);
      expect(hostProbe.anyHostReachable, isTrue);
    });

    test(
      'keeps the current host when none reachable (default policy)',
      () async {
        final resolver = BackendHostResolver(
          candidates: ['lan', 'tailscale'],
          probePort: 3000,
          probe: const _FakeProbe({}),
        );

        final hostProbe = await resolver.refineByTcpProbe();

        expect(resolver.currentHost, 'lan');
        expect(hostProbe.anyHostReachable, isFalse);
        expect(hostProbe.stayedOnReachableHost, isFalse);
      },
    );

    test('logs an outage once, and nothing for one dead host', () async {
      final reachableHosts = <String>{'lan'};
      final resolver = BackendHostResolver(
        candidates: ['lan', 'tailscale'],
        probePort: 3005,
        probe: _FakeProbe(reachableHosts),
      );
      appLogBuffer.clear();
      Future<List<String>> loggedAfterProbing() async {
        await resolver.refineByTcpProbe();
        await resolver.refineByTcpProbe();
        return [for (final entry in appLogBuffer.entries) entry.formattedText];
      }

      expect(await loggedAfterProbing(), isEmpty);

      reachableHosts.clear();
      final List<String> duringOutage = await loggedAfterProbing();
      expect(duringOutage, hasLength(1));
      expect(duringOutage.single, contains('WARN'));
      expect(duringOutage.single, contains('No candidate reachable'));

      reachableHosts.add('lan');
      final List<String> afterOutage = await loggedAfterProbing();
      expect(afterOutage, hasLength(2));
      expect(afterOutage.last, contains('answers on port 3005 again'));
    });

    test('keeps a manually picked route while it answers', () async {
      final reachableHosts = {'lan', 'tailscale'};
      final resolver = BackendHostResolver(
        candidates: ['lan', 'tailscale'],
        probePort: 3000,
        probe: _FakeProbe(reachableHosts),
      );

      resolver.setHost('tailscale');
      await resolver.refineByTcpProbe();
      expect(resolver.currentHost, 'tailscale');

      reachableHosts.remove('tailscale');
      await resolver.refineByTcpProbe();
      expect(resolver.currentHost, 'lan');

      reachableHosts.add('tailscale');
      await resolver.refineByTcpProbe();
      expect(resolver.currentHost, 'tailscale');
    });

    test('overlapping host checks share one probe', () async {
      final probe = _CountingProbe();
      final resolver = BackendHostResolver(
        candidates: ['lan', 'tailscale'],
        probePort: 3000,
        probe: probe,
      );

      await Future.wait([
        resolver.refineByTcpProbe(),
        resolver.refineByTcpProbe(),
        resolver.refineByTcpProbe(),
      ]);

      expect(probe.probeCount, 2);
    });

    test('every host check records what each route answered', () async {
      final resolver = BackendHostResolver(
        candidates: ['lan', 'tailscale'],
        probePort: 3000,
        probe: const _FakeProbe({'lan'}),
      );
      expect(resolver.routeChecks.lastCheckedAt, isNull);
      expect(resolver.routeChecks.noHostAnswered, isFalse);

      await resolver.refineByTcpProbe();
      await pumpEventQueue();

      expect(resolver.routeChecks.isChecking, isFalse);
      expect(resolver.routeChecks.forHost('lan')!.reachable, isTrue);
      expect(resolver.routeChecks.forHost('tailscale')!.reachable, isFalse);
      expect(resolver.routeChecks.noHostAnswered, isFalse);
      expect(resolver.routeChecks.lastCheckedAt, isNotNull);
    });

    test('no route answering is known once every route was checked', () async {
      final resolver = BackendHostResolver(
        candidates: ['lan', 'tailscale'],
        probePort: 3000,
        probe: const _FakeProbe({}),
      );
      await resolver.refineByTcpProbe();
      expect(resolver.routeChecks.noHostAnswered, isTrue);
    });

    test('requires at least one candidate', () {
      expect(
        () => BackendHostResolver(candidates: const [], probePort: 3000),
        throwsStateError,
      );
    });
  });

  group('TieredBatchUploadStrategy', () {
    test('uploads upserts parent-first then deletes child-first', () async {
      final strategy = TieredBatchUploadStrategy(
        dependencies: const {
          'a': {},
          'b': {'a'},
          'c': {'b'},
        },
      );
      final uploader = _RecordingUploader();
      final batch = _batch([
        _entry(1, UpdateType.put, 'c', 'c-new', {}),
        _entry(2, UpdateType.put, 'a', 'a-new', {}),
        _entry(3, UpdateType.put, 'b', 'b-new', {}),
        _entry(4, UpdateType.delete, 'a', 'a-old'),
        _entry(5, UpdateType.delete, 'c', 'c-old'),
        _entry(6, UpdateType.delete, 'b', 'b-old'),
      ]);

      final uploadOutcome = await strategy.upload(batch, uploader);

      final order = uploader.recorded
          .map((op) => '${op.op.name}:${op.table}')
          .toList();
      expect(order, [
        'put:a',
        'put:b',
        'put:c',
        'delete:c',
        'delete:b',
        'delete:a',
      ]);
      expect(uploadOutcome.uploaded, 6);
      expect(uploadOutcome.discarded, 0);
    });

    test('skips put and patch of a row deleted in the same batch', () async {
      final strategy = TieredBatchUploadStrategy(
        dependencies: const {
          'items': {},
          'item_labels': {'items'},
        },
      );
      final uploader = _RecordingUploader();
      final batch = _batch([
        _entry(1, UpdateType.put, 'items', 'dup', {
          'url': 'https://example.com',
        }),
        _entry(2, UpdateType.patch, 'items', 'dup', {'title': 'x'}),
        _entry(3, UpdateType.put, 'items', 'keep', {'url': 'https://kept.com'}),
        _entry(4, UpdateType.delete, 'items', 'dup'),
      ]);

      final uploadOutcome = await strategy.upload(batch, uploader);

      expect(uploader.recorded.map((op) => '${op.op.name}:${op.id}').toList(), [
        'put:keep',
        'delete:dup',
      ]);
      expect(uploadOutcome.uploaded, 2);
    });

    test('patches children before deleting parent they referenced', () async {
      final strategy = TieredBatchUploadStrategy(
        dependencies: const {
          'categories': {},
          'transactions': {'categories'},
        },
      );
      final uploader = _RecordingUploader();
      final batch = _batch([
        _entry(1, UpdateType.delete, 'categories', 'cat_old'),
        _entry(2, UpdateType.patch, 'transactions', 'txn1', {
          'user_category_id': 'cat_new',
        }),
        _entry(3, UpdateType.patch, 'transactions', 'txn2', {
          'user_category_id': 'cat_new',
        }),
      ]);

      await strategy.upload(batch, uploader);

      final order = uploader.recorded
          .map((op) => '${op.op.name}:${op.table}')
          .toList();
      expect(order, [
        'patch:transactions',
        'patch:transactions',
        'delete:categories',
      ]);
    });
  });

  group('CoalescingBatchUploadStrategy', () {
    test('merges successive PATCHes to the same row into one upload', () async {
      final progressHeard = <UploadProgress?>[];
      final strategy = CoalescingBatchUploadStrategy(
        onProgress: progressHeard.add,
      );
      final uploader = _RecordingUploader();
      final batch = _batch([
        _entry(1, UpdateType.patch, 't', 'id1', {'a': 1}),
        _entry(2, UpdateType.patch, 't', 'id1', {'b': 2}),
        _entry(3, UpdateType.put, 't', 'id2', {'x': 1}),
      ]);

      final uploadOutcome = await strategy.upload(batch, uploader);

      expect(uploader.recorded.length, 2);
      final merged = uploader.recorded.firstWhere((op) => op.id == 'id1');
      expect(merged.opData, {'a': 1, 'b': 2});
      expect(uploadOutcome.uploaded, 2);
      expect(progressHeard.last, isNull);
    });
  });

  group('PostgrestCrudUploader array PUT', () {
    test('posts same-table PUTs as one JSON array', () async {
      final requestedBodies = <String>[];
      final requestedUrls = <String>[];
      final client = MockClient((request) async {
        requestedUrls.add(request.url.toString());
        requestedBodies.add(request.body);
        return http.Response('', 201);
      });
      final uploader = PostgrestCrudUploader(
        postgrestUrl: 'http://host:3000',
        tokenSigner: _tokenSigner,
        conflictColumns: const {
          'cardio_route_points': 'workout_id,point_index',
        },
        putRowsPerRequest: 200,
      );

      final discarded = await uploader.uploadPuts([
        _entry(1, UpdateType.put, 'cardio_route_points', 'p1', {
          'point_index': 0,
        }),
        _entry(2, UpdateType.put, 'cardio_route_points', 'p2', {
          'point_index': 1,
        }),
        _entry(3, UpdateType.put, 'cardio_workouts', 'w1', {
          'activity_type': 'run',
        }),
      ], client);

      expect(discarded, 0);
      expect(requestedUrls, [
        'http://host:3000/cardio_route_points?on_conflict=workout_id,point_index',
        'http://host:3000/cardio_workouts',
      ]);
      expect(requestedBodies[0], contains('"id":"p1"'));
      expect(requestedBodies[0], contains('"id":"p2"'));
      expect(requestedBodies[0].startsWith('['), isTrue);
      expect(requestedBodies[1].startsWith('{'), isTrue);
    });

    test('pads omitted columns with null so array keys match', () async {
      String? postedBody;
      final client = MockClient((request) async {
        postedBody = request.body;
        return http.Response('', 201);
      });
      final uploader = PostgrestCrudUploader(
        postgrestUrl: 'http://host:3000',
        tokenSigner: _tokenSigner,
      );

      await uploader.uploadPuts([
        _entry(1, UpdateType.put, 'cardio_workouts', 'w1', {
          'activity_type': 'outdoorRun',
          'energy_kcal': 400,
        }),
        _entry(2, UpdateType.put, 'cardio_workouts', 'w2', {
          'activity_type': 'indoorWalk',
        }),
      ], client);

      final decoded = jsonDecode(postedBody!) as List<dynamic>;
      expect(decoded, hasLength(2));
      final firstKeys = (decoded[0] as Map).keys.toSet();
      final secondKeys = (decoded[1] as Map).keys.toSet();
      expect(firstKeys, secondKeys);
      expect(decoded[1]['energy_kcal'], isNull);
      expect(decoded[0]['energy_kcal'], 400);
    });

    test('posts only the last PUT per on_conflict key', () async {
      String? postedBody;
      final client = MockClient((request) async {
        postedBody = request.body;
        return http.Response('', 201);
      });
      final uploader = PostgrestCrudUploader(
        postgrestUrl: 'http://host:3000',
        tokenSigner: _tokenSigner,
        conflictColumns: const {
          'cardio_best_efforts': 'workout_id,distance_meters',
        },
      );

      await uploader.uploadPuts([
        _entry(1, UpdateType.put, 'cardio_best_efforts', 'old-id', {
          'workout_id': 'w1',
          'distance_meters': 5000,
          'elapsed_seconds': 1200,
        }),
        _entry(2, UpdateType.put, 'cardio_best_efforts', 'new-id', {
          'workout_id': 'w1',
          'distance_meters': 5000.0,
          'elapsed_seconds': 1180,
        }),
        _entry(3, UpdateType.put, 'cardio_best_efforts', 'other', {
          'workout_id': 'w1',
          'distance_meters': 1609.344,
          'elapsed_seconds': 360,
        }),
      ], client);

      final decoded = jsonDecode(postedBody!) as List<dynamic>;
      expect(decoded, hasLength(2));
      expect(decoded.map((row) => (row as Map)['id']).toList(), [
        'new-id',
        'other',
      ]);
    });

    test('retries array upsert one row at a time on 21000', () async {
      final requestedBodies = <String>[];
      final client = MockClient((request) async {
        requestedBodies.add(request.body);
        if (request.body.startsWith('[')) {
          return http.Response(
            '{"code":"21000","message":"ON CONFLICT DO UPDATE command '
            'cannot affect row a second time"}',
            500,
          );
        }
        return http.Response('', 201);
      });
      final uploader = PostgrestCrudUploader(
        postgrestUrl: 'http://host:3000',
        tokenSigner: _tokenSigner,
      );

      await uploader.uploadPuts([
        _entry(1, UpdateType.put, 'plain', 'a', {'name': 'one'}),
        _entry(2, UpdateType.put, 'plain', 'b', {'name': 'two'}),
      ], client);

      expect(requestedBodies, hasLength(3));
      expect(requestedBodies[0].startsWith('['), isTrue);
      expect(jsonDecode(requestedBodies[1]), containsPair('id', 'a'));
      expect(jsonDecode(requestedBodies[2]), containsPair('id', 'b'));
    });
  });

  group('PostgrestCrudUploader conflict-column URLs', () {
    test(
      'adds on_conflict for configured tables and omits it otherwise',
      () async {
        final requestedUrls = <String>[];
        final client = MockClient((request) async {
          requestedUrls.add(request.url.toString());
          return http.Response('', 201);
        });
        final uploader = PostgrestCrudUploader(
          postgrestUrl: 'http://host:3000',
          tokenSigner: _tokenSigner,
          conflictColumns: const {
            'recipe_ingredients': 'recipe_id,ingredient_id',
          },
        );

        await uploader.upload(
          _entry(1, UpdateType.put, 'recipe_ingredients', 'x', {}),
          client,
        );
        await uploader.upload(
          _entry(2, UpdateType.put, 'plain', 'y', {}),
          client,
        );

        expect(
          requestedUrls[0],
          'http://host:3000/recipe_ingredients?on_conflict=recipe_id,ingredient_id',
        );
        expect(requestedUrls[1], 'http://host:3000/plain');
      },
    );
  });

  group('SyncPhase.handshakeCountsAsConnecting', () {
    test('treats connecting-but-not-connected as connecting, not offline', () {
      expect(
        SyncPhase.handshakeCountsAsConnecting(
          const SyncStatus(connecting: true),
        ),
        SyncPhase.connecting,
      );
    });

    test('stays offline when disconnected and not connecting', () {
      expect(
        SyncPhase.handshakeCountsAsConnecting(const SyncStatus()),
        SyncPhase.offline,
      );
    });

    test('uses explicit isOnline to distinguish retry from offline', () {
      expect(
        SyncPhase.handshakeCountsAsConnecting(
          const SyncStatus(),
          isOnline: true,
        ),
        SyncPhase.connecting,
      );
      expect(
        SyncPhase.handshakeCountsAsConnecting(
          const SyncStatus(),
          isOnline: false,
        ),
        SyncPhase.offline,
      );
    });

    test('between sync windows with nothing pending reads as synced', () {
      expect(
        SyncPhase.handshakeCountsAsConnecting(
          const SyncStatus(hasSynced: true),
          isBetweenSyncWindows: true,
        ),
        SyncPhase.synced,
      );
    });

    test('between sync windows with queued changes waits to upload', () {
      expect(
        SyncPhase.handshakeCountsAsConnecting(
          const SyncStatus(hasSynced: true),
          isBetweenSyncWindows: true,
          pendingUploads: 2,
        ),
        SyncPhase.waitingToUpload,
      );
    });

    test('upload error is the error phase even while connecting', () {
      expect(
        SyncPhase.handshakeCountsAsConnecting(
          const SyncStatus(
            connecting: true,
            uploadError: 'PostgREST conflict: 409',
          ),
        ),
        SyncPhase.error,
      );
    });

    test('idle stream close during first connect stays connecting', () {
      expect(
        SyncPhase.handshakeCountsAsConnecting(
          const SyncStatus(
            connecting: true,
            downloadError:
                'ClientException: Connection closed while receiving data, '
                'uri=http://localhost:8081/sync/stream',
          ),
        ),
        SyncPhase.connecting,
      );
    });

    test('unreachable host during first connect stays connecting', () {
      expect(
        SyncPhase.handshakeCountsAsConnecting(
          const SyncStatus(
            connecting: true,
            downloadError:
                'ClientException: SocketException: Connection failed '
                '(OS Error: No route to host, errno = 65)',
          ),
        ),
        SyncPhase.connecting,
      );
    });
  });

  group('SyncStatusCaption', () {
    test('names connecting, first download, and offline last sync', () {
      expect(
        SyncStatusCaption.fromStatus(
          const SyncStatus(connecting: true),
          routeLabel: 'LAN',
        ),
        'Connecting to LAN...',
      );
      expect(
        SyncStatusCaption.fromStatus(
          const SyncStatus(connected: true, downloading: true),
        ),
        'Downloading library...',
      );
      expect(
        SyncStatusCaption.fromStatus(
          const SyncStatus(connected: true, downloading: true, hasSynced: true),
        ),
        'Downloading updates...',
      );
      expect(
        SyncStatusCaption.fromStatus(const SyncStatus(connected: true)),
        'Connected · waiting for first download',
      );
    });

    test('says which routes are unreachable when offline', () {
      expect(
        SyncStatusCaption.fromStatus(
          const SyncStatus(),
          unreachableRouteLabels: ['Home LAN', 'Tailscale'],
        ),
        "Can't reach Home LAN or Tailscale",
      );
    });

    test('names the route once synced', () {
      expect(
        SyncStatusCaption.fromStatus(
          const SyncStatus(connected: true, hasSynced: true),
          routeLabel: 'Tailscale',
        ),
        'Synced · Tailscale',
      );
    });

    test('keeps the caption short when PowerSync reports an error', () {
      expect(
        SyncStatusCaption.fromStatus(
          const SyncStatus(uploadError: 'PostgREST conflict: 409 {...}'),
        ),
        'Sync error',
      );
    });

    test('first-connect host miss stays a connecting caption', () {
      expect(
        SyncStatusCaption.fromStatus(
          const SyncStatus(
            connecting: true,
            downloadError:
                'ClientException: SocketException: Connection failed '
                '(OS Error: No route to host, errno = 65)',
          ),
          routeLabel: 'Home LAN',
        ),
        'Connecting to Home LAN...',
      );
    });
  });

  group('SyncStatusDetails', () {
    test('summarizes connection, last sync, and upload queue', () {
      final lastSyncedAt = clock.now().subtract(const Duration(minutes: 3));
      final details = SyncStatusDetails(
        phase: SyncPhase.synced,
        caption: 'Synced 3m ago',
        connected: true,
        lastSyncedAt: lastSyncedAt,
        pendingUploads: 2,
      );
      expect(
        details.lastSyncedCaption,
        lastSyncedAt.relativeTimeAgo(includeClock: true),
      );
      expect(details.waitingToUploadCaption, '2 changes');
    });

    test('exposes download fraction for the status icon', () {
      final details = SyncStatusDetails(
        phase: SyncPhase.downloading,
        caption: 'Downloading library...',
        connected: true,
        downloadedOperations: 25,
        totalOperations: 100,
      );
      expect(details.downloadFraction, 0.25);
    });

    test('treats a missing status as not connected', () {
      final details = SyncStatusDetails.fromStatus(
        null,
        phase: SyncPhase.connecting,
        caption: 'Connecting...',
      );
      expect(details.connected, isFalse);
      expect(details.lastSyncedCaption, 'Never');
      expect(details.waitingToUploadCaption, 'None');
    });

    test('copies PowerSync uploadError onto details', () {
      final details = SyncStatusDetails.fromStatus(
        const SyncStatus(uploadError: 'PostgREST conflict: 409'),
        phase: SyncPhase.error,
        caption: 'Sync error',
      );
      expect(details.errorMessage, 'PostgREST conflict: 409');
      expect(details.isSignInRefused, isFalse);
    });

    test('says a sign-in was refused, by PostgREST or PowerSync', () {
      const uploadRefused = SignInRefusedException(
        statusCode: 401,
        responseBody: 'JWT expired',
      );
      for (final status in [
        const SyncStatus(connected: true, uploadError: uploadRefused),
        SyncStatus(connected: true, uploadError: uploadRefused.toString()),
        SyncStatus(downloadError: SyncResponseException(401, 'Unauthorized')),
      ]) {
        expect(SyncStatusCaption.fromStatus(status), 'Sign-in refused');
        final details = SyncStatusDetails.fromStatus(
          status,
          phase: SyncPhase.handshakeCountsAsConnecting(status),
          caption: '',
        );
        expect(details.phase, SyncPhase.error);
        expect(details.isSignInRefused, isTrue);
      }
    });

    test('does not surface an idle sync-stream close', () {
      final details = SyncStatusDetails.fromStatus(
        const SyncStatus(
          connecting: true,
          downloadError:
              'ClientException: Connection closed while receiving data, '
              'uri=http://localhost:8081/sync/stream',
        ),
        phase: SyncPhase.connecting,
        caption: 'Connecting...',
      );
      expect(details.errorMessage, isNull);
    });

    test('does not surface an unreachable-host download error', () {
      final details = SyncStatusDetails.fromStatus(
        const SyncStatus(
          connecting: true,
          downloadError:
              'ClientException: SocketException: Connection failed '
              '(OS Error: No route to host, errno = 65)',
        ),
        phase: SyncPhase.connecting,
        caption: 'Connecting...',
      );
      expect(details.errorMessage, isNull);
    });
  });

  group('ConfigurablePowerSyncConnector', () {
    test('rechecks the host before PowerSync retries after an error', () async {
      final resolver = BackendHostResolver(
        candidates: ['lan', 'tailscale'],
        probePort: 3000,
        probe: const _FakeProbe({'tailscale'}),
      );
      final connector = ConfigurablePowerSyncConnector(
        currentPowersyncUrl: () => 'http://${resolver.currentHost}:8080',
        recheckBackendHost: resolver.refineByTcpProbe,
        tokenSigner: _tokenSigner,
        uploader: _RecordingUploader(),
        uploadStrategy: CoalescingBatchUploadStrategy(),
      );

      final firstCredentials = await connector.fetchCredentials();
      expect(firstCredentials?.endpoint, 'http://lan:8080');

      // PowerSync re-fetches credentials after the LAN attempt fails.
      final retryCredentials = await connector.fetchCredentials();
      expect(retryCredentials?.endpoint, 'http://tailscale:8080');
    });
  });

  group('DisconnectedReconnectScheduler', () {
    testWidgets('reconnects with exponential backoff while idle-disconnected', (
      tester,
    ) async {
      final statuses = StreamController<SyncStatus>.broadcast();
      var currentSyncStatus = const SyncStatus();
      final connectReasons = <String>[];
      var beforeReconnectCount = 0;
      var disconnectCount = 0;

      final scheduler = DisconnectedReconnectScheduler(
        connect: (reason) async {
          connectReasons.add(reason);
        },
        disconnect: () async {
          disconnectCount++;
        },
        recheckHostThenShouldConnect: () async {
          beforeReconnectCount++;
          return true;
        },
        statusStream: statuses.stream,
        currentStatus: () => currentSyncStatus,
        initialDelay: const Duration(milliseconds: 20),
        maxDelay: const Duration(milliseconds: 80),
      )..start();

      // Idle disconnected → first attempt after initialDelay.
      await tester.pump(const Duration(milliseconds: 30));
      expect(beforeReconnectCount, 1);
      expect(connectReasons, ['disconnected backoff']);

      // Still disconnected → second attempt after ~40ms (doubled).
      await tester.pump(const Duration(milliseconds: 50));
      expect(beforeReconnectCount, 2);

      // Connected → backoff resets; no further connects.
      currentSyncStatus = const SyncStatus(connected: true);
      statuses.add(currentSyncStatus);
      final connectsAfterSync = connectReasons.length;
      await tester.pump(const Duration(milliseconds: 100));
      expect(connectReasons.length, connectsAfterSync);
      expect(disconnectCount, 0);

      scheduler.dispose();
      await statuses.close();
    });

    testWidgets('does not connect while PowerSync reports connecting', (
      tester,
    ) async {
      final statuses = StreamController<SyncStatus>.broadcast();
      var currentSyncStatus = const SyncStatus(connecting: true);
      var connectCount = 0;

      final scheduler = DisconnectedReconnectScheduler(
        connect: (_) async {
          connectCount++;
        },
        disconnect: () async {},
        statusStream: statuses.stream,
        currentStatus: () => currentSyncStatus,
        initialDelay: const Duration(milliseconds: 10),
        connectingTimeout: const Duration(seconds: 30),
      )..start();

      await tester.pump(const Duration(milliseconds: 40));
      expect(connectCount, 0);

      currentSyncStatus = const SyncStatus();
      statuses.add(currentSyncStatus);
      await tester.pump(const Duration(milliseconds: 80));
      expect(connectCount, 1);

      scheduler.dispose();
      await statuses.close();
    });

    testWidgets('aborts hung connecting after connectingTimeout', (
      tester,
    ) async {
      final statuses = StreamController<SyncStatus>.broadcast();
      final currentSyncStatus = const SyncStatus(connecting: true);
      final connectReasons = <String>[];
      var beforeReconnectCount = 0;

      final scheduler = DisconnectedReconnectScheduler(
        connect: (reason) async {
          connectReasons.add(reason);
        },
        disconnect: () async {},
        recheckHostThenShouldConnect: () async {
          beforeReconnectCount++;
          return true;
        },
        statusStream: statuses.stream,
        currentStatus: () => currentSyncStatus,
        // Keep the host-recheck timer out of the way of the watchdog.
        initialDelay: const Duration(seconds: 1),
        connectingTimeout: const Duration(milliseconds: 30),
      )..start();

      await tester.pump(const Duration(milliseconds: 20));
      expect(connectReasons, isEmpty);

      // Between the first watchdog abort (30ms) and its re-arm (60ms).
      await tester.pump(const Duration(milliseconds: 25));
      expect(beforeReconnectCount, 1);
      expect(connectReasons, ['connecting timeout']);

      scheduler.dispose();
      await statuses.close();
    });

    testWidgets(
      'disconnects to abort hung connect owned by an in-flight attempt',
      (tester) async {
        final statuses = StreamController<SyncStatus>.broadcast();
        var currentSyncStatus = const SyncStatus();
        var disconnectCount = 0;
        final handshake = Completer<void>();

        final scheduler = DisconnectedReconnectScheduler(
          connect: (_) async {
            currentSyncStatus = const SyncStatus(connecting: true);
            statuses.add(currentSyncStatus);
            // Simulate OS TCP hang; only disconnect unblocks this.
            await handshake.future;
          },
          disconnect: () async {
            disconnectCount++;
            if (!handshake.isCompleted) handshake.complete();
            currentSyncStatus = const SyncStatus();
            statuses.add(currentSyncStatus);
          },
          recheckHostThenShouldConnect: () async => true,
          statusStream: statuses.stream,
          currentStatus: () => currentSyncStatus,
          initialDelay: const Duration(milliseconds: 10),
          connectingTimeout: const Duration(milliseconds: 40),
        )..start();

        await tester.pump(const Duration(milliseconds: 90));
        expect(disconnectCount, greaterThanOrEqualTo(1));

        scheduler.dispose();
        await statuses.close();
      },
    );

    testWidgets(
      'skips connect when recheckHostThenShouldConnect reports no reachable host',
      (tester) async {
        final statuses = StreamController<SyncStatus>.broadcast();
        final currentSyncStatus = const SyncStatus();
        var connectCount = 0;

        final scheduler = DisconnectedReconnectScheduler(
          connect: (_) async {
            connectCount++;
          },
          disconnect: () async {},
          recheckHostThenShouldConnect: () async => false,
          statusStream: statuses.stream,
          currentStatus: () => currentSyncStatus,
          initialDelay: const Duration(milliseconds: 10),
          maxDelay: const Duration(milliseconds: 20),
        )..start();

        await tester.pump(const Duration(milliseconds: 50));
        expect(connectCount, 0);

        scheduler.dispose();
        await statuses.close();
      },
    );

    testWidgets(
      'keeps rechecking the host while PowerSync retries flip connecting',
      (tester) async {
        final statuses = StreamController<SyncStatus>.broadcast();
        var currentSyncStatus = const SyncStatus();
        var hostRecheckCount = 0;

        final scheduler = DisconnectedReconnectScheduler(
          connect: (_) async {},
          disconnect: () async {},
          recheckHostThenShouldConnect: () async {
            hostRecheckCount++;
            return true;
          },
          statusStream: statuses.stream,
          currentStatus: () => currentSyncStatus,
          initialDelay: const Duration(milliseconds: 10),
          maxDelay: const Duration(milliseconds: 40),
          connectingTimeout: const Duration(seconds: 30),
        )..start();

        // PowerSync's own retry loop against a dead host: connecting → error.
        final sdkRetries = Timer.periodic(const Duration(milliseconds: 8), (
          tick,
        ) {
          currentSyncStatus = SyncStatus(connecting: tick.tick.isOdd);
          statuses.add(currentSyncStatus);
        });
        await tester.pump(const Duration(milliseconds: 250));
        sdkRetries.cancel();

        expect(hostRecheckCount, greaterThanOrEqualTo(4));

        scheduler.dispose();
        await statuses.close();
      },
    );

    testWidgets('keeps rechecking while no host is reachable', (tester) async {
      final statuses = StreamController<SyncStatus>.broadcast();
      final currentSyncStatus = const SyncStatus();
      var reachable = false;
      var connectCount = 0;

      final scheduler = DisconnectedReconnectScheduler(
        connect: (_) async {
          connectCount++;
        },
        disconnect: () async {},
        recheckHostThenShouldConnect: () async => reachable,
        statusStream: statuses.stream,
        currentStatus: () => currentSyncStatus,
        initialDelay: const Duration(milliseconds: 10),
        maxDelay: const Duration(seconds: 30),
        noReachableHostMaxDelay: const Duration(milliseconds: 20),
      )..start();

      await tester.pump(const Duration(milliseconds: 60));
      expect(connectCount, 0);

      // Tailscale tunnel finishes coming up after the network change.
      reachable = true;
      await tester.pump(const Duration(milliseconds: 40));
      expect(connectCount, 1);

      scheduler.dispose();
      await statuses.close();
    });

    testWidgets('pause stops reconnects until resume', (tester) async {
      final statuses = StreamController<SyncStatus>.broadcast();
      final currentSyncStatus = const SyncStatus();
      var connectCount = 0;

      final scheduler = DisconnectedReconnectScheduler(
        connect: (_) async {
          connectCount++;
        },
        disconnect: () async {},
        statusStream: statuses.stream,
        currentStatus: () => currentSyncStatus,
        initialDelay: const Duration(milliseconds: 15),
      )..start();

      scheduler.pause();
      await tester.pump(const Duration(milliseconds: 40));
      expect(connectCount, 0);

      scheduler.resume();
      await tester.pump(const Duration(milliseconds: 30));
      expect(connectCount, 1);

      scheduler.dispose();
      await statuses.close();
    });
  });

  group('PowerSyncConnectionController', () {
    testWidgets('launch opens one sync stream', (tester) async {
      final syncDatabase = FakeSyncDatabase();
      final controller = alwaysOnController(syncDatabase)..start();

      await tester.pump(const Duration(seconds: 3));
      expect(syncDatabase.connectCount, 1);
      expect(syncDatabase.isStreamOpen, isTrue);

      controller.dispose();
    });

    testWidgets('resuming the app opens one sync stream', (tester) async {
      final syncDatabase = FakeSyncDatabase();
      final controller = alwaysOnController(syncDatabase)..start();
      await tester.pump(const Duration(seconds: 3));

      await controller.disconnectForBackground();
      unawaited(controller.connectAfterResume());
      await tester.pump(const Duration(seconds: 3));

      expect(syncDatabase.connectCount, 2);
      expect(syncDatabase.isStreamOpen, isTrue);

      controller.dispose();
    });

    testWidgets('backgrounding mid-connect leaves the sync stream closed', (
      tester,
    ) async {
      final syncDatabase = FakeSyncDatabase();
      final controller = alwaysOnController(syncDatabase)..start();
      await tester.pump(const Duration(seconds: 3));
      await controller.disconnectForBackground();

      final resumeConnect = Completer<void>();
      syncDatabase.holdNextConnect = resumeConnect;
      unawaited(controller.connectAfterResume());
      await tester.pump(const Duration(milliseconds: 1100));
      expect(syncDatabase.connectCount, 2);

      await controller.disconnectForBackground();
      resumeConnect.complete();
      await tester.pump(const Duration(seconds: 3));

      expect(syncDatabase.isStreamOpen, isFalse);
      expect(syncDatabase.connectCount, 2);

      controller.dispose();
    });

    testWidgets('a backgrounded app opens no sync stream until resumed', (
      tester,
    ) async {
      final syncDatabase = FakeSyncDatabase();
      final networkPath = FakeNetworkPath();
      final controller = alwaysOnController(
        syncDatabase,
        networkPath: networkPath,
      )..start();
      await tester.pump(const Duration(seconds: 3));

      await controller.disconnectForBackground();
      networkPath.changePath();
      unawaited(controller.connect('host changed'));
      await tester.pump(const Duration(seconds: 3));
      expect(syncDatabase.isStreamOpen, isFalse);

      unawaited(controller.connectAfterResume());
      await tester.pump(const Duration(seconds: 3));
      expect(syncDatabase.isStreamOpen, isTrue);

      controller.dispose();
    });
  });

  group('UnreachableBackend', () {
    test('hides the 408 the server sends for a request that stalled', () {
      final requestTimeout = SyncResponseException(
        408,
        'Request Timeout: {"error":"Request Timeout",'
        '"message":"Client Timeout","statusCode":408}',
      );

      expect(requestTimeout.userFacingSyncMessage, isNull);
      expect(
        SyncPhase.handshakeCountsAsConnecting(
          SyncStatus(connecting: true, downloadError: requestTimeout),
        ),
        SyncPhase.connecting,
      );
    });

    test('still surfaces a PowerSync rejection', () {
      final rejection = SyncResponseException(403, 'Forbidden: PSYNC_S2101');

      expect(rejection.userFacingSyncMessage, rejection.toString());
    });

    test('hides an idle PowerSync stream close', () {
      expect(
        'ClientException: Connection closed while receiving data, '
                'uri=http://localhost:8081/sync/stream'
            .userFacingSyncMessage,
        isNull,
      );
      expect(
        http.ClientException(
          'Connection closed while receiving data',
          Uri.parse('http://localhost:8081/sync/stream'),
        ).isUnreachableBackend,
        isTrue,
      );
    });
  });

  group('SyncWhileAppForeground', () {
    testWidgets('stays connected while a window is only hidden', (
      tester,
    ) async {
      var backgrounded = 0;
      final binding = SyncWhileAppForeground(
        onAppBackgrounded: () async {
          backgrounded++;
        },
        onAppForegrounded: () async {},
        onAppExitRequested: () async {},
      )..start();
      addTearDown(binding.dispose);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(backgrounded, 0);
    });

    testWidgets('waits for the final sync before quitting, even if it fails', (
      tester,
    ) async {
      var exitSyncs = 0;
      final binding = SyncWhileAppForeground(
        onAppBackgrounded: () async {},
        onAppForegrounded: () async {},
        onAppExitRequested: () async {
          exitSyncs++;
          throw StateError('no backend');
        },
      )..start();
      addTearDown(binding.dispose);

      expect(await binding.didRequestAppExit(), AppExitResponse.exit);
      expect(exitSyncs, 1);
    });

    testWidgets('disconnects once when backgrounded, reconnects on resume', (
      tester,
    ) async {
      var backgrounded = 0;
      var foregrounded = 0;
      final binding = SyncWhileAppForeground(
        onAppBackgrounded: () async {
          backgrounded++;
        },
        onAppForegrounded: () async {
          foregrounded++;
        },
        onAppExitRequested: () async {},
      )..start();
      addTearDown(binding.dispose);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(backgrounded, 1);
      expect(foregrounded, 0);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(foregrounded, 1);
    });

    testWidgets('backgrounding during a slow resume disconnects at once', (
      tester,
    ) async {
      final resumeHostProbe = Completer<void>();
      var backgrounded = 0;
      final binding = SyncWhileAppForeground(
        onAppBackgrounded: () async {
          backgrounded++;
        },
        onAppForegrounded: () => resumeHostProbe.future,
        onAppExitRequested: () async {},
      )..start();
      addTearDown(binding.dispose);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(backgrounded, 2);

      resumeHostProbe.complete();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
    });
  });

  group('SqliteConstraintKind', () {
    test('treats primary-key and unique failures as id conflicts', () {
      expect(
        SqliteException(
          SqliteConstraintKind.primaryKey,
          'UNIQUE constraint failed',
        ).isPrimaryKeyOrUniqueConstraint,
        isTrue,
      );
      expect(
        SqliteException(
          SqliteConstraintKind.unique,
          'UNIQUE constraint failed',
        ).isPrimaryKeyOrUniqueConstraint,
        isTrue,
      );
      expect(
        SqliteException(
          SqliteConstraintKind.rowid,
          'UNIQUE constraint failed',
        ).isPrimaryKeyOrUniqueConstraint,
        isTrue,
      );
    });

    test('does not treat other constraint failures as id conflicts', () {
      expect(
        SqliteException(
          787,
          'FOREIGN KEY constraint failed',
        ).isPrimaryKeyOrUniqueConstraint,
        isFalse,
      );
      expect(
        SqliteException(
          1299,
          'NOT NULL constraint failed',
        ).isPrimaryKeyOrUniqueConstraint,
        isFalse,
      );
    });
  });

  group('rewritePowerSyncSdkJargon', () {
    test('rewrites checkpoint-blocked-by-local-upload', () {
      expect(
        rewritePowerSyncSdkJargon(
          'Could not apply checkpoint due to local data. '
          'Will retry at completed upload or next checkpoint.',
        ),
        contains('local edits are still uploading'),
      );
    });

    test('rewrites rust sync iteration start/end', () {
      expect(
        rewritePowerSyncSdkJargon('Starting Rust sync iteration'),
        'Connecting to PowerSync to pull/push changes.',
      );
      expect(
        rewritePowerSyncSdkJargon(
          'Ending Rust sync iteration. Immediate restart: true',
        ),
        'Sync stream ended; reconnecting immediately.',
      );
    });

    test('rewrites upload failure without deferring to other logs', () {
      expect(
        rewritePowerSyncSdkJargon('Data upload error'),
        'Local change upload failed.',
      );
      expect(
        rewritePowerSyncSdkJargon(
          'Caught exception when uploading. Upload will retry after a delay',
        ),
        'Local upload will retry after a delay.',
      );
    });

    test('leaves unrelated messages alone', () {
      expect(
        rewritePowerSyncSdkJargon('Some unrelated SDK noise'),
        'Some unrelated SDK noise',
      );
    });
  });
}
