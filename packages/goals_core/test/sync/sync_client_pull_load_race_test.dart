import 'dart:async';

import 'package:goals_core/model.dart';
import 'package:goals_core/sync.dart';
import 'package:test/test.dart';

// MEK-Org/glass_goals_devkit#70: a pull used to put its ops straight into
// the base and only then hand them to the store, which indexed them later.
// A goal read from the store in between came back without them, and nothing
// else in memory still held them (they were not working ops, and receiving
// them cleared them from the unsynced ops). A load that installed such a
// read dropped the pulled edit for the rest of the session.
//
// The pull now stores its ops, and waits for that, before memory changes.
// These tests pin the orderings that used to lose the edit.

String _h(int t) => '${'$t'.padLeft(15, '0')}:00000:srv';

Op _text(String i, int t, String goalId, String text) => Op.fromJsonMap({
      'h': _h(t),
      'i': i,
      'v': 6,
      't': 'd',
      'd': {'i': goalId, 't': text},
    });

Op _addParent(String i, int t, String goalId, String parentId) =>
    Op.fromJsonMap({
      'h': _h(t),
      'i': i,
      'v': 6,
      't': 'd',
      'd': {
        'i': goalId,
        'lE': {'t': 'aP', 'i': 'e-$i', 'cT': t, 'pI': parentId},
      },
    });

final _history = [
  _text('a1', 1000, 'alpha', 'Alpha'),
  _text('c1', 1001, 'child', 'Child'),
  _addParent('cp', 1002, 'child', 'alpha'),
  _text('o1', 1003, 'other', 'Other'),
];

/// The edits a reloaded session pulls: newer than the store's cursor.
final _childEdit = _text('c2', 2000, 'child', 'Child edited');
final _alphaEdit = _text('a2', 2001, 'alpha', 'Alpha edited');

/// Lets stream deliveries settle. The caching store batches repo reads on a
/// 10ms timer, so wait past it.
Future<void> _pump(MemoryPersistenceService persistence) async {
  for (var i = 0; i < 3; i++) {
    await persistence.settled;
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
}

/// Stores [_history] through a producer session, so it sits before the
/// cursor, then puts the two edits on the server only.
Future<MemoryPersistenceService> _seed(MemoryLocalStore store) async {
  final persistence = MemoryPersistenceService();
  await persistence.save(_history);
  await _pump(persistence);
  final producer =
      SyncClient(persistenceService: persistence, localStore: store);
  await producer.init();
  await _pump(persistence);
  producer.dispose();
  expect(store.cursor, _h(1003));

  await persistence.save([_childEdit, _alphaEdit]);
  await _pump(persistence);
  return persistence;
}

/// Starts [callers] loads of [raceGoalId] from inside the pull's own load of
/// it, as a view restoring its goals does while init is still pulling. Their
/// store reads finish once the pull has installed its ops and handed them to
/// the store, before the store has indexed them.
class _RacingLocalStore extends MemoryLocalStore {
  _RacingLocalStore({this.raceGoalId = 'child', this.callers = 1});

  final String raceGoalId;
  final int callers;
  SyncClient? client;
  final List<Future<Goal?>> concurrentLoads = [];
  int raceReads = 0;
  final List<void Function()> _releases = [];

  @override
  Future<Iterable<Op>> loadOpsForGoal(String goalId) {
    final ops = super.loadOpsForGoal(goalId);
    if (goalId != raceGoalId || client == null) return ops;
    raceReads++;
    if (raceReads == 1) {
      for (var i = 0; i < callers; i++) {
        concurrentLoads.add(client!.loadGoal(goalId));
      }
      return ops;
    }
    if (raceReads > 1 + callers) return ops;
    final completer = Completer<Iterable<Op>>();
    ops.then((loaded) {
      void release() {
        if (!completer.isCompleted) completer.complete(loaded);
      }

      _releases.add(release);
      // Never hold longer than this, so a client that waits on a held read
      // fails its expectations instead of hanging.
      Timer(const Duration(milliseconds: 500), release);
    });
    return completer.future;
  }

  @override
  Future<void> storeSyncedOps(Iterable<Op> ops) {
    final releases = [..._releases];
    _releases.clear();
    final stored = super.storeSyncedOps(ops);
    for (final release in releases) {
      release();
    }
    return stored;
  }
}

/// Holds every op batch the client stores until [open]s, so a test can act
/// while a pull is waiting for the store.
class _GatedStorageLocalStore extends MemoryLocalStore {
  Completer<void>? gate;
  void Function()? onHeld;

  void open() {
    final held = gate;
    gate = null;
    held?.complete();
  }

  @override
  Future<void> storeSyncedOps(Iterable<Op> ops) async {
    final held = gate;
    if (held != null) {
      cacheOps(ops);
      final callback = onHeld;
      onHeld = null;
      callback?.call();
      await held.future;
    }
    return super.storeSyncedOps(ops);
  }

  @override
  Future<void> settled() async {
    final held = gate;
    if (held != null) await held.future;
    return super.settled();
  }
}

Future<void> _expectEdited(SyncClient client) async {
  expect(client.stateSubject.value['child']?.text, 'Child edited');
  expect(client.stateSubject.value['alpha']?.text, 'Alpha edited');
  expect((await client.loadGoal('child'))?.text, 'Child edited');
  expect((await client.loadGoal('alpha'))?.text, 'Alpha edited');
  expect(client.stateSubject.value['child']?.superGoalIds, ['alpha']);
}

void main() {
  group('SyncClient — a goal load racing a pull that installs the base (#70)',
      () {
    test(
        'fast reload: pulled echoes of unsynced edits survive a concurrent '
        'load of the edited child', () async {
      final store = _RacingLocalStore();
      final persistence = await _seed(store);
      // The previous session pushed both edits but closed before their
      // echoes came back, so the store still lists them as unsynced.
      await store.setUnsyncedOps([_childEdit, _alphaEdit]);

      final client = SyncClient(
        persistenceService: persistence,
        localStore: store,
        baseFoldWindow: Duration.zero,
      );
      store.client = client;
      await client.init();
      final concurrent = await Future.wait(store.concurrentLoads);
      await _pump(persistence);

      expect(store.raceReads, greaterThanOrEqualTo(1));
      expect(store.getUnsyncedOps(), isEmpty);
      expect(concurrent.map((goal) => goal?.text), ['Child edited']);
      await _expectEdited(client);

      // Folding the working ops into the base keeps the edit.
      await client.debugAdvanceBase();
      await _expectEdited(client);
      client.dispose();
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('remote-only: a pulled edit survives a concurrent load of its goal',
        () async {
      final store = _RacingLocalStore();
      final persistence = await _seed(store);
      expect(store.getUnsyncedOps(), isEmpty);

      final client = SyncClient(
        persistenceService: persistence,
        localStore: store,
        baseFoldWindow: Duration.zero,
      );
      store.client = client;
      await client.init();
      final concurrent = await Future.wait(store.concurrentLoads);
      await _pump(persistence);

      expect(concurrent.map((goal) => goal?.text), ['Child edited']);
      await _expectEdited(client);

      await client.debugAdvanceBase();
      await _expectEdited(client);
      client.dispose();
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('several concurrent loads of the pulled goal all keep the edit',
        () async {
      final store = _RacingLocalStore(callers: 3);
      final persistence = await _seed(store);

      final client =
          SyncClient(persistenceService: persistence, localStore: store);
      store.client = client;
      await client.init();
      final concurrent = await Future.wait(store.concurrentLoads);
      await _pump(persistence);

      expect(concurrent.map((goal) => goal?.text),
          ['Child edited', 'Child edited', 'Child edited']);
      await _expectEdited(client);
      client.dispose();
    }, timeout: const Timeout(Duration(seconds: 30)));

    test(
        'goals loaded and evicted while the store is still saving a pull show '
        'the edit once it is saved', () async {
      final store = _GatedStorageLocalStore();
      final persistence = await _seed(store);

      final client = SyncClient(
        persistenceService: persistence,
        localStore: store,
        residentSoftCap: 2,
        baseFoldWindow: Duration.zero,
      );
      final reloads = <Future<Goal?>>[];
      final acted = Completer<void>();
      store.gate = Completer<void>();
      store.onHeld = () {
        // The pull is waiting for the store, so memory does not show its
        // edits yet. Loading three goals under a cap of two loads, evicts
        // and reloads them from the store in the meantime.
        unawaited(() async {
          final other = client.loadGoal('other');
          await Future<void>.delayed(const Duration(milliseconds: 60));
          reloads
            ..add(client.loadGoal('child'))
            ..add(client.loadGoal('alpha'))
            ..add(other);
          await Future<void>.delayed(const Duration(milliseconds: 150));
          store.open();
          acted.complete();
        }());
      };

      await client.init();
      await acted.future;
      final reloaded = await Future.wait(reloads);
      await _pump(persistence);

      // Loads that finished before the save show what the device had.
      expect(reloaded.map((goal) => goal?.text), ['Child', 'Alpha', 'Other']);
      expect(client.stateSubject.value['child']?.text, 'Child edited');
      expect(client.stateSubject.value['alpha']?.text, 'Alpha edited');
      expect((await client.loadGoal('child'))?.text, 'Child edited');
      expect((await client.loadGoal('alpha'))?.text, 'Alpha edited');

      await client.debugAdvanceBase();
      expect((await client.loadGoal('child'))?.text, 'Child edited');
      expect((await client.loadGoal('alpha'))?.text, 'Alpha edited');
      client.dispose();
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
