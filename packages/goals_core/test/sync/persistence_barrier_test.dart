import 'dart:async';

import 'package:goals_core/sync.dart';
import 'package:hlc/hlc.dart';
import 'package:test/test.dart';

import 'sync_client_server_receipt_test.dart' show DelayedEchoServer;

DeltaOp _op(int n) => DeltaOp(
      id: 'op$n',
      hlcTimestamp:
          HLC(timestamp: 1700000000000 + n, count: 0, node: 'peer').pack(),
      delta: GoalDelta(id: 'g$n', text: 'title$n'),
    );

class _Repo extends MemorySyncRepository {
  String? fail;
  final writes = <String>[];
  final committing = Completer<void>();
  Completer<void>? gate;

  void check(String stage) {
    if (fail == stage) throw StateError(stage);
  }

  @override
  Future<void> storeStrings(Map<String, String> values) async {
    check('strings');
    await super.storeStrings(values);
  }

  @override
  Future<void> storeSyncedOps(Iterable<Op> ops) async {
    writes.addAll(ops.map((o) => o.id));
    check('ops');
    await super.storeSyncedOps(ops);
  }

  @override
  Future<void> storeGoalIndexEntries(
      Map<String, Map<String, dynamic>> entries) async {
    check('goal index');
    await super.storeGoalIndexEntries(entries);
  }

  @override
  Future<void> setIndexGoalIds(String key, Set<String> goalIds) async {
    check(key);
    await super.setIndexGoalIds(key, goalIds);
  }

  @override
  Future<void> setSearchIndex(String indexKey, String indexData) async {
    check('search');
    await super.setSearchIndex(indexKey, indexData);
  }

  @override
  Future<void> commitCursor(String value) async {
    if (!committing.isCompleted) committing.complete();
    await gate?.future;
    check('cursor');
    await super.commitCursor(value);
  }
}

Future<Op> _waitForCommitted(DelayedEchoServer server) async {
  for (var i = 0; i < 50 && server.committed.isEmpty; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  return server.committed.single;
}

void main() {
  for (final stage in [
    'strings',
    'ops',
    'goal index',
    'rootGoals',
    'statusGoals',
    'search',
    'cursor'
  ]) {
    test('failed $stage keeps pending echo and cursor until replay', () async {
      final repo = _Repo();
      final store = CachingLocalStore(repo: repo);
      final server = DelayedEchoServer();
      final client = SyncClient(localStore: store, persistenceService: server);
      addTearDown(client.dispose);
      await client.init();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'local'));
      final echo = await _waitForCommitted(server);
      repo.fail = stage;
      await expectLater(client.sync(), throwsStateError);
      expect(repo.cursor, isNull);
      expect(repo.getUnsyncedOps().single.id, echo.id);
      expect(repo.getAckedOpIds(), {echo.id});
      repo.fail = null;
      await client.sync();
      expect(repo.cursor, echo.hlcTimestamp);
      expect(repo.getUnsyncedOps(), isEmpty);
      expect(repo.getAckedOpIds(), isEmpty);
      expect((await repo.loadGoalIndexEntry('g'))!['opIds'], [echo.id]);
      expect(server.saveCounts[echo.id], 1);
    });
  }

  test('a queued write cannot jump a failed batch', () async {
    final repo = _Repo()..fail = 'ops';
    final store = CachingLocalStore(repo: repo);
    await store.init();
    await Future.wait([
      expectLater(store.storeSyncedOps([_op(1)]), throwsStateError),
      expectLater(store.storeSyncedOps([_op(2)]), throwsStateError),
    ]);
    expect(repo.cursor, isNull);
    expect(repo.writes, ['op1']);
    await expectLater(store.commitCursor(_op(2).hlcTimestamp), throwsStateError);
    repo.fail = null;
    await store.storeSyncedOps([_op(1)]);
    await store.storeSyncedOps([_op(2)]);
    expect(repo.cursor, _op(2).hlcTimestamp);
  });

  test('pending echo and a later delivery wait for the cursor write', () async {
    final repo = _Repo()..gate = Completer<void>();
    final server = DelayedEchoServer();
    final client = SyncClient(
        localStore: CachingLocalStore(repo: repo), persistenceService: server);
    addTearDown(client.dispose);
    await client.init();
    await client.modifyGoal(GoalDelta(id: 'g', text: 'one'));
    final echo = await _waitForCommitted(server);
    await server.releaseEchoes();
    await repo.committing.future;
    await server.deliver([_op(2)]);
    expect(repo.writes, [echo.id]);
    expect(repo.getUnsyncedOps().single.id, echo.id);
    expect(repo.cursor, isNull);
    repo.gate!.complete();
    await client.sync();
    expect(repo.getUnsyncedOps(), isEmpty);
    expect(repo.cursor, echo.hlcTimestamp);
  });

  test('a failed listener holds later batches until explicit sync', () async {
    final repo = _Repo();
    final server = DelayedEchoServer();
    final client = SyncClient(
        localStore: CachingLocalStore(repo: repo), persistenceService: server);
    addTearDown(client.dispose);
    await client.init();
    await server.deliver([_op(1)]);
    await client.syncFuture;
    repo.fail = 'ops';
    final failure = Completer<Object>();
    final subscription =
        client.stateSubject.listen((_) {}, onError: failure.complete);
    addTearDown(subscription.cancel);
    await server.deliver([_op(2)]);
    expect(await failure.future, isA<StateError>());
    await server.deliver([_op(3)]);
    expect(repo.cursor, _op(1).hlcTimestamp);
    expect(repo.writes, ['op1', 'op2']);
    await expectLater(client.sync(), throwsStateError);
    expect(repo.cursor, _op(1).hlcTimestamp);
    expect(repo.writes, ['op1', 'op2', 'op2']);
    repo.fail = null;
    await client.sync();
    expect(repo.cursor, _op(3).hlcTimestamp);
    expect((await repo.loadAllSyncedOps()).map((op) => op.id),
        unorderedEquals(['op1', 'op2', 'op3']));
  });

  test('initial download does not commit before final search index', () async {
    final repo = _Repo()..fail = 'search';
    final store = CachingLocalStore(repo: repo);
    await store.init();
    final server = DelayedEchoServer()..committed.add(_op(1));
    Future<void> download() =>
        InitialOpFetcher(localStore: store, persistenceService: server)
            .doInitialFetch();
    await expectLater(download(), throwsStateError);
    expect(repo.cursor, isNull);
    repo.fail = null;
    await download();
    expect(repo.cursor, _op(1).hlcTimestamp);
  });

  test('a failed remote write leaves memory and cursor unchanged until replay',
      () async {
    final repo = _Repo();
    final server = DelayedEchoServer();
    final client = SyncClient(
        localStore: CachingLocalStore(repo: repo), persistenceService: server);
    addTearDown(client.dispose);
    await client.init();
    await server.deliver([_op(1)]);
    await client.syncFuture;
    expect(client.stateSubject.value['g1']?.text, 'title1');

    repo.fail = 'ops';
    final failure = Completer<Object>();
    final sub = client.stateSubject.listen((_) {}, onError: failure.complete);
    addTearDown(sub.cancel);
    await server.deliver([
      DeltaOp(
        id: 'op-rename',
        hlcTimestamp: HLC(timestamp: 1700000000010, count: 0, node: 'peer').pack(),
        delta: GoalDelta(id: 'g1', text: 'failed-rename'),
      ),
    ]);
    expect(await failure.future, isA<StateError>());
    expect(repo.cursor, _op(1).hlcTimestamp);
    expect(client.stateSubject.value['g1']?.text, 'title1');

    // A local edit on another goal must not fold the failed remote op into memory.
    await client.modifyGoal(GoalDelta(id: 'other', text: 'local'));
    expect(client.stateSubject.value['other']?.text, 'local');
    expect(client.stateSubject.value['g1']?.text, 'title1');

    repo.fail = null;
    await client.sync();
    expect(client.stateSubject.value['g1']?.text, 'failed-rename');
    expect((await repo.loadGoalIndexEntry('g1'))!['opIds'],
        contains('op-rename'));
  });
}
