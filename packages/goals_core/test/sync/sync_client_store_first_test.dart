import 'dart:async';

import 'package:goals_core/src/sync/persistence_service.dart'
    show MemoryPersistenceService;
import 'package:goals_core/sync.dart'
    show
        CachingLocalStore,
        MemoryLocalStore,
        MemorySyncRepository,
        Op,
        SyncClient;
import 'package:goals_types/goals_types.dart' show AddParentLogEntry, GoalDelta;
import 'package:test/test.dart';

/// A server that keeps every saved op.
class _Server extends MemoryPersistenceService {
  @override
  Future<void> save(Iterable<Op> ops) => super.save([...this.ops, ...ops]);
}

/// A device store whose writes can be held, as when saving is slow.
class _Device extends MemorySyncRepository {
  Completer<void>? _holdWrites;
  final storedOpIds = <String>{};

  void holdWrites() => _holdWrites = Completer<void>();
  void releaseWrites() {
    _holdWrites?.complete();
    _holdWrites = null;
  }

  /// The tab went away: writes still waiting never happen.
  void dropHeldWrites() => _holdWrites = null;

  @override
  Future<void> storeSyncedOps(Iterable<Op> ops) async {
    final batch = ops.toList();
    await _holdWrites?.future;
    await super.storeSyncedOps(batch);
    storedOpIds.addAll(batch.map((op) => op.id));
  }
}

Future<void> _wait([int ms = 100]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  // Pulled ops are saved on the device before memory changes, so a goal
  // read from the device can never be behind what memory already shows.
  group('pulled ops are stored before memory changes', () {
    late _Server server;
    late SyncClient laptop;
    late _Device device;
    SyncClient? phone;

    Future<SyncClient> openPhone() async {
      final store = CachingLocalStore(repo: device);
      await store.init();
      // As in the app: ops newer than two minutes stay working ops.
      final client = phone = SyncClient(
          persistenceService: server,
          localStore: store,
          baseFoldWindow: const Duration(minutes: 2));
      await client.init();
      return client;
    }

    setUp(() async {
      server = _Server();
      device = _Device();
      laptop = SyncClient(
          persistenceService: server, localStore: MemoryLocalStore());
      await laptop.init();
      await laptop.modifyGoal(GoalDelta(id: 'groceries', text: 'Groceries'));
      await laptop.modifyGoals([
        GoalDelta(id: 'milk', text: 'Milk'),
        GoalDelta(
            id: 'milk',
            logEntry: AddParentLogEntry(
                id: 'milk-parent',
                parentId: 'groceries',
                creationTime: DateTime.utc(2026))),
      ]);
      await laptop.sync();
    });

    tearDown(() {
      device.releaseWrites();
      phone?.dispose();
      laptop.dispose();
    });

    test('a pulled edit is on the device by the time it is shown', () async {
      final client = await openPhone();
      await client.loadGoal('milk');
      await client.sync();

      Set<String>? storedWhenShown;
      final sub = client.stateSubject.listen((state) {
        if (state['milk']?.text == 'Oat milk') {
          storedWhenShown ??= {...device.storedOpIds};
        }
      });
      addTearDown(sub.cancel);

      device.holdWrites();
      await laptop.modifyGoal(GoalDelta(id: 'milk', text: 'Oat milk'));
      await laptop.sync();
      await _wait();
      final rename = server.ops.last;

      // The device has not saved the edit yet, so memory does not show it.
      expect(device.storedOpIds, isNot(contains(rename.id)));
      expect(client.stateSubject.value['milk']?.text, 'Milk');

      device.releaseWrites();
      await _wait();

      expect(client.stateSubject.value['milk']?.text, 'Oat milk');
      expect(storedWhenShown, contains(rename.id));
    });

    test('a tab closed before a pulled edit was saved pulls it again',
        () async {
      var client = await openPhone();
      await client.loadGoal('milk');
      await client.sync();

      device.holdWrites();
      await laptop.modifyGoal(GoalDelta(id: 'milk', text: 'Oat milk'));
      await laptop.sync();
      await _wait();
      client.dispose();

      // The held write is lost with the tab.
      device.dropHeldWrites();
      client = await openPhone();
      await client.loadGoal('milk');
      await _wait();

      expect(client.stateSubject.value['milk']?.text, 'Oat milk');
    });
  });
}
