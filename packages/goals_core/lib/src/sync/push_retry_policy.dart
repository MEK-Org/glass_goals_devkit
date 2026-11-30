import 'dart:math' show min;

/// How [SyncClient] retries a push whose save failed, without waiting for
/// another edit, a reload or an explicit sync.
///
/// Unsynced ops stay in the local store whether or not a retry is scheduled;
/// the policy only decides when the client tries to send them again. Only
/// failures [isTransient] accepts are retried (for example a dropped
/// connection, a timeout or a 5xx), so a signed-out client or a rejected
/// write is never retried on a timer. Delays start at [initialDelay], double
/// after each failed retry up to [maxDelay], and stop after [maxAttempts]
/// consecutive failed retries. A successful push resets the count, and
/// [SyncClient.retryPush] (for example on a connectivity signal) starts a
/// fresh round.
class PushRetryPolicy {
  /// Whether a save failure is worth retrying on a timer.
  final bool Function(Object error) isTransient;
  final Duration initialDelay;
  final Duration maxDelay;
  final int maxAttempts;

  const PushRetryPolicy({
    required this.isTransient,
    this.initialDelay = const Duration(seconds: 2),
    this.maxDelay = const Duration(seconds: 30),
    this.maxAttempts = 30,
  });

  /// The delay before retry number [attempt] (1-based).
  Duration delayFor(int attempt) {
    final shift = min(attempt - 1, 30);
    final micros = initialDelay.inMicroseconds * (1 << shift);
    return Duration(microseconds: min(micros, maxDelay.inMicroseconds));
  }
}
