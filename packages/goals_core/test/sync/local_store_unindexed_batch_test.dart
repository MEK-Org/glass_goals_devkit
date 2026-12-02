import 'package:goals_core/sync.dart';
import 'package:test/test.dart';

/// MEK-Org/glass_goals#496: an op that reached syncedOps but never reached
/// goalOpsIndex for its goal. The store writes a batch's ops, then indexes
/// them, then moves the cursor. If the index step fails, a later batch that
/// succeeds moves the cursor past the failed batch, so its ops are never
/// pulled again and a cold load of their goal never sees them.

/// A repository whose next goal-index write fails, after the batch's ops have
/// been written (a failed IndexedDB transaction, for instance).
class _FailingIndexWriteRepository extends MemorySyncRepository {
  var failNextIndexWrite = false;

  @override
  Future<void> storeGoalIndexEntries(
      Map<String, Map<String, dynamic>> entries) async {
    if (failNextIndexWrite) {
      failNextIndexWrite = false;
      throw StateError('index write failed');
    }
    await super.storeGoalIndexEntries(entries);
  }
}

const _excerptId = 'excerpt';
const _parentId = 'parent';

DeltaOp _contents(String id, String hlc, String goalId, String text) => DeltaOp(
      id: id,
      hlcTimestamp: hlc,
      delta: GoalDelta(
        id: goalId,
        logEntry: DocumentContentsEntry(
          id: '$id-entry',
          creationTime: DateTime.utc(2026, 12, 1),
          text: text,
        ),
      ),
    );

DeltaOp _named(String id, String hlc, String goalId, String parentId) =>
    DeltaOp(
      id: id,
      hlcTimestamp: hlc,
      delta: GoalDelta(
        id: goalId,
        text: 'Excerpt',
        logEntry: AddParentLogEntry(
          id: '$id-entry',
          creationTime: DateTime.utc(2026, 12, 1),
          parentId: parentId,
        ),
      ),
    );

// The shape of the MCP nest_text write: the new goal named under its parent,
// its contents, then the parent's contents, in one millisecond.
final _excerptNamed =
    _named('op_named', '001796159368656:0002t:N7aN', _excerptId, _parentId);
final _excerptContents = _contents('op_excerpt_contents',
    '001796159368656:0002u:N7aN', _excerptId, 'Excerpt text.');
final _parentContents = _contents('op_parent_contents',
    '001796159368656:0002x:N7aN', _parentId, ':gg-goal{v=1 path="gg://x"}');
final _laterOp = _contents('op_later', '001796159369728:00035:N7aN',
    'elsewhere', 'A later write elsewhere.');

/// The ops a store restarted over [repo] (fresh caches) returns for [goalId].
Future<List<String>> _coldOpIds(SyncRepository repo, String goalId) async {
  final restarted = CachingLocalStore(repo: repo);
  return [for (final op in await restarted.loadOpsForGoal(goalId)) op.id];
}

void main() {
  test(
      'a batch whose index write fails is still indexed for its goals after '
      'a later batch moves the cursor and the store restarts', () async {
    final repo = _FailingIndexWriteRepository();
    final store = CachingLocalStore(repo: repo);

    repo.failNextIndexWrite = true;
    final batch1 = [_excerptNamed, _excerptContents, _parentContents];
    Object? batch1Error;
    await store.storeSyncedOps(batch1).catchError((Object e) {
      batch1Error = e;
    });
    expect(batch1Error, isNotNull, reason: 'the fault was injected');
    expect((await repo.loadOps(batch1.map((op) => op.id))).nonNulls.length, 3,
        reason: 'the ops themselves were written');

    await store.storeSyncedOps([_laterOp]);
    await store.settled();
    expect(repo.cursor, _laterOp.hlcTimestamp,
        reason: 'a pull after restart starts past batch 1');

    expect(await _coldOpIds(repo, _excerptId),
        containsAll(['op_named', 'op_excerpt_contents']));
    expect(await _coldOpIds(repo, _parentId),
        containsAll(['op_named', 'op_parent_contents']));
  });

  test(
      'a batch with a toggle whose target is not loadable still indexes its '
      'other ops', () async {
    // No injected fault: the index step throws on its own for an Enable or
    // Disable op whose target op the store cannot load.
    final repo = MemorySyncRepository();
    final store = CachingLocalStore(repo: repo);

    final batch1 = <Op>[
      _excerptNamed,
      _excerptContents,
      DisableOp(
        id: 'op_disable',
        hlcTimestamp: '001796159368656:0002v:N7aN',
        opId: 'op_not_here',
      ),
      _parentContents,
    ];
    await store.storeSyncedOps(batch1).catchError((Object _) {});
    await store.storeSyncedOps([_laterOp]);
    await store.settled();

    expect(await _coldOpIds(repo, _excerptId),
        containsAll(['op_named', 'op_excerpt_contents']));
    expect(await _coldOpIds(repo, _parentId),
        containsAll(['op_named', 'op_parent_contents']));
  });

  test(
      'while a failed batch stays unindexed the cursor does not pass it, so a '
      'restart pulls it again', () async {
    final repo = _FailingIndexWriteRepository();
    final store = CachingLocalStore(repo: repo);
    final earlier = _contents(
        'op_earlier', '001796159360000:00001:N7aN', 'elsewhere', 'Before.');
    await store.storeSyncedOps([earlier]);
    expect(repo.cursor, earlier.hlcTimestamp);

    repo.failNextIndexWrite = true;
    await store.storeSyncedOps([
      _excerptNamed,
      _excerptContents,
      _parentContents
    ]).catchError((Object _) {});
    repo.failNextIndexWrite = true;
    await store.storeSyncedOps([_laterOp]).catchError((Object _) {});
    await store.settled();

    expect(repo.cursor, earlier.hlcTimestamp);
  });

  test('a nest_text-shaped batch indexes every op for its goals (control)',
      () async {
    final repo = MemorySyncRepository();
    final store = CachingLocalStore(repo: repo);
    await store.storeSyncedOps(
        [_excerptNamed, _excerptContents, _parentContents, _laterOp]);
    await store.settled();

    expect(await _coldOpIds(repo, _excerptId),
        ['op_named', 'op_excerpt_contents']);
    expect(
        await _coldOpIds(repo, _parentId), ['op_named', 'op_parent_contents']);
  });
}
