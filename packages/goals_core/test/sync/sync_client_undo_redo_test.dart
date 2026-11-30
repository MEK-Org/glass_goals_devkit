// Regressions for glass_goals_devkit#38: an op restored by an EnableOp must
// keep its own id, so a later DisableOp of that op (the next undo) finds it.
// The TypeScript suite (goals-core/src/sync-client.undo-redo.test.ts) covers
// the same cases against the TypeScript SyncClient; the shared
// `reenabled_op_identity` parity scenario covers remote Enable/Disable order.
import 'package:goals_core/sync.dart';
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
  });
}
