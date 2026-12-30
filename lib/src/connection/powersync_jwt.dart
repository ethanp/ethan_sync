import 'package:dart_jsonwebtoken/dart_jsonwebtoken.dart';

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
  String sign() {
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final jwt = JWT(
      {
        'sub': userId,
        'aud': audience,
        'iat': nowSeconds,
        'exp': DateTime.now().add(expiry).millisecondsSinceEpoch ~/ 1000,
      },
      header: {'kid': keyId},
    );
    return jwt.sign(SecretKey(secret), algorithm: JWTAlgorithm.HS256);
  }
}
