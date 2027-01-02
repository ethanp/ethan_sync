import 'dart:convert';
import 'dart:math' as math;

import 'package:ethan_utils/headless.dart';
import 'package:http/http.dart' as http;
import 'package:powersync_core/powersync_core.dart';

import '../connection/postgrest_client.dart';
import '../connection/sign_in_refused.dart';
import '../connection/sync_token_signer.dart';
import '../connection/unreachable_backend.dart';

const _log = ELogger('PostgrestCrudUploader');

/// Outcome of a [ConflictResolver] handling a 409 on upsert.
enum ConflictOutcome() {
  /// The conflict was reconciled (e.g. patched the existing row). Treat as a
  /// successful upload.
  resolved,

  /// The op should be dropped from the queue (e.g. an orphaned child whose
  /// parent no longer exists server-side).
  discarded,
}

/// Everything a [ConflictResolver] needs to reconcile a PostgREST 409, plus the
/// PostgreSQL error-code probes the resolvers branch on. Carries the signed-in
/// client so resolvers can issue their own follow-up requests.
class PostgrestConflict({
  required final CrudEntry op,
  required final Map<String, dynamic>? data,
  required final String responseBody,
  required final http.Client client,
  required final String postgrestUrl,
}) {
  static const _uniqueViolation = '"23505"';
  static const _foreignKeyViolation = '"23503"';

  bool get isUniqueViolation => responseBody.contains(_uniqueViolation);

  bool get isForeignKeyViolation => responseBody.contains(_foreignKeyViolation);
}

/// App-specific strategy for resolving PostgREST 409 conflicts on upsert.
///
/// The uploader has no opinion on how conflicts are reconciled — apps inject a
/// resolver (exercise-by-name patching, duplicate-id recovery, orphan
/// discarding, …). The default throws, matching apps that never expect 409s.
abstract class const ConflictResolver() {
  Future<ConflictOutcome> resolve(PostgrestConflict conflict);
}

/// Rethrows every conflict as an error. Used by apps with no secondary
/// constraints to reconcile.
class const ThrowingConflictResolver() extends ConflictResolver {
  @override
  Future<ConflictOutcome> resolve(PostgrestConflict conflict) {
    throw Exception('PostgREST conflict: 409 ${conflict.responseBody}');
  }
}

/// Uploads [CrudEntry] rows to PostgREST.
///
/// Hides verb dispatch, idempotent upsert (`Prefer: resolution=merge-duplicates`),
/// same-table PUT array POSTs, per-table `on_conflict` column selection,
/// signing in, transient-vs-real error classification, and 409 delegation to the injected
/// [ConflictResolver].
class PostgrestCrudUploader({
  required final String postgrestUrl,
  required final SyncTokenSigner _tokenSigner,

  /// table -> comma-separated unique columns for PostgREST `on_conflict`. Tables
  /// not listed fall back to the primary key.
  final Map<String, String> conflictColumns = const {},
  final ConflictResolver _conflictResolver = const ThrowingConflictResolver(),

  /// Invoked with a human-readable message for *real* (non-transient) failures
  /// only. Transient network errors are logged but not surfaced.
  final void Function(String message)? onError,

  /// Max PUT rows in one PostgREST JSON array. Health-kit series must not
  /// become one HTTP call per GPS/HR sample.
  final int putRowsPerRequest = 200,
}) {
  /// Returns true when the entry was discarded rather than uploaded.
  Future<bool> upload(CrudEntry op, http.Client httpClient) async {
    final PostgrestClient client = _signedIn(httpClient);
    try {
      switch (op.op) {
        case UpdateType.put:
          return await _upsertMergingDuplicates(op, client);
        case UpdateType.patch:
          await _patch(op, client);
        case UpdateType.delete:
          await _delete(op, client);
      }
      return false;
    } catch (error, stackTrace) {
      _deferTransientAndSurfaceRealFailures(op, error, stackTrace);
      rethrow;
    }
  }

  /// PUT/upsert ops for one or more tables as PostgREST array POSTs (one HTTP
  /// call per table chunk). A 409 on a chunk falls back to per-row upsert so
  /// [ConflictResolver] can still discard or patch a single row.
  ///
  /// Returns how many ops were discarded by [ConflictResolver] (the rest
  /// uploaded).
  Future<int> uploadPuts(List<CrudEntry> putOps, http.Client httpClient) async {
    if (putOps.isEmpty) return 0;
    final PostgrestClient client = _signedIn(httpClient);
    try {
      var discarded = 0;
      for (final tablePuts in _putsGroupedByTable(putOps)) {
        final uniquePuts = _lastPutPerConflictKey(tablePuts);
        for (
          var chunkStart = 0;
          chunkStart < uniquePuts.length;
          chunkStart += putRowsPerRequest
        ) {
          final chunk = uniquePuts.sublist(
            chunkStart,
            math.min(chunkStart + putRowsPerRequest, uniquePuts.length),
          );
          discarded += await _upsertPutChunk(chunk, client);
        }
      }
      return discarded;
    } catch (error, stackTrace) {
      _deferTransientAndSurfaceRealFailures(putOps.first, error, stackTrace);
      rethrow;
    }
  }

  PostgrestClient _signedIn(http.Client httpClient) =>
      PostgrestClient(token: _tokenSigner.sign, httpClient: httpClient);

  void _deferTransientAndSurfaceRealFailures(
    CrudEntry op,
    Object error,
    StackTrace stackTrace,
  ) {
    if (error.isUnreachableBackend) {
      _log.warn('Deferred upload (offline): ${_describeOp(op)} — $error');
      return;
    }
    _log.error('Upload failed: ${_describeOp(op)}', error, stackTrace);
    onError?.call('Upload failed: ${_describeOp(op)} — $error');
  }

  static List<List<CrudEntry>> _putsGroupedByTable(List<CrudEntry> putOps) {
    final tableOrder = <String>[];
    final putsByTable = <String, List<CrudEntry>>{};
    for (final putOp in putOps) {
      putsByTable
          .putIfAbsent(putOp.table, () {
            tableOrder.add(putOp.table);
            return <CrudEntry>[];
          })
          .add(putOp);
    }
    return tableOrder.mapL((table) => putsByTable[table]!);
  }

  Future<int> _upsertPutChunk(
    List<CrudEntry> chunk,
    PostgrestClient client,
  ) async {
    if (chunk.length == 1) {
      return await _upsertMergingDuplicates(chunk.single, client) ? 1 : 0;
    }
    final table = chunk.first.table;
    final response = await client.post(
      Uri.parse(_upsertUrl(table)),
      headers: const {
        'Content-Type': 'application/json',
        'Prefer': 'resolution=merge-duplicates',
      },
      body: jsonEncode(_putRowsWithMatchingKeys(chunk)),
    );
    if (_shouldRetryPutsOneByOne(response)) {
      _log.warn(
        'Array upsert ${response.statusCode} on $table (${chunk.length} rows); '
        'retrying one row at a time.',
      );
      var discarded = 0;
      for (final putOp in chunk) {
        if (await _upsertMergingDuplicates(putOp, client)) discarded++;
      }
      return discarded;
    }
    _throwIfPostgrestRejected(response, 'upsert');
    _log.fine('Uploaded ${chunk.length} $table upserts in one request.');
    return 0;
  }

  /// PostgREST array POST (PGRST102) requires every object to have the same
  /// keys. PowerSync omits null columns, so optional fields differ per row.
  static List<Map<String, dynamic>> _putRowsWithMatchingKeys(
    List<CrudEntry> chunk,
  ) {
    final putRows = chunk.mapL((putOp) => {...?putOp.opData, 'id': putOp.id});
    final keys = <String>{};
    for (final putRow in putRows) {
      keys.addAll(putRow.keys);
    }
    return putRows.mapL((putRow) => {for (final key in keys) key: putRow[key]});
  }

  /// Keeps the last PUT per PostgREST `on_conflict` key (or `id`). A batch
  /// that reminted child-row UUIDs can otherwise POST two rows that share
  /// `(workout_id, distance_meters)` and Postgres rejects the whole command
  /// (`21000` / affect row a second time).
  List<CrudEntry> _lastPutPerConflictKey(List<CrudEntry> tablePuts) {
    if (tablePuts.length < 2) return tablePuts;
    final lastByKey = <String, CrudEntry>{};
    for (final putOp in tablePuts) {
      lastByKey[_conflictKey(putOp)] = putOp;
    }
    if (lastByKey.length < tablePuts.length) {
      _log.warn(
        'Coalesced ${tablePuts.length - lastByKey.length} '
        '${tablePuts.first.table} PUTs that shared an on_conflict key.',
      );
    }
    return lastByKey.values.toList();
  }

  String _conflictKey(CrudEntry putOp) {
    final configured = conflictColumns[putOp.table];
    if (configured == null) return putOp.id;
    final row = {...?putOp.opData, 'id': putOp.id};
    return configured
        .split(',')
        .map((column) {
          final name = column.trim();
          return '$name=${_conflictKeyValue(row[name])}';
        })
        .join('|');
  }

  static Object? _conflictKeyValue(Object? value) {
    if (value is num) return value.toDouble();
    return value;
  }

  static bool _shouldRetryPutsOneByOne(http.Response response) =>
      response.statusCode == 409 ||
      _isMismatchedArrayKeys(response) ||
      _isOnConflictUpdatingTheSameRowTwice(response);

  static bool _isMismatchedArrayKeys(http.Response response) =>
      response.statusCode == 400 && response.body.contains('PGRST102');

  static bool _isOnConflictUpdatingTheSameRowTwice(http.Response response) =>
      response.statusCode == 500 &&
      response.body.contains('cannot affect row a second time');

  String _upsertUrl(String table) {
    final onConflict = conflictColumns[table];
    if (onConflict == null) return '$postgrestUrl/$table';
    return '$postgrestUrl/$table?on_conflict=$onConflict';
  }

  Future<bool> _upsertMergingDuplicates(
    CrudEntry op,
    PostgrestClient client,
  ) async {
    final response = await client.post(
      Uri.parse(_upsertUrl(op.table)),
      headers: const {
        'Content-Type': 'application/json',
        'Prefer': 'resolution=merge-duplicates',
      },
      body: jsonEncode({...?op.opData, 'id': op.id}),
    );

    if (response.statusCode == 409) {
      final outcome = await _conflictResolver.resolve(
        PostgrestConflict(
          op: op,
          data: op.opData,
          responseBody: response.body,
          client: client,
          postgrestUrl: postgrestUrl,
        ),
      );
      if (outcome == ConflictOutcome.discarded) {
        _log.fine('Discarded conflicting upsert: ${_describeOp(op)}');
        return true;
      }
      _log.fine('Resolved conflict on upsert: ${_describeOp(op)}');
      return false;
    }

    _throwIfPostgrestRejected(response, 'upsert');
    _log.fine('Uploaded upsert: ${_describeOp(op)}');
    return false;
  }

  Future<void> _patch(CrudEntry op, PostgrestClient client) async {
    final response = await client.patch(
      Uri.parse('$postgrestUrl/${op.table}?id=eq.${op.id}'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(op.opData),
    );
    _throwIfPostgrestRejected(response, 'update');
    _log.fine('Uploaded update: ${_describeOp(op)}');
  }

  Future<void> _delete(CrudEntry op, PostgrestClient client) async {
    final response = await client.delete(
      Uri.parse('$postgrestUrl/${op.table}?id=eq.${op.id}'),
    );
    _throwIfPostgrestRejected(response, 'delete');
    _log.fine('Uploaded delete: ${_describeOp(op)}');
  }

  /// e.g. `categories id=cat_transfers fields=name,group_id`
  static String _describeOp(CrudEntry op) {
    final fields = op.opData?.keys.where((key) => key != 'id').toList();
    final fieldSuffix = fields == null || fields.isEmpty
        ? ''
        : ' fields=${fields.join(',')}';
    return '${op.table} id=${op.id}$fieldSuffix';
  }

  static void _throwIfPostgrestRejected(http.Response response, String action) {
    if (SignInRefusedException.isStatus(response.statusCode)) {
      throw SignInRefusedException(
        statusCode: response.statusCode,
        responseBody: response.body,
      );
    }
    if (response.statusCode >= 400) {
      throw Exception(
        'PostgREST $action error: ${response.statusCode} ${response.body}',
      );
    }
  }
}
