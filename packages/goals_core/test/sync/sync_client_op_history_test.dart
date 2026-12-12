// glass_goals#573: the debug op history of a goal lists every op the client
// knows touches it, in HLC order: undone edits stay, marked disabled, beside
// the DisableOp/EnableOp ops app-level Undo and Redo write.
import 'dart:async';

import 'package:collection/collection.dart';
import 'package:goals_core/sync.dart';
import 'package:test/test.dart';

/// Accepts every save and holds its listener echo until [releaseEchoes].
/// [loadString] knows no strings, so a restarted client's entry text must
/// come from its own strings store.
class _EchoServer implements PersistenceService {
  final committed = <Op>[];
  final _pending = <Op>[];
  final _controller = StreamController<(Iterable<Op>, String)>.broadcast();

  @override
  Future<void> save(Iterable<Op> ops) async {
    committed.addAll(ops);
    _pending.addAll(ops);
  }

  Future<void> releaseEchoes() async {
    final ops = [..._pending];
    _pending.clear();
    for (final op in ops) {
      _controller.add(([op], op.hlcTimestamp));
      await _drain();
    }
  }

  @override
  Future<LoadOpsResp> load({String? cursor, int? limit}) async {
    final ops = committed
        .where((op) => cursor == null || op.hlcTimestamp.compareTo(cursor) > 0)
        .sorted((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp))
        .take(limit ?? 1 << 30)
        .toList();
    return LoadOpsResp(
        ops: ops, cursor: ops.isEmpty ? cursor : ops.last.hlcTimestamp);
  }

  @override
  Future<String?> loadString(String entryId) async => null;

  @override
  Future<int> count({String? cursor}) async => committed.length;

  @override
  Stream<(Iterable<Op>, String)> stream(String? cursor) => _controller.stream;
}

Future<void> _drain() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

GoalDelta _contents(String goalId, String entryId, String text) => GoalDelta(
      id: goalId,
      logEntry: DocumentContentsEntry(
        id: entryId,
        creationTime: DateTime.utc(2026, 12, 12),
        text: text,
      ),
    );

/// One row per op, in the form the assertions compare: kind, the edited
/// entry or the target op, in-effect state and sync state.
List<String> _rows(Iterable<OpHistoryEntry> history,
    Map<String, String> names) {
  String name(String? opId) => names[opId] ?? '?$opId';
  return [
    for (final entry in history)
      switch (entry.op) {
        DisableOp(opId: final target) =>
          'undo of ${name(target)} [${entry.syncState.name}]',
        EnableOp(opId: final target) =>
          'redo of ${name(target)} [${entry.syncState.name}]',
        _ => '${name(entry.op.id)} '
            '${entry.inEffect == true ? 'in effect' : 'disabled'} '
            '"${entry.entryText ?? ''}" [${entry.syncState.name}]',
      }
  ];
}

/// Names the goal's delta ops by the order they were made.
Future<Map<String, String>> _deltaNames(SyncClient client, String goalId,
    List<String> labels) async {
  final deltas = (await client.loadOpHistoryForGoal(goalId))
      .map((entry) => entry.op)
      .whereType<DeltaOp>()
      .toList();
  expect(deltas.length, labels.length, reason: 'delta ops for $goalId');
  return {for (var i = 0; i < labels.length; i++) deltas[i].id: labels[i]};
}

void main() {
  group('SyncClient.loadOpHistoryForGoal (#573)', () {
    test('lists an undone edit with its undo and redo, in HLC order',
        () async {
      final client = SyncClient();
      await client.init();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Goal'));
      await client.modifyGoal(_contents('g', 'doc-1', 'first'));
      await client.modifyGoal(_contents('g', 'doc-2', 'second'));
      final names =
          await _deltaNames(client, 'g', ['create', 'edit 1', 'edit 2']);

      await client.undo();
      expect(_rows(await client.loadOpHistoryForGoal('g'), names), [
        'create in effect "" [unsynced]',
        'edit 1 in effect "first" [unsynced]',
        'edit 2 disabled "second" [unsynced]',
        'undo of edit 2 [unsynced]',
      ]);

      await client.redo();
      final history = await client.loadOpHistoryForGoal('g');
      expect(_rows(history, names), [
        'create in effect "" [unsynced]',
        'edit 1 in effect "first" [unsynced]',
        'edit 2 in effect "second" [unsynced]',
        'undo of edit 2 [unsynced]',
        'redo of edit 2 [unsynced]',
      ]);
      expect(history.map((e) => e.subjectGoalId), everyElement('g'));
      expect(
        history.map((e) => e.op.hlcTimestamp).toList(),
        history.map((e) => e.op.hlcTimestamp).sorted(),
      );
      client.dispose();
    });

    test('keeps the same list once stored and after a reload', () async {
      final server = _EchoServer();
      final repository = MemorySyncRepository();
      final client = SyncClient(
        persistenceService: server,
        localStore: CachingLocalStore(repo: repository),
      );
      await client.init();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Goal'));
      await client.modifyGoal(_contents('g', 'doc-1', 'edited'));
      await _drain();
      final names = await _deltaNames(client, 'g', ['create', 'edit']);
      await client.undo();
      await client.redo();
      await _drain();
      await client.undo();
      await _drain();

      const undone = [
        'create in effect "" [stored]',
        'edit disabled "edited" [stored]',
        'undo of edit [stored]',
        'redo of edit [stored]',
        'undo of edit [stored]',
      ];
      expect(
        _rows(await client.loadOpHistoryForGoal('g'), names),
        undone.map((row) => row.replaceAll('[stored]', '[unsynced]')),
        reason: 'before the echoes',
      );

      await server.releaseEchoes();
      await client.localStore.settled();
      expect(_rows(await client.loadOpHistoryForGoal('g'), names), undone,
          reason: 'after the echoes');
      client.dispose();

      // Reload: a fresh store over the same repository, so nothing comes
      // from the old client's caches.
      final reloaded = SyncClient(
        persistenceService: server,
        localStore: CachingLocalStore(repo: repository),
      );
      await reloaded.init();
      await reloaded.loadGoal('g');
      expect(_rows(await reloaded.loadOpHistoryForGoal('g'), names), undone,
          reason: 'after reload');
      reloaded.dispose();
    });

    test("shows another goal's op indexed against this one with its subject",
        () async {
      final client = SyncClient();
      await client.init();
      await client.modifyGoal(GoalDelta(id: 'p', text: 'Parent'));
      await client.modifyGoal(GoalDelta(
        id: 'c',
        text: 'Child',
        logEntry: AddParentLogEntry(
          id: 'add-parent',
          creationTime: DateTime.utc(2026, 12, 12),
          parentId: 'p',
        ),
      ));

      final history = await client.loadOpHistoryForGoal('p');
      expect(history.map((e) => e.subjectGoalId), ['p', 'c']);
      expect(history.last.inEffect, isTrue);
      client.dispose();
    });
  });
}
