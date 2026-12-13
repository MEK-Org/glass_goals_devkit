import 'dart:async';
import 'package:goals_core/model.dart' show Goal;
import 'package:goals_core/sync.dart';
import 'package:hlc/hlc.dart';
import 'package:test/test.dart';

class PausingStore extends MemoryLocalStore {
  Completer<void>? entered;
  Completer<void>? release;
  @override
  Future<void> settled() async {
    await super.settled();
    final gate = release;
    if (gate != null) {
      release = null;
      entered!.complete();
      await gate.future;
    }
  }
}

class ObservingClient extends SyncClient {
  ObservingClient(MemoryPersistenceService persistence, PausingStore store)
      : super(persistenceService: persistence, localStore: store);
  (String?, int)? beforeColdLoad;
  (String?, int)? afterColdLoad;
  @override
  Future<Goal?> loadGoal(String goalId) async {
    if (goalId == 'other') {
      beforeColdLoad = (stateSubject.value['parent']?.text, stateVersion);
    }
    final result = await super.loadGoal(goalId);
    if (goalId == 'other') {
      afterColdLoad = (stateSubject.value['parent']?.text, stateVersion);
    }
    return result;
  }
}

Future<(ObservingClient, MemoryPersistenceService, PausingStore)>
    setup() async {
  final persistence = MemoryPersistenceService();
  final store = PausingStore();
  final t = HLC.now('producer');
  final ops = [
    DeltaOp(
        id: 'parent-op',
        hlcTimestamp: t.pack(),
        delta: GoalDelta(
            id: 'parent',
            text: 'Parent',
            logEntry: AddParentLogEntry(
                id: 'pa', creationTime: DateTime(2026), parentId: 'missing'))),
    DeltaOp(
        id: 'other-op',
        hlcTimestamp: t.increment().pack(),
        delta: GoalDelta(
            id: 'other',
            text: 'Other',
            logEntry: AddParentLogEntry(
                id: 'oa', creationTime: DateTime(2026), parentId: 'missing'))),
  ];
  await persistence.save(ops);
  await store.storeSyncedOps(ops);
  store.cursor = ops.last.hlcTimestamp;
  await persistence.settled;
  final client = ObservingClient(persistence, store);
  await client.init();
  await client.loadGoal('parent');
  return (client, persistence, store);
}

void assertVisibility(ObservingClient client, String text) {
  expect(client.beforeColdLoad, isNotNull);
  expect(client.afterColdLoad, isNotNull);
  expect(client.beforeColdLoad!.$1, 'Parent');
  expect(client.afterColdLoad!.$1, text);
  expect(client.afterColdLoad!.$2, greaterThan(client.beforeColdLoad!.$2),
      reason: 'new visible text must never share the old text version');
}

void main() {
  test('ordinary cold and warm loads leave the version stable', () async {
    final (client, _, _) = await setup();
    final version = client.stateVersion;
    await client.loadGoal('other');
    await client.loadGoal('other');
    expect(client.stateVersion, version);
    client.dispose();
  });
  test('debug-added unsynced ops advance the version', () async {
    final (client, _, _) = await setup();
    final before = client.stateVersion;
    final op = DeltaOp(
        id: 'debug-parent',
        hlcTimestamp: HLC.now('debug').pack(),
        delta: GoalDelta(id: 'parent', text: 'Debug'));
    await client.debugAddUnsyncedOps([op.toJson()]);
    expect(client.stateVersion, greaterThan(before));
    client.dispose();
  });
  test('local batch changes version at first visibility during cold load',
      () async {
    final (client, _, _) = await setup();
    await client.modifyGoals([
      GoalDelta(id: 'parent', text: 'Local'),
      GoalDelta(id: 'other', text: 'Other2')
    ]);
    assertVisibility(client, 'Local');
    client.dispose();
  });
  test('remote batch changes version at first visibility during cold load',
      () async {
    final (client, persistence, _) = await setup();
    final t = HLC.now('remote');
    await persistence.save([
      DeltaOp(
          id: 'remote-parent',
          hlcTimestamp: t.pack(),
          delta: GoalDelta(id: 'parent', text: 'Remote')),
      DeltaOp(
          id: 'remote-other',
          hlcTimestamp: t.increment().pack(),
          delta: GoalDelta(id: 'other', text: 'Other2')),
    ]);
    await persistence.settled;
    for (var i = 0; i < 100 && client.afterColdLoad == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    assertVisibility(client, 'Remote');
    client.dispose();
  });
  test('pull changes version at first visibility during paused sync', () async {
    final (client, persistence, store) = await setup();
    persistence.ops.add(DeltaOp(
        id: 'pulled-parent',
        hlcTimestamp: HLC.now('remote').pack(),
        delta: GoalDelta(id: 'parent', text: 'Pull')));
    store.entered = Completer<void>();
    store.release = Completer<void>();
    final release = store.release!;
    final sync = client.sync();
    await store.entered!.future.timeout(const Duration(seconds: 5));
    await client.loadGoal('other');
    release.complete();
    await sync;
    assertVisibility(client, 'Pull');
    client.dispose();
  });
  test('stale watch is not current when a load exposes pulled state', () async {
    final (client, persistence, store) = await setup();
    final watch = client.watchGoals(['parent']);
    expect(watch.currentValue['parent']?.text, 'Parent');
    persistence.ops.add(DeltaOp(
        id: 'pulled-watch-parent',
        hlcTimestamp: HLC.now('remote').pack(),
        delta: GoalDelta(id: 'parent', text: 'Pull')));
    store.entered = Completer<void>();
    store.release = Completer<void>();
    final release = store.release!;
    final sync = client.sync();
    try {
      await store.entered!.future.timeout(const Duration(seconds: 5));
      await client.loadGoal('other');
      final stale = watch.currentValue['parent']!;
      final current = client.stateSubject.value['parent']!;
      expect(stale.text, 'Parent');
      expect(current.text, 'Pull');
      expect(client.isCurrentGoal(current), isTrue);
      expect(client.isCurrentGoal(stale), isFalse);
    } finally {
      release.complete();
      await sync;
      watch.dispose();
      client.dispose();
    }
  });
}
