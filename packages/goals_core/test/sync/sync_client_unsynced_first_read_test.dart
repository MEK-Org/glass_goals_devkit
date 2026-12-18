import 'package:goals_core/model.dart' show Goal;
import 'package:goals_core/sync.dart';
import 'package:test/test.dart';

/// A goal whose ops are all still unsynced has nothing in the store's goal
/// index, so its first `loadGoal` takes the empty indexed-op path. The goal
/// is already resident: the unsynced ops are applied on top of the base on
/// every emission. The first read must return that goal, as every later
/// read does. See https://github.com/MEK-Org/glass_goals_devkit/issues/91.

/// Writes a chapter and a child with a document through one session and
/// returns a second session over the same repository, after a reload. All
/// three ops are still unsynced: there is no persistence service.
Future<({SyncClient writer, SyncClient reader})> _reloadOverUnsyncedOps() async {
  final writer = SyncClient();
  await writer.init();
  await writer.modifyGoal(GoalDelta(id: 'ch3', text: 'Chapter'));
  await writer.modifyGoal(GoalDelta(
    id: 'source',
    text: 'Source',
    logEntry: AddParentLogEntry(
      id: 'p_source',
      parentId: 'ch3',
      creationTime: DateTime(2026),
    ),
  ));
  await writer.modifyGoal(GoalDelta(
    id: 'source',
    logEntry: DocumentContentsEntry(
      id: 'd_source',
      text: '![source](gg://a/authoritative.pdf)',
      creationTime: DateTime(2026),
    ),
  ));

  final reader = SyncClient(
    localStore:
        CachingLocalStore(repo: (writer.localStore as CachingLocalStore).repo),
  );
  await reader.init();
  return (writer: writer, reader: reader);
}

Future<void> _drain() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('first loadGoal of a goal with only unsynced ops', () {
    late SyncClient writer;
    late SyncClient reader;

    setUp(() async {
      final clients = await _reloadOverUnsyncedOps();
      writer = clients.writer;
      reader = clients.reader;
    });

    tearDown(() {
      reader.dispose();
      writer.dispose();
    });

    test('returns the resident child with its document (issue script)',
        () async {
      expect(reader.localStore.getUnsyncedOps(), hasLength(3),
          reason: 'precondition: every op is still unsynced');
      await reader.loadGoal('ch3');
      final before = reader.stateSubject.value['source'];
      expect(before?.id, 'source', reason: 'precondition: child is resident');

      final first = await reader.loadGoal('source');
      final after = reader.stateSubject.value['source'];
      final second = await reader.loadGoal('source');

      expect(first?.id, 'source', reason: 'first read missed a resident child');
      expect(first, same(after));
      expect(second, same(first));
      expect(first!.text, 'Source');
      expect(first.superGoalIds, contains('ch3'));
      expect(
        first.log.whereType<DocumentContentsEntry>().single.id,
        'd_source',
      );
    });

    test('returns the child without loading its parent first', () async {
      expect(reader.stateSubject.value['source']?.id, 'source',
          reason: 'precondition: child is resident');

      final first = await reader.loadGoal('source');

      expect(first?.id, 'source');
      expect(first, same(reader.stateSubject.value['source']));
      expect(await reader.loadGoal('source'), same(first));
    });

    test('GoalRef.goal reads the resident child on the first load', () async {
      final ref = await reader.loadGoalRef('source');
      expect(ref.goal?.id, 'source');
      expect(ref.goal, same(reader.stateSubject.value['source']));
      await ref.dispose();
    });

    test('still returns null for an id with no ops', () async {
      expect(reader.stateSubject.value.containsKey('missing'), isFalse);

      expect(await reader.loadGoal('missing'), isNull);
      expect(await reader.loadGoal('missing'), isNull);
      expect(reader.stateSubject.value.containsKey('missing'), isFalse);
    });

    test('leaves the state, the sync cursor and a watch unchanged', () async {
      // The watch starts its own load of the child; read it in the same
      // turn, so both loads take the empty indexed-op path together.
      final watch = reader.watchGoals(['source']);
      final watched = watch.currentValue['source'];
      expect(watched?.id, 'source', reason: 'precondition: watch sees child');

      final cursorBefore = reader.syncSubject.value;
      final stateBefore = reader.stateSubject.value;
      final cursors = <String?>[];
      final states = <Map<String, Goal>>[];
      final watches = <Map<String, Goal>>[];
      final cursorSub = reader.syncSubject.skip(1).listen(cursors.add);
      final stateSub = reader.stateSubject.skip(1).listen(states.add);
      final watchSub = watch.stream.skip(1).listen(watches.add);

      final first = await reader.loadGoal('source');
      await _drain();

      expect(first, same(watched));
      expect(reader.syncSubject.value, cursorBefore);
      expect(cursors, isEmpty);
      expect(reader.stateSubject.value, same(stateBefore));
      expect(states, isEmpty);
      for (final emitted in watches) {
        expect(emitted['source'], same(watched));
      }
      expect(watch.currentValue['source'], same(watched));

      await cursorSub.cancel();
      await stateSub.cancel();
      await watchSub.cancel();
      await watch.dispose();
    });

    test('a later edit after the first read reaches every read path',
        () async {
      final first = await reader.loadGoal('source');
      expect(first?.text, 'Source');

      await reader.modifyGoal(GoalDelta(id: 'source', text: 'Edited'));

      expect(reader.stateSubject.value['source']?.text, 'Edited');
      expect((await reader.loadGoal('source'))?.text, 'Edited');
    });
  });
}
