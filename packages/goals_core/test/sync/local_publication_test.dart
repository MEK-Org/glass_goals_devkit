import 'dart:async';

import 'package:goals_core/sync.dart';
import 'package:test/test.dart';

class _GatedStore extends MemoryLocalStore {
  final release = Completer<void>();

  @override
  Future<void> setUnsyncedOps(Iterable<Op> ops) async {
    await super.setUnsyncedOps(ops);
    await release.future;
  }
}

class _RollingBackStore extends MemoryLocalStore {
  @override
  Future<void> setUnsyncedOps(Iterable<Op> ops) async {
    final previous = getUnsyncedOps().toList();
    await super.setUnsyncedOps(ops);
    await super.setUnsyncedOps(previous);
    throw StateError('disk full');
  }
}

void main() {
  test('a fresh goal publishes before its first write settles', () async {
    final store = _GatedStore();
    final client = SyncClient(localStore: store);
    addTearDown(client.dispose);
    await client.init();
    const id = 'fresh';
    expect(client.stateSubject.value.containsKey(id), isFalse);
    final edit = client.modifyGoal(GoalDelta(id: id, text: 'new'));
    expect(client.stateSubject.value[id]?.text, 'new');
    expect(client.getRootGoalIds(), contains(id));
    expect((await client.loadGoal(id))?.text, 'new');
    store.release.complete();
    await edit;
    await client.undo();
    expect(client.stateSubject.value.containsKey(id), isFalse);
    await client.redo();
    expect(client.stateSubject.value[id]?.text, 'new');
  });

  test('a failed pending write restores the store snapshot', () async {
    final client = SyncClient(localStore: _RollingBackStore());
    addTearDown(client.dispose);
    await client.init();
    await client.loadGoal('g');
    final watch = client.watchGoals(['g']);
    addTearDown(watch.dispose);
    await Future<void>.delayed(Duration.zero);
    final edit = client.modifyGoal(GoalDelta(id: 'g', text: 'temporary'));
    expect(watch.currentValue['g']?.text, 'temporary');
    await expectLater(edit, throwsStateError);
    expect(client.stateSubject.value['g'], isNull);
    expect(watch.currentValue['g'], isNull);
  });

  test('explicit sync cannot upload a visible edit before its write', () async {
    final store = _GatedStore();
    final server = MemoryPersistenceService();
    final client = SyncClient(localStore: store, persistenceService: server);
    addTearDown(client.dispose);
    await client.init();
    await client.loadGoal('g');
    final edit = client.modifyGoal(GoalDelta(id: 'g', text: 'draft'));
    await client.sync();
    expect(server.ops, isEmpty);
    store.release.complete();
    await edit;
    expect(server.ops, hasLength(1));
  });

  test('loaded edits publish before the write settles, including undo and redo',
      () async {
    final store = _GatedStore();
    final client = SyncClient(localStore: store);
    addTearDown(client.dispose);
    await client.init();
    await client.loadGoal('g');
    final watch = client.watchGoals(['g']);
    addTearDown(watch.dispose);
    final seen = <String?>[];
    watch.stream.listen((goals) => seen.add(goals['g']?.text));
    await Future<void>.delayed(Duration.zero);
    seen.clear();

    final first = client.modifyGoal(GoalDelta(id: 'g', text: 'one'));
    expect(client.stateSubject.value['g']?.text, 'one');
    expect(watch.currentValue['g']?.text, 'one');
    expect(seen, ['one']);
    final second = client.modifyGoal(GoalDelta(id: 'g', text: 'two'));
    expect(seen, ['one', 'two']);
    store.release.complete();
    await Future.wait([first, second]);
    expect(seen, ['one', 'two']);
    final undo = client.undo();
    expect(seen.last, 'one');
    await undo;
    final redo = client.redo();
    expect(seen.last, 'two');
    await redo;
  });

  test('listener edits and watch removals preserve publication order', () async {
    final client = SyncClient(localStore: MemoryLocalStore());
    addTearDown(client.dispose);
    await client.init();
    await client.loadGoal('g');
    final watch = client.watchGoals(['g']);
    addTearDown(watch.dispose);
    Future<void>? nested;
    client.stateSubject.listen((goals) {
      if (goals['g']?.text == 'first') {
        nested = client.modifyGoal(GoalDelta(id: 'g', text: 'second'));
      }
    });
    watch.stream.listen((goals) {
      if (goals['g']?.text == 'second') watch.remove('g');
    });
    final seen = <String?>[];
    watch.stream.listen((goals) => seen.add(goals['g']?.text));
    await Future<void>.delayed(Duration.zero);
    seen.clear();
    final edit = client.modifyGoal(GoalDelta(id: 'g', text: 'first'));
    expect(seen, ['first', 'second', null]);
    expect(client.stateSubject.value['g']?.text, 'second');
    await Future.wait([edit, nested!]);
  });
}
