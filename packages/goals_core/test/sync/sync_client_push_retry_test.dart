import 'dart:async';

import 'package:collection/collection.dart';
import 'package:fake_async/fake_async.dart';
import 'package:goals_core/sync.dart'
    show
        GoalDelta,
        LoadOpsResp,
        MemoryLocalStore,
        Op,
        PersistenceService,
        PushRetryPolicy,
        SyncClient;
import 'package:test/test.dart';

/// A connection failure the test policy treats as transient.
class Unavailable implements Exception {
  @override
  String toString() => 'Unavailable';
}

/// A server whose saves fail while [failure] is set. Each save attempt is
/// recorded with the fake time it started at; accepted ops echo through the
/// listener at once, so receipt clears them from the unsynced queue.
class FlakyServer implements PersistenceService {
  final Duration Function() now;
  FlakyServer(this.now);

  /// Thrown by every save while non-null.
  Object? failure = Unavailable();

  /// How long each save takes before it succeeds or fails.
  Duration saveDelay = Duration.zero;

  final attempts = <(Duration, List<String>)>[];
  final committed = <Op>[];
  final _controller = StreamController<(Iterable<Op>, String)>.broadcast();

  /// How many times each op id was accepted.
  Map<String, int> get accepted =>
      committed.groupFoldBy((op) => op.id, (int? n, _) => (n ?? 0) + 1);

  /// While set, each save waits until the test completes its entry in
  /// [held], so overlapping saves can finish in any order and outcome.
  bool holdSaves = false;
  final held = <Completer<void>>[];

  @override
  Future<void> save(Iterable<Op> ops) async {
    attempts.add((now(), [for (final op in ops) op.id]));
    if (holdSaves) {
      final completer = Completer<void>();
      held.add(completer);
      await completer.future;
    } else {
      await Future<void>.delayed(saveDelay);
      if (failure != null) throw failure!;
    }
    committed.addAll(ops);
    _controller.add((ops.toList(), ops.last.hlcTimestamp));
  }

  @override
  Future<LoadOpsResp> load({String? cursor, int? limit}) async =>
      LoadOpsResp(ops: [], cursor: cursor);

  @override
  Future<String?> loadString(String entryId) async => null;

  @override
  Future<int> count({String? cursor}) async => committed.length;

  @override
  Stream<(Iterable<Op>, String)> stream(String? cursor) => _controller.stream;
}

final _start = DateTime.utc(2026, 11, 30, 12);

PushRetryPolicy _policy({int maxAttempts = 30}) => PushRetryPolicy(
      isTransient: (e) => e is Unavailable,
      initialDelay: const Duration(seconds: 2),
      maxDelay: const Duration(seconds: 8),
      maxAttempts: maxAttempts,
    );

/// A started client on [server] with one queued local edit whose first push
/// failed at t=1s.
SyncClient _clientWithFailedEdit(
    FakeAsync async, FlakyServer server, PushRetryPolicy? policy) {
  final client = SyncClient(
    persistenceService: server,
    localStore: MemoryLocalStore(),
    clock: () => _start.add(async.elapsed),
    pushRetry: policy,
  );
  client.init();
  async.elapse(const Duration(seconds: 1));
  client.modifyGoal(GoalDelta(id: 'g', text: 'Offline edit'));
  // Runs the save, including its zero-length delay, to its failure.
  async.elapse(Duration.zero);
  expect(server.attempts, hasLength(1), reason: 'the edit pushes once');
  expect(client.numUnsyncedOps, greaterThan(0));
  return client;
}

/// A started client with two edits whose saves are both in flight: edit A
/// ('a') started first, then edit B ('b'), with disjoint op ids. Later saves
/// are not held.
(SyncClient, List<String>, List<String>) _overlappingSaves(
    FakeAsync async, FlakyServer server) {
  final client = SyncClient(
    persistenceService: server,
    localStore: MemoryLocalStore(),
    clock: () => _start.add(async.elapsed),
    pushRetry: _policy(),
  );
  client.init();
  async.elapse(const Duration(seconds: 1));
  server.holdSaves = true;
  client.modifyGoal(GoalDelta(id: 'a', text: 'Edit A'));
  async.flushMicrotasks();
  client.modifyGoal(GoalDelta(id: 'b', text: 'Edit B'));
  async.flushMicrotasks();
  server.holdSaves = false;
  expect(server.held, hasLength(2), reason: 'both saves are in flight');
  final [(_, a), (_, b)] = server.attempts;
  expect(a.toSet().intersection(b.toSet()), isEmpty,
      reason: 'the overlapping saves carry disjoint ops');
  return (client, a, b);
}

List<int> _attemptSeconds(FlakyServer server) =>
    [for (final (at, _) in server.attempts) at.inSeconds];

void main() {
  test(
      'a transiently failed push is retried with backoff, without another '
      'edit, and delivered exactly once', () {
    fakeAsync((async) {
      final server = FlakyServer(() => async.elapsed);
      final client = _clientWithFailedEdit(async, server, _policy());
      final opIds = server.attempts.single.$2;

      // Still unavailable: retries at +2 s and then +4 s, ops stay queued.
      async.elapse(const Duration(seconds: 4));
      expect(_attemptSeconds(server), [1, 3]);
      expect(client.numUnsyncedOps, opIds.length,
          reason: 'failed retries keep the ops pending');

      // Connectivity returns; nothing else happens in the client.
      server.failure = null;
      async.elapse(const Duration(seconds: 10));

      expect(_attemptSeconds(server), [1, 3, 7],
          reason: 'the next scheduled retry sends the queued edit');
      expect(server.accepted, {for (final id in opIds) id: 1},
          reason: 'each queued op reaches the server exactly once');
      expect(client.numUnsyncedOps, 0,
          reason: 'the server echo acknowledges the retried ops');
      expect(client.stateSubject.value['g']?.text, 'Offline edit');

      async.elapse(const Duration(minutes: 10));
      expect(server.attempts, hasLength(3), reason: 'no retry after success');
      expect(async.pendingTimers, isEmpty);
      client.dispose();
    });
  });

  test('a permanent failure or signed-out client is not retried', () {
    fakeAsync((async) {
      final server = FlakyServer(() => async.elapsed)
        ..failure = StateError('Not signed in');
      final client = _clientWithFailedEdit(async, server, _policy());

      async.elapse(const Duration(minutes: 10));
      expect(server.attempts, hasLength(1));
      expect(async.pendingTimers, isEmpty);
      expect(client.numUnsyncedOps, greaterThan(0),
          reason: 'the op stays queued for an explicit recovery');
      client.dispose();
    });
  });

  test(
      'retries stop after maxAttempts; retryPush starts a fresh round and '
      'delivers once', () {
    fakeAsync((async) {
      final server = FlakyServer(() => async.elapsed);
      final client =
          _clientWithFailedEdit(async, server, _policy(maxAttempts: 3));
      final opIds = server.attempts.single.$2;

      async.elapse(const Duration(hours: 1));
      // Initial push at 1 s, then retries after 2, 4 and 8 s.
      expect(_attemptSeconds(server), [1, 3, 7, 15]);
      expect(async.pendingTimers, isEmpty, reason: 'retries are bounded');
      expect(client.numUnsyncedOps, opIds.length);

      // A connectivity signal while still failing pushes once and re-arms.
      client.retryPush();
      async.elapse(Duration.zero);
      expect(server.attempts, hasLength(5));
      expect(async.pendingTimers, hasLength(1));

      server.failure = null;
      async.elapse(const Duration(seconds: 2));
      expect(server.attempts, hasLength(6));
      expect(server.accepted, {for (final id in opIds) id: 1});
      expect(client.numUnsyncedOps, 0);
      client.dispose();
    });
  });

  test('logOut and dispose cancel a scheduled retry', () {
    fakeAsync((async) {
      final server = FlakyServer(() => async.elapsed);
      final client = _clientWithFailedEdit(async, server, _policy());
      expect(async.pendingTimers, hasLength(1), reason: 'a retry is scheduled');
      client.logOut();
      async.flushMicrotasks();
      expect(async.pendingTimers, isEmpty);
      async.elapse(const Duration(minutes: 1));
      expect(server.attempts, hasLength(1));
      client.dispose();
    });
    fakeAsync((async) {
      final server = FlakyServer(() => async.elapsed);
      final client = _clientWithFailedEdit(async, server, _policy());
      expect(async.pendingTimers, hasLength(1), reason: 'a retry is scheduled');
      client.dispose();
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('a save that fails after logOut finished schedules no retry', () {
    fakeAsync((async) {
      final server = FlakyServer(() => async.elapsed)
        ..saveDelay = const Duration(seconds: 1);
      final client = SyncClient(
        persistenceService: server,
        localStore: MemoryLocalStore(),
        clock: () => _start.add(async.elapsed),
        pushRetry: _policy(),
      );
      client.init();
      async.elapse(const Duration(seconds: 1));
      client.modifyGoal(GoalDelta(id: 'g', text: 'Edit before sign-out'));
      async.flushMicrotasks();
      expect(server.attempts, hasLength(1), reason: 'the save is in flight');

      // Sign-out completes while the save is still in flight.
      client.logOut();
      async.flushMicrotasks();
      expect(client.numUnsyncedOps, 0, reason: 'sign-out cleared the queue');

      // The in-flight save then fails with a transient error.
      async.elapse(const Duration(seconds: 1));
      expect(async.pendingTimers, isEmpty,
          reason: 'a push from before sign-out schedules no retry');
      async.elapse(const Duration(minutes: 10));
      expect(server.attempts, hasLength(1));
      client.dispose();
    });
  });

  test('retryPush does not resend after a permanent failure', () {
    fakeAsync((async) {
      final server = FlakyServer(() => async.elapsed)
        ..failure = StateError('Permission denied');
      final client = _clientWithFailedEdit(async, server, _policy());

      // A connectivity signal after the server rejected the write.
      client.retryPush();
      async.elapse(const Duration(minutes: 10));
      expect(server.attempts, hasLength(1),
          reason: 'a rejected write is not resent on a connectivity signal');
      expect(async.pendingTimers, isEmpty);
      expect(client.numUnsyncedOps, greaterThan(0),
          reason: 'the op stays queued for an explicit recovery');
      client.dispose();
    });
  });

  test('retryPush does nothing when no push has failed', () {
    fakeAsync((async) {
      final server = FlakyServer(() => async.elapsed)..failure = null;
      final client = SyncClient(
        persistenceService: server,
        localStore: MemoryLocalStore(),
        clock: () => _start.add(async.elapsed),
        pushRetry: _policy(),
      );
      client.init();
      async.elapse(const Duration(seconds: 1));
      client.modifyGoal(GoalDelta(id: 'g', text: 'Online edit'));
      async.elapse(Duration.zero);
      expect(server.attempts, hasLength(1));
      expect(client.numUnsyncedOps, 0);

      client.retryPush();
      async.elapse(const Duration(minutes: 1));
      expect(server.attempts, hasLength(1));
      expect(async.pendingTimers, isEmpty);
      client.dispose();
    });
  });

  // Edit A's save is rejected and edit B's fails transiently, in either
  // completion order. Only B is retried, by the timer or on reconnect; A
  // stays queued, unsent, until an explicit sync.
  for (final permanentFirst in [true, false]) {
    final order = permanentFirst
        ? 'rejected save completes first'
        : 'transient failure completes first';
    void completeBoth(FlakyServer server) {
      final [saveA, saveB] = server.held;
      void rejectA() => saveA.completeError(StateError('Permission denied'));
      void failB() => saveB.completeError(Unavailable());
      (permanentFirst ? rejectA : failB)();
      (permanentFirst ? failB : rejectA)();
    }

    for (final viaReconnect in [false, true]) {
      test(
          'overlapping saves ($order): only the transient edit is retried '
          '${viaReconnect ? 'on reconnect' : 'by the timer'}, the rejected '
          'one is kept for explicit recovery', () {
        fakeAsync((async) {
          final server = FlakyServer(() => async.elapsed);
          final (client, a, b) = _overlappingSaves(async, server);
          completeBoth(server);
          async.flushMicrotasks();
          server.failure = null;

          if (viaReconnect) {
            client.retryPush();
            // Also runs the save's zero-length delay to its result.
            async.elapse(Duration.zero);
          } else {
            async.elapse(const Duration(seconds: 2));
          }
          expect(server.attempts, hasLength(3),
              reason: 'the transient failure is retried once');
          expect(server.attempts[2].$2, b,
              reason: 'the retry carries only the transiently failed edit');
          expect(server.accepted, {for (final id in b) id: 1});
          expect(client.stateSubject.value['b']?.text, 'Edit B');
          expect(client.numUnsyncedOps, a.length,
              reason: 'the rejected edit stays queued');

          // Neither the timer nor a connectivity signal resends edit A.
          client.retryPush();
          async.elapse(const Duration(minutes: 10));
          expect(server.attempts, hasLength(3));
          expect(async.pendingTimers, isEmpty);

          // An explicit sync still delivers it once the server accepts it.
          client.sync();
          async.elapse(Duration.zero);
          expect(server.attempts, hasLength(4));
          expect(server.accepted, {for (final id in [...a, ...b]) id: 1});
          expect(client.numUnsyncedOps, 0);
          client.dispose();
        });
      });
    }
  }

  test('without a retry policy a failed push waits, as before', () {
    fakeAsync((async) {
      final server = FlakyServer(() => async.elapsed);
      final client = _clientWithFailedEdit(async, server, null);
      async.elapse(const Duration(minutes: 10));
      expect(server.attempts, hasLength(1));
      expect(async.pendingTimers, isEmpty);
      client.dispose();
    });
  });
}
