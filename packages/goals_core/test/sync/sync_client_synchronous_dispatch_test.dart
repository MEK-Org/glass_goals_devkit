import 'dart:async';

import 'package:goals_core/src/sync/persistence_service.dart'
    show MemoryPersistenceService;
import 'package:goals_core/sync.dart' show MemoryLocalStore, Op, SyncClient;
import 'package:goals_types/goals_types.dart' show GoalDelta;
import 'package:test/test.dart';

/// A server whose uploads can be held open, as on a stuck connection.
class _HeldUploads extends MemoryPersistenceService {
  Completer<void>? _hold;
  int saveCalls = 0;

  void hold() => _hold = Completer<void>();
  void release() {
    _hold?.complete();
    _hold = null;
  }

  @override
  Future<void> save(Iterable<Op> ops) async {
    saveCalls++;
    await _hold?.future;
    await super.save([...this.ops, ...ops]);
  }
}

void main() {
  // Dispatching an op runs synchronously through to the emitted state.
  // Upload and storage come afterwards and never hold the edit back.
  group('synchronous dispatch', () {
    late _HeldUploads server;
    late SyncClient client;

    setUp(() async {
      server = _HeldUploads();
      client = SyncClient(
          localStore: MemoryLocalStore(), persistenceService: server);
      await client.init();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'before'));
    });

    tearDown(() {
      server.release();
      client.dispose();
    });

    test('an edit is in the emitted state before anything is awaited', () {
      unawaited(client.modifyGoal(GoalDelta(id: 'g', text: 'after')));

      expect(client.stateSubject.value['g']!.text, 'after');
    });

    test('the upload starts in the same turn, after the emit', () {
      final before = server.saveCalls;
      int? savesAtEmit;
      final sub = client.stateSubject.listen((state) {
        if (state['g']?.text == 'after') {
          savesAtEmit ??= server.saveCalls - before;
        }
      });
      addTearDown(sub.cancel);

      unawaited(client.modifyGoal(GoalDelta(id: 'g', text: 'after')));

      expect(server.saveCalls - before, 1);
      return Future<void>.delayed(Duration.zero).then((_) {
        expect(savesAtEmit, isNotNull);
      });
    });

    test('a watched goal receives the edit while the upload is stuck',
        () async {
      final watch = client.watchGoals(['g']);
      addTearDown(watch.dispose);
      await client.loadGoal('g');
      await Future<void>.delayed(Duration.zero);
      server.hold();

      await client
          .modifyGoal(GoalDelta(id: 'g', text: 'after'))
          .timeout(const Duration(seconds: 2));

      expect(watch.currentValue['g']?.text, 'after');
      expect(
          server.ops.where((op) => op.toJsonMap().toString().contains('after')),
          isEmpty,
          reason: 'the upload is still held');
    });

    test('undo and redo show at once while the upload is stuck', () {
      server.hold();
      unawaited(client.modifyGoal(GoalDelta(id: 'g', text: 'after')));
      expect(client.stateSubject.value['g']!.text, 'after');

      unawaited(client.undo());
      expect(client.stateSubject.value['g']!.text, 'before');

      unawaited(client.redo());
      expect(client.stateSubject.value['g']!.text, 'after');
    });

    test('a held upload is delivered once it is released', () async {
      server.hold();
      await client.modifyGoal(GoalDelta(id: 'g', text: 'after'));
      server.release();
      await client.sync();

      final other = SyncClient(
          localStore: MemoryLocalStore(), persistenceService: server);
      addTearDown(other.dispose);
      await other.init();
      await other.loadGoal('g');
      expect(other.stateSubject.value['g']!.text, 'after');
    });
  });
}
