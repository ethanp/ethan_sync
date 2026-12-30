import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Signs the short-lived HS256 JWT PowerSync expects for custom authentication.
///
/// Claims follow the PowerSync custom-auth spec:
/// https://docs.powersync.com/installation/authentication-setup/custom
///
/// Replaces the per-app token generators — apps differ only in [secret] and
/// [keyId], so those are the only required inputs.
class const PowerSyncJwtCredentials({
  required final String secret,
  required final String keyId,
  final String userId = 'default',
  final String audience = 'powersync',
  final Duration expiry = const Duration(hours: 24),
}) {
  /// Signed here because a token library would bring a `pointycastle` version
  /// that not every app's other encryption libraries accept.
  String sign() {
    final DateTime now = DateTime.now();
    final String headerAndClaims =
        [
              {'alg': 'HS256', 'typ': 'JWT', 'kid': keyId},
              {
                'sub': userId,
                'aud': audience,
                'iat': now.millisecondsSinceEpoch ~/ 1000,
                'exp': now.add(expiry).millisecondsSinceEpoch ~/ 1000,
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
