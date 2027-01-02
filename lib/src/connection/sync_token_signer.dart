import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';

/// Signs the HS256 token an app presents to both halves of its backend:
/// PowerSync, for downloads, and PostgREST, for uploads and direct requests.
///
/// PowerSync wants `sub`, `aud`, `iat` and `exp`, at most 24 hours apart:
/// https://docs.powersync.com/installation/authentication-setup/custom
/// PostgREST runs a request as the Postgres role its `role` claim names
/// (`infra/postgrest-roles.sql`).
///
/// `scripts/sync_token.mjs` signs the same token for Node scripts.
class const SyncTokenSigner({
  /// The app's `POWERSYNC_JWT_SECRET`.
  required final String secret,

  /// The app's database name on the server, snake_case (e.g. `workbench`).
  required final String appName,
  final String userId = 'default',
}) {
  static const _validFor = Duration(hours: 24);

  /// A token valid for 24 hours from now. Sign one for each use rather than
  /// keeping it: an app can stay open for days.
  ///
  /// Signed here because a token library would bring a `pointycastle` version
  /// that not every app's other encryption libraries accept.
  String sign() {
    final DateTime now = clock.now();
    final String headerAndClaims =
        [
              {
                'alg': 'HS256',
                'typ': 'JWT',
                'kid': '${appName.replaceAll('_', '-')}-dev-key',
              },
              {
                'sub': userId,
                'aud': 'powersync',
                'role': '${appName}_with_token',
                'iat': now.millisecondsSinceEpoch ~/ 1000,
                'exp': now.add(_validFor).millisecondsSinceEpoch ~/ 1000,
              },
            ]
            .map((part) => _unpaddedBase64Url(utf8.encode(jsonEncode(part))))
            .join('.');
    final Digest signature = Hmac(
      sha256,
      utf8.encode(secret),
    ).convert(utf8.encode(headerAndClaims));
    return '$headerAndClaims.${_unpaddedBase64Url(signature.bytes)}';
  }

  String _unpaddedBase64Url(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
}
