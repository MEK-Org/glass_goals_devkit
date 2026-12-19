import 'dart:async';

import 'package:goals_core/sync.dart';
import 'package:goals_core/src/sync/history_scan.dart' show historyPages;
import 'package:hlc/hlc.dart';
import 'package:test/test.dart';

final start = DateTime.utc(2026, 12, 19, 12);
const window = Duration(seconds: 90);

DeltaOp edit(int seconds, {int count = 0}) {
  final id = '$seconds-$count';
  return DeltaOp(
      id: id,
      hlcTimestamp: HLC(
              timestamp: start.millisecondsSinceEpoch + seconds * 1000,
              count: count,
              node: 'peer')
          .pack(),
      delta: GoalDelta(id: id, text: 'title $id'));
}

class _History extends MemoryPersistenceService {
  final pokes = StreamController<PersistenceChange>.broadcast(sync: true);
  final reads = <String?>[];
  final starts = <String?>[];
  Future<void> Function()? afterRead;
  int pushes = 0;

  @override
  Stream<PersistenceChange> changes(String? after) {
    starts.add(after);
    return pokes.stream;
  }

  @override
  Future<void> save(Iterable<Op> ops) async {
    pushes++;
    await super.save(ops);
  }

  @override
  Future<LoadOpsResp> load({String? cursor, int? limit}) async {
    reads.add(cursor);
    if (reads.length > 30) throw StateError('pagination loop');
    final result = await super.load(cursor: cursor, limit: limit);
    final hook = afterRead;
    afterRead = null;
    await hook?.call();
    return result;
  }
}

class _Repo extends MemorySyncRepository {
  final stored = <String>[];
  final checkpoints = <String>[];
  int failures = 0;

  @override
  Future<void> storeSyncedOps(Iterable<Op> ops) async {
    if (failures > 0) {
      failures--;
      throw StateError('disk failure');
    }
    stored.addAll(ops.map((op) => op.id));
    await super.storeSyncedOps(ops);
  }

  @override
  Future<void> commitCursor(String value) async {
    checkpoints.add(value);
    await super.commitCursor(value);
  }
}

void main() {
  late _History server;
  late _Repo repo;
  late SyncClient client;
  late DateTime now;
  final fence = historyBoundary(start, window);
  SyncClient create() => SyncClient(
      persistenceService: server,
      localStore: CachingLocalStore(repo: repo),
      pageSize: 2,
      clock: () => now);

  setUp(() {
    now = start;
    server = _History();
    repo = _Repo();
    client = create();
  });
  tearDown(() async {
    client.dispose();
    await server.pokes.close();
  });

  test('a legacy checkpoint ahead of an acknowledged op still replays it',
      () async {
    final missing = edit(-300);
    server.ops = [missing, edit(-200)];
    repo.cursor = edit(-200).hlcTimestamp;
    await repo.setUnsyncedOps([missing]);
    await repo.setAckedOpIds({missing.id});
    await client.init();
    expect(server.reads.first!.compareTo(missing.hlcTimestamp), lessThan(0));
    expect(repo.stored, contains(missing.id));
    expect(client.numUnsyncedOps, 0);
    expect(server.pushes, 0);
  });

  test('memory saves retain earlier pages and replay by document HLC',
      () async {
    final memory = MemoryPersistenceService();
    await memory.save([edit(-3)]);
    await memory.save([edit(-5), edit(-3), edit(-1)]);
    final pages =
        await historyPages(memory, start: start, pageSize: 2).toList();
    expect(pages.expand((page) => page.ops).map((op) => op.id),
        [edit(-5).id, edit(-3).id, edit(-1).id]);
    expect(await memory.count(cursor: edit(-3).hlcTimestamp), 2);
  });

  test('initial download stores recent edits beyond its checkpoint', () async {
    final store = client.localStore;
    await store.init();
    final recent = DeltaOp(
        id: 'fresh',
        hlcTimestamp: HLC.now('peer').pack(),
        delta: GoalDelta(id: 'goal', text: 'recent'));
    server.ops = [recent];
    final before = DateTime.now();
    await InitialOpFetcher(persistenceService: server, localStore: store)
        .doInitialFetch();
    expect(repo.stored, [recent.id]);
    expect(repo.checkpoints.single.compareTo(historyBoundary(before, window)),
        greaterThanOrEqualTo(0));
    expect(store.cursor!.compareTo(historyBoundary(DateTime.now(), window)),
        lessThanOrEqualTo(0));
  });

  test(
      'a slow scan retains its original fence and a restart catches a late insert',
      () async {
    server.ops = [edit(-60), edit(-30), edit(-10), edit(-1)];
    server.afterRead = () async {
      // Accepted behind page one while the operation is still young.
      server.ops.insert(1, edit(-45));
      now = start.add(const Duration(minutes: 5));
    };
    await client.init();
    expect(server.reads, [null, edit(-30).hlcTimestamp, edit(-1).hlcTimestamp]);
    expect(repo.checkpoints, [fence]);
    expect(server.starts, [fence]);
    expect(repo.stored, isNot(contains(edit(-45).id)));
    client.dispose();
    client = create();
    await client.init();
    expect(server.reads[3], fence);
    expect((await repo.loadAllSyncedOps()).length, 5);
    expect(repo.cursor, edit(-1).hlcTimestamp);
    expect((await client.loadGoal(edit(-45).id))?.text, edit(-45).delta.text);
  });

  test(
      'an old cursor is exact; recent documents age into coverage without a rewrite',
      () async {
    repo.cursor = edit(-300).hlcTimestamp;
    server.ops = [
      edit(-95),
      edit(-91),
      edit(-90),
      edit(-90, count: 1),
      edit(-5)
    ];
    await client.init();
    expect(server.reads, [
      edit(-300).hlcTimestamp,
      edit(-91).hlcTimestamp,
      edit(-90, count: 1).hlcTimestamp
    ]);
    expect(repo.checkpoints, [edit(-91).hlcTimestamp, fence]);
    now = start.add(const Duration(minutes: 2));
    await client.sync();
    expect(server.reads[3], fence);
    expect(repo.cursor, edit(-5).hlcTimestamp);
    expect(repo.stored, server.ops.map((op) => op.id));
  });

  test('legacy recent cursor is rewound before the first read', () async {
    repo.cursor = edit(-1).hlcTimestamp;
    server.ops = [edit(-27), edit(-1)];
    await client.init();
    expect(server.reads.first, fence);
    expect(repo.cursor, fence);
    expect(repo.stored, contains(edit(-27).id));
  });

  test('pokes coalesce during a read, fetch the late op, and never push',
      () async {
    await client.init();
    await repo.setUnsyncedOps([edit(-3)]);
    server.ops = [edit(-5)];
    server.afterRead = () async {
      server.ops.insert(0, edit(-20));
      for (var i = 0; i < 50; i++) {
        server.pokes.add(PersistenceChange.documents);
      }
    };
    server.pokes.add(PersistenceChange.documents);
    await client.syncFuture;
    await client.syncFuture;
    expect(server.reads, [null, null, fence, edit(-5).hlcTimestamp]);
    expect(repo.stored, [edit(-5).id, edit(-20).id]);
    expect(server.pushes, 0);
    expect(client.numUnsyncedOps, 1);
    expect(repo.cursor, fence);
  });

  test('a server confirmation upgrades a queued pull to one sync', () async {
    await client.init();
    await repo.setUnsyncedOps([edit(-3)]);
    server.pokes
      ..add(PersistenceChange.documents)
      ..add(PersistenceChange.serverConfirmed)
      ..add(PersistenceChange.documents);
    await client.syncFuture;
    expect(server.reads, hasLength(2));
    expect(server.pushes, 1);
  });

  test('retry starts a fresh scan and accepts a reordered page', () async {
    await client.init();
    server.ops = [edit(-20), edit(-10)];
    server.afterRead = () async => server.ops.insert(0, edit(-30));
    repo.failures = 1;
    server.pokes.add(PersistenceChange.documents);
    await client.syncFuture;
    expect(server.reads, [null, null, null, edit(-20).hlcTimestamp]);
    expect(repo.stored, server.ops.map((op) => op.id));
    expect(client.pullPaused, isFalse);
    expect(repo.cursor, fence);
  });

  test(
      'failure blocks further pokes and explicit recovery resumes from the safe prefix',
      () async {
    await client.init();
    final error = Completer<Object>();
    client.stateSubject.listen((_) {}, onError: error.complete);
    server.ops = [edit(-20), edit(-10)];
    repo.failures = 2;
    server.pokes.add(PersistenceChange.documents);
    expect(await error.future, isA<StateError>());
    server.ops.insert(1, edit(-15));
    server.pokes.add(PersistenceChange.serverConfirmed);
    await client.syncFuture;
    expect(repo.cursor, isNull);
    expect(server.reads.length, 3);
    await client.sync();
    expect(repo.cursor, fence);
    expect(repo.stored, unorderedEquals(server.ops.map((op) => op.id)));
  });

  test('4000 recent ops followed by another page use the exact last document',
      () async {
    server.ops = List.generate(4001, (i) => edit(-10, count: i));
    final pages = await historyPages(server, start: start).toList();
    expect(server.reads, [null, server.ops[3999].hlcTimestamp]);
    expect(pages.map((page) => page.ops.length), [4000, 1]);
    expect(pages.map((page) => page.checkpoint), [fence, fence]);
  });

  test('a non-advancing page is rejected before it reaches disk', () async {
    server.ops = [edit(-10), edit(-10)];
    await expectLater(client.init(), throwsStateError);
    expect(repo.stored, isEmpty);
    expect(repo.cursor, isNull);
  });
}
