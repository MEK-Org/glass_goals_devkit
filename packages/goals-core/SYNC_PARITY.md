# SyncClient parity with the Dart

The Dart `SyncClient` in `packages/goals_core/lib/src/sync/` is the source of
truth. The TypeScript client in this package is a port of it and should behave
identically, including the Dart's lazy loading.

## How parity is checked

Both languages run the same scenarios. The scenarios live in
`packages/goals_core/test/sync/fixtures/sync_parity_scenarios.json`, generated
by `gen_sync_parity_scenarios.mjs` in the same directory.

- `goals_core/test/sync/sync_parity_fixture_test.dart` runs each scenario
  against the Dart client. With `UPDATE_SYNC_PARITY=1` it records what it
  observed in `sync_parity_expected.json`. Without that variable, it checks the
  Dart client still produces that output.
- `goals-core/src/sync-client.parity.test.ts` runs the same scenarios against
  the TS client. It asserts the output equals the Dart-recorded file exactly.

Each snapshot records:

- the emitted state: each goal's title, parents, children and log;
- resident and pinned goal counts;
- the root index and the unsynced op count;
- per-goal `loadOpsForGoal` counts and `getAllOps` calls, from an
  instrumented store;
- `GoalRef` and `WatchedGoalSet` contents;
- optionally, the cursor and stored strings.

The scenarios cover:

- parent-first and child-first cold loads;
- late older-HLC batches;
- exact redelivery;
- Disable/Enable before and after the base cursor;
- mutate, echo, undo and redo across a restart;
- a re-enabled op that is disabled again, in HLC order (#38);
- the root index;
- LRU touches and eviction;
- pin, release and watch disposal;
- string conservation across reload;
- cycle guards, on cold load and in session.

`sync-client.lazy.test.ts` adds deterministic cost checks:

- a cold start loads only the root goals and never reads the full history;
- `loadGoal` reads a goal's indexed ops once;
- warm batches replay only the session's working ops;
- eviction respects `residentSoftCap`;
- a goal whose load is in flight is not evicted, even across init and
  restart with more roots than the cap;
- projections never mutate the base or an earlier emission.

## Port map

| Dart (`goals_core/lib/src/sync/`) | TypeScript (`goals-core/src/`) |
| --- | --- |
| `sync_client.dart` `SyncClient`, `GoalRef`, `WatchedGoalSet` | `sync-client.ts` |
| `goal_subject_registry.dart` | `goal-subject-registry.ts` |
| `local_store.dart` `LocalStore`, `CachingLocalStore`, `MemoryLocalStore`, `CacheMissException` | `local-store.ts` |
| `sync_repository.dart` `SyncRepository`, `MemorySyncRepository` | `sync-repository.ts` |
| `persistence_service.dart` `PersistenceService`, `MemoryPersistenceService` | `persistence.ts` |
| rxdart `BehaviorSubject` | `subject.ts` (minimal) |
| `getAffectedGoalIdsFromDeltaOp`, `Op.extractEntryTextField` (goals_types) | `op-utils.ts` |

## SyncClient API inventory

Construction differs in shape:

```ts
new SyncClient(persistenceService?, localStore?, { residentSoftCap, onError })
```

The Dart takes named parameters, including `logger`.

| Dart member | TS member | Notes |
| --- | --- | --- |
| `stateSubject` | `stateSubject` | Holds the **loaded** goals, not the whole graph. |
| `syncSubject` | `syncSubject` | Same `"$cursor:%05d"` value. |
| `hlc`, `syncFuture`, `residentSoftCap` | same | |
| `persistenceService`, `localStore` | same | |
| `modificationMap`, `undoStack`, `redoStack` | same | |
| `init`, `dispose`, `sync`, `logOut` | same | |
| `modifyGoal`, `modifyGoals`, `undo`, `redo` | same | |
| `loadGoal`, `loadGoalRef`, `watchGoals` | same | |
| `getRootGoalIds`, `getStatusGoalIds`, `searchGoalsByName` | same | Index-backed; they cover unloaded goals. |
| `numUnsyncedOps`, `numResidentGoals`, `numPinnedGoals` | same | |
| `cursor`, `fullSyncCount`, `lastSyncTime` | same | |
| `getUnsyncedOpStrings`, `getAllOpStrings`, `loadString` | same | Strings are wire JSON (`compressOp`). |
| `debugAddUnsyncedOps` | same | |
| `persistenceSubscription` | — | TS keeps the unsubscribe function private. |
| `baseStateQueue` | — | Unused in the Dart. |
| `syncPerfLogEnabled`, `[sync-perf]`/`SYNC-DIAG` prints, `SyncEventLogger` | — | Not ported. Background errors go to `onError` (default `console.error`). |
| — | `subscribe(cb)` | TS only. Calls `cb` now with `stateSubject.value`, then on each emission. |
| — | `getGoals()` | TS only. A copy of `stateSubject.value`: the loaded goals. |
| — | `applyOps(ops)` | TS only. Applies synced ops through the remote-batch path without moving the cursor. |
| — | `stats.appliedDeltaOps` | TS only. A diagnostic counter used by the cost tests. |

`GoalRef` and `WatchedGoalSet` match the Dart. `WatchedGoalSet.stream` is the
TS `BehaviorSubject`; subscribe to it with `stream.subscribe(listener)`.

Other modules:

- `InitialOpFetcher` (`initial_op_fetcher.dart`) is not ported.
- `MemoryLocalStore` used to live in `sync-client.ts` and is still re-exported
  from there.

## Implementation differences that do not change observed behavior

- LRU order uses a monotonic counter instead of `DateTime.now()`.
- `CachingLocalStore` batches op reads on the Dart's 10 ms timer (30 ms cap)
  and goal index reads through one serial queue, as the Dart does. Its string
  cache ports the Dart `LruCache`: a 10-minute expiry, culled past 1000
  entries.
- A goal index read never replaces a cache entry written while the read was
  pending; the Dart writes the repository copy unconditionally. Because a
  concurrent read of the same goal joins the pending request, no known
  sequence reaches this, so the guard is defensive only.
- `CachingLocalStore.settled()` exists in both clients. It drains queued op
  storage, including batches queued while it waits, so the repository and its
  cursor cover those batches when it resolves. `SyncClient.sync()` awaits this
  barrier after its pull and push in both clients. It covers storage already
  queued by the pull or an echo; a pushed operation whose server echo arrives
  only after that drain can still remain pending/acknowledged when `sync()`
  returns.
- `MemoryPersistenceService.settled()` is a method; the Dart's is a getter.
- After `dispose`, a late emission is dropped. The Dart throws "Cannot add new
  events after calling close" into the zone.
- A failed push goes to `onError`; the Dart prints it.

## Ordering rules both clients keep

- A local edit is in the emitted state when the dispatching call returns its
  future, before anything is awaited. The upload starts in the same turn, and
  local storage follows. Listeners on the TS `BehaviorSubject` still run on a
  microtask; `stateSubject.value` is current at once.
- Ops pulled from the server are saved to the local store, and that save is
  awaited, before memory or the base changes. A goal read that overlaps a pull
  therefore sees the pulled ops. A failed save leaves memory unchanged.
- `storeSyncedOps` does not remove an op from the unsynced ops. The sync
  client drops it once memory holds the synced copy; `InitialOpFetcher` drops
  the ops it has just saved. Any other direct caller must do the same.

## Dart only: moving the base forward in session

When the app passes a `baseFoldWindow` (Glass Goals passes two minutes; the
default is off), the Dart client folds working ops older than it into the
base and drops them from memory, on a timer that runs 10 s after the last op
or 60 s after the first, whichever comes first. It also stamps each
new local op from the wall clock, where the port increments the last HLC.
The TS client does not fold: its base stays where startup left it. Both
clients handle an op behind the base the same way (1 and 2 below), which is
all the shared fixture can observe.

## Known Dart behaviors the port keeps

These are observed in the shared fixture. The TS client reproduces each one,
because the two clients are meant to behave identically. Fixing any of them
belongs in the Dart first, with the fixture regenerated.

1. **Late op older than the base cursor.** Fixed in both clients. The op is
   kept out of the working ops and each loaded goal it touches is recomputed
   from the store, so it is ordered by its HLC in session as it is after a
   restart. An exact redelivery of a stored op is skipped. See
   `late_older_hlc_batch`.
2. **Enable/Disable of an op at or before the base cursor.** Fixed in both
   clients. The goals the target touches are recomputed from the store, with
   disables and enables paired across the base cursor, so the Enable/Disable
   applies in session. See `disable_enable_across_cursor`.
3. **An edge to a parent created later in HLC order stays one-sided.** The
   child records the parent, but the parent gets no child. This holds in
   session and after a restart. See `remote_edges_in_session`. An earlier TS
   port deferred such down edges; that was removed for parity.
4. **The cycle guard rejects both sides of a cycle-closing edge.** It fails
   open when a frontier parent is not loaded. A partial load can therefore
   admit an edge the full graph would reject, and the result can depend on load
   order. See `cycle_guard`.
5. **The memory test double keeps only the latest batch.**
   `MemoryPersistenceService.save` rebuilds its op list from the batch being
   saved. Both test doubles do this.

The goals-types TS `expandLogEntry` drops `te` for entry types it does not
know. The Dart keeps the text in its own entry classes.
