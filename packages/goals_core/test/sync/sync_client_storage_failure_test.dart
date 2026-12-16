// glass_goals#496: a batch the local store fails to store must not let a
// later batch move the cursor past it. Storage fails closed, and the client
// re-fetches from the store cursor at most twice before it halts and reports
// the error; a manual retry resumes it.
//
// The recovery API is reached through `dynamic` so this file also compiles
// against a SyncClient without it, where these tests fail on behavior.
import 'dart:async';

import 'package:collection/collection.dart';
import 'package:goals_core/sync.dart';
import 'package:hlc/hlc.dart';
import 'package:test/test.dart';

final _t0 = DateTime.utc(2026, 1, 1);
var _opCount = 0;

String _nextHlc() => HLC(
        timestamp: _t0.millisecondsSinceEpoch + (++_opCount) * 1000,
        count: 0,
        node: 'server')
    .pack();

DeltaOp _textOp(String id, String goalId, String text) => DeltaOp(
    id: id,
    hlcTimestamp: _nextHlc(),
    delta: GoalDelta(id: goalId, text: text));

dynamic _api(SyncClient client) => client;

/// A server that keeps every op and counts loads; loads can be held.
class _FakeServer implements PersistenceService {
  final history = <Op>[];
  final _controller = StreamController<(Iterable<Op>, String)>.broadcast();
  int loadCount = 0;
  Future<void>? loadGate;

  _FakeServer(Iterable<Op> seed) {
    history.addAll(seed);
  }

  @override
  Future<void> save(Iterable<Op> ops) async {
    history.addAll(ops);
  }

  @override
  Future<LoadOpsResp> load({String? cursor, int? limit}) async {
    loadCount++;
    final gate = loadGate;
    if (gate != null) await gate;
    final ops = history
        .where((op) => cursor == null || op.hlcTimestamp.compareTo(cursor) > 0)
        .sorted((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp))
        .take(limit ?? 1 << 30)
        .toList();
    return LoadOpsResp(
        ops: ops, cursor: ops.isEmpty ? cursor : ops.last.hlcTimestamp);
  }

  @override
  Future<String?> loadString(String entryId) async => null;

  @override
  Future<int> count({String? cursor}) async => history.length;

  @override
  Stream<(Iterable<Op>, String)> stream(String? cursor) => _controller.stream;

  /// Publishes a new batch to the live stream.
  void deliver(List<Op> ops) {
    history.addAll(ops);
    publish(ops);
  }

  /// Sends ops the server already holds down the live stream again.
  void publish(List<Op> ops) {
    _controller.add((ops, ops.last.hlcTimestamp));
  }
}

/// Fails to store any batch holding [failOpId], [failuresLeft] times, or
/// every batch while [failAll] is set, and records every cursor write that
/// covers a [watched] op not yet stored.
class _FaultyRepository extends MemorySyncRepository {
  String? failOpId;
  int failuresLeft = 0;
  int failures = 0;
  bool failAll = false;
  final stored = <String>{};
  final watched = <Op>[];
  final leapfrogs = <String>[];

  @override
  Future<void> storeSyncedOps(Iterable<Op> ops) async {
    final batch = ops.toList();
    if (failAll ||
        (failuresLeft > 0 && batch.any((op) => op.id == failOpId))) {
      if (!failAll) failuresLeft--;
      failures++;
      throw StateError('disk full');
    }
    await super.storeSyncedOps(batch);
    stored.addAll(batch.map((op) => op.id));
  }

  @override
  set cursor(String? value) {
    if (value != null) {
      for (final op in watched) {
        if (op.hlcTimestamp.compareTo(value) <= 0 && !stored.contains(op.id)) {
          leapfrogs.add('cursor $value passed unstored ${op.id}');
        }
      }
    }
    super.cursor = value;
  }
}

const _forever = 1 << 30;

Future<void> _flush() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> _waitFor(FutureOr<bool> Function() condition, String what,
    {Duration timeout = const Duration(seconds: 2)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

/// A restart that reads only the local store: no server to fill gaps.
Future<Map<String, String?>> _offlineTexts(
    MemorySyncRepository repo, List<String> goalIds) async {
  final client = SyncClient(localStore: CachingLocalStore(repo: repo));
  await client.init();
  final texts = <String, String?>{};
  for (final goalId in goalIds) {
    texts[goalId] = (await client.loadGoal(goalId))?.text;
  }
  client.dispose();
  return texts;
}

class _Setup {
  final _FakeServer server;
  final _FaultyRepository repo;
  final CachingLocalStore store;
  final SyncClient client;
  final String seedCursor;
  _Setup(this.server, this.repo, this.store, this.client, this.seedCursor);
}

Future<_Setup> _setUp({Duration? baseFoldWindow}) async {
  final seed = _textOp('s0', 'g', 'zero');
  final server = _FakeServer([seed]);
  final repo = _FaultyRepository();
  final store = CachingLocalStore(repo: repo);
  final client = SyncClient(
    persistenceService: server,
    localStore: store,
    baseFoldWindow: baseFoldWindow,
    clock: baseFoldWindow == null
        ? null
        : () => _t0.add(const Duration(hours: 1)),
  );
  await client.init();
  await store.settled();
  expect(repo.cursor, equals(seed.hlcTimestamp));
  return _Setup(server, repo, store, client, seed.hlcTimestamp);
}

List<String> _storedIds(_FaultyRepository repo,
        [List<String> inOrder = const ['s0', 'b1', 'b2', 'b3', 'b4']]) =>
    inOrder.where(repo.stored.contains).toList();

/// Ids of the ops the client quarantined, read through `dynamic` like the
/// recovery API.
List<String> _quarantinedIds(SyncClient client) => [
      for (final record in (_api(client).quarantinedOps as List))
        (record as dynamic).opId as String
    ];

void main() {
  group('SyncClient storage failure recovery (glass_goals#496)', () {
    for (final failures in [1, 2]) {
      test(
          'recovers from a batch that fails to store $failures time(s) '
          'without moving the cursor past it', () async {
        final s = await _setUp();
        final loadsBefore = s.server.loadCount;
        final b1 = _textOp('b1', 'g', 'one');
        final b2 = _textOp('b2', 'h', 'two');
        s.repo
          ..failOpId = b1.id
          ..failuresLeft = failures
          ..watched.add(b1);

        s.server.deliver([b1]);
        s.server.deliver([b2]);
        await _flush();
        expect(s.repo.leapfrogs, isEmpty,
            reason: 'a later batch moved the cursor past the failed one');

        await _waitFor(() => s.repo.stored.contains(b1.id),
            'the failed batch to be stored by a re-fetch');
        await _waitFor(() => _api(s.client).isRecoveringSync == false,
            'recovery to end');
        await s.store.settled();

        expect(s.repo.failures, equals(failures));
        final refetches = s.server.loadCount - loadsBefore;
        expect(refetches, inInclusiveRange(1, 2));
        expect(s.repo.leapfrogs, isEmpty);
        expect(_storedIds(s.repo), equals(['s0', 'b1', 'b2']));
        expect(s.repo.cursor, equals(b2.hlcTimestamp));
        expect(_api(s.client).syncError, isNull);
        expect(_api(s.client).syncErrorStream.value, isNull);
        expect(_api(s.client).isSyncHalted, isFalse);
        expect(s.client.stateSubject.value['g']?.text, equals('one'));

        // The live stream resumes.
        final b3 = _textOp('b3', 'g', 'three');
        s.server.deliver([b3]);
        await _waitFor(() => s.repo.cursor == b3.hlcTimestamp,
            'the live batch to be stored');
        s.client.dispose();

        // A restart sees the failed batch's ops and the later ones.
        expect(await _offlineTexts(s.repo, ['g', 'h']),
            equals({'g': 'three', 'h': 'two'}));
      });
    }

    test('halts after two re-fetches when storage keeps failing', () async {
      final s = await _setUp(baseFoldWindow: const Duration(minutes: 1));
      final loadsBefore = s.server.loadCount;
      final b1 = _textOp('b1', 'g', 'one');
      final b2 = _textOp('b2', 'h', 'two');
      s.repo
        ..failOpId = b1.id
        ..failuresLeft = _forever
        ..watched.add(b1);

      s.server.deliver([b1]);
      s.server.deliver([b2]);
      await _flush();
      expect(s.repo.leapfrogs, isEmpty,
          reason: 'a later batch moved the cursor past the failed one');
      expect(s.repo.cursor, equals(s.seedCursor));

      await _waitFor(
          () => _api(s.client).isSyncHalted == true, 'the client to halt');
      expect(s.server.loadCount - loadsBefore, equals(2));
      expect(s.repo.failures, equals(3));
      expect(s.repo.cursor, equals(s.seedCursor));
      expect(_storedIds(s.repo), equals(['s0']));

      // Later live batches neither move the cursor nor trigger reads.
      s.server.deliver([_textOp('b3', 'g', 'three')]);
      await _flush();
      expect(s.repo.cursor, equals(s.seedCursor));
      expect(s.server.loadCount - loadsBefore, equals(2));

      await expectLater(s.store.settled(),
          throwsA(predicate((e) => '$e'.contains('disk full'))));
      expect('${_api(s.client).syncError}', contains('disk full'));
      expect('${_api(s.client).syncErrorStream.value}', contains('disk full'));

      // The base fold keeps the unstored ops in memory.
      expect(await s.client.debugAdvanceBase(), isFalse);
      expect(s.client.stateSubject.value['g']?.text, equals('one'));
      expect(s.client.stateSubject.isClosed, isFalse);
      expect(s.repo.leapfrogs, isEmpty);
      s.client.dispose();
    });

    test('resumes on a manual retry once storage works again', () async {
      final s = await _setUp();
      final b1 = _textOp('b1', 'g', 'one');
      final b2 = _textOp('b2', 'h', 'two');
      s.repo
        ..failOpId = b1.id
        ..failuresLeft = _forever
        ..watched.add(b1);
      s.server.deliver([b1]);
      s.server.deliver([b2]);
      await _waitFor(
          () => _api(s.client).isSyncHalted == true, 'the client to halt');

      // A sync while halted is one clean pull, not a retry storm.
      final loadsBeforeSync = s.server.loadCount;
      await expectLater(s.client.sync(), throwsA(anything));
      expect(s.server.loadCount - loadsBeforeSync, equals(1));
      expect(_api(s.client).isSyncHalted, isTrue);

      s.repo.failuresLeft = 0;
      expect(await _api(s.client).retrySync(), isTrue);
      await s.store.settled();
      expect(_storedIds(s.repo), equals(['s0', 'b1', 'b2']));
      expect(s.repo.cursor, equals(b2.hlcTimestamp));
      expect(_api(s.client).syncError, isNull);
      expect(_api(s.client).isSyncHalted, isFalse);

      final b3 = _textOp('b3', 'g', 'three');
      s.server.deliver([b3]);
      await _waitFor(() => s.repo.cursor == b3.hlcTimestamp,
          'the live stream to resume');
      await s.client.sync();
      s.client.dispose();
      expect(s.repo.leapfrogs, isEmpty);

      expect(await _offlineTexts(s.repo, ['g', 'h']),
          equals({'g': 'three', 'h': 'two'}));
    });

    test('takes in a batch holding orphan and non-delta toggles', () async {
      final s = await _setUp();
      final delta = _textOp('b1', 'g', 'kept');
      final orphan =
          DisableOp(id: 't1', hlcTimestamp: _nextHlc(), opId: 'never-stored');
      final toggleOfToggle =
          EnableOp(id: 't2', hlcTimestamp: _nextHlc(), opId: 't1');
      final sibling = _textOp('b2', 'h', 'later');

      s.server.deliver([delta, orphan, toggleOfToggle, sibling]);
      await _waitFor(() => s.repo.cursor == sibling.hlcTimestamp,
          'the mixed batch to be stored');
      await s.store.settled();
      expect((s.store as dynamic).storageError, isNull);
      expect(_api(s.client).isSyncHalted, isFalse);
      s.client.dispose();

      expect(await _offlineTexts(s.repo, ['g', 'h']),
          equals({'g': 'kept', 'h': 'later'}));
    });

    test('disposes cleanly while a re-fetch is running', () async {
      final s = await _setUp();
      s.repo
        ..failOpId = 'b1'
        ..failuresLeft = _forever;
      final gate = Completer<void>();
      s.server.loadGate = gate.future;
      s.server.deliver([_textOp('b1', 'g', 'one')]);
      await _waitFor(() => _api(s.client).isRecoveringSync == true,
          'a re-fetch to start');

      s.client.dispose();
      gate.complete();
      await _flush();
      expect(_api(s.client).isRecoveringSync, isFalse);
      expect(_api(s.client).isSyncHalted, isFalse);
    });

    test('logs out cleanly while halted and while a re-fetch is running',
        () async {
      final s = await _setUp();
      s.repo
        ..failOpId = 'b1'
        ..failuresLeft = _forever;
      s.server.deliver([_textOp('b1', 'g', 'one')]);
      await _waitFor(
          () => _api(s.client).isSyncHalted == true, 'the client to halt');

      await s.client.logOut();
      expect(_api(s.client).isSyncHalted, isFalse);
      expect(_api(s.client).syncError, isNull);
      expect((s.store as dynamic).storageError, isNull);

      // The cleared store pulls everything again. Then fail on a new batch,
      // and log out while its re-fetch waits on the server.
      s.repo.failOpId = 'b2';
      await s.client.sync();
      expect(s.repo.stored, containsAll(['s0', 'b1']));
      final gate = Completer<void>();
      s.server.loadGate = gate.future;
      s.server.deliver([_textOp('b2', 'g', 'two')]);
      await _waitFor(() => _api(s.client).isRecoveringSync == true,
          'a re-fetch to start');
      await s.client.logOut();
      gate.complete();
      await _flush();
      expect(_api(s.client).isRecoveringSync, isFalse);
      expect(_api(s.client).isSyncHalted, isFalse);
      expect(_api(s.client).syncError, isNull);

      s.server.loadGate = null;
      s.repo.failuresLeft = 0;
      await s.client.sync();
      expect((s.store as dynamic).storageError, isNull);
      s.client.dispose();
    });
  });

  group('CachingLocalStore toggles without a delta target (glass_goals#496)',
      () {
    test('indexes the rest of a batch holding orphan and non-delta toggles',
        () async {
      final repo = MemorySyncRepository();
      final store = CachingLocalStore(repo: repo);
      final delta = _textOp('d1', 'g', 'kept');
      final orphan =
          DisableOp(id: 't1', hlcTimestamp: _nextHlc(), opId: 'never-stored');
      final toggleOfToggle =
          EnableOp(id: 't2', hlcTimestamp: _nextHlc(), opId: 't1');
      final sibling = _textOp('d2', 'g', 'later');

      await store.storeSyncedOps([delta, orphan, toggleOfToggle, sibling]);
      await store.settled();

      expect(repo.cursor, equals(sibling.hlcTimestamp));
      final restarted = CachingLocalStore(repo: repo);
      expect((await restarted.loadOpsForGoal('g')).map((op) => op.id),
          unorderedEquals(['d1', 'd2']));
    });
  });

  group('SyncClient poison op quarantine (glass_goals#496)', () {
    const poisonOrder = ['s0', 'p1', 'bad', 'p2', 'p3'];

    /// Halts on `bad`, which can never be stored, delivered between p1 and
    /// p2.
    Future<(_Setup, Op, Op, Op)> haltOnPoison() async {
      final s = await _setUp();
      final loadsBefore = s.server.loadCount;
      final p1 = _textOp('p1', 'g', 'one');
      final bad = _textOp('bad', 'h', 'poison');
      final p2 = _textOp('p2', 'k', 'two');
      s.repo
        ..failOpId = bad.id
        ..failuresLeft = _forever;
      s.server.deliver([p1, bad, p2]);
      await _waitFor(
          () => _api(s.client).isSyncHalted == true, 'the client to halt');
      // Never quarantines on its own.
      expect(s.server.loadCount - loadsBefore, equals(2));
      expect(_quarantinedIds(s.client), isEmpty);
      return (s, p1, bad, p2);
    }

    test('quarantines only the op that keeps failing, on request, and moves on',
        () async {
      final (s, _, bad, p2) = await haltOnPoison();

      final dynamic record =
          await _api(s.client).quarantineFailingOpAndResume();
      expect(record?.opId, equals(bad.id));
      expect(record?.hlcTimestamp, equals(bad.hlcTimestamp));
      expect('${record?.error}', contains('disk full'));
      expect((record?.rawOp as Map?)?[Op.ID_JSON_KEY], equals(bad.id));
      expect(_quarantinedIds(s.client), equals([bad.id]));
      await s.store.settled();
      expect(_storedIds(s.repo, poisonOrder), equals(['s0', 'p1', 'p2']));
      expect(s.repo.cursor, equals(p2.hlcTimestamp));
      expect(_api(s.client).syncError, isNull);
      expect(_api(s.client).isSyncHalted, isFalse);
      expect(s.client.stateSubject.value['h']?.text, isNull);

      // The live stream resumes.
      final p3 = _textOp('p3', 'g', 'three');
      s.server.deliver([p3]);
      await _waitFor(() => s.repo.cursor == p3.hlcTimestamp,
          'the live stream to resume');
      s.client.dispose();

      // A restart on the same store stays unblocked and keeps the record.
      final restarted = SyncClient(
          persistenceService: s.server,
          localStore: CachingLocalStore(repo: s.repo));
      await restarted.init();
      expect(_api(restarted).isSyncHalted, isFalse);
      expect(_quarantinedIds(restarted), equals([bad.id]));
      expect((await restarted.loadGoal('g'))?.text, equals('three'));
      expect((await restarted.loadGoal('k'))?.text, equals('two'));
      restarted.dispose();
    });

    test('quarantines at most one op when every op fails, then halts again',
        () async {
      final s = await _setUp();
      final p1 = _textOp('p1', 'g', 'one');
      final p2 = _textOp('p2', 'h', 'two');
      final p3 = _textOp('p3', 'k', 'three');
      s.repo.failAll = true;
      s.server.deliver([p1, p2, p3]);
      await _waitFor(
          () => _api(s.client).isSyncHalted == true, 'the client to halt');
      expect(s.repo.cursor, equals(s.seedCursor));

      final dynamic record =
          await _api(s.client).quarantineFailingOpAndResume();
      expect(record?.opId, equals(p1.id));
      expect(_quarantinedIds(s.client), equals([p1.id]));
      expect(_api(s.client).isSyncHalted, isTrue);
      expect('${_api(s.client).syncError}', contains('disk full'));
      expect(_storedIds(s.repo, ['s0', 'p1', 'p2', 'p3']), equals(['s0']));
      // Past the quarantined op only.
      expect(s.repo.cursor, equals(p1.hlcTimestamp));
      s.client.dispose();
    });

    test(
        'replays a quarantined op after clearQuarantinedOps once it can be '
        'stored', () async {
      final (s, _, bad, p2) = await haltOnPoison();
      final dynamic record =
          await _api(s.client).quarantineFailingOpAndResume();
      expect(record?.opId, equals(bad.id));

      s.repo.failuresLeft = 0;
      await _api(s.client).clearQuarantinedOps();
      expect(_quarantinedIds(s.client), isEmpty);
      await s.client.sync();
      await s.store.settled();
      expect(_storedIds(s.repo, poisonOrder),
          equals(['s0', 'p1', 'bad', 'p2']));
      expect(s.repo.cursor, equals(p2.hlcTimestamp));
      s.client.dispose();

      expect(await _offlineTexts(s.repo, ['g', 'h', 'k']),
          equals({'g': 'one', 'h': 'poison', 'k': 'two'}));
    });

    test("drops a quarantined op's goal from the goal indexes", () async {
      final (s, _, bad, _) = await haltOnPoison();
      // The poison op created a root goal named "poison" in memory.
      expect(s.client.getRootGoalIds(), contains('h'));
      expect(s.client.searchGoalsByName('poison'), equals(['h']));

      final dynamic record =
          await _api(s.client).quarantineFailingOpAndResume();
      expect(record?.opId, equals(bad.id));
      await s.store.settled();
      expect(s.store.getIndexGoalIds('rootGoals'), isNot(contains('h')));
      expect(s.client.getRootGoalIds(), isNot(contains('h')));
      expect(s.client.getRootGoalIds(), contains('k'));
      expect(s.client.searchGoalsByName('poison'), isEmpty);
      expect(s.client.searchGoalsByName('two'), equals(['k']));
      s.client.dispose();

      // A restart on the same store does not bring them back.
      final restarted = SyncClient(
          persistenceService: s.server,
          localStore: CachingLocalStore(repo: s.repo));
      await restarted.init();
      expect(restarted.getRootGoalIds(), isNot(contains('h')));
      expect(restarted.searchGoalsByName('poison'), isEmpty);
      expect(restarted.searchGoalsByName('two'), equals(['k']));
      restarted.dispose();
    });
  });

  group('SyncClient echo acknowledgement (glass_goals#496)', () {
    test('keeps an echoed own op unsynced and acked until its batch is stored',
        () async {
      final s = await _setUp();
      await s.client.modifyGoal(GoalDelta(id: 'm', text: 'mine'));
      // Pushed: the server holds it, and it stays unsynced and acked until
      // the echo is stored.
      final echo = s.store.getUnsyncedOps().single;
      expect(s.store.getAckedOpIds(), equals({echo.id}));

      // A later server op moves the cursor past the echo before it arrives.
      final later = DeltaOp(
          id: 'later',
          hlcTimestamp: HLC(
                  timestamp: HLC.unpack(echo.hlcTimestamp).timestamp + 1000,
                  count: 0,
                  node: 'server')
              .pack(),
          delta: GoalDelta(id: 'g', text: 'later'));
      s.server.deliver([later]);
      await _waitFor(() => s.repo.cursor == later.hlcTimestamp,
          'the later op to be stored');
      await s.store.settled();

      // The echo fails to store once; the re-fetch waits on the server.
      s.repo
        ..failOpId = echo.id
        ..failuresLeft = 1;
      final gate = Completer<void>();
      s.server.loadGate = gate.future;
      final loadsBefore = s.server.loadCount;
      s.server.publish([echo]);
      await _waitFor(
          () => s.server.loadCount > loadsBefore, 'a re-fetch to start');
      expect(s.repo.failures, equals(1));
      expect(s.repo.stored, isNot(contains(echo.id)));
      expect(s.store.getUnsyncedOps().map((op) => op.id), equals([echo.id]));
      expect(s.store.getAckedOpIds(), equals({echo.id}));

      // The re-fetch starts before the echo, stores it, and only then clears
      // it.
      gate.complete();
      await _waitFor(() => _api(s.client).isRecoveringSync == false,
          'recovery to end');
      await s.store.settled();
      expect(_api(s.client).isSyncHalted, isFalse);
      expect(s.repo.stored, contains(echo.id));
      expect(s.store.getUnsyncedOps(), isEmpty);
      expect(s.store.getAckedOpIds(), isEmpty);
      expect(s.repo.cursor, equals(later.hlcTimestamp));
      s.client.dispose();

      expect(await _offlineTexts(s.repo, ['m', 'g']),
          equals({'m': 'mine', 'g': 'later'}));
    });
  });
}
