// The sync client moves its base state forward during a session (#456 in
// glass_goals): working ops older than the fold window are applied to the
// base and dropped from memory. These tests pin that the visible state is
// the same with and without folding, that undo and redo stay correct on
// both sides of the base, and when the fold runs.
import 'dart:async';
import 'dart:io' show Platform;

import 'package:fake_async/fake_async.dart';
import 'package:goals_core/model.dart' show Goal;
import 'package:goals_core/sync.dart';
import 'package:hlc/hlc.dart';
import 'package:test/test.dart';

class _CountingStore extends MemoryLocalStore {
  int goalLoads = 0;

  @override
  Future<Iterable<Op>> loadOpsForGoal(String goalId) {
    goalLoads++;
    return super.loadOpsForGoal(goalId);
  }
}

Map<String, dynamic> _describe(Map<String, Goal> state) => {
      for (final id in state.keys.toList()..sort())
        id: {
          'text': state[id]!.text,
          'parents': state[id]!.superGoalIds.toList()..sort(),
          'children': state[id]!.subGoalIds.toList()..sort(),
          'log': state[id]!.log.map((e) => '${e.runtimeType}:${e.id}').toList(),
        },
    };

/// One client on its own server and store, with a clock the test moves.
class _Session {
  final persistence = MemoryPersistenceService();
  final store = _CountingStore();
  final Duration? window;
  DateTime now = DateTime.utc(2026, 1, 1, 12);
  late SyncClient client;
  int _remoteCount = 0;

  _Session({this.window = const Duration(minutes: 2)});

  SyncClient _newClient() => SyncClient(
        persistenceService: persistence,
        localStore: store,
        baseFoldWindow: window,
        clock: () => now,
      );

  Future<void> start() async {
    client = _newClient();
    await client.init();
  }

  /// Lets echoes, stream deliveries and store writes finish.
  Future<void> pump() async {
    for (var i = 0; i < 3; i++) {
      await persistence.settled;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    await store.settled();
  }

  void advance(Duration d) => now = now.add(d);

  String _remoteHlc() => HLC(
          timestamp: now.millisecondsSinceEpoch,
          count: 500 + _remoteCount++,
          node: 'other')
      .pack();

  /// An op from another client, arriving over the listener.
  Future<void> remote(String opId, GoalDelta delta) async {
    await persistence
        .save([DeltaOp(id: opId, hlcTimestamp: _remoteHlc(), delta: delta)]);
    await pump();
  }

  Future<void> remoteDisable(String opId, String targetId) async {
    await persistence.save(
        [DisableOp(id: opId, hlcTimestamp: _remoteHlc(), opId: targetId)]);
    await pump();
  }

  Future<void> remoteEnable(String opId, String targetId) async {
    await persistence
        .save([EnableOp(id: opId, hlcTimestamp: _remoteHlc(), opId: targetId)]);
    await pump();
  }

  Future<void> edit(String id, String text) async {
    await client.modifyGoal(GoalDelta(id: id, text: text));
    await pump();
  }

  Future<void> undo() async {
    await client.undo();
    await pump();
  }

  Future<void> redo() async {
    await client.redo();
    await pump();
  }

  Future<bool> fold() async {
    final folded = await client.debugAdvanceBase();
    await pump();
    return folded;
  }

  /// A fold emits nothing, so the state read after one could be the
  /// emission from before it. An op on a goal of its own makes the client
  /// compute the state again from the new base.
  Future<void> poke() =>
      remote('poke${_remoteCount}', GoalDelta(id: 'poke', text: 'poke'));

  Map<String, dynamic> get visible => _describe(client.stateSubject.value);

  /// What a fresh client on the same store shows for [ids]: the cold start
  /// this session's state must agree with.
  Future<Map<String, dynamic>> coldStart(Iterable<String> ids) async {
    await pump();
    final cold = _newClient();
    await cold.init();
    for (final id in ids) {
      await cold.loadGoal(id);
    }
    final result = _describe(cold.stateSubject.value);
    cold.dispose();
    return result;
  }

  void stop() => client.dispose();
}

void main() {
  group('folding the base forward', () {
    test('shows the same state as never folding, step for step', () async {
      final folding = _Session();
      final never = _Session(window: null);
      await folding.start();
      await never.start();
      addTearDown(folding.stop);
      addTearDown(never.stop);

      var step = 0;
      Future<void> both(String label, Future<void> Function(_Session s) action,
          {bool foldAfter = false}) async {
        step++;
        for (final s in [folding, never]) {
          await action(s);
        }
        if (foldAfter) {
          expect(await folding.fold(), isTrue,
              reason: 'step $step ($label) should have ops to fold');
          for (final s in [folding, never]) {
            await s.poke();
          }
        }
        expect(folding.visible, never.visible, reason: 'step $step: $label');
      }

      await both('create parent', (s) => s.edit('p', 'parent'));
      await both('create child', (s) async {
        await s.client.modifyGoal(GoalDelta(
            id: 'c',
            text: 'child',
            logEntry: AddParentLogEntry(
                id: 'c-in-p', parentId: 'p', creationTime: s.now)));
        await s.pump();
      });
      await both('edit before fold', (s) => s.edit('p', 'parent v2'));
      await both('remote op before fold',
          (s) => s.remote('r1', GoalDelta(id: 'c', text: 'child from remote')));
      await both('undo before fold', (s) => s.undo());
      await both('redo before fold', (s) => s.redo());

      await both('three minutes pass, then an edit', (s) async {
        s.advance(const Duration(minutes: 3));
        await s.edit('c', 'child v3');
      }, foldAfter: true);
      expect(folding.client.baseFoldCount, 1);

      await both('edit after fold', (s) => s.edit('p', 'parent v4'));
      await both(
          'remote op after fold',
          (s) =>
              s.remote('r2', GoalDelta(id: 'p', text: 'parent from remote')));
      await both('undo inside the window', (s) => s.undo());
      await both('redo inside the window', (s) => s.redo());
      // Undo back past the fold: 'parent v4', 'child v3', then 'parent v2',
      // which the fold moved into the base.
      await both('undo 1', (s) => s.undo());
      await both('undo 2', (s) => s.undo());
      await both('undo 3, behind the base', (s) => s.undo());
      await both('redo 3, behind the base', (s) => s.redo());
      await both('redo 2', (s) => s.redo());

      await both('another three minutes and an edit', (s) async {
        s.advance(const Duration(minutes: 3));
        await s.edit('c', 'child v5');
      }, foldAfter: true);
      await both('undo after second fold', (s) => s.undo());
      await both('redo after second fold', (s) => s.redo());

      expect(folding.client.baseFoldCount, 2);
      expect(never.client.baseFoldCount, 0);
      expect(
          folding.client.numWorkingOps, lessThan(never.client.numWorkingOps));
      expect(folding.visible, await folding.coldStart(['p', 'c', 'poke']),
          reason: 'the folded session agrees with a cold start');
    });

    test('undo and redo inside the window never read a goal from the store',
        () async {
      final s = _Session();
      await s.start();
      addTearDown(s.stop);

      await s.edit('g', 'a');
      s.advance(const Duration(minutes: 3));
      await s.edit('g', 'b');
      expect(await s.fold(), isTrue);
      await s.poke();
      await s.edit('g', 'c');

      final loadsBefore = s.store.goalLoads;
      await s.undo();
      expect(s.client.stateSubject.value['g']!.text, 'b');
      await s.redo();
      expect(s.client.stateSubject.value['g']!.text, 'c');
      // 'b' is also still inside the window.
      await s.undo();
      await s.undo();
      expect(s.client.stateSubject.value['g']!.text, 'a');

      expect(s.store.goalLoads, loadsBefore);
      expect(s.client.behindBaseRecomputeCount, 0);
    });

    test('a local undo and redo of a folded op match a cold start', () async {
      final s = _Session();
      await s.start();
      addTearDown(s.stop);

      await s.edit('g', 'a');
      await s.edit('g', 'b');
      await s.edit('other', 'untouched');
      s.advance(const Duration(minutes: 3));
      await s.edit('other', 'recent');
      expect(await s.fold(), isTrue);
      // Everything but the recent edit is in the base and out of memory.
      expect(s.client.numWorkingOps, 1);

      final loadsBefore = s.store.goalLoads;
      await s.undo(); // 'recent', inside the window
      expect(s.store.goalLoads, loadsBefore);
      await s.undo(); // 'untouched', which created the goal
      await s.undo(); // 'b'
      expect(s.client.stateSubject.value['g']!.text, 'a');
      expect(s.client.stateSubject.value.containsKey('other'), isFalse);
      expect(s.client.behindBaseRecomputeCount, 2,
          reason: 'one goal per undo, not a full rebuild');
      expect(s.visible, await s.coldStart(['g', 'other']));

      await s.redo();
      expect(s.client.stateSubject.value['g']!.text, 'b');
      expect(s.visible, await s.coldStart(['g', 'other']));
    });

    test(
        "another client's disable and enable of a folded op match a cold "
        'start', () async {
      final s = _Session();
      await s.start();
      addTearDown(s.stop);

      await s.remote('r1', GoalDelta(id: 'g', text: 'a'));
      await s.remote('r2', GoalDelta(id: 'g', text: 'b'));
      await s.remote('r3', GoalDelta(id: 'h', text: 'bystander'));
      s.advance(const Duration(minutes: 3));
      await s.remote('r4', GoalDelta(id: 'h', text: 'recent'));
      expect(await s.fold(), isTrue);

      await s.remoteDisable('x1', 'r2');
      expect(s.client.stateSubject.value['g']!.text, 'a');
      expect(s.client.behindBaseRecomputeCount, 1);
      expect(s.visible, await s.coldStart(['g', 'h']));

      await s.remoteEnable('x2', 'r2');
      expect(s.client.stateSubject.value['g']!.text, 'b');
      expect(s.client.behindBaseRecomputeCount, 2);
      expect(s.visible, await s.coldStart(['g', 'h']));

      // The disable and enable are folded in turn; the result holds.
      s.advance(const Duration(minutes: 3));
      await s.remote('r5', GoalDelta(id: 'h', text: 'later'));
      expect(await s.fold(), isTrue);
      await s.poke();
      expect(s.client.stateSubject.value['g']!.text, 'b');
      expect(s.visible, await s.coldStart(['g', 'h', 'poke']));
    });

    test('an op that arrives behind the base is ordered by its HLC', () async {
      final s = _Session(window: const Duration(seconds: 20));
      await s.start();
      addTearDown(s.stop);

      await s.remote('r1', GoalDelta(id: 'g', text: 'old'));
      s.advance(const Duration(seconds: 10));
      final lateHlc =
          HLC(timestamp: s.now.millisecondsSinceEpoch, count: 0, node: 'slow')
              .pack();
      s.advance(const Duration(seconds: 10));
      await s.remote('r2', GoalDelta(id: 'g', text: 'new'));
      s.advance(const Duration(seconds: 25));
      await s.remote('r3', GoalDelta(id: 'h', text: 'recent'));
      expect(await s.fold(), isTrue);

      await s.persistence.save([
        DeltaOp(
            id: 'late',
            hlcTimestamp: lateHlc,
            delta: GoalDelta(id: 'g', text: 'late'))
      ]);
      await s.pump();

      expect(s.client.stateSubject.value['g']!.text, 'new');
      expect(s.client.behindBaseRecomputeCount, 1);
      expect(s.visible, await s.coldStart(['g', 'h']));
    });

    test(
        'an edit undone inside the window stays out of the base when the '
        'edit itself is older than the window', () async {
      final s = _Session();
      await s.start();
      addTearDown(s.stop);

      await s.edit('g', 'before');
      s.advance(const Duration(minutes: 5));
      await s.edit('g', 'edited'); // 0:00
      s.advance(const Duration(seconds: 90));
      await s.undo(); // 1:30
      s.advance(const Duration(seconds: 40));
      expect(await s.fold(), isTrue); // 2:10: the edit is out, the undo is in

      expect(s.client.numWorkingOps, 1, reason: 'only the disable remains');
      await s.poke();
      expect(s.client.stateSubject.value['g']!.text, 'before');
      expect(s.visible, await s.coldStart(['g', 'poke']));

      s.advance(const Duration(seconds: 10));
      await s.redo(); // 2:20, the edit is behind the base now
      expect(s.client.stateSubject.value['g']!.text, 'edited');
      expect(s.visible, await s.coldStart(['g', 'poke']));

      await s.undo();
      expect(s.client.stateSubject.value['g']!.text, 'before');
      expect(s.visible, await s.coldStart(['g', 'poke']));
    });

    test('an unsynced op holds the base behind it', () async {
      final persistence = MemoryPersistenceService();
      var now = DateTime.utc(2026, 1, 1, 12);
      final client = SyncClient(
        persistenceService: persistence,
        clock: () => now,
      );
      await client.init();
      addTearDown(client.dispose);
      Future<void> pump() async {
        for (var i = 0; i < 3; i++) {
          await persistence.settled;
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }

      await client.modifyGoal(GoalDelta(id: 'g', text: 'synced'));
      await pump();
      expect(client.numUnsyncedOps, 0);

      // A local op that never reaches the server.
      now = now.add(const Duration(seconds: 30));
      client.localStore.setUnsyncedOps([
        DeltaOp(
            id: 'stuck',
            hlcTimestamp: HLC(
                    timestamp: now.millisecondsSinceEpoch - 60000,
                    count: 0,
                    node: 'me')
                .pack(),
            delta: GoalDelta(id: 'g', text: 'stuck, older than synced')),
      ]);
      now = now.add(const Duration(minutes: 10));

      expect(await client.debugAdvanceBase(), isFalse);
      expect(client.numWorkingOps, 1);
    });
  });

  group('pinning the base', () {
    String at(DateTime t) =>
        HLC(timestamp: t.millisecondsSinceEpoch, count: 0, node: '').pack();

    Future<_Session> edited() async {
      final s = _Session();
      await s.start();
      await s.edit('a', 'a1');
      await s.remote('r1', GoalDelta(id: 'b', text: 'b1'));
      s.advance(const Duration(minutes: 1));
      await s.edit('a', 'a2');
      await s.remote('r2', GoalDelta(id: 'b', text: 'b2'));
      s.advance(const Duration(minutes: 1));
      await s.edit('a', 'a3');
      return s;
    }

    test('forward: the base holds every op and no fold moves it', () async {
      final s = await edited();
      final before = s.visible;
      final target = at(s.now.add(const Duration(seconds: 1)));

      expect(await s.client.debugPinBase(target), target);
      await s.pump();
      expect(s.client.pinnedBaseCursor, target);
      expect(s.client.baseStateCursor, target);
      expect(s.client.numWorkingOps, 0);
      expect(s.visible, before);

      // An hour of edits later the base has not moved.
      for (var i = 0; i < 6; i++) {
        s.advance(const Duration(minutes: 10));
        await s.edit('a', 'later$i');
        await s.remote('late$i', GoalDelta(id: 'b', text: 'later$i'));
        expect(await s.fold(), isFalse);
      }
      expect(s.client.baseStateCursor, target);
      expect(s.client.numWorkingOps, 12);
      expect(s.visible, await s.coldStart(['a', 'b']));

      // Undo reaches behind the pinned base like any folded op.
      await s.undo();
      expect(s.visible, await s.coldStart(['a', 'b']));
      await s.redo();

      s.client.debugUnpinBase();
      expect(s.client.pinnedBaseCursor, isNull);
      expect(await s.fold(), isTrue);
      expect(s.client.baseStateCursor, isNot(target));
      expect(s.client.numWorkingOps, lessThan(12));
      await s.poke();
      final cold = await s.coldStart(['a', 'b', 'poke']);
      expect(s.visible, cold);
      s.stop();
    });

    test('backward: folded ops come back into memory, state unchanged',
        () async {
      final s = await edited();
      s.advance(const Duration(minutes: 10));
      await s.edit('a', 'a4');
      expect(await s.fold(), isTrue);
      final foldedCursor = s.client.baseStateCursor!;
      final workingAfterFold = s.client.numWorkingOps;
      final before = s.visible;

      final target = at(DateTime.utc(2026, 1, 1, 11));
      expect(await s.client.debugPinBase(target), target);
      await s.pump();
      expect(target.compareTo(foldedCursor), lessThan(0));
      expect(s.client.baseStateCursor, target);
      expect(s.client.numWorkingOps, greaterThan(workingAfterFold));
      expect(s.visible, before);

      s.advance(const Duration(minutes: 10));
      await s.edit('a', 'a5');
      await s.remote('r3', GoalDelta(id: 'b', text: 'b3'));
      expect(await s.fold(), isFalse);
      expect(s.client.baseStateCursor, target);
      expect(s.visible, await s.coldStart(['a', 'b']));

      await s.undo();
      expect(s.visible, await s.coldStart(['a', 'b']));
      await s.redo();
      expect(s.visible, await s.coldStart(['a', 'b']));

      // Forward again from the pin, then back to normal.
      final later = at(s.now.subtract(const Duration(minutes: 5)));
      expect(await s.client.debugPinBase(later), later);
      await s.pump();
      expect(s.visible, await s.coldStart(['a', 'b']));

      s.client.debugUnpinBase();
      s.advance(const Duration(minutes: 10));
      expect(await s.fold(), isTrue);
      await s.poke();
      expect(s.visible, await s.coldStart(['a', 'b', 'poke']));
      s.stop();
    });
  });

  group('fold timing', () {
    // Folding is opt-in. A widget test that edits a goal and never disposes
    // its client must not end with a fold timer still pending.
    test('a client without a fold window never schedules a timer', () {
      fakeAsync((async) {
        final persistence = MemoryPersistenceService();
        final client = SyncClient(persistenceService: persistence);
        client.init();
        async.elapse(const Duration(seconds: 1));

        client.modifyGoal(GoalDelta(id: 'g', text: 'local'));
        persistence.save([
          DeltaOp(
              id: 'r0',
              hlcTimestamp: HLC(
                      timestamp: DateTime.utc(2026, 1, 1, 12)
                          .millisecondsSinceEpoch,
                      count: 0,
                      node: 'other')
                  .pack(),
              delta: GoalDelta(id: 'g', text: 'remote')),
        ]);
        // The in-memory service delivers on short timers of its own.
        async.elapse(const Duration(seconds: 1));

        expect(async.pendingTimers, isEmpty);
        async.elapse(const Duration(minutes: 10));
        expect(client.baseFoldCount, 0);
      });
    });

    // Ops arrive from the server at the given second marks; the fold runs
    // 10 s after the last op or 60 s after the first, whichever is first,
    // and then nothing is scheduled until the next op.
    test('quiet period, max delay, then idle until the next op', () {
      fakeAsync((async) {
        final start = DateTime.utc(2026, 1, 1, 12);
        DateTime now() => start.add(async.elapsed);
        final persistence = MemoryPersistenceService();
        final client = SyncClient(
          persistenceService: persistence,
          baseFoldWindow: const Duration(minutes: 2),
          clock: now,
        );
        client.init();
        async.elapse(const Duration(seconds: 1));

        var n = 0;
        void remoteOp() {
          persistence.save([
            DeltaOp(
                id: 'r${n++}',
                hlcTimestamp: HLC(
                        timestamp: now().millisecondsSinceEpoch,
                        count: 0,
                        node: 'other')
                    .pack(),
                delta: GoalDelta(id: 'g', text: 'text $n')),
          ]);
        }

        void elapseTo(int second) =>
            async.elapse(Duration(seconds: second) - async.elapsed);
        int cursorSecond() =>
            (HLC.unpack(client.baseStateCursor!).timestamp -
                start.millisecondsSinceEpoch) ~/
            1000;

        // An op at 0:01 with nothing older than the window: the timers
        // run, the base stays.
        remoteOp();
        elapseTo(180);
        expect(client.baseFoldCount, 0);
        expect(client.numWorkingOps, 1);

        // t1: an op at 3:00 starts both timers.
        remoteOp();
        elapseTo(189);
        expect(client.baseFoldCount, 0, reason: 'still inside the 10 s');
        elapseTo(191);
        // t1 + 10 s: the base moves to two minutes before the fold.
        expect(client.baseFoldCount, 1);
        expect(cursorSecond(), 190 - 120);
        expect(client.numWorkingOps, 1, reason: 'the 3:00 op stays');

        // Idle: no op, no fold, however long.
        elapseTo(400);
        expect(client.baseFoldCount, 1);
        expect(client.numWorkingOps, 1);

        // Ops every 5 s from 6:40 keep pushing the 10 s timer back; the
        // 60 s timer from the first of them fires at 7:40.
        for (var second = 400; second <= 470; second += 5) {
          elapseTo(second);
          remoteOp();
          if (second == 455) {
            elapseTo(459);
            expect(client.baseFoldCount, 1, reason: 'not before 60 s');
          }
          if (second == 460) {
            elapseTo(461);
            expect(client.baseFoldCount, 2, reason: 'the 60 s cap');
            expect(cursorSecond(), 460 - 120);
          }
        }
        // The op at 7:40 or after starts a new pair; the last op is at
        // 7:50, so the quiet-period timer fires at 8:00 with nothing older
        // than the window to fold.
        elapseTo(600);
        expect(client.baseFoldCount, 2);
        expect(client.numWorkingOps, 15, reason: 'the ops since 6:40');

        // The next op folds 10 s later.
        remoteOp();
        elapseTo(611);
        expect(client.baseFoldCount, 3);
        expect(cursorSecond(), 610 - 120);
        expect(client.numWorkingOps, 1);

        client.dispose();
        async.elapse(const Duration(minutes: 5));
        expect(client.baseFoldCount, 3);
      });
    });
  });

  group('a long session', () {
    test('keeps the ops in memory bounded by the window, not the session',
        () async {
      final folding = _Session();
      final never = _Session(window: null);
      await folding.start();
      await never.start();
      addTearDown(folding.stop);
      addTearDown(never.stop);

      const rounds = 60;
      var maxWorking = 0;
      for (var i = 0; i < rounds; i++) {
        for (final s in [folding, never]) {
          s.advance(const Duration(seconds: 40));
          await s.client.modifyGoal(GoalDelta(id: 'g${i % 5}', text: 'v$i'));
          await s.persistence.settled;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await s.persistence.settled;
        }
        await folding.client.debugAdvanceBase();
        if (folding.client.numWorkingOps > maxWorking) {
          maxWorking = folding.client.numWorkingOps;
        }
      }
      await folding.pump();
      await never.pump();
      expect(never.client.numWorkingOps, rounds);
      await folding.poke();
      await never.poke();

      // 40 s apart with a 2 minute window: at most the last four.
      expect(maxWorking, lessThanOrEqualTo(4));
      expect(folding.visible, never.visible);
      expect(folding.visible,
          await folding.coldStart(['poke', for (var i = 0; i < 5; i++) 'g$i']));
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  // Manual benchmark: RUN_PERF_TESTS=1 dart test \
  //   test/sync/sync_client_base_fold_test.dart -n "edit latency" -r expanded
  test(
      'edit latency and ops in memory after a long session on a large '
      'document', () async {
    const goals = 2000;
    const batches = 40;
    const batchSize = 500;
    final results = <String, String>{};
    for (final window in [null, const Duration(minutes: 2)]) {
      final s = _Session(window: window);
      await s.start();
      var opCount = 0;
      for (var b = 0; b < batches; b++) {
        s.advance(const Duration(seconds: 30));
        final ms = s.now.millisecondsSinceEpoch;
        await s.persistence.save([
          for (var i = 0; i < batchSize; i++, opCount++)
            DeltaOp(
                id: 'op$opCount',
                hlcTimestamp:
                    HLC(timestamp: ms, count: i, node: 'other').pack(),
                delta: GoalDelta(
                    id: 'g${opCount % goals}', text: 'text $opCount')),
        ]);
        await s.pump();
        await s.client.debugAdvanceBase();
      }
      final micros = <int>[];
      for (var i = 0; i < 30; i++) {
        s.advance(const Duration(seconds: 1));
        final sw = Stopwatch()..start();
        await s.client.modifyGoal(GoalDelta(id: 'g$i', text: 'local $i'));
        micros.add(sw.elapsedMicroseconds);
        await s.pump();
      }
      micros.sort();
      results[window == null ? 'no fold' : 'fold'] =
          'working ops=${s.client.numWorkingOps} '
          'folds=${s.client.baseFoldCount} '
          'median edit=${(micros[micros.length ~/ 2] / 1000).toStringAsFixed(2)}ms '
          'p90 edit=${(micros[micros.length * 9 ~/ 10] / 1000).toStringAsFixed(2)}ms';
      s.stop();
    }
    // ignore: avoid_print
    results.forEach((k, v) => print('[FOLD-BENCH] $k: $v'));
  },
      skip: Platform.environment['RUN_PERF_TESTS'] == null
          ? 'manual benchmark, run with RUN_PERF_TESTS=1'
          : null,
      timeout: const Timeout(Duration(minutes: 10)));
}
