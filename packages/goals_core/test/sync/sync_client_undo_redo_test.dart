// Regressions for glass_goals_devkit#38: an op restored by an EnableOp must
// keep its own id, so a later DisableOp of that op (the next undo) finds it.
// The TypeScript suite (goals-core/src/sync-client.undo-redo.test.ts) covers
// the same cases against the TypeScript SyncClient; the shared
// `reenabled_op_identity` parity scenario covers remote Enable/Disable order.
import 'dart:async';

import 'package:goals_core/sync.dart';
import 'package:hlc/hlc.dart';
import 'package:test/test.dart';

Future<SyncClient> _freshClient() async {
  final client = SyncClient();
  await client.init();
  return client;
}

String? _text(SyncClient client, String goalId) =>
    client.stateSubject.value[goalId]?.text;

List<String?> _notes(SyncClient client, String goalId) => [
      for (final entry
          in client.stateSubject.value[goalId]?.log ?? const <GoalLogEntry>[])
        if (entry is NoteLogEntry) entry.text
    ];

/// A server double that keeps every op it was ever sent, so a peer that
/// pulls later still finds ops from earlier saves.
class _HistoryPersistence extends MemoryPersistenceService {
  final Map<String, Op> history = {};

  @override
  Future<void> save(Iterable<Op> ops) {
    for (final op in ops) {
      history[op.id] = op;
    }
    return super.save(ops);
  }
}

/// A peer's view of [_HistoryPersistence] with its live listener paused: it
/// only sees ops when it pulls, or when a test [deliver]s them.
class _QuietPeerPersistence extends MemoryPersistenceService {
  final _HistoryPersistence server;
  _QuietPeerPersistence(this.server);

  final _watch = StreamController<(Iterable<Op>, String)>.broadcast();

  /// Delivers [ops] through the peer's live listener, as a watch would.
  void deliver(List<Op> ops) => _watch.add((ops, ops.last.hlcTimestamp));

  @override
  Future<LoadOpsResp> load({String? cursor, int? limit}) {
    ops = server.history.values.toList()
      ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
    return super.load(cursor: cursor, limit: limit);
  }

  @override
  Future<String?> loadString(String entryId) => server.loadString(entryId);

  @override
  Future<void> save(Iterable<Op> ops) => server.save(ops);

  @override
  Stream<(Iterable<Op>, String)> stream(_) => _watch.stream;
}

void main() {
  group('SyncClient undo/redo keeps op identity (#38)', () {
    test('undo after redo restores the earlier value', () async {
      final client = await _freshClient();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Original'));
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Changed'));

      await client.undo();
      expect(_text(client, 'g'), 'Original');
      await client.redo();
      expect(_text(client, 'g'), 'Changed');
      await client.undo();
      expect(_text(client, 'g'), 'Original');
    });

    test('survives repeated undo/redo cycles', () async {
      final client = await _freshClient();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Original'));
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Changed'));

      for (var cycle = 0; cycle < 4; cycle++) {
        await client.undo();
        expect(_text(client, 'g'), 'Original', reason: 'undo, cycle $cycle');
        await client.redo();
        expect(_text(client, 'g'), 'Changed', reason: 'redo, cycle $cycle');
      }

      // Unwind past the creation, then rewind both actions.
      await client.undo();
      expect(_text(client, 'g'), 'Original');
      await client.undo();
      expect(client.stateSubject.value.containsKey('g'), isFalse);
      await client.redo();
      expect(_text(client, 'g'), 'Original');
      await client.redo();
      expect(_text(client, 'g'), 'Changed');
      await client.undo();
      expect(_text(client, 'g'), 'Original');
    });

    test('unwinds and rewinds interleaved edits to several goals', () async {
      final client = await _freshClient();
      await client.modifyGoal(GoalDelta(id: 'a', text: 'a1'));
      await client.modifyGoal(GoalDelta(id: 'b', text: 'b1'));
      await client.modifyGoal(GoalDelta(id: 'a', text: 'a2'));
      await client.modifyGoals([
        GoalDelta(id: 'a', text: 'a3'),
        GoalDelta(id: 'b', text: 'b2'),
      ]);

      List<String?> state() => [_text(client, 'a'), _text(client, 'b')];
      const history = [
        ['a1', null],
        ['a1', 'b1'],
        ['a2', 'b1'],
        ['a3', 'b2'],
      ];
      expect(state(), history[3]);

      // Two full unwind/rewind passes: the second only works when every
      // re-enabled op is still addressable by its own id.
      for (var pass = 0; pass < 2; pass++) {
        for (var i = 2; i >= 0; i--) {
          await client.undo();
          expect(state(), history[i], reason: 'pass $pass undo to $i');
        }
        await client.undo();
        expect(client.stateSubject.value.containsKey('a'), isFalse,
            reason: 'pass $pass all undone');
        for (var i = 0; i <= 3; i++) {
          await client.redo();
          expect(state(), history[i], reason: 'pass $pass redo to $i');
        }
      }

      // A partial zig-zag in the middle of the stack.
      await client.undo();
      await client.undo();
      expect(state(), history[1]);
      await client.redo();
      expect(state(), history[2]);
      await client.undo();
      expect(state(), history[1]);
      await client.redo();
      await client.redo();
      expect(state(), history[3]);
    });

    test('toggles a metadata log entry through repeated undo/redo', () async {
      final client = await _freshClient();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Doc'));
      await client.modifyGoal(GoalDelta(
        id: 'g',
        logEntry: NoteLogEntry(
          id: 'note-1',
          creationTime: DateTime.utc(2026, 11, 12),
          text: 'a note',
        ),
      ));
      expect(_notes(client, 'g'), ['a note']);

      for (var cycle = 0; cycle < 3; cycle++) {
        await client.undo();
        expect(_notes(client, 'g'), isEmpty, reason: 'undo, cycle $cycle');
        await client.redo();
        expect(_notes(client, 'g'), ['a note'], reason: 'redo, cycle $cycle');
      }
      await client.undo();
      expect(_notes(client, 'g'), isEmpty);
      expect(_text(client, 'g'), 'Doc');
    });
  });

  group('undo/redo replays the same after a restart (#38)', () {
    /// Lets the echo of every pushed op reach the local store before a
    /// restart, like the parity runner's pump. The client sets the store
    /// cursor before it persists an echo, and the caching store batches on a
    /// 10ms timer, so `settled` alone can stop a client mid-echo.
    Future<void> settle(MemoryPersistenceService persistence) async {
      for (var i = 0; i < 4; i++) {
        await persistence.settled;
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
    }

    Future<SyncClient> restarted(
        MemoryPersistenceService persistence, MemoryLocalStore store) async {
      await settle(persistence);
      final client =
          SyncClient(persistenceService: persistence, localStore: store);
      await client.init();
      await client.loadGoal('g');
      await settle(persistence);
      return client;
    }

    /// A fresh client that pulls the whole recorded history from a new
    /// server. The memory server keeps only its latest saved batch, so it is
    /// seeded from every op the first client stored.
    Future<SyncClient> replayedFromScratch(MemoryLocalStore store) async {
      final ops = (await store.getAllOps()).toList()
        ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
      final history = MemoryPersistenceService()..ops = ops;
      return restarted(history, MemoryLocalStore());
    }

    test('keeps undo after redo undone across a restart', () async {
      final persistence = MemoryPersistenceService();
      final store = MemoryLocalStore();
      final client =
          SyncClient(persistenceService: persistence, localStore: store);
      await client.init();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Original'));
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Changed'));
      await client.undo();
      await client.redo();
      await client.undo();
      expect(_text(client, 'g'), 'Original');
      await client.redo();
      await client.undo();
      expect(_text(client, 'g'), 'Original');
      await settle(persistence);
      client.dispose();

      final reopened = await restarted(persistence, store);
      expect(_text(reopened, 'g'), 'Original');
      reopened.dispose();

      final replayed = await replayedFromScratch(store);
      expect(_text(replayed, 'g'), 'Original');
      replayed.dispose();
    });

    test('keeps a redone value across a restart after repeated cycles',
        () async {
      final persistence = MemoryPersistenceService();
      final store = MemoryLocalStore();
      final client =
          SyncClient(persistenceService: persistence, localStore: store);
      await client.init();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Original'));
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Changed'));
      for (var cycle = 0; cycle < 3; cycle++) {
        await client.undo();
        await client.redo();
      }
      expect(_text(client, 'g'), 'Changed');
      await settle(persistence);
      client.dispose();

      final reopened = await restarted(persistence, store);
      expect(_text(reopened, 'g'), 'Changed');
      reopened.dispose();

      final replayed = await replayedFromScratch(store);
      expect(_text(replayed, 'g'), 'Changed');
      replayed.dispose();
    });
  });


  // glass_goals#447: sync() pulls with the working ops folded into the base
  // state. An undo of a synced working op then has to take the per-goal
  // recompute, or the disabled entry stays in the writer's own state. A text
  // change looked fine only because re-applying the creation op overwrote
  // it. The TypeScript twin is in sync-client.undo-redo.test.ts.
  group('undo/redo of a synced op after sync() (glass_goals#447)', () {
    Future<void> settle(MemoryPersistenceService persistence) async {
      for (var i = 0; i < 4; i++) {
        await persistence.settled;
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
    }

    NoteLogEntry note(String id, String text) => NoteLogEntry(
          id: id,
          creationTime: DateTime.utc(2026, 11, 30),
          text: text,
        );

    /// Prints the base cursor, the store cursor and every stored op in HLC
    /// order, so a run shows the ordering the toggle detector saw.
    Future<void> diag(
        String label, SyncClient client, MemoryLocalStore store) async {
      final ops = (await store.getAllOps()).toList()
        ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
      String describe(Op op) => switch (op) {
            DisableOp(:final opId) => 'dO>$opId',
            EnableOp(:final opId) => 'eO>$opId',
            DeltaOp(:final delta) => delta.logEntry == null
                ? 'text'
                : 'entry:${delta.logEntry!.id}',
            _ => op.runtimeType.toString(),
          };
      // ignore: avoid_print
      print('[447-DIAG] $label base=${client.baseStateCursor} '
          'store=${store.cursor} '
          'unsynced=${store.getUnsyncedOps().length} ops=['
          '${ops.map((op) => '${op.id}@${op.hlcTimestamp}:${describe(op)}').join(' ')}]');
    }

    Future<List<String?>> loadedNotes(SyncClient client, String goalId) async =>
        [
          for (final entry in (await client.loadGoal(goalId))?.log ??
              const <GoalLogEntry>[])
            if (entry is NoteLogEntry) entry.text
        ];

    test('undoes and redoes a synced log entry after sync()', () async {
      final persistence = MemoryPersistenceService();
      final store = MemoryLocalStore();
      final client =
          SyncClient(persistenceService: persistence, localStore: store);
      await client.init();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Doc'));
      await client
          .modifyGoal(GoalDelta(id: 'g', logEntry: note('note-1', 'a note')));
      await settle(persistence);
      await client.sync();
      await settle(persistence);
      expect(_notes(client, 'g'), ['a note']);

      await diag('one.beforeUndo', client, store);
      await client.undo();
      await diag('one.afterUndo', client, store);
      expect(_notes(client, 'g'), isEmpty);
      expect(await loadedNotes(client, 'g'), isEmpty);
      await client.redo();
      await diag('one.afterRedo', client, store);
      expect(_notes(client, 'g'), ['a note']);
      expect(await loadedNotes(client, 'g'), ['a note']);
      await client.undo();
      expect(_notes(client, 'g'), isEmpty);
      expect(_text(client, 'g'), 'Doc');
      client.dispose();
    });

    test('undoes and redoes a synced log entry after sync() on a reopened '
        'store', () async {
      final persistence = MemoryPersistenceService();
      final store = MemoryLocalStore();
      final first =
          SyncClient(persistenceService: persistence, localStore: store);
      await first.init();
      await first.modifyGoal(GoalDelta(id: 'g', text: 'Doc'));
      await settle(persistence);
      first.dispose();

      // Reopened, the base cursor is the stored cursor, so the note sits
      // after it.
      final client =
          SyncClient(persistenceService: persistence, localStore: store);
      await client.init();
      await client.loadGoal('g');
      await client
          .modifyGoal(GoalDelta(id: 'g', logEntry: note('note-1', 'a note')));
      await settle(persistence);
      await client.sync();
      await settle(persistence);
      expect(_notes(client, 'g'), ['a note']);

      await diag('reopened.beforeUndo', client, store);
      await client.undo();
      await diag('reopened.afterUndo', client, store);
      expect(_notes(client, 'g'), isEmpty);
      expect(await loadedNotes(client, 'g'), isEmpty);
      await client.redo();
      await diag('reopened.afterRedo', client, store);
      expect(_notes(client, 'g'), ['a note']);
      expect(await loadedNotes(client, 'g'), ['a note']);
      expect(_text(client, 'g'), 'Doc');
      client.dispose();
    });

    test('undoes the second of two synced log entries after sync()',
        () async {
      final persistence = MemoryPersistenceService();
      final store = MemoryLocalStore();
      final client =
          SyncClient(persistenceService: persistence, localStore: store);
      await client.init();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Doc'));
      await client
          .modifyGoal(GoalDelta(id: 'g', logEntry: note('note-1', 'first')));
      await settle(persistence);
      await client.sync();
      await client
          .modifyGoal(GoalDelta(id: 'g', logEntry: note('note-2', 'second')));
      await settle(persistence);
      await client.sync();
      await settle(persistence);
      expect(_notes(client, 'g').toSet(), {'first', 'second'});

      await diag('two.beforeUndo', client, store);
      await client.undo();
      await diag('two.afterUndo', client, store);
      expect(_notes(client, 'g'), ['first']);
      expect(await loadedNotes(client, 'g'), ['first']);
      await client.redo();
      expect(_notes(client, 'g').toSet(), {'first', 'second'});
      client.dispose();
    });

    test('control: undoes a synced text change after sync()', () async {
      final persistence = MemoryPersistenceService();
      final store = MemoryLocalStore();
      final client =
          SyncClient(persistenceService: persistence, localStore: store);
      await client.init();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Original'));
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Changed'));
      await settle(persistence);
      await client.sync();
      await settle(persistence);

      await diag('control.beforeUndo', client, store);
      await client.undo();
      await diag('control.afterUndo', client, store);
      expect(_text(client, 'g'), 'Original');
      await client.redo();
      expect(_text(client, 'g'), 'Changed');
      client.dispose();
    });

    // A peer with its listener paused gets the note and its undo by pull
    // alone. The first pull folds the note into the base; a toggle pulled
    // later must recompute the goal, as one from the listener does.
    Future<
        ({
          SyncClient writer,
          SyncClient peer,
          _HistoryPersistence server,
          MemoryLocalStore peerStore,
        })> writerAndQuietPeer([MemoryLocalStore? peerStoreOverride]) async {
      final server = _HistoryPersistence();
      final writer =
          SyncClient(persistenceService: server, localStore: MemoryLocalStore());
      await writer.init();
      await writer.modifyGoal(GoalDelta(id: 'g', text: 'Doc'));
      await settle(server);
      await writer.sync();
      await settle(server);

      final peerStore = peerStoreOverride ?? MemoryLocalStore();
      final peer = SyncClient(
          persistenceService: _QuietPeerPersistence(server),
          localStore: peerStore);
      await peer.init();
      await peer.sync();
      expect((await peer.loadGoal('g'))?.text, 'Doc');
      return (writer: writer, peer: peer, server: server, peerStore: peerStore);
    }

    /// The peer's emitted and loaded goal is present, so an absent goal
    /// cannot pass for an absent note, and both list exactly [want].
    Future<void> expectPeerNotes(SyncClient peer, List<String?> want,
        {required String step}) async {
      expect(_text(peer, 'g'), 'Doc', reason: '$step: emitted goal present');
      expect((await peer.loadGoal('g'))?.text, 'Doc',
          reason: '$step: loaded goal present');
      expect(_notes(peer, 'g'), want, reason: '$step: emitted notes');
      expect(await loadedNotes(peer, 'g'), want, reason: '$step: loaded notes');
    }

    Future<void> writerSyncs(SyncClient writer, MemoryPersistenceService server) async {
      await settle(server);
      await writer.sync();
      await settle(server);
    }

    test('a resident peer pulls a note, then its undo and redo', () async {
      final (:writer, :peer, :server, :peerStore) = await writerAndQuietPeer();

      await writer
          .modifyGoal(GoalDelta(id: 'g', logEntry: note('note-1', 'a note')));
      await writerSyncs(writer, server);
      await peer.sync();
      await expectPeerNotes(peer, ['a note'], step: 'note pulled');

      await writer.undo();
      await writerSyncs(writer, server);
      await peer.sync();
      await diag('pullFirst.afterUndo', peer, peerStore);
      await expectPeerNotes(peer, [], step: 'undo pulled');

      await writer.redo();
      await writerSyncs(writer, server);
      await peer.sync();
      await diag('pullFirst.afterRedo', peer, peerStore);
      await expectPeerNotes(peer, ['a note'], step: 'redo pulled');

      // Control: a fresh client replays the same ops to the same state.
      final fresh = SyncClient(
          persistenceService: _QuietPeerPersistence(server),
          localStore: MemoryLocalStore());
      await fresh.init();
      await expectPeerNotes(fresh, ['a note'], step: 'fresh replay');
      writer.dispose();
      peer.dispose();
      fresh.dispose();
    });

    test('a resident peer pulls a note with its undo, then the redo',
        () async {
      final (:writer, :peer, :server, :peerStore) = await writerAndQuietPeer();

      await writer
          .modifyGoal(GoalDelta(id: 'g', logEntry: note('note-1', 'a note')));
      await writer.undo();
      await writerSyncs(writer, server);
      await peer.sync();
      await expectPeerNotes(peer, [], step: 'note+undo pulled');

      await writer.redo();
      await writerSyncs(writer, server);
      await peer.sync();
      await diag('pullTogether.afterRedo', peer, peerStore);
      await expectPeerNotes(peer, ['a note'], step: 'redo pulled');

      await writer.undo();
      await writerSyncs(writer, server);
      await peer.sync();
      await expectPeerNotes(peer, [], step: 'second undo pulled');
      writer.dispose();
      peer.dispose();
    });

    // Another client on the same device can write a synced toggle row into
    // the shared repository before this resident client pulls it. The row is
    // readable by id, but this client has not applied it, so its pull must
    // still recompute the goal (MEK-Org/glass_goals_devkit#59 review).

    /// Writes the newest toggle the writer saved into [peerStore]'s
    /// repository only, leaving the peer's cursor and state untouched.
    Future<Op> shareToggleRow(
        _HistoryPersistence server, MemoryLocalStore peerStore) async {
      final toggle = (server.history.values
              .where((op) => op is DisableOp || op is EnableOp)
              .toList()
            ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp)))
          .last;
      final cursor = peerStore.cursor;
      await peerStore.repo.storeSyncedOps([toggle]);
      expect(peerStore.cursor, cursor, reason: 'shared row leaves the cursor');
      expect((await peerStore.loadOpsById([toggle.id])).single?.id, toggle.id,
          reason: 'shared row is readable by id');
      return toggle;
    }

    test('a resident peer pulls an undo another client already stored',
        () async {
      final (:writer, :peer, :server, :peerStore) = await writerAndQuietPeer();

      await writer
          .modifyGoal(GoalDelta(id: 'g', logEntry: note('note-1', 'a note')));
      await writerSyncs(writer, server);
      await peer.sync();
      await expectPeerNotes(peer, ['a note'], step: 'note pulled');

      await writer.undo();
      await writerSyncs(writer, server);
      final undo = await shareToggleRow(server, peerStore);
      expect(undo, isA<DisableOp>());
      await expectPeerNotes(peer, ['a note'], step: 'undo row shared');

      await peer.sync();
      await diag('sharedRow.afterUndo', peer, peerStore);
      await expectPeerNotes(peer, [], step: 'undo pulled');

      final fresh = SyncClient(
          persistenceService: _QuietPeerPersistence(server),
          localStore: MemoryLocalStore());
      await fresh.init();
      await expectPeerNotes(fresh, [], step: 'fresh replay');
      writer.dispose();
      peer.dispose();
      fresh.dispose();
    });

    test('a resident peer pulls a redo another client already stored',
        () async {
      final (:writer, :peer, :server, :peerStore) = await writerAndQuietPeer();

      await writer
          .modifyGoal(GoalDelta(id: 'g', logEntry: note('note-1', 'a note')));
      await writerSyncs(writer, server);
      await peer.sync();
      await writer.undo();
      await writerSyncs(writer, server);
      await peer.sync();
      await expectPeerNotes(peer, [], step: 'undo pulled');

      await writer.redo();
      await writerSyncs(writer, server);
      final redo = await shareToggleRow(server, peerStore);
      expect(redo, isA<EnableOp>());
      await expectPeerNotes(peer, [], step: 'redo row shared');

      await peer.sync();
      await diag('sharedRow.afterRedo', peer, peerStore);
      await expectPeerNotes(peer, ['a note'], step: 'redo pulled');

      final fresh = SyncClient(
          persistenceService: _QuietPeerPersistence(server),
          localStore: MemoryLocalStore());
      await fresh.init();
      await expectPeerNotes(fresh, ['a note'], step: 'fresh replay');
      writer.dispose();
      peer.dispose();
      fresh.dispose();
    });

    // A pull can fail after it has read a toggle: another goal in the same
    // batch fails to load, so the cursor stays before the batch, or the
    // recompute itself fails a read after the store cursor already covers
    // the toggle's row. The ordinary retry must still bring the resident
    // goal current (MEK-Org/glass_goals_devkit#59 review).
    for (final kind in ['undo', 'redo']) {
      final before = kind == 'undo' ? ['a note'] : <String>[];
      final after = kind == 'undo' ? <String>[] : ['a note'];

      /// The writer adds a note, (for a redo) undoes it, and the peer pulls
      /// both, so the note is folded into the peer's base.
      Future<
          ({
            SyncClient writer,
            SyncClient peer,
            _HistoryPersistence server,
            _FlakyReadStore peerStore,
          })> residentPeer() async {
        final peerStore = _FlakyReadStore();
        final (:writer, :peer, :server, peerStore: _) =
            await writerAndQuietPeer(peerStore);
        await writer
            .modifyGoal(GoalDelta(id: 'g', logEntry: note('note-1', 'a note')));
        await writerSyncs(writer, server);
        if (kind == 'redo') {
          await writer.undo();
          await writerSyncs(writer, server);
        }
        await peer.sync();
        await expectPeerNotes(peer, before, step: 'setup pulled');
        return (writer: writer, peer: peer, server: server, peerStore: peerStore);
      }

      Future<void> toggle(SyncClient writer) =>
          kind == 'undo' ? writer.undo() : writer.redo();

      Future<void> expectFreshReplay(_HistoryPersistence server) async {
        final fresh = SyncClient(
            persistenceService: _QuietPeerPersistence(server),
            localStore: MemoryLocalStore());
        await fresh.init();
        await expectPeerNotes(fresh, after, step: 'fresh replay');
        fresh.dispose();
      }

      test('a resident peer retries a pulled $kind after another goal fails '
          'to load', () async {
        final (:writer, :peer, :server, :peerStore) = await residentPeer();

        await toggle(writer);
        await writer.modifyGoal(GoalDelta(id: 'h', text: 'Other'));
        await writerSyncs(writer, server);
        final cursor = peerStore.cursor;

        peerStore.failNext.add('h');
        await expectLater(peer.sync(),
            throwsA(predicate((e) => '$e'.contains('injected read failure: h'))),
            reason: 'first pull');
        expect(peerStore.failed, ['h'], reason: "the other goal's read failed");
        await peerStore.settled();
        expect(peerStore.cursor, cursor, reason: 'cursor stays before the batch');

        await peer.sync();
        await diag('retryBatch.$kind', peer, peerStore);
        await expectPeerNotes(peer, after, step: '$kind after retry');
        expect((await peer.loadGoal('h'))?.text, 'Other',
            reason: 'other goal loaded');

        await expectFreshReplay(server);
        writer.dispose();
        peer.dispose();
      });

      test('a resident peer retries a pulled $kind whose recompute failed',
          () async {
        final (:writer, :peer, :server, :peerStore) = await residentPeer();

        await toggle(writer);
        await writerSyncs(writer, server);
        final pulledToggle = (server.history.values
                .where((op) => op is DisableOp || op is EnableOp)
                .toList()
              ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp)))
            .last;

        peerStore.failNext.add('g');
        await expectLater(peer.sync(),
            throwsA(predicate((e) => '$e'.contains('injected read failure: g'))),
            reason: 'first pull');
        expect(peerStore.failed, ['g'], reason: "the recompute's read failed");
        await peerStore.settled();
        expect(peerStore.cursor!.compareTo(pulledToggle.hlcTimestamp) >= 0, true,
            reason: "store cursor covers the toggle's row");

        await peer.sync();
        await diag('retryRecompute.$kind', peer, peerStore);
        await expectPeerNotes(peer, after, step: '$kind after retry');

        await expectFreshReplay(server);
        writer.dispose();
        peer.dispose();
      });

      // A pull queues the toggle, then waits on another goal's read before
      // it stores the batch. A delivery that finishes meanwhile must not
      // take the toggle's recompute from a store that lacks its row.
      test('a resident peer keeps a pulled $kind queued while another '
          'delivery recomputes', () async {
        final (:writer, :peer, :server, :peerStore) = await residentPeer();

        await toggle(writer);
        await writer.modifyGoal(GoalDelta(id: 'h', text: 'Other'));
        await writerSyncs(writer, server);
        final pulledToggle = (server.history.values
                .where((op) => op is DisableOp || op is EnableOp)
                .toList()
              ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp)))
            .last;

        final held = peerStore.holdNext('h');
        final pull = peer.sync();
        await held.reached;

        (peer.persistenceService! as _QuietPeerPersistence).deliver([
          DeltaOp(
              id: 'watched-edit',
              hlcTimestamp: HLC(
                      timestamp: DateTime.now().millisecondsSinceEpoch + 1,
                      count: 0,
                      node: 'watch')
                  .pack(),
              delta: GoalDelta(id: 'u', text: 'Watched')),
        ]);
        // The listener is not awaitable: wait for its edit and stored row,
        // then for its recompute, whose store reads batch on 10-30 ms timers.
        // A short wait could only hide the red, never fail a correct client.
        for (var i = 0;
            i < 400 &&
                ((await peerStore.repo.loadOps(['watched-edit'])).single ==
                        null ||
                    _text(peer, 'u') == null);
            i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(_text(peer, 'u'), 'Watched',
            reason: 'the other delivery finished');
        expect((await peerStore.repo.loadOps(['watched-edit'])).single?.id,
            'watched-edit',
            reason: "the other delivery's row is stored");
        expect((await peerStore.repo.loadOps([pulledToggle.id])).single, isNull,
            reason: "the toggle's row is not stored yet");
        expect(_notes(peer, 'g'), before, reason: 'notes while the pull waits');

        held.release();
        await pull;
        await diag('watchDuringPull.$kind', peer, peerStore);
        await expectPeerNotes(peer, after, step: '$kind after the pull');
        expect((await peer.loadGoal('h'))?.text, 'Other',
            reason: 'other goal loaded');
        expect(_text(peer, 'u'), 'Watched', reason: 'watched edit kept');

        await expectFreshReplay(server);
        writer.dispose();
        peer.dispose();
      });
    }
  });
}

/// Fails, or holds until released, the next read of an armed goal's ops.
class _FlakyReadStore extends MemoryLocalStore {
  final Set<String> failNext = {};
  final List<String> failed = [];
  final Map<String, (Completer<void>, Completer<void>)> _holds = {};

  /// Holds the next read of [goalId]'s ops: `reached` completes once that
  /// read is waiting, and `release` lets it go on.
  ({Future<void> reached, void Function() release}) holdNext(String goalId) {
    final reached = Completer<void>();
    final gate = Completer<void>();
    _holds[goalId] = (reached, gate);
    return (reached: reached.future, release: gate.complete);
  }

  @override
  Future<Iterable<Op>> loadOpsForGoal(String goalId) async {
    final hold = _holds.remove(goalId);
    if (hold != null) {
      final (reached, gate) = hold;
      reached.complete();
      await gate.future;
    }
    if (failNext.remove(goalId)) {
      failed.add(goalId);
      throw StateError('injected read failure: $goalId');
    }
    return super.loadOpsForGoal(goalId);
  }
}
