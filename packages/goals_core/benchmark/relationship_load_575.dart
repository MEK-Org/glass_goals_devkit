// #575: time complete cold loadGoal calls in a 2,020-goal synthetic graph.
// From packages/goals_core: DOC575_RUNS=1 dart run benchmark/relationship_load_575.dart
// Run the same script on each revision; it includes replay and fanout costs.
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:goals_core/sync.dart';
import 'package:hlc/hlc.dart';

Future<void> main() async {
  final allRuns = <Object>[];
  final runs = int.parse(Platform.environment['DOC575_RUNS'] ?? '2');
  for (var run = 0; run < runs; run++) {
    final store = MemoryLocalStore();
    final persistence = MemoryPersistenceService();
    var clock = HLC.now('relationship-bench');
    final ops = <Op>[];
    for (var i = 0; i < 20; i++) {
      clock = clock.increment();
      ops.add(DeltaOp(
          id: 'parent-op-$i',
          hlcTimestamp: clock.pack(),
          delta: GoalDelta(id: 'parent-$i', text: 'Parent $i')));
    }
    for (var i = 0; i < 2000; i++) {
      clock = clock.increment();
      ops.add(DeltaOp(
          id: 'op-$i',
          hlcTimestamp: clock.pack(),
          delta: GoalDelta(
              id: 'goal-$i',
              text: 'Goal $i',
              logEntry: AddParentLogEntry(
                  id: 'edge-$i',
                  creationTime: DateTime(2026),
                  parentId: 'parent-${i ~/ 100}'))));
    }
    await persistence.save(ops);
    await store.storeSyncedOps(ops);
    store.cursor = ops.last.hlcTimestamp;
    await persistence.settled;
    final client = SyncClient(
        localStore: store,
        persistenceService: persistence,
        residentSoftCap: 2200);
    await client.init();
    for (var i = 0; i < 20; i++) {
      if (await client.loadGoal('parent-$i') == null) {
        throw StateError('missing parent-$i');
      }
    }
    final times = <int>[];
    for (var i = 0; i < 2000; i++) {
      final timer = Stopwatch()..start();
      final goal = await client.loadGoal('goal-$i');
      timer.stop();
      if (goal == null) throw StateError('missing goal-$i');
      times.add(timer.elapsedMicroseconds);
    }
    Map<String, Object> describe(List<int> values) {
      final sorted = [...values]..sort();
      return {
        'n': values.length,
        'totalMs': values.reduce((a, b) => a + b) / 1000,
        'p50Ms': sorted[(values.length * .5).ceil() - 1] / 1000,
        'p95Ms': sorted[(values.length * .95).ceil() - 1] / 1000
      };
    }

    allRuns.add({
      'all': describe(times),
      'last500': describe(times.sublist(1500)),
      'residentCount': client.stateSubject.value.length
    });
    client.dispose();
  }
  print('RELATIONSHIP_BENCH ${jsonEncode(allRuns)}');
}
