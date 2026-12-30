/// A reply that could not be had or could not be used. [message] is plain
/// enough to show.
class LlmException(final String message) implements Exception {
  @override
  String toString() => message;
}

/// No reply came, as opposed to one that made no sense: the proxy could not be
/// reached, or it refused or failed the request.
class LlmRequestException(super.message) extends LlmException;

class LlmUnreachableException() extends LlmRequestException {
  this : super('Could not reach the server. You may be offline.');
}

class LlmRateLimitedException() extends LlmRequestException {
  this : super('Rate limited. Try again later.');
}
