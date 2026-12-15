// Pins the Dart SyncClient.getAllOpStrings contract that the TypeScript port
// (goals-core/src/sync-client.op-export.test.ts) must match: every op is
// exported as wire JSON, and each text log entry carries its exact body under
// d.lE.te, hydrated from the string store. Refs glass_goals_devkit#39.
import 'dart:convert';

import 'package:goals_core/sync.dart';
import 'package:test/test.dart';

const _noteBody =
    'Line one\n\n  indented "quoted" \\ back\tslash — “curly” é 🧪\r\nend';
const _docBody = '# Heading\n\n- item one\n- item two\n\nTrailing  spaces  ';

final _time = DateTime.fromMillisecondsSinceEpoch(1000);

Future<void> _settle(MemoryPersistenceService persistence) async {
  for (var i = 0; i < 4; i++) {
    await persistence.settled;
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
}

Future<List<List<String>>> _exportChunks(SyncClient client) async {
  final chunks = <List<String>>[];
  await client.getAllOpStrings((chunk) async {
    // The Dart client reuses its buffer after the callback returns.
    chunks.add(List.of(chunk));
  });
  return chunks;
}

Map<String, dynamic>? _exportedEntry(List<String> strings, String entryId) {
  for (final s in strings) {
    final json = jsonDecode(s) as Map<String, dynamic>;
    final delta = json['d'] as Map<String, dynamic>?;
    final entry = delta?['lE'] as Map<String, dynamic>?;
    if (entry != null && entry['i'] == entryId) return entry;
  }
  return null;
}

void main() {
  group('SyncClient.getAllOpStrings exports text log entries (#39)', () {
    final kinds = <String, GoalLogEntry>{
      'note': NoteLogEntry(id: 'entry', creationTime: _time, text: _noteBody),
      'setSummary':
          SetSummaryEntry(id: 'entry', creationTime: _time, text: _noteBody),
      'parentContextComment': ParentContextCommentEntry(
          id: 'entry', creationTime: _time, parentId: 'p', text: _noteBody),
      'documentContents':
          DocumentContentsEntry(id: 'entry', creationTime: _time, text: _docBody),
    };

    kinds.forEach((kind, entry) {
      test('exports a $kind entry with its exact body', () async {
        final client = SyncClient();
        await client.init();
        await client.modifyGoal(GoalDelta(id: 'g', text: 'Goal'));
        await client.modifyGoal(GoalDelta(id: 'g', logEntry: entry));

        final strings = (await _exportChunks(client)).expand((c) => c).toList();

        expect(strings, hasLength(2));
        expect(_exportedEntry(strings, 'entry')?['te'],
            equals((entry as TextGoalLogEntry).text));
        client.dispose();
      });
    });

    test('hydrates bodies from the persisted string store after a restart',
        () async {
      final persistence = MemoryPersistenceService();
      final repo = MemorySyncRepository();
      final first = SyncClient(
          persistenceService: persistence,
          localStore: CachingLocalStore(repo: repo));
      await first.init();
      await first.modifyGoal(GoalDelta(id: 'g', text: 'Goal'));
      await first.modifyGoal(GoalDelta(
          id: 'g',
          logEntry:
              NoteLogEntry(id: 'n1', creationTime: _time, text: _noteBody)));
      await first.modifyGoal(GoalDelta(
          id: 'g',
          logEntry: DocumentContentsEntry(
              id: 'd1', creationTime: _time, text: _docBody)));
      await _settle(persistence);
      first.dispose();

      // A new store over the same repository starts with an empty cache.
      final cold = SyncClient(
          persistenceService: persistence,
          localStore: CachingLocalStore(repo: repo));
      await cold.init();
      await _settle(persistence);

      final strings = (await _exportChunks(cold)).expand((c) => c).toList();
      expect(strings, hasLength(3));
      expect(_exportedEntry(strings, 'n1')?['te'], equals(_noteBody));
      expect(_exportedEntry(strings, 'd1')?['te'], equals(_docBody));
      cold.dispose();
    });

    test('flushes full chunks of text entries and delivers the final chunk',
        () async {
      final client = SyncClient();
      await client.init();
      const noteCount = 1500;
      await client.modifyGoal(GoalDelta(id: 'g', text: 'Goal'));
      await client.modifyGoals([
        for (var i = 0; i < noteCount; i++)
          GoalDelta(
              id: 'g',
              logEntry: NoteLogEntry(
                  id: 'n$i', creationTime: _time, text: 'body $i\n')),
      ]);

      final chunks = await _exportChunks(client);

      expect(chunks.map((c) => c.length).toList(),
          equals([1000, noteCount + 1 - 1000]));
      final bodies = <String, dynamic>{};
      for (final s in chunks.expand((c) => c)) {
        final entry = (jsonDecode(s)['d'] as Map<String, dynamic>?)?['lE'];
        if (entry != null) bodies[entry['i'] as String] = entry['te'];
      }
      expect(bodies, hasLength(noteCount));
      for (var i = 0; i < noteCount; i++) {
        expect(bodies['n$i'], equals('body $i\n'));
      }
      client.dispose();
    });
  });

  group('SyncClient.getAllOpStrings checks entry.text before loadString (#93)',
      () {
    test(
        'exports unsynced inline text for all kinds and empty string when strings store misses them',
        () async {
      final repo = _DroppingStringsRepo();
      final first = SyncClient(localStore: CachingLocalStore(repo: repo));
      await first.init();
      await first.modifyGoal(GoalDelta(id: 'g', text: 'Goal'));
      await first.modifyGoals([
        GoalDelta(
            id: 'g',
            logEntry:
                NoteLogEntry(id: 'n1', creationTime: _time, text: _noteBody)),
        GoalDelta(
            id: 'g',
            logEntry: NoteLogEntry(id: 'n-empty', creationTime: _time, text: '')),
        GoalDelta(
            id: 'g',
            logEntry: SetSummaryEntry(
                id: 's1', creationTime: _time, text: 'Summary body')),
        GoalDelta(
            id: 'g',
            logEntry: ParentContextCommentEntry(
                id: 'p1',
                creationTime: _time,
                parentId: 'parent',
                text: 'Parent context body')),
        GoalDelta(
            id: 'g',
            logEntry: DocumentContentsEntry(
                id: 'd1', creationTime: _time, text: _docBody)),
      ]);
      first.dispose();

      // Cold restart over the same repo: unsynced ops still carry inline text,
      // while the strings store has none of them.
      final cold = SyncClient(localStore: CachingLocalStore(repo: repo));
      await cold.init();
      repo.loadedKeys.clear();

      for (final id in ['n1', 'n-empty', 's1', 'p1', 'd1']) {
        expect(await cold.localStore.loadString(id), isNull);
      }
      repo.loadedKeys.clear();

      final strings = (await _exportChunks(cold)).expand((c) => c).toList();
      expect(_exportedEntry(strings, 'n1')?['te'], equals(_noteBody));
      expect(_exportedEntry(strings, 'n-empty')?['te'], equals(''));
      expect(_exportedEntry(strings, 's1')?['te'], equals('Summary body'));
      expect(
          _exportedEntry(strings, 'p1')?['te'], equals('Parent context body'));
      expect(_exportedEntry(strings, 'd1')?['te'], equals(_docBody));
      expect(repo.loadedKeys, isEmpty,
          reason: 'inline entry.text should be used without calling loadString');
      cold.dispose();
    });

    test(
        'falls back to loadString for stripped synced ops while keeping inline unsynced text',
        () async {
      final persistence = MemoryPersistenceService();
      final repo = _CountingStringsRepo();
      final first = SyncClient(
          persistenceService: persistence,
          localStore: CachingLocalStore(repo: repo));
      await first.init();
      await first.modifyGoal(GoalDelta(id: 'g', text: 'Goal'));
      await first.modifyGoal(GoalDelta(
          id: 'g',
          logEntry: NoteLogEntry(
              id: 'synced-note', creationTime: _time, text: _noteBody)));
      await _settle(persistence);
      first.dispose();

      // Now drop string writes for an unsynced edit added while offline.
      repo.dropWrites = true;
      final offline = SyncClient(localStore: CachingLocalStore(repo: repo));
      await offline.init();
      await offline.modifyGoal(GoalDelta(
          id: 'g',
          logEntry: DocumentContentsEntry(
              id: 'unsynced-doc', creationTime: _time, text: _docBody)));
      offline.dispose();

      final cold = SyncClient(localStore: CachingLocalStore(repo: repo));
      await cold.init();
      repo.loadedKeys.clear();

      final strings = (await _exportChunks(cold)).expand((c) => c).toList();
      expect(_exportedEntry(strings, 'synced-note')?['te'], equals(_noteBody));
      expect(_exportedEntry(strings, 'unsynced-doc')?['te'], equals(_docBody));
      expect(repo.loadedKeys, contains('synced-note'));
      expect(repo.loadedKeys, isNot(contains('unsynced-doc')));
      cold.dispose();
    });
  });
}

class _DroppingStringsRepo extends MemorySyncRepository {
  final List<String> loadedKeys = [];

  @override
  Future<void> storeString(String key, String value) async {
    // Drop string writes to simulate reload/export beating the separate write.
  }

  @override
  Future<String?> loadString(String key) {
    loadedKeys.add(key);
    return super.loadString(key);
  }
}

class _CountingStringsRepo extends MemorySyncRepository {
  bool dropWrites = false;
  final List<String> loadedKeys = [];

  @override
  Future<void> storeString(String key, String value) async {
    if (dropWrites) return;
    await super.storeString(key, value);
  }

  @override
  Future<String?> loadString(String key) {
    loadedKeys.add(key);
    return super.loadString(key);
  }
}
