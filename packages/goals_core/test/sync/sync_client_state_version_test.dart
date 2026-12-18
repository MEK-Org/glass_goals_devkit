import 'dart:async';

import 'package:goals_core/model.dart' show Goal;
import 'package:goals_core/sync.dart';
import 'package:hlc/hlc.dart';
import 'package:test/test.dart';

/// [SyncClient.stateVersion] changes whenever the goals the client shows
/// may have changed, and only then: a cache keyed by it may keep anything
/// computed from the state until it changes. Loading a goal into memory,
/// evicting it and folding the base are not changes. See
/// https://github.com/MEK-Org/glass_goals/issues/575.

Future<void> _pump(
    MemoryPersistenceService persistence, LocalStore store) async {
  for (var i = 0; i < 3; i++) {
    await persistence.settled;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  await store.settled();
}

/// A client over a parent and a child that are not loaded at startup: the
/// parent is not a root and the child is below it.
Future<(SyncClient, MemoryPersistenceService, MemoryLocalStore)> _client({
  DateTime Function()? clock,
  Duration? baseFoldWindow,
}) async {
  final persistence = MemoryPersistenceService();
  final store = MemoryLocalStore();
  final t0 = HLC.now('producer');
  final t1 = t0.increment();
  final t2 = t1.increment();
  final ops = [
    DeltaOp(
      id: 'op-parent',
      hlcTimestamp: t0.pack(),
      delta: GoalDelta(
        id: 'parent',
        text: 'Parent',
        logEntry: AddParentLogEntry(
          id: 'add-grandparent',
          creationTime: DateTime(2026, 12, 1),
          parentId: 'unloaded-grandparent',
        ),
      ),
    ),
    DeltaOp(
      id: 'op-child',
      hlcTimestamp: t1.pack(),
      delta: GoalDelta(
        id: 'child',
        text: 'Child',
        logEntry: AddParentLogEntry(
          id: 'add-parent',
          creationTime: DateTime(2026, 12, 1),
          parentId: 'parent',
        ),
      ),
    ),
    DeltaOp(
      id: 'op-other',
      hlcTimestamp: t2.pack(),
      delta: GoalDelta(
        id: 'other',
        text: 'Other',
        logEntry: AddParentLogEntry(
          id: 'add-other-parent',
          creationTime: DateTime(2026, 12, 1),
          parentId: 'unloaded-other-parent',
        ),
      ),
    ),
  ];
  await persistence.save(ops);
  await store.storeSyncedOps(ops);
  store.cursor = t2.pack();
  await persistence.settled;

  final client = SyncClient(
    persistenceService: persistence,
    localStore: store,
    clock: clock,
    baseFoldWindow: baseFoldWindow,
  );
  await client.init();
  await _pump(persistence, store);
  return (client, persistence, store);
}

void main() {
  for (final localUndo in [true, false]) {
    test(
        'cycle replay updates indirect relationship watches (localUndo=$localUndo)',
        () async {
      final store = MemoryLocalStore();
      final persistence = MemoryPersistenceService();
      final client =
          SyncClient(localStore: store, persistenceService: persistence);
      await client.init();
      addTearDown(client.dispose);
      await client.modifyGoals([
        for (final id in ['a', 'b', 'c', 'd', 'x', 'y'])
          GoalDelta(id: id, text: id)
      ]);
      await _pump(persistence, store);
      GoalDelta parent(String child, String parent) => GoalDelta(
          id: child,
          logEntry: AddParentLogEntry(
              id: '$child-$parent',
              parentId: parent,
              creationTime: DateTime.utc(2026),
              displayedChildPath: child == 'c' ? ['a', 'c'] : null));
      await client.modifyGoals([parent('x', 'a'), parent('y', 'a')]);
      await _pump(persistence, store);
      String firstId;
      HLC time;
      if (localUndo) {
        await client.modifyGoal(parent('a', 'b'));
        final first = store.getUnsyncedOps().whereType<DeltaOp>().last;
        firstId = first.id;
        time = HLC.unpack(first.hlcTimestamp).increment();
      } else {
        time = HLC.now('remote');
        firstId = 'remote-a-b';
        await persistence.save([
          DeltaOp(
              id: firstId, hlcTimestamp: time.pack(), delta: parent('a', 'b'))
        ]);
        await _pump(persistence, store);
        time = time.increment();
      }
      await persistence.save([
        DeltaOp(
            id: 'remote-b-c',
            hlcTimestamp: time.pack(),
            delta: parent('b', 'c')),
        DeltaOp(
            id: 'remote-c-a',
            hlcTimestamp: time.increment().pack(),
            delta: parent('c', 'a')),
      ]);
      await _pump(persistence, store);
      final watch = client.watchGoals(['a', 'b', 'c']);
      final unrelated = client.watchGoals(['d']);
      addTearDown(watch.dispose);
      addTearDown(unrelated.dispose);
      final oldC = watch.currentValue['c']!;
      final oldD = unrelated.currentValue['d']!;
      var emissions = 0;
      final subscription = unrelated.stream.listen((_) => emissions++);
      addTearDown(subscription.cancel);
      await Future<void>.delayed(Duration.zero);
      final initialEmissions = emissions;
      expect(client.stateSubject.value['c']!.superGoalIds, isEmpty);
      if (localUndo) {
        await client.undo();
      } else {
        await persistence.save([
          DisableOp(
              id: 'remote-disable',
              hlcTimestamp: time.increment().increment().pack(),
              opId: firstId)
        ]);
      }
      await _pump(persistence, store);
      void check(bool enabled) {
        final state = client.stateSubject.value;
        expect(state['a']!.subGoalIds.toList(),
            enabled ? ['x', 'y'] : ['x', 'y', 'c']);
        expect(state['c']!.superGoalIds, enabled ? isEmpty : contains('a'));
        if (!enabled) {
          final expected = (parent('c', 'a').logEntry as AddParentLogEntry)
              .toJsonMap();
          expect(state['a']!.subGoalRelationships['c']!.toJsonMap(), expected);
          expect(state['c']!.superGoalRelationships['a']!.toJsonMap(), expected);
        }
        expect(state['a']!.superGoalIds, enabled ? contains('b') : isEmpty);
        expect(state['b']!.subGoalIds, enabled ? contains('a') : isEmpty);
        final fresh = client.watchGoals(['a', 'b', 'c']);
        addTearDown(fresh.dispose);
        for (final id in ['a', 'b', 'c']) {
          expect(watch.currentValue[id], same(state[id]),
              reason: 'existing $id');
          expect(fresh.currentValue[id], same(state[id]), reason: 'fresh $id');
        }
        expect(unrelated.currentValue['d'], same(oldD));
        expect(client.stateSubject.value['d'], same(oldD));
        expect(emissions, initialEmissions);
      }

      check(false);
      expect(client.isCurrentGoal(oldC), isFalse);
      if (localUndo) {
        await client.redo();
      } else {
        await persistence.save([
          EnableOp(
              id: 'remote-enable',
              hlcTimestamp: time.increment().increment().increment().pack(),
              opId: firstId)
        ]);
      }
      await _pump(persistence, store);
      check(true);
    });
  }

  for (final usePersistence in [false, true]) {
    test(
        'source changes update instances and watches (persistence=$usePersistence)',
        () async {
      final store = MemoryLocalStore();
      final persistence = usePersistence ? MemoryPersistenceService() : null;
      final client =
          SyncClient(localStore: store, persistenceService: persistence);
      await client.init();
      addTearDown(client.dispose);
      await client.modifyGoal(GoalDelta(id: 'source', text: 'Old'));
      await client.modifyGoal(GoalDelta(
        id: 'source',
        logEntry: CreateInstanceLogEntry(
            id: 'instance', creationTime: DateTime.now()),
      ));
      await client.modifyGoal(GoalDelta(
        id: 'instance',
        logEntry:
            CreateInstanceLogEntry(id: 'derived', creationTime: DateTime.now()),
      ));
      if (persistence != null) await _pump(persistence, store);
      final watch = client.watchGoals(['instance', 'derived']);
      addTearDown(watch.dispose);
      final oldInstance = watch.currentValue['instance']!;
      final oldDerived = watch.currentValue['derived']!;
      await client.modifyGoal(GoalDelta(id: 'source', text: 'New'));
      if (persistence != null) await _pump(persistence, store);

      void check(String text) {
        final fresh = client.watchGoals(['instance', 'derived']);
        addTearDown(fresh.dispose);
        for (final id in ['instance', 'derived']) {
          final resident = client.stateSubject.value[id]!;
          expect(resident.text, text, reason: id);
          expect(watch.currentValue[id], same(resident), reason: id);
          expect(fresh.currentValue[id], same(resident), reason: id);
          expect(client.isCurrentGoal(resident), isTrue, reason: id);
        }
      }

      check('New');
      expect(client.isCurrentGoal(oldInstance), isFalse);
      expect(client.isCurrentGoal(oldDerived), isFalse);
      final current = watch.currentValue['instance']!;
      await client.modifyGoal(GoalDelta(id: 'other', text: 'Other'));
      expect(watch.currentValue['instance'], same(current));
      await client.undo(); // unrelated edit
      await client.undo(); // source rename
      check('Old');
      await client.redo();
      check('New');
    });
  }

  for (final editedId in ['parent', 'other']) {
    test('watched parent stays current after syncing edit to $editedId',
        () async {
      final (client, persistence, store) = await _client();
      await client.loadGoal('parent');
      await client.loadGoal('other');
      final existing = client.watchGoals(['parent']);
      await _pump(persistence, store);
      await client.modifyGoal(GoalDelta(id: editedId, text: 'Edited'));
      await client.sync();
      await _pump(persistence, store);
      final fresh = client.watchGoals(['parent']);
      final resident = client.stateSubject.value['parent']!;
      expect(existing.currentValue['parent']!.text,
          editedId == 'parent' ? 'Edited' : 'Parent');
      expect(identical(existing.currentValue['parent'], resident), isTrue);
      expect(identical(fresh.currentValue['parent'], resident), isTrue);
      expect(client.isCurrentGoal(fresh.currentValue['parent']!), isTrue);
      existing.dispose();
      fresh.dispose();
      client.dispose();
    });
  }

  for (final scenario in [
    'local',
    'remote',
    'local-unloaded',
    'remote-unloaded',
    'load',
    'fold-load'
  ]) {
    test('unaffected watch stays current without emissions after $scenario',
        () async {
      var now = DateTime.now();
      final (client, persistence, store) = await _client(
        clock: () => now,
        baseFoldWindow: const Duration(minutes: 2),
      );
      await client.loadGoal('parent');
      if (scenario == 'local' || scenario == 'remote') {
        await client.loadGoal('other');
      }
      await client.modifyGoal(GoalDelta(id: 'parent', text: 'Edited parent'));
      await _pump(persistence, store);
      final watch = client.watchGoals(['parent']);
      addTearDown(() {
        watch.dispose();
        client.dispose();
      });
      final original = watch.currentValue['parent']!;
      var emissions = 0;
      final subscription = watch.stream.listen((_) => emissions++);
      await Future<void>.delayed(Duration.zero);
      final initialEmissions = emissions;
      if (scenario == 'fold-load') {
        now = now.add(const Duration(minutes: 5));
        expect(await client.debugAdvanceBase(), isTrue);
        await _pump(persistence, store);
      }
      final version = client.stateVersion;
      if (scenario == 'local' || scenario == 'local-unloaded') {
        await client.modifyGoal(GoalDelta(id: 'other', text: 'Local other'));
      } else if (scenario == 'remote' || scenario == 'remote-unloaded') {
        await persistence.save([
          DeltaOp(
            id: 'remote-other-watch',
            hlcTimestamp: HLC.now('remote').pack(),
            delta: GoalDelta(id: 'other', text: 'Remote other'),
          )
        ]);
        await _pump(persistence, store);
      } else {
        await client.loadGoal('other');
        expect(client.stateVersion, version);
      }
      await Future<void>.delayed(Duration.zero);
      final fresh = client.watchGoals(['parent']);
      expect(client.stateSubject.value['parent'], same(original));
      expect(watch.currentValue['parent'], same(original));
      expect(fresh.currentValue['parent'], same(original));
      expect(client.isCurrentGoal(original), isTrue);
      expect(emissions, initialEmissions);
      await subscription.cancel();
      fresh.dispose();
    });
  }

  test(
      'mixed remote batch updates affected watch and preserves unrelated watch',
      () async {
    final (client, persistence, store) = await _client();
    await client.loadGoal('parent');
    await client.loadGoal('child');
    await client.modifyGoal(GoalDelta(id: 'child', text: 'Edited child'));
    await _pump(persistence, store);
    final parent = client.watchGoals(['parent']);
    final child = client.watchGoals(['child']);
    addTearDown(() {
      parent.dispose();
      child.dispose();
      client.dispose();
    });
    final oldParent = parent.currentValue['parent']!;
    final oldChild = child.currentValue['child']!;
    var childEmissions = 0;
    final subscription = child.stream.listen((_) => childEmissions++);
    addTearDown(subscription.cancel);
    await Future<void>.delayed(Duration.zero);
    final initialEmissions = childEmissions;
    final now = HLC.now('remote-batch');
    await persistence.save([
      DeltaOp(
          id: 'batch-parent',
          hlcTimestamp: now.pack(),
          delta: GoalDelta(id: 'parent', text: 'New parent')),
      DeltaOp(
          id: 'batch-other',
          hlcTimestamp: now.increment().pack(),
          delta: GoalDelta(id: 'other', text: 'New other')),
    ]);
    await _pump(persistence, store);
    final fresh = client.watchGoals(['child']);
    addTearDown(fresh.dispose);
    expect(client.stateSubject.value['parent']!.text, 'New parent');
    expect(client.isCurrentGoal(oldParent), isFalse);
    expect(parent.currentValue['parent']!.text, 'New parent');
    expect(client.isCurrentGoal(parent.currentValue['parent']!), isTrue);
    expect(client.stateSubject.value['child'], same(oldChild));
    expect(child.currentValue['child'], same(oldChild));
    expect(fresh.currentValue['child'], same(oldChild));
    expect(client.isCurrentGoal(oldChild), isTrue);
    expect(childEmissions, initialEmissions);
  });

  test('loading goals into memory does not change the version', () async {
    final (client, persistence, store) = await _client();
    final before = client.stateVersion;

    expect((await client.loadGoal('parent'))?.text, 'Parent');
    expect((await client.loadGoal('child'))?.text, 'Child');
    await client.loadGoal('parent');
    await _pump(persistence, store);

    expect(client.stateVersion, before);
    client.dispose();
  });

  test('a local edit changes the version, also while it is in flight',
      () async {
    final (client, persistence, store) = await _client();
    await client.loadGoal('parent');
    final before = client.stateVersion;

    final edit = client.modifyGoal(GoalDelta(id: 'parent', text: 'Edited'));
    // The new op is in the unsynced ops before modifyGoal returns, and a
    // goal loaded now already shows it.
    expect(client.stateVersion, isNot(before));
    await edit;
    final afterEdit = client.stateVersion;
    expect(afterEdit, greaterThan(before));
    expect(client.stateSubject.value['parent']?.text, 'Edited');

    await _pump(persistence, store);
    expect(client.stateSubject.value['parent']?.text, 'Edited');
    client.dispose();
  });

  test('undo and redo change the version', () async {
    final (client, persistence, store) = await _client();
    await client.loadGoal('parent');
    await client.modifyGoal(GoalDelta(id: 'parent', text: 'Edited'));
    await _pump(persistence, store);

    final beforeUndo = client.stateVersion;
    await client.undo();
    expect(client.stateSubject.value['parent']?.text, 'Parent');
    expect(client.stateVersion, greaterThan(beforeUndo));

    final beforeRedo = client.stateVersion;
    await client.redo();
    expect(client.stateSubject.value['parent']?.text, 'Edited');
    expect(client.stateVersion, greaterThan(beforeRedo));
    client.dispose();
  });

  test('ops from another client change the version', () async {
    final (client, persistence, store) = await _client();
    await client.loadGoal('parent');
    final before = client.stateVersion;

    await persistence.save([
      DeltaOp(
        id: 'remote-edit',
        hlcTimestamp: HLC.now('other').pack(),
        delta: GoalDelta(id: 'parent', text: 'Remote'),
      ),
    ]);
    await _pump(persistence, store);

    expect(client.stateSubject.value['parent']?.text, 'Remote');
    expect(client.stateVersion, greaterThan(before));
    client.dispose();
  });

  test('sync and log out change the version', () async {
    final (client, persistence, store) = await _client();
    await client.loadGoal('parent');

    final beforeSync = client.stateVersion;
    await client.sync();
    expect(client.stateVersion, greaterThan(beforeSync));

    final beforeLogOut = client.stateVersion;
    await client.logOut();
    expect(client.stateSubject.value, isEmpty);
    expect(client.stateVersion, greaterThan(beforeLogOut));
    client.dispose();
  });

  test('folding the base does not change the version', () async {
    var now = DateTime.now();
    final (client, persistence, store) = await _client(
      clock: () => now,
      baseFoldWindow: const Duration(minutes: 2),
    );
    await client.loadGoal('parent');
    await client.modifyGoal(GoalDelta(id: 'parent', text: 'Edited'));
    await _pump(persistence, store);

    final before = client.stateVersion;
    now = now.add(const Duration(minutes: 5));
    expect(await client.debugAdvanceBase(), isTrue);
    await _pump(persistence, store);

    expect(client.stateSubject.value['parent']?.text, 'Edited');
    expect(client.stateVersion, before);
    client.dispose();
  });

  test('isCurrentGoal holds for the goals the client shows now only', () async {
    final (client, persistence, store) = await _client();
    final watch = client.watchGoals(['parent']);
    await client.loadGoal('parent');
    await _pump(persistence, store);

    final shown = client.stateSubject.value['parent']!;
    expect(client.isCurrentGoal(shown), isTrue);
    final watched = watch.currentValue['parent']!;
    expect(client.isCurrentGoal(watched), isTrue);
    expect(client.isCurrentGoal(shown.clone()), isFalse);

    await client.modifyGoal(GoalDelta(id: 'parent', text: 'Edited'));
    await _pump(persistence, store);
    expect(client.isCurrentGoal(shown), isFalse);
    expect(client.isCurrentGoal(watched), isFalse);
    expect(client.isCurrentGoal(client.stateSubject.value['parent']!), isTrue);
    final watchedAfterEdit = watch.currentValue['parent']!;
    expect(watchedAfterEdit.text, 'Edited');
    expect(client.isCurrentGoal(watchedAfterEdit), isTrue);

    final unknown =
        Goal(id: 'unknown', text: 'Unknown', creationTime: DateTime.now());
    expect(client.isCurrentGoal(unknown), isFalse);
    watch.dispose();
    client.dispose();
  });
}
