// glass_goals#496: a remote op the persistence service cannot decode halts
// the client like an op the store cannot store. The user can quarantine it;
// the service is then told to leave it out.
import 'dart:async';

import 'package:collection/collection.dart';
import 'package:goals_core/sync.dart';
import 'package:hlc/hlc.dart';
import 'package:test/test.dart';

final _t0 = DateTime.utc(2026, 1, 1);
var _opCount = 0;

DeltaOp _textOp(String id, String goalId, String text) => DeltaOp(
    id: id,
    hlcTimestamp: HLC(
            timestamp: _t0.millisecondsSinceEpoch + (++_opCount) * 1000,
            count: 0,
            node: 'server')
        .pack(),
    delta: GoalDelta(id: goalId, text: text));

/// A server holding one op it cannot decode until the client skips it.
class _DecodingServer
    implements PersistenceService, QuarantineAwarePersistenceService {
  final List<Op> history;
  final Op badOp;
  final _controller = StreamController<(Iterable<Op>, String)>.broadcast();
  Set<String> skipped = {};
  int loadCount = 0;

  /// Whether [badOp] is on the server yet; see [breakStream].
  bool badVisible;

  _DecodingServer(this.history, this.badOp, {bool live = false})
      : badVisible = !live;

  /// Makes a `live` server's bad op, and [later] ops, readable, and fails
  /// the live stream on the bad op the way a listener that cannot decode it
  /// would.
  void breakStream([List<Op> later = const []]) {
    badVisible = true;
    history.addAll(later);
    _controller.addError(OpDecodeException(badOp.id, badOp.hlcTimestamp,
        cause: const FormatException('unreadable doc')));
  }

  @override
  void setQuarantinedOpIds(Set<String> opIds) {
    skipped = Set.of(opIds);
  }

  @override
  Future<void> save(Iterable<Op> ops) async {
    history.addAll(ops);
  }

  @override
  Future<LoadOpsResp> load({String? cursor, int? limit}) async {
    loadCount++;
    final ops = [...history, if (badVisible) badOp]
        .where((op) => cursor == null || op.hlcTimestamp.compareTo(cursor) > 0)
        .sorted((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp))
        .take(limit ?? 1 << 30)
        .toList();
    final respCursor = ops.isEmpty ? cursor : ops.last.hlcTimestamp;
    if (ops.any((op) => op.id == badOp.id)) {
      if (!skipped.contains(badOp.id)) {
        throw OpDecodeException(badOp.id, badOp.hlcTimestamp,
            cause: const FormatException('unreadable doc'));
      }
      ops.removeWhere((op) => op.id == badOp.id);
    }
    return LoadOpsResp(ops: ops, cursor: respCursor);
  }

  @override
  Future<String?> loadString(String entryId) async => null;

  @override
  Future<int> count({String? cursor}) async => history.length;

  @override
  Stream<(Iterable<Op>, String)> stream(String? cursor) => _controller.stream;
}

class _RecordingRepository extends MemorySyncRepository {
  final stored = <String>[];

  @override
  Future<void> storeSyncedOps(Iterable<Op> ops) async {
    await super.storeSyncedOps(ops);
    stored.addAll(ops.map((op) => op.id));
  }
}

Future<void> _waitFor(bool Function() condition, String what) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('Timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

void main() {
  test('quarantines an op the server cannot decode (glass_goals#496)',
      () async {
    final s0 = _textOp('s0', 'g', 'zero');
    final p1 = _textOp('p1', 'g', 'one');
    final bad = _textOp('bad', 'h', 'unreadable');
    final p2 = _textOp('p2', 'k', 'two');
    final server = _DecodingServer([s0, p1, p2], bad);
    final repo = _RecordingRepository();
    final store = CachingLocalStore(repo: repo);
    final client = SyncClient(persistenceService: server, localStore: store);
    await client.init();
    await _waitFor(() => client.isSyncHalted, 'the client to halt');
    // The first pull and two re-fetches, then nothing.
    expect(server.loadCount, equals(3));
    expect(client.syncError, isA<OpDecodeException>());
    expect(client.quarantinedOps, isEmpty);

    final record = await client.quarantineFailingOpAndResume();
    expect(record?.opId, equals(bad.id));
    expect(record?.hlcTimestamp, equals(bad.hlcTimestamp));
    expect(server.skipped, equals({bad.id}));
    await store.settled();
    expect(repo.stored.toSet(), equals({'s0', 'p1', 'p2'}));
    expect(repo.cursor, equals(p2.hlcTimestamp));
    expect(client.isSyncHalted, isFalse);
    expect(client.syncError, isNull);
    expect(client.quarantinedOpsStream.value.map((r) => r.opId),
        equals([bad.id]));
    client.dispose();

    // A restart tells the server what to skip before it pulls.
    server.skipped = {};
    final restarted = SyncClient(
        persistenceService: server, localStore: CachingLocalStore(repo: repo));
    await restarted.init();
    expect(server.skipped, equals({bad.id}));
    expect(restarted.isSyncHalted, isFalse);
    expect(restarted.quarantinedOps.map((r) => r.opId), equals([bad.id]));
    restarted.dispose();
  });
  group('live stream (glass_goals#496)', () {
    /// A client synced to s0 and p1 whose server cannot decode `bad` later.
    Future<(_DecodingServer, _RecordingRepository, CachingLocalStore,
        SyncClient, Op, Op)> liveSetUp() async {
      final s0 = _textOp('s0', 'g', 'zero');
      final p1 = _textOp('p1', 'g', 'one');
      final bad = _textOp('bad', 'h', 'unreadable');
      final server = _DecodingServer([s0, p1], bad, live: true);
      final repo = _RecordingRepository();
      final store = CachingLocalStore(repo: repo);
      final client = SyncClient(persistenceService: server, localStore: store);
      await client.init();
      await store.settled();
      expect(repo.cursor, equals(p1.hlcTimestamp));
      expect(server.loadCount, equals(1));
      return (server, repo, store, client, p1, bad);
    }

    test('recovers from an op the live stream cannot decode', () async {
      final (server, repo, store, client, p1, bad) = await liveSetUp();
      final p2 = _textOp('p2', 'k', 'two');

      server.breakStream([p2]);
      // Two re-fetches from the cursor, then a halt the user can act on.
      await _waitFor(() => client.isSyncHalted, 'the client to halt');
      expect(server.loadCount, equals(3));
      expect(client.syncError, isA<OpDecodeException>());
      expect(repo.cursor, equals(p1.hlcTimestamp));

      final record = await client.quarantineFailingOpAndResume();
      expect(record?.opId, equals(bad.id));
      await store.settled();
      expect(repo.stored.toSet(), equals({'s0', 'p1', 'p2'}));
      expect(repo.cursor, equals(p2.hlcTimestamp));
      expect(client.isSyncHalted, isFalse);
      expect(client.stateSubject.value['k']?.text, equals('two'));
      client.dispose();
    });

    test('moves the cursor past an undecodable last op, and back on clear',
        () async {
      final (server, repo, store, client, p1, bad) = await liveSetUp();

      server.breakStream();
      await _waitFor(() => client.isSyncHalted, 'the client to halt');
      final record = await client.quarantineFailingOpAndResume();
      expect(record?.opId, equals(bad.id));
      expect(record?.resumeCursor, equals(p1.hlcTimestamp));
      await store.settled();
      // Nothing after the bad op is stored, yet the cursor moves past it.
      expect(repo.stored.toSet(), equals({'s0', 'p1'}));
      expect(repo.cursor, equals(bad.hlcTimestamp));
      expect(client.isSyncHalted, isFalse);

      await client.clearQuarantinedOps();
      expect(client.quarantinedOps, isEmpty);
      expect(repo.cursor, equals(p1.hlcTimestamp));
      client.dispose();
    });
  });
}
