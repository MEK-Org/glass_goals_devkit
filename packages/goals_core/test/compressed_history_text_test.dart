import 'package:goals_core/model.dart';
import 'package:goals_core/sync.dart';
import 'package:goals_core/util.dart';
import 'package:test/test.dart';

final _t0 = DateTime.utc(2026, 12, 1, 10, 0, 0);
final _t1 = DateTime.utc(2026, 12, 1, 10, 1, 0);
final _t2 = DateTime.utc(2026, 12, 1, 10, 2, 0);

const _parentUuid = '11111111-1111-4111-8111-111111111111';
const _childUuid = '22222222-2222-4222-8222-222222222222';
const _noteUuid = '33333333-3333-4333-8333-333333333333';
const _emptyNoteUuid = '44444444-4444-4444-8444-444444444444';
const _summaryUuid = '55555555-5555-4555-8555-555555555555';
const _parentCtxUuid = '66666666-6666-4666-8666-666666666666';
const _docUuid = '77777777-7777-4777-8777-777777777777';

Goal _goalWithLog({
  required String id,
  required DateTime creationTime,
  required String text,
  List<GoalLogEntry> entries = const [],
}) {
  final goal = Goal(id: id, creationTime: creationTime, text: text);
  for (final entry in entries) {
    goal.prependEntry(entry);
  }
  return goal;
}

void main() {
  group('computeCompressedHistory checks entry.text before loadString (#93)',
      () {
    test(
        'preserves inline text for all TextGoalLogEntry kinds without calling loadString',
        () async {
      final parent = Goal(id: _parentUuid, creationTime: _t0, text: 'Parent');
      final child = _goalWithLog(
        id: _childUuid,
        creationTime: _t0,
        text: 'Child',
        entries: [
          NoteLogEntry(
              id: _noteUuid, creationTime: _t1, text: 'Inline note body'),
          NoteLogEntry(id: _emptyNoteUuid, creationTime: _t1, text: ''),
          SetSummaryEntry(
              id: _summaryUuid, creationTime: _t1, text: 'Inline summary'),
          ParentContextCommentEntry(
              id: _parentCtxUuid,
              creationTime: _t1,
              parentId: _parentUuid,
              text: 'Inline parent context'),
          DocumentContentsEntry(
              id: _docUuid,
              creationTime: _t1,
              text: 'See #gg://$_parentUuid/comp# for details.'),
        ],
      );

      final loadedKeys = <String>[];
      final compressed = await computeCompressedHistory(
        {_parentUuid: parent, _childUuid: child},
        (id) async {
          loadedKeys.add(id);
          return null;
        },
      );

      expect(loadedKeys, isEmpty,
          reason: 'inline entry.text should be used without calling loadString');

      final entries = compressed
          .whereType<DeltaOp>()
          .map((op) => op.delta.logEntry)
          .whereType<GoalLogEntry>()
          .toList();

      final note = entries.whereType<NoteLogEntry>().firstWhere(
          (e) => e.id == Cupid.toNewId(_noteUuid));
      expect(note.text, equals('Inline note body'));

      final emptyNote = entries.whereType<NoteLogEntry>().firstWhere(
          (e) => e.id == Cupid.toNewId(_emptyNoteUuid));
      expect(emptyNote.text, equals(''));

      final summary = entries.whereType<SetSummaryEntry>().single;
      expect(summary.text, equals('Inline summary'));

      final parentCtx = entries.whereType<ParentContextCommentEntry>().single;
      expect(parentCtx.text, equals('Inline parent context'));

      final doc = entries.whereType<DocumentContentsEntry>().single;
      expect(
        doc.text,
        equals('See #gg://${Cupid.toNewId(_parentUuid)}/comp# for details.'),
      );
    });

    test(
        'falls back to loadString when entry.text is null and preserves null if absent',
        () async {
      final parent = Goal(id: _parentUuid, creationTime: _t0, text: 'Parent');
      final child = _goalWithLog(
        id: _childUuid,
        creationTime: _t0,
        text: 'Child',
        entries: [
          NoteLogEntry(id: _noteUuid, creationTime: _t1, text: null),
          NoteLogEntry(id: _emptyNoteUuid, creationTime: _t1, text: null),
          SetSummaryEntry(id: _summaryUuid, creationTime: _t1, text: null),
          ParentContextCommentEntry(
              id: _parentCtxUuid,
              creationTime: _t1,
              parentId: _parentUuid,
              text: null),
          DocumentContentsEntry(id: _docUuid, creationTime: _t1, text: null),
        ],
      );

      final stored = <String, String>{
        _noteUuid: 'Stored note',
        _summaryUuid: 'Stored summary',
        _parentCtxUuid: 'Stored parent context',
        _docUuid: 'Ref #gg://$_parentUuid/comp#',
      };
      final loadedKeys = <String>[];
      final compressed = await computeCompressedHistory(
        {_parentUuid: parent, _childUuid: child},
        (id) async {
          loadedKeys.add(id);
          return stored[id];
        },
      );

      expect(
        loadedKeys,
        unorderedEquals(
            [_noteUuid, _emptyNoteUuid, _summaryUuid, _parentCtxUuid, _docUuid]),
      );

      final entries = compressed
          .whereType<DeltaOp>()
          .map((op) => op.delta.logEntry)
          .whereType<GoalLogEntry>()
          .toList();

      expect(
        entries
            .whereType<NoteLogEntry>()
            .firstWhere((e) => e.id == Cupid.toNewId(_noteUuid))
            .text,
        equals('Stored note'),
      );
      expect(
        entries
            .whereType<NoteLogEntry>()
            .firstWhere((e) => e.id == Cupid.toNewId(_emptyNoteUuid))
            .text,
        isNull,
      );
      expect(entries.whereType<SetSummaryEntry>().single.text,
          equals('Stored summary'));
      expect(entries.whereType<ParentContextCommentEntry>().single.text,
          equals('Stored parent context'));
      expect(
        entries.whereType<DocumentContentsEntry>().single.text,
        equals('Ref #gg://${Cupid.toNewId(_parentUuid)}/comp#'),
      );
    });

    test(
        'preserves text after cold restart when unsynced op string write was dropped',
        () async {
      final repo = _DroppingStringsRepo();
      final first = SyncClient(localStore: CachingLocalStore(repo: repo));
      await first.init();
      await first.modifyGoal(GoalDelta(id: _childUuid, text: 'Migrated Goal'));
      await first.modifyGoal(GoalDelta(
        id: _childUuid,
        logEntry: DocumentContentsEntry(
          id: _docUuid,
          creationTime: _t2,
          text: 'Unsynced migration document',
        ),
      ));
      first.dispose();

      final cold = SyncClient(localStore: CachingLocalStore(repo: repo));
      await cold.init();

      expect(await cold.loadString(_docUuid), isNull);

      final compressed = await computeCompressedHistory(
        cold.stateSubject.value,
        cold.loadString,
      );
      final doc = compressed
          .whereType<DeltaOp>()
          .map((op) => op.delta.logEntry)
          .whereType<DocumentContentsEntry>()
          .single;
      expect(doc.text, equals('Unsynced migration document'));
      cold.dispose();
    });
  });

  group('diffGoals parent context checks entry.text before loadString (#93)',
      () {
    test('compares inline parentContext text without calling loadString',
        () async {
      final wc = WorldContext(time: _t2);
      final goalA = _goalWithLog(
        id: _childUuid,
        creationTime: _t0,
        text: 'Child',
        entries: [
          ParentContextCommentEntry(
            id: _parentCtxUuid,
            creationTime: _t1,
            parentId: _parentUuid,
            text: 'Context A',
          ),
        ],
      );
      final goalBSame = _goalWithLog(
        id: Cupid.toNewId(_childUuid),
        creationTime: _t0,
        text: 'Child',
        entries: [
          ParentContextCommentEntry(
            id: Cupid.toNewId(_parentCtxUuid),
            creationTime: _t1,
            parentId: Cupid.toNewId(_parentUuid),
            text: 'Context A',
          ),
        ],
      );
      final goalBDiff = _goalWithLog(
        id: Cupid.toNewId(_childUuid),
        creationTime: _t0,
        text: 'Child',
        entries: [
          ParentContextCommentEntry(
            id: Cupid.toNewId(_parentCtxUuid),
            creationTime: _t1,
            parentId: Cupid.toNewId(_parentUuid),
            text: 'Context B',
          ),
        ],
      );

      final loadedA = <String>[];
      final loadedB = <String>[];

      final sameDiff = await diffGoals(
        wc,
        {_childUuid: goalA},
        GoalPath([_childUuid]),
        {goalBSame.id: goalBSame},
        GoalPath([goalBSame.id]),
        (id) async {
          loadedA.add(id);
          return null;
        },
        (id) async {
          loadedB.add(id);
          return null;
        },
      );
      expect(sameDiff, isEmpty);
      expect(loadedA, isEmpty);
      expect(loadedB, isEmpty);

      final differentDiff = await diffGoals(
        wc,
        {_childUuid: goalA},
        GoalPath([_childUuid]),
        {goalBDiff.id: goalBDiff},
        GoalPath([goalBDiff.id]),
        (id) async {
          loadedA.add(id);
          return null;
        },
        (id) async {
          loadedB.add(id);
          return null;
        },
      );
      expect(differentDiff, contains('parent context text $_parentUuid'));
      expect(loadedA, isEmpty);
      expect(loadedB, isEmpty);
    });

    test('falls back to loadString when parentContext entry.text is null',
        () async {
      final wc = WorldContext(time: _t2);
      final goalA = _goalWithLog(
        id: _childUuid,
        creationTime: _t0,
        text: 'Child',
        entries: [
          ParentContextCommentEntry(
            id: _parentCtxUuid,
            creationTime: _t1,
            parentId: _parentUuid,
            text: null,
          ),
        ],
      );
      final goalB = _goalWithLog(
        id: Cupid.toNewId(_childUuid),
        creationTime: _t0,
        text: 'Child',
        entries: [
          ParentContextCommentEntry(
            id: Cupid.toNewId(_parentCtxUuid),
            creationTime: _t1,
            parentId: Cupid.toNewId(_parentUuid),
            text: null,
          ),
        ],
      );

      final diff = await diffGoals(
        wc,
        {_childUuid: goalA},
        GoalPath([_childUuid]),
        {goalB.id: goalB},
        GoalPath([goalB.id]),
        (id) async => 'Context A',
        (id) async => 'Context B',
      );
      expect(diff, contains('parent context text $_parentUuid'));
    });
  });
}

class _DroppingStringsRepo extends MemorySyncRepository {
  @override
  Future<void> storeString(String key, String value) async {}
}
