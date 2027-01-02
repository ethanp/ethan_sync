import 'dart:io';

import 'package:powersync_core/powersync_core.dart';

/// PostgREST turned down an upload's token. The change stays queued and is
/// sent again, with a newly signed token, until it is accepted.
class const SignInRefusedException({
  required final int statusCode,
  required final String responseBody,
}) implements Exception {
  /// Found again in the text of an error that lost its type on the way, such
  /// as through PowerSync's sync isolate or [PostgrestCrudUploader.onError].
  static const _phrase = 'The server refused the sign-in';

  static bool isStatus(int statusCode) =>
      statusCode == HttpStatus.unauthorized ||
      statusCode == HttpStatus.forbidden;

  @override
  String toString() => '$_phrase: $statusCode $responseBody';
}

extension SignInRefusal on Object? {
  /// Whether PostgREST or PowerSync turned down this app's token.
  bool get isSignInRefused => switch (this) {
    SignInRefusedException() => true,
    SyncResponseException(:final statusCode) => SignInRefusedException.isStatus(
      statusCode,
    ),
    null => false,
    final error => error.toString().contains(SignInRefusedException._phrase),
  };
}
