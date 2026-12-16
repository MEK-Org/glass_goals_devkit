import {
  AnyOp,
  DeltaOp,
  DisableOp,
  EnableOp,
  GoalDelta,
  GoalLogEntry,
  LogEntry,
  TextGoalLogEntry,
  compressOp,
  expandOp,
} from "@thkp-eng/goals-types";
import { Cupid } from "./cupid";
import { GoalSubjectRegistry } from "./goal-subject-registry";
import { HLC } from "./hlc";
import {
  CachingLocalStore,
  LocalStore,
  MemoryLocalStore,
  QuarantinedOp,
  StorageFailedException,
} from "./local-store";
import { Goal, GoalInstance, GoalStatus } from "./model";
import {
  byHlc,
  compareHlc,
  getAffectedGoalIdsFromDeltaOp,
  isDeltaOp,
  isDisableOp,
  isEnableOp,
} from "./op-utils";
import {
  LoadOpsResp,
  OpDecodeException,
  PersistenceService,
} from "./persistence";
import { BehaviorSubject } from "./subject";

// Kept so existing imports of these from "./sync-client" keep working.
export { CachingLocalStore, MemoryLocalStore } from "./local-store";
export type { LocalStore } from "./local-store";

export type SyncStateCallback = (state: Map<string, Goal>) => void;

export interface SyncClientOptions {
  /**
   * Past this many resident goals, the least recently used unpinned goals are
   * evicted from memory. They are reloaded from the local store on demand.
   */
  residentSoftCap?: number;
  /** Receives errors from background work: remote batches, op storage, push. */
  onError?: (error: unknown) => void;
}

enum GoalLoadState {
  loading,
  fullyLoaded,
}

const GOAL_NAMES_INDEX_KEY = "goalNamesIndex";
const TEXT_ENTRY_TYPES = new Set(["note", "documentContents"]);

type ParentEntry = LogEntry & { parentId?: string | null; isSlice?: boolean };

/**
 * Port of the Dart `SyncClient` (`goals_core/lib/src/sync/sync_client.dart`).
 *
 * Goals are loaded lazily. [loadGoal] reads one goal's indexed ops from the
 * local store. Ops at or before the base cursor (the local store's cursor when
 * the client started) are folded into a per-goal base state. Later ops, and
 * every op received or created this session, are working ops, replayed over a
 * copy-on-write view of the base for each projection. Unpinned goals past
 * `residentSoftCap` are evicted least recently used first; [loadGoalRef] and
 * [watchGoals] pin goals.
 *
 * `stateSubject.value` holds the loaded goals only. It is not the whole graph.
 *
 * Behavior intentionally matches the Dart, including its known in-session
 * divergences (see SYNC_PARITY.md): a late op older than the base cursor, and
 * an Enable/Disable whose target is at or before the base cursor, are not
 * reflected until the client restarts.
 */
export class SyncClient {
  readonly stateSubject = new BehaviorSubject<Map<string, Goal>>(new Map());
  readonly syncSubject = new BehaviorSubject<string | null>(null);
  hlc!: HLC;
  syncFuture: Promise<void> = Promise.resolve();
  readonly residentSoftCap: number;

  /** TS-only diagnostics: delta ops applied while computing projections. */
  readonly stats = { appliedDeltaOps: 0 };

  readonly modificationMap = new Map<string, Set<string>>();
  undoStack: string[] = [];
  redoStack: string[] = [];

  private baseState = new Map<string, Goal>();
  private baseStateCursor: string | null = null;
  private lastEmittedStateOpCount: number | null = null;
  private readonly loadedSinceEmit = new Set<string>();
  private readonly emittedBaseStateOpIds = new Set<string>();
  private readonly emittedWorkingStateOpIds = new Set<string>();
  private readonly workingOps = new Map<string, AnyOp>();
  private readonly pushingOpIds = new Set<string>();
  private readonly goalLoadState = new Map<string, GoalLoadState>();
  private readonly pinCount = new Map<string, number>();
  /** Loads in flight per goal; their base entries must not be evicted. */
  private readonly loadingCount = new Map<string, number>();
  // The Dart records DateTime.now(); a monotonic counter gives the same order
  // without ties between touches in the same clock tick.
  private readonly lastAccessed = new Map<string, number>();
  private accessClock = 0;
  /** @internal */
  readonly goalSubjects = new GoalSubjectRegistry();
  private readonly indexers = new Map<string, (goal: Goal) => boolean>();
  private goalNamesIndex = new Map<string, string>();
  private unsubscribePersistence: (() => void) | null = null;
  private readonly onError: (error: unknown) => void;
  private disposed = false;

  /**
   * How many clean re-fetches run on their own after the local store fails to
   * store a batch. After that the client halts until `retrySync` or `sync`
   * (glass_goals#496).
   */
  static readonly maxAutomaticRefetches = 2;

  /**
   * The storage failure the client halted on, or null while it syncs. Set
   * once `maxAutomaticRefetches` clean re-fetches failed; cleared when a
   * later `retrySync` or `sync` stores everything from the cursor on.
   */
  readonly syncErrorSubject = new BehaviorSubject<unknown>(null);

  /**
   * The running recovery after a storage failure; resolves to whether it
   * stored everything from the store cursor on. Every failure reported while
   * it runs joins it.
   */
  private recovery: Promise<boolean> | null = null;
  /**
   * Live batches received while `recovery` runs. Handled once it succeeds;
   * dropped when it fails, since the next pull from the cursor brings them
   * again.
   */
  private heldBatches: AnyOp[][] | null = null;
  /**
   * Set once the automatic re-fetches failed. Live batches are dropped and
   * nothing is read until `retrySync` or `sync`.
   */
  private halted = false;
  /** Bumped by `logOut`, so a recovery started before it stops. */
  private sessionEpoch = 0;
  private refetchCount = 0;

  /**
   * The ops the user quarantined with `quarantineFailingOpAndResume`, oldest
   * first. They are kept out of the store and out of the goal state.
   */
  readonly quarantinedOpsSubject = new BehaviorSubject<QuarantinedOp[]>([]);
  private quarantinedOpIds = new Set<string>();

  constructor(
    readonly persistenceService: PersistenceService | null = null,
    readonly localStore: LocalStore = new MemoryLocalStore(),
    { residentSoftCap = 2000, onError }: SyncClientOptions = {},
  ) {
    this.residentSoftCap = residentSoftCap;
    this.onError =
      onError ?? ((error) => console.error("[SyncClient]", error));
  }

  async init(): Promise<void> {
    await this.localStore.init();
    // The service learns what to skip before the first pull.
    this.publishQuarantine();
    this.hlc = HLC.now(this.localStore.clientId);
    if (this.localStore.cursor != null) {
      this.hlc = this.hlc.receive(HLC.unpack(this.localStore.cursor));
    }

    this.indexers.set("rootGoals", (goal) => this.isRootGoal(goal));
    this.indexers.set("statusGoals", (goal) => this.isStatusGoal(goal));

    await this.loadGoalNamesIndex();

    this.baseStateCursor = this.localStore.cursor;
    try {
      await this.sync();
    } catch (error) {
      // A storage halt is reported on syncErrorSubject; the client still
      // starts, so a retry can resume it.
      if (!(this.halted && error instanceof StorageFailedException)) {
        throw error;
      }
    }
    this.baseStateCursor = this.localStore.cursor;

    await Promise.all(
      [...this.getRootGoalIds()].map((goalId) => this.loadGoal(goalId)),
    );

    if (this.persistenceService) {
      this.unsubscribePersistence = this.persistenceService.subscribeJSON(
        this.localStore.cursor,
        (ops) => {
          this.onStreamBatch(ops);
        },
        (error) => {
          // An op the stream cannot decode halts like one a pull cannot.
          if (error instanceof OpDecodeException) {
            this.onDecodeFailure(error);
          } else {
            this.onError(error);
          }
        },
      );
    }
  }

  private onStreamBatch(ops: AnyOp[]): void {
    if (this.disposed) return;
    if (this.recovery != null && this.heldBatches != null) {
      // The recovery reads from the store cursor; storing this batch now
      // could move the cursor past what it has yet to store.
      this.heldBatches.push(ops);
      return;
    }
    if (this.halted) return;
    this.handleRemoteOps(ops).catch(this.onError);
  }

  // The local store moves the cursor past these ops once it has stored and
  // indexed them, so a stop before then pulls them again on restart (#42).
  // A storage failure starts a recovery instead of escaping.
  private async handleRemoteOps(ops: AnyOp[]): Promise<void> {
    try {
      await this.receiveSyncedOps(ops, "remote ops received");
    } catch (error) {
      if (
        !(error instanceof StorageFailedException) &&
        this.localStore.storageError == null
      ) {
        throw error;
      }
      this.onStorageFailure(error);
    }
  }

  /** The current value of `syncErrorSubject`. */
  get syncError(): unknown {
    return this.syncErrorSubject.value;
  }

  /** Whether the client stopped syncing after a storage failure. */
  get isSyncHalted(): boolean {
    return this.halted;
  }

  /** Whether a clean re-fetch after a storage failure is running. */
  get isRecoveringSync(): boolean {
    return this.recovery != null;
  }

  /** Clean re-fetches run so far. For tests. */
  get debugRefetchCount(): number {
    return this.refetchCount;
  }

  /**
   * The local store failed to store a batch, or rejected one because an
   * earlier batch failed. Starts the recovery unless one runs already, the
   * client halted, or nothing is latched (a batch from before the last
   * re-fetch was dropped; that re-fetch covers it).
   */
  private onStorageFailure(error: unknown): void {
    if (this.disposed || this.halted || this.recovery != null) return;
    const storageError = this.localStore.storageError;
    if (storageError == null) return;
    console.warn(
      `[SyncClient] storage failed, re-fetching from cursor=${this.localStore.cursor}:`,
      error,
    );
    this.recovery = this.recover(
      storageError,
      SyncClient.maxAutomaticRefetches,
    );
  }

  /**
   * The service could not read an op. Like a storage failure: re-fetch from
   * the cursor, then halt until the user acts. Returns the recovery, or null
   * when one already runs, the client halted or it is disposed.
   */
  private onDecodeFailure(error: OpDecodeException): Promise<boolean> | null {
    if (this.disposed || this.halted || this.recovery != null) return null;
    console.warn(
      `[SyncClient] could not decode op ${error.opId}, re-fetching from cursor=${this.localStore.cursor}:`,
      error,
    );
    const recovery = this.recover(error, SyncClient.maxAutomaticRefetches);
    this.recovery = recovery;
    return recovery;
  }

  /**
   * Pulls everything after the store cursor again, once. Use it after
   * `syncErrorSubject` reports a halt. Resolves to whether it stored
   * everything; on success the error clears and the live stream resumes.
   * Joins a recovery that is already running.
   */
  retrySync(): Promise<boolean> {
    if (this.recovery != null) return this.recovery;
    if (this.disposed) return Promise.resolve(false);
    const recovery = this.recover(
      this.syncErrorSubject.value ?? this.localStore.storageError,
      1,
    );
    this.recovery = recovery;
    return recovery;
  }

  /** The ops the user quarantined, oldest first. */
  get quarantinedOps(): QuarantinedOp[] {
    return this.quarantinedOpsSubject.value;
  }

  /**
   * The user's way past an op sync keeps halting on (glass_goals#496). While
   * halted, pulls from the store cursor again, taking the ops in one at a
   * time; the first op that cannot be stored, or that the service cannot
   * decode, is quarantined: recorded with the store, skipped, and the cursor
   * moves past it. The ops after it are taken in as usual. At most one op is
   * quarantined per call: if another fails, the client halts again with that
   * error.
   *
   * Resolves to the op it quarantined, or null when it quarantined nothing
   * (the client was not halted, or the pull failed before any op did).
   */
  async quarantineFailingOpAndResume(): Promise<QuarantinedOp | null> {
    while (this.recovery != null) await this.recovery;
    if (this.disposed || !this.halted) return null;
    const added: { record: QuarantinedOp | null } = { record: null };
    const recovery = this.recover(
      this.syncErrorSubject.value ?? this.localStore.storageError,
      1,
      (aborted) => this.isolatingRefetch(aborted, added),
    );
    this.recovery = recovery;
    await recovery;
    return added.record;
  }

  /**
   * Empties the quarantine list. The store cursor moves back to where the
   * first quarantined op was, so the next sync pulls those ops again.
   */
  async clearQuarantinedOps(): Promise<void> {
    await this.localStore.clearQuarantinedOps();
    this.publishQuarantine();
  }

  /**
   * Reads the quarantine list from the store into `quarantinedOpsSubject`
   * and passes the ids to the service.
   */
  private publishQuarantine(): void {
    const records = this.localStore.getQuarantinedOps();
    this.quarantinedOpIds = new Set(records.map((record) => record.opId));
    if (!this.quarantinedOpsSubject.isClosed) {
      this.quarantinedOpsSubject.add(records);
    }
    this.persistenceService?.setQuarantinedOpIds?.(
      new Set(this.quarantinedOpIds),
    );
  }

  private withoutQuarantined(ops: AnyOp[]): AnyOp[] {
    const quarantined = this.quarantinedOpIds;
    return quarantined.size === 0
      ? ops
      : ops.filter((op) => !quarantined.has(op.id));
  }

  private quarantineRecord(
    opId: string,
    hlcTimestamp: string,
    error: unknown,
    rawOp: unknown,
  ): QuarantinedOp {
    return {
      opId,
      hlcTimestamp,
      error: String(error),
      quarantinedAt: new Date().toISOString(),
      resumeCursor: this.localStore.cursor,
      ...(rawOp !== undefined ? { rawOp } : {}),
    };
  }

  /**
   * Records [record] with the store and drops the op from memory: the goals
   * it touched are rebuilt from the store and emitted without it.
   */
  private async quarantine(
    record: QuarantinedOp,
    op: AnyOp | null,
  ): Promise<void> {
    console.warn(
      `[SyncClient] quarantining op ${record.opId} at ${record.hlcTimestamp}: ${record.error}`,
    );
    await this.localStore.quarantineOp(record);
    this.publishQuarantine();
    const inMemory = this.workingOps.get(record.opId) ?? op;
    this.workingOps.delete(record.opId);
    if (inMemory == null || this.disposed) return;
    const affectedIds = await this.computeAffectedGoalIds([inMemory]);
    await this.recomputeGoalsBehindBase(
      new Map([[inMemory, "quarantined"]]),
      "quarantine",
    );
    for (const goalId of affectedIds) this.loadedSinceEmit.add(goalId);
    // The goal indexes drop what the op gave them too. A goal that is not
    // resident is only dropped when the store holds nothing for it.
    const indexedIds = new Set<string>();
    for (const goalId of affectedIds) {
      if (
        this.goalLoadState.get(goalId) === GoalLoadState.fullyLoaded ||
        this.baseState.has(goalId) ||
        (await this.localStore.loadOpsForGoal(goalId)).length === 0
      ) {
        indexedIds.add(goalId);
      }
    }
    if (this.disposed) return;
    this.updateGoalIndexes(
      indexedIds,
      this.computeStateFromBase(this.workingOps.values()),
    );
    this.computeAndEmitUnsyncedState("quarantine", affectedIds);
  }

  /**
   * Like `cleanRefetch`, but takes the pulled ops in one at a time until one
   * fails, quarantines it, and takes the rest in as usual. An op the service
   * cannot decode is quarantined and the page loaded again without it. At
   * most one op is quarantined; any later failure throws.
   */
  private async isolatingRefetch(
    aborted: () => boolean,
    added: { record: QuarantinedOp | null },
  ): Promise<void> {
    this.refetchCount++;
    this.localStore.clearStorageError();
    let decodeFailed: QuarantinedOp | null = null;
    const persistenceService = this.persistenceService;
    if (persistenceService != null) {
      const batchSize = 4000;
      let cursor = this.pullStartCursor();
      for (;;) {
        let result: LoadOpsResp;
        try {
          result = await persistenceService.load({ cursor, limit: batchSize });
        } catch (error) {
          if (added.record != null || !(error instanceof OpDecodeException)) {
            throw error;
          }
          if (aborted()) throw new RefetchAborted();
          const record = this.quarantineRecord(
            error.opId,
            error.hlcTimestamp,
            error,
            error.rawOp,
          );
          await this.quarantine(record, null);
          added.record = record;
          decodeFailed = record;
          if (aborted()) throw new RefetchAborted();
          // Load the same page again; the service now leaves the op out.
          continue;
        }
        if (aborted()) throw new RefetchAborted();
        for (const op of result.ops) {
          this.hlc = this.hlc.receive(HLC.unpack(op.hlcTimestamp));
        }
        let rest = result.ops;
        if (added.record == null) {
          rest = [];
          for (let i = 0; i < result.ops.length; i++) {
            const op = result.ops[i];
            let failure: unknown = null;
            try {
              await this.handleRemoteOps([op]);
              await this.localStore.settled();
            } catch (error) {
              failure = error;
            }
            if (aborted()) throw new RefetchAborted();
            if (failure == null) continue;
            const cause =
              failure instanceof StorageFailedException
                ? (failure.cause ?? failure)
                : failure;
            const record = this.quarantineRecord(
              op.id,
              op.hlcTimestamp,
              cause,
              op,
            );
            await this.quarantine(record, op);
            added.record = record;
            if (aborted()) throw new RefetchAborted();
            // Skips the op and moves the cursor past it.
            this.localStore.clearStorageError();
            await this.localStore.storeSyncedOps([op]);
            rest = result.ops.slice(i + 1);
            break;
          }
        }
        if (rest.length > 0) {
          await this.handleRemoteOps(rest);
          if (aborted()) throw new RefetchAborted();
          const storageError = this.localStore.storageError;
          if (storageError != null) {
            throw new StorageFailedException(storageError);
          }
        }
        if (
          result.cursor != null &&
          (cursor == null || compareHlc(result.cursor, cursor) > 0)
        ) {
          cursor = result.cursor;
        }
        if (result.ops.length < batchSize) break;
      }
    }
    await this.localStore.settled();
    // The store never saw an op the service could not decode, so nothing
    // moved the cursor past it when it was the last one. Do it here, so the
    // next pull starts after it; clearQuarantinedOps still rewinds to its
    // resume cursor.
    if (decodeFailed != null && !aborted()) {
      const cursor = this.localStore.cursor;
      if (cursor == null || compareHlc(decodeFailed.hlcTimestamp, cursor) > 0) {
        this.localStore.cursor = decodeFailed.hlcTimestamp;
      }
    }
  }

  /**
   * Runs up to `attempts` re-fetches, clean ones unless [refetch] says
   * otherwise. Never rejects.
   */
  private async recover(
    error: unknown,
    attempts: number,
    refetch: (aborted: () => boolean) => Promise<void> = (aborted) =>
      this.cleanRefetch(aborted),
  ): Promise<boolean> {
    const epoch = this.sessionEpoch;
    const aborted = () => this.disposed || epoch !== this.sessionEpoch;
    this.heldBatches = [];
    let succeeded = false;
    let lastError = error;
    // A sync running now may still be pulling; wait for it, so nothing else
    // stores ops while the re-fetch runs.
    const previousSync = this.syncFuture;
    let complete!: () => void;
    this.syncFuture = new Promise((resolve) => (complete = resolve));
    try {
      await previousSync.catch(() => {});
      for (let attempt = 1; attempt <= attempts; attempt++) {
        if (aborted()) return false;
        try {
          await refetch(aborted);
        } catch (e) {
          if (e instanceof RefetchAborted) return false;
          lastError = e instanceof StorageFailedException ? (e.cause ?? e) : e;
          console.warn(
            `[SyncClient] re-fetch ${attempt}/${attempts} failed:`,
            e,
          );
          continue;
        }
        if (aborted()) return false;
        succeeded = true;
        this.halted = false;
        this.syncErrorSubject.add(null);
        return true;
      }
      if (aborted()) return false;
      // Stay put: nothing moves the cursor until a manual retry.
      this.halted = true;
      const surfaced = lastError ?? new StorageFailedException(null);
      this.syncErrorSubject.add(surfaced);
      this.onError(surfaced);
      return false;
    } catch (e) {
      // Not expected; never leave a rejection unobserved.
      this.onError(e);
      return false;
    } finally {
      complete();
      this.recovery = null;
      const heldBatches = this.heldBatches;
      this.heldBatches = null;
      if (succeeded && heldBatches != null) {
        for (const ops of heldBatches) this.onStreamBatch(ops);
      }
    }
  }

  /**
   * Clears the store's failure and pulls from the store cursor, as a live
   * batch would be taken in, until every pulled op is stored. Throws when any
   * step fails.
   */
  private async cleanRefetch(aborted: () => boolean): Promise<void> {
    this.refetchCount++;
    this.localStore.clearStorageError();
    const persistenceService = this.persistenceService;
    if (persistenceService != null) {
      const batchSize = 4000;
      let cursor = this.pullStartCursor();
      let result: LoadOpsResp;
      do {
        result = await persistenceService.load({ cursor, limit: batchSize });
        if (aborted()) throw new RefetchAborted();
        for (const op of result.ops) {
          this.hlc = this.hlc.receive(HLC.unpack(op.hlcTimestamp));
        }
        await this.handleRemoteOps(result.ops);
        if (aborted()) throw new RefetchAborted();
        const storageError = this.localStore.storageError;
        if (storageError != null) {
          throw new StorageFailedException(storageError);
        }
        if (
          result.cursor != null &&
          (cursor == null || compareHlc(result.cursor, cursor) > 0)
        ) {
          cursor = result.cursor;
        }
      } while (result.ops.length >= batchSize);
    }
    await this.localStore.settled();
  }

  private async receiveSyncedOps(
    receivedOps: AnyOp[],
    trigger: string,
  ): Promise<void> {
    // Quarantined ops stay out of memory; the store skips them too.
    const ops = this.withoutQuarantined(receivedOps);
    // An op at or before the base cursor cannot join the working ops: they
    // are applied after the base, and this one belongs inside it. The goals
    // it touches are recomputed from the store below.
    const baseStateCursor = this.baseStateCursor;
    const ownEchoIds = new Set(
      this.localStore.getUnsyncedOps().map((op) => op.id),
    );
    let lateOps: AnyOp[] = [];
    for (const op of ops) {
      if (
        baseStateCursor != null &&
        compareHlc(op.hlcTimestamp, baseStateCursor) <= 0
      ) {
        lateOps.push(op);
        continue;
      }
      this.workingOps.set(op.id, op);
    }
    if (lateOps.length > 0) {
      // A redelivered op that is already stored is already in the base of
      // every loaded goal it touches.
      const storedHlcs = new Map<string, string>();
      for (const op of await this.localStore.loadOpsById(
        lateOps.map((op) => op.id),
      )) {
        if (op != null) storedHlcs.set(op.id, op.hlcTimestamp);
      }
      lateOps = lateOps.filter(
        (op) => storedHlcs.get(op.id) !== op.hlcTimestamp,
      );
    }
    await this.persistOps(receivedOps);
    const affectedIds = await this.computeAffectedGoalIds(ops);

    const behindBase = new Map<AnyOp, string>();
    for (const op of lateOps) behindBase.set(op, "op at or before the base");
    for (const [op, cause] of await this.toggleOpsBehindBase(
      ops.filter((op) => !lateOps.includes(op) && !ownEchoIds.has(op.id)),
    )) {
      behindBase.set(op, cause);
    }
    if (behindBase.size > 0) {
      // The recompute reads the store, so these ops must be in it.
      await this.localStore.settled();
      await this.recomputeGoalsBehindBase(behindBase, "remote");
    }

    if (this.disposed) return;
    this.computeAndEmitUnsyncedState(trigger, affectedIds);
  }

  /**
   * Of [ops], the disables and enables whose target is already in the base,
   * each with the reason. Their target is not in memory, so applying them
   * takes a recompute of the goals it touches.
   */
  private async toggleOpsBehindBase(
    ops: Iterable<AnyOp>,
  ): Promise<Map<AnyOp, string>> {
    const result = new Map<AnyOp, string>();
    const baseStateCursor = this.baseStateCursor;
    if (baseStateCursor == null) return result;
    for (const op of ops) {
      if (!isDisableOp(op) && !isEnableOp(op)) continue;
      if (this.lookupOpInMemory(op.opId) != null) continue;
      const target = (await this.localStore.loadOpsById([op.opId]))[0];
      if (
        target == null ||
        compareHlc(target.hlcTimestamp, baseStateCursor) > 0
      ) {
        continue;
      }
      result.set(
        op,
        `${isDisableOp(op) ? "disable" : "enable"} of an op at or before the base`,
      );
    }
    return result;
  }

  /**
   * Recomputes the base entry of each loaded goal touched by [ops] from its
   * stored ops, in place. Per goal, never a rebuild of everything.
   */
  private async recomputeGoalsBehindBase(
    ops: Map<AnyOp, string>,
    source: string,
  ): Promise<void> {
    const goalIds = await this.computeAffectedGoalIds(ops.keys());
    const recomputed: string[] = [];
    for (const goalId of goalIds) {
      const resident = () =>
        this.goalLoadState.get(goalId) === GoalLoadState.fullyLoaded ||
        this.baseState.has(goalId);
      if (!resident()) continue;

      const goalOps = await this.localStore.loadOpsForGoal(goalId);
      if (!resident()) continue;

      const baseStateCursor = this.baseStateCursor;
      const baseOps: AnyOp[] = [];
      const workingOps: AnyOp[] = [];
      for (const op of goalOps) {
        if (
          baseStateCursor != null &&
          compareHlc(op.hlcTimestamp, baseStateCursor) <= 0
        ) {
          baseOps.push(op);
        } else {
          workingOps.push(op);
        }
      }
      const goal =
        baseOps.length === 0
          ? null
          : this.computeBaseGoal(goalId, baseOps, goalOps);
      if (goal != null) {
        this.baseState.set(goalId, goal);
      } else {
        this.baseState.delete(goalId);
      }
      this.loadedSinceEmit.add(goalId);
      for (const op of baseOps) this.emittedBaseStateOpIds.add(op.id);
      for (const op of workingOps) {
        if (!this.workingOps.has(op.id)) this.workingOps.set(op.id, op);
      }
      recomputed.push(goalId);
    }
    const causes = [...ops].map(([op, cause]) => `${op.id}: ${cause}`);
    console.log(
      `[SYNC-BASE] recomputed ${recomputed.length} goal(s) from the store ` +
        `(${source}): ${causes.join("; ")} goals=${recomputed.join(",")} ` +
        `base=${this.baseStateCursor}`,
    );
  }

  /**
   * Builds [goalId]'s base entry from [baseOps], its stored ops at or before
   * the base cursor. Disables and enables are paired over all of [goalOps]
   * and the ops in memory, so one that sits after the cursor still decides
   * whether its target belongs in the base.
   */
  private computeBaseGoal(
    goalId: string,
    baseOps: AnyOp[],
    goalOps: AnyOp[],
  ): Goal | null {
    const pairingOps = new Map<string, AnyOp>();
    for (const op of goalOps) pairingOps.set(op.id, op);
    for (const [id, op] of this.workingOps) pairingOps.set(id, op);
    for (const op of this.localStore.getUnsyncedOps()) {
      pairingOps.set(op.id, op);
    }
    const effectiveOpIds = new Set(
      this.applyEnableAndDisableOps(pairingOps.values()).map((op) => op.id),
    );
    const seenOpIds = new Set<string>();
    const opsToApply = baseOps
      .filter((op): op is DeltaOp => {
        if (!isDeltaOp(op) || !effectiveOpIds.has(op.id)) return false;
        if (seenOpIds.has(op.id)) return false;
        seenOpIds.add(op.id);
        return true;
      })
      .sort(byHlc);
    const state = new Map(this.baseState);
    state.delete(goalId);
    for (const op of opsToApply) {
      this.applyDeltaOp(state, op);
    }
    return state.get(goalId) ?? null;
  }

  dispose(): void {
    this.disposed = true;
    this.heldBatches = null;
    this.syncErrorSubject.close();
    this.quarantinedOpsSubject.close();
    this.stateSubject.close();
    this.syncSubject.close();
    this.goalSubjects.closeAll();
    this.unsubscribePersistence?.();
    this.unsubscribePersistence = null;
  }

  /**
   * Calls [callback] now with the current (loaded-goal) state, then with each
   * state the client emits. Returns a function that ends the subscription.
   */
  subscribe(callback: SyncStateCallback): () => void {
    callback(this.stateSubject.value);
    return this.stateSubject.subscribe(callback, false);
  }

  /** A copy of the current state: the loaded goals, not the whole graph. */
  getGoals(): Map<string, Goal> {
    return new Map(this.stateSubject.value);
  }

  /**
   * Applies already-synced ops as if they had arrived from the server, without
   * moving the cursor. Intended for tests and for clients with no
   * persistence service.
   */
  async applyOps(ops: AnyOp[]): Promise<void> {
    if (ops.length === 0) return;
    await this.receiveSyncedOps(ops, "ops applied");
  }

  async modifyGoal(delta: GoalDelta): Promise<void> {
    await this.modifyGoalsInternal([delta]);
  }

  async modifyGoals(deltas: GoalDelta[]): Promise<void> {
    await this.modifyGoalsInternal(deltas);
  }

  async debugAddUnsyncedOps(ops: string[]): Promise<void> {
    const allOps = await this.localStore.getAllOps();
    const knownOps = new Set(allOps.map((op) => op.id));
    const opMap = new Map<string, AnyOp>();
    for (const op of ops) {
      const parsedOp = expandOp(JSON.parse(op));
      if (knownOps.has(parsedOp.id)) {
        continue;
      }
      opMap.set(parsedOp.hlcTimestamp, parsedOp);
    }
    void this.localStore.setUnsyncedOps([
      ...this.localStore.getUnsyncedOps(),
      ...opMap.values(),
    ]);
    void this.push();
  }

  get numUnsyncedOps(): number {
    return this.localStore.getUnsyncedOps().length;
  }

  get numResidentGoals(): number {
    return this.baseState.size;
  }

  get numPinnedGoals(): number {
    return this.pinCount.size;
  }

  /** @internal */
  _pin(goalId: string): void {
    this.pinCount.set(goalId, (this.pinCount.get(goalId) ?? 0) + 1);
    this.touch(goalId);
  }

  /** @internal */
  _unpin(goalId: string): void {
    const current = this.pinCount.get(goalId);
    if (current == null) {
      return;
    }
    if (current <= 1) {
      this.pinCount.delete(goalId);
    } else {
      this.pinCount.set(goalId, current - 1);
    }
  }

  /** @internal */
  _pinCountOf(goalId: string): number {
    return this.pinCount.get(goalId) ?? 0;
  }

  private touch(goalId: string): void {
    this.lastAccessed.set(goalId, ++this.accessClock);
  }

  private evict(goalId: string): void {
    this.baseState.delete(goalId);
    this.goalLoadState.delete(goalId);
    this.lastAccessed.delete(goalId);
  }

  private maybeEvict(): void {
    const overage = this.baseState.size - this.residentSoftCap;
    if (overage <= 0) return;
    const evictable = [...this.baseState.keys()]
      .filter(
        (id) =>
          (this.pinCount.get(id) ?? 0) === 0 && !this.loadingCount.has(id),
      )
      .sort((a, b) => {
        const aTime = this.lastAccessed.get(a);
        const bTime = this.lastAccessed.get(b);
        if (aTime == null && bTime == null) return 0;
        if (aTime == null) return -1;
        if (bTime == null) return 1;
        return aTime - bTime;
      });
    for (const id of evictable.slice(0, overage)) {
      this.evict(id);
    }
  }

  private isRootGoal(goal: Goal): boolean {
    return goal.superGoalIds.size === 0;
  }

  private isStatusGoal(goal: Goal): boolean {
    const now = Date.now();
    for (const entry of goal.log as Array<GoalLogEntry & Record<string, any>>) {
      if (entry.type === "clearStatus") {
        return false;
      }
      if (entry.type !== "status") {
        continue;
      }
      const { startTime, endTime, status } = entry;
      if (status === GoalStatus.Archived) {
        continue;
      }
      if (endTime == null) {
        if (status === GoalStatus.Active) {
          return true;
        }
        continue;
      }
      if (startTime == null) {
        if (endTime > now) {
          return true;
        }
        continue;
      }
      if (startTime > now || endTime > now) {
        return true;
      }
    }
    return false;
  }

  /**
   * The ids of every root goal: the store's root index, adjusted for working
   * and unsynced ops. Unlike the state, this covers goals that are not loaded.
   */
  getRootGoalIds(): Set<string> {
    const rootGoalIds = new Set(this.localStore.getIndexGoalIds("rootGoals"));
    for (const [goalId, goal] of this.projectUnsyncedOps()) {
      if (this.isRootGoal(goal)) {
        rootGoalIds.add(goalId);
      } else {
        rootGoalIds.delete(goalId);
      }
    }
    return rootGoalIds;
  }

  getStatusGoalIds(): string[] {
    const statusGoalIds = new Set(
      this.localStore.getIndexGoalIds("statusGoals"),
    );
    for (const [goalId, goal] of this.projectUnsyncedOps()) {
      if (this.isStatusGoal(goal)) {
        statusGoalIds.add(goalId);
      } else {
        statusGoalIds.delete(goalId);
      }
    }
    return [...statusGoalIds];
  }

  /** The goals the unsynced ops modify, as they would be with those ops. */
  private projectUnsyncedOps(): Map<string, Goal> {
    const clonedBase = new Map<string, Goal>();
    const workingState = this.computeStateFromBase(this.workingOps.values());
    for (const [id, goal] of workingState) {
      clonedBase.set(id, goal.clone());
    }
    const modifiedGoalIds = new Set<string>();
    const sortedOps = [...this.localStore.getUnsyncedOps()].sort(byHlc);
    const disabledOps = this.computeDisabledOps(sortedOps);
    for (const op of sortedOps) {
      if (!isDeltaOp(op) || disabledOps.has(op.id)) {
        continue;
      }
      for (const id of this.applyDeltaOp(clonedBase, op)) {
        modifiedGoalIds.add(id);
      }
    }
    const result = new Map<string, Goal>();
    for (const goalId of modifiedGoalIds) {
      const goal = clonedBase.get(goalId);
      if (goal) result.set(goalId, goal);
    }
    return result;
  }

  get cursor(): string | null {
    return this.localStore.cursor;
  }

  get fullSyncCount(): number {
    return this.localStore.fullSyncCount;
  }

  get lastSyncTime(): Date | null {
    return this.localStore.lastSyncTime;
  }

  getUnsyncedOpStrings(): string[] {
    return this.localStore
      .getUnsyncedOps()
      .map((op) => JSON.stringify(compressOp(op)));
  }

  async loadString(key: string): Promise<string | null> {
    const localString = await this.localStore.loadString(key);
    if (localString != null) {
      return localString;
    }
    if (this.persistenceService == null) {
      return null;
    }
    const remoteString = await this.persistenceService.loadString(key);
    if (remoteString == null) {
      return null;
    }
    void this.localStore.setString(key, remoteString);
    return remoteString;
  }

  async getAllOpStrings(
    handleChunk: (chunk: string[]) => Promise<void>,
  ): Promise<void> {
    const ops = await this.localStore.getAllOps();
    let result: string[] = [];
    const chunkSize = 1000;
    for (const op of ops) {
      const entry = isDeltaOp(op) ? op.delta.logEntry : undefined;
      if (entry == null || !TEXT_ENTRY_TYPES.has(entry.type)) {
        result.push(JSON.stringify(compressOp(op)));
        continue;
      }
      const wire = compressOp(op) as any;
      wire.d.lE.te =
        (entry as TextGoalLogEntry).text ?? (await this.loadString(entry.id));
      result.push(JSON.stringify(wire));
      if (result.length >= chunkSize) {
        await handleChunk(result);
        result = [];
      }
    }
    if (result.length > 0) {
      await handleChunk(result);
    }
  }

  private processDeltas(deltas: Iterable<GoalDelta>): DeltaOp[] {
    const actionOpIds = new Set<string>();
    const deltaOps: DeltaOp[] = [];
    for (const delta of deltas) {
      this.hlc = this.hlc.increment();
      const op: DeltaOp = {
        id: Cupid.random().encode(),
        hlcTimestamp: this.hlc.pack(),
        version: 6,
        type: "delta",
        delta: { ...delta },
      };
      deltaOps.push(op);
      actionOpIds.add(op.id);
    }
    if (deltaOps.length === 0) {
      return [];
    }
    const actionId = Cupid.random().encode();
    this.modificationMap.set(actionId, actionOpIds);
    this.undoStack.push(actionId);
    this.redoStack = [];
    return deltaOps;
  }

  private async handleNewUnsyncedOps(newOps: AnyOp[]): Promise<void> {
    const unsyncedOps = this.localStore.getUnsyncedOps();
    void this.localStore.setUnsyncedOps([...unsyncedOps, ...newOps]);

    await this.push();

    const affectedGoalIds = await this.computeAffectedGoalIds(newOps);
    for (const goalId of affectedGoalIds) {
      if (this.goalLoadState.get(goalId) === GoalLoadState.fullyLoaded) {
        continue;
      }
      await this.loadGoal(goalId);
    }

    // An undo or redo of an op that is already in the base cannot be
    // applied on top of it; recompute the goals it touches.
    const behindBase = await this.toggleOpsBehindBase(newOps);
    if (behindBase.size > 0) {
      await this.recomputeGoalsBehindBase(behindBase, "local");
    }

    this.computeAndEmitUnsyncedState(
      "new unsynced ops, after goal loads",
      affectedGoalIds,
    );

    // Let listeners see the emission before goals are evicted.
    await Promise.resolve();
    this.maybeEvict();
  }

  private async computeAffectedGoalIds(
    ops: Iterable<AnyOp>,
  ): Promise<Set<string>> {
    const result = new Set<string>();

    const addDelta = (op: DeltaOp, restoring = false) => {
      for (const id of getAffectedGoalIdsFromDeltaOp(op)) result.add(id);
      if (op.delta.logEntry?.type === "setParent") {
        const goal = this.stateSubject.value.get(op.delta.id);
        for (const id of goal?.superGoalIds ?? []) result.add(id);
        if (restoring && goal) {
          for (const entry of goal.log as ParentEntry[]) {
            if (entry.type === "addParent" && entry.parentId != null) {
              result.add(entry.parentId);
            }
            if (entry.type === "setParent" && entry.parentId != null) {
              result.add(entry.parentId);
            }
          }
        }
      }
    };

    for (const op of ops) {
      if (isDeltaOp(op)) {
        addDelta(op);
      } else if (isEnableOp(op) || isDisableOp(op)) {
        let affectedOp = this.lookupOpInMemory(op.opId);
        affectedOp ??= (await this.localStore.loadOpsById([op.opId]))[0];
        if (affectedOp == null || !isDeltaOp(affectedOp)) {
          continue;
        }
        addDelta(affectedOp, true);
      }
    }
    return result;
  }

  private lookupOpInMemory(opId: string): AnyOp | null {
    const working = this.workingOps.get(opId);
    if (working) return working;
    for (const op of this.localStore.getUnsyncedOps()) {
      if (op.id === opId) return op;
    }
    return null;
  }

  private computeAndEmitUnsyncedState(
    _trigger: string,
    affectedGoalIds?: Set<string>,
  ): Map<string, Goal> {
    const opsToApply = [
      ...this.workingOps.values(),
      ...this.localStore.getUnsyncedOps(),
    ];
    const clonedBase = this.computeStateFromBase(opsToApply);
    for (const op of opsToApply) {
      this.emittedWorkingStateOpIds.add(op.id);
    }
    this.emitState(clonedBase, affectedGoalIds);
    return clonedBase;
  }

  /**
   * Returns the goal [goalId] in [goalMap], cloning it first if it is still
   * the base state's instance, so projections never mutate the base.
   */
  private ensureMutable(
    goalMap: Map<string, Goal>,
    goalId: string,
  ): Goal | null {
    const existing = goalMap.get(goalId);
    if (existing == null) return null;
    if (this.baseState.get(goalId) === existing) {
      const cloned = existing.clone();
      goalMap.set(goalId, cloned);
      return cloned;
    }
    return existing;
  }

  private computeStateFromBase(ops: Iterable<AnyOp>): Map<string, Goal> {
    const workingState = new Map(this.baseState);
    const effectiveOps = this.applyEnableAndDisableOps(ops);
    const sortedOps = [...effectiveOps].filter(isDeltaOp).sort(byHlc);
    const handledOpIds = new Set<string>();
    for (const op of sortedOps) {
      if (handledOpIds.has(op.id)) {
        continue;
      }
      handledOpIds.add(op.id);
      this.applyDeltaOp(workingState, op);
      this.stats.appliedDeltaOps++;
    }
    return workingState;
  }

  private emitState(
    newState: Map<string, Goal>,
    affectedGoalIds?: Set<string>,
  ): void {
    if (this.stateSubject.isClosed) return;
    const emittedStateOpCount =
      this.emittedBaseStateOpIds.size + this.emittedWorkingStateOpIds.size;
    const opsAdvanced = this.lastEmittedStateOpCount !== emittedStateOpCount;
    const stateAdvanced =
      opsAdvanced ||
      [...(affectedGoalIds ?? newState.keys())].some((id) =>
        this.loadedSinceEmit.has(id),
      );
    if (stateAdvanced) {
      this.lastEmittedStateOpCount = emittedStateOpCount;
      this.loadedSinceEmit.clear();
      this.stateSubject.add(newState);
    }

    const fanOutIds = affectedGoalIds ?? new Set(this.goalSubjects.subjectIds);
    for (const id of fanOutIds) {
      const subject = this.goalSubjects.get(id);
      if (subject == null) continue;
      const newValue = newState.get(id) ?? null;
      if (subject.value === newValue) continue;
      subject.add(newValue);
    }

    if (!stateAdvanced) return;
    const stateCursor = `${this.baseStateCursor}:${String(
      this.emittedWorkingStateOpIds.size,
    ).padStart(5, "0")}`;
    if (this.syncSubject.value === stateCursor) {
      return;
    }
    this.syncSubject.add(stateCursor);
  }

  private async modifyGoalsInternal(deltas: GoalDelta[]): Promise<void> {
    if (deltas.length === 0) {
      return;
    }
    const newOps = this.processDeltas(deltas);
    await this.handleNewUnsyncedOps(newOps);
  }

  async undo(): Promise<void> {
    const actionToUndo = this.undoStack.pop();
    if (actionToUndo == null) {
      return;
    }
    await this.undoAction(actionToUndo);
    this.redoStack.push(actionToUndo);
  }

  async redo(): Promise<void> {
    const actionToRedo = this.redoStack.pop();
    if (actionToRedo == null) {
      return;
    }
    await this.redoAction(actionToRedo);
    this.undoStack.push(actionToRedo);
  }

  private async undoAction(actionId: string): Promise<void> {
    const actionOpIds = this.modificationMap.get(actionId);
    if (actionOpIds == null) {
      throw new Error(`Action not found: ${actionId}`);
    }
    const newOps: AnyOp[] = [];
    for (const opId of actionOpIds) {
      this.hlc = this.hlc.increment();
      const op: DisableOp = {
        id: Cupid.random().encode(),
        hlcTimestamp: this.hlc.pack(),
        version: 6,
        type: "disable",
        opId,
      };
      newOps.push(op);
    }
    await this.handleNewUnsyncedOps(newOps);
  }

  private async redoAction(actionId: string): Promise<void> {
    const actionOpIds = this.modificationMap.get(actionId);
    if (actionOpIds == null) {
      throw new Error(`Action not found: ${actionId}`);
    }
    const newOps: AnyOp[] = [];
    for (const opId of actionOpIds) {
      this.hlc = this.hlc.increment();
      const op: EnableOp = {
        id: Cupid.random().encode(),
        hlcTimestamp: this.hlc.pack(),
        version: 6,
        type: "enable",
        opId,
      };
      newOps.push(op);
    }
    await this.handleNewUnsyncedOps(newOps);
  }

  /**
   * Walks the `superGoalIds` frontier upward looking for [goalId]; returns
   * true if reaching it means the prospective edge would close a cycle.
   *
   * A frontier parent that is not loaded fails open: the Dart allows the edge
   * rather than dropping a legitimate one. Do not "harden" that.
   */
  private checkCycles(
    goalMap: Map<string, Goal>,
    goalId: string,
    frontierIds: Set<string>,
    seenIds: Set<string>,
  ): boolean {
    if (frontierIds.size === 0) {
      return false;
    }
    if (frontierIds.has(goalId)) {
      return true;
    }
    const newFrontierIds = new Set<string>();
    for (const parentId of frontierIds) {
      const parent = goalMap.get(parentId);
      if (parent == null) {
        return false;
      }
      for (const superGoalId of parent.superGoalIds) {
        if (superGoalId === goalId) {
          return true;
        }
        if (!seenIds.has(superGoalId)) {
          newFrontierIds.add(superGoalId);
          seenIds.add(superGoalId);
        }
      }
    }
    return this.checkCycles(goalMap, goalId, newFrontierIds, seenIds);
  }

  private evaluateSuperGoals(
    goalMap: Map<string, Goal>,
    goal: Goal,
    entry: LogEntry | undefined,
  ): Set<string> {
    const modifiedGoalIds = new Set<string>();
    const relationship = entry as ParentEntry | undefined;
    if (relationship?.type === "setParent") {
      const priorSuperGoalIds = [...goal.superGoalIds];
      for (const superGoalId of priorSuperGoalIds) {
        this.ensureMutable(goalMap, superGoalId)?.removeSubGoal(goal.id);
        modifiedGoalIds.add(superGoalId);
      }
      goal.superGoalRelationships.clear();
      modifiedGoalIds.add(goal.id);

      const newParentId = relationship.parentId;
      if (newParentId == null) {
        return modifiedGoalIds;
      }
      const newSuperGoal = this.ensureMutable(goalMap, newParentId);
      if (
        newSuperGoal != null &&
        this.checkCycles(
          goalMap,
          goal.id,
          new Set([newSuperGoal.id]),
          new Set([newSuperGoal.id]),
        )
      ) {
        // Reject both sides of an edge that would close a cycle.
        return modifiedGoalIds;
      }
      goal.addSuperGoal(newParentId, relationship as any);
      newSuperGoal?.addSubGoal(goal.id, relationship as any);
      modifiedGoalIds.add(newParentId);
    } else if (relationship?.type === "addParent") {
      const parentId = relationship.parentId!;
      const childId = relationship.isSlice ? relationship.id : goal.id;
      const newSuperGoal = this.ensureMutable(goalMap, parentId);
      if (
        newSuperGoal != null &&
        this.checkCycles(
          goalMap,
          childId,
          new Set([newSuperGoal.id]),
          new Set([newSuperGoal.id]),
        )
      ) {
        return modifiedGoalIds;
      }
      goal.addSuperGoal(parentId, relationship as any);
      newSuperGoal?.addSubGoal(goal.id, relationship as any);
      modifiedGoalIds.add(goal.id);
      modifiedGoalIds.add(parentId);
    } else if (relationship?.type === "removeParent") {
      const parentId = relationship.parentId!;
      goal.removeSuperGoal(parentId);
      modifiedGoalIds.add(goal.id);
      this.ensureMutable(goalMap, parentId)?.removeSubGoal(goal.id);
      modifiedGoalIds.add(parentId);
    }
    return modifiedGoalIds;
  }

  private applyDeltaOp(goalMap: Map<string, Goal>, op: DeltaOp): Set<string> {
    const modifiedGoalIds = new Set<string>();
    const opHlc = HLC.unpack(op.hlcTimestamp);
    this.hlc = this.hlc.receive(opHlc);
    this.touch(op.delta.id);

    let goal = goalMap.get(op.delta.id);
    if (goal == null) {
      goal = new Goal(
        op.delta.id,
        op.delta.text ?? undefined,
        new Date(opHlc.timestamp),
      );
      modifiedGoalIds.add(op.delta.id);
      goalMap.set(op.delta.id, goal);
    } else {
      goal = this.ensureMutable(goalMap, op.delta.id)!;
    }

    if (op.delta.text != null && goal.text !== op.delta.text) {
      goal.text = op.delta.text;
      modifiedGoalIds.add(op.delta.id);
    }

    const entry = op.delta.logEntry;
    if (entry != null) {
      // Dedup on (id, type), like the Dart's (id, runtimeType).
      if (!goal.log.some((e) => e.id === entry.id && e.type === entry.type)) {
        goal.prependEntry(entry as any);
        modifiedGoalIds.add(op.delta.id);
        if (entry.type === "createInstance") {
          goalMap.set(
            entry.id,
            new GoalInstance(goal, entry.id, new Date(entry.creationTime)),
          );
          modifiedGoalIds.add(entry.id);
        }
      }
      // Evaluate parents even for a known entry: an Enable can re-apply it.
      for (const id of this.evaluateSuperGoals(goalMap, goal, entry)) {
        modifiedGoalIds.add(id);
      }
    }
    return modifiedGoalIds;
  }

  private computeDisabledOps(ops: Iterable<AnyOp> = []): Map<string, string> {
    const disabledOps = new Map<string, string>();
    const allOps = [
      ...ops,
      ...this.workingOps.values(),
      ...this.localStore.getUnsyncedOps(),
    ].sort(byHlc);
    for (const op of allOps) {
      if (isDisableOp(op)) {
        disabledOps.set(op.opId, op.id);
      } else if (isEnableOp(op)) {
        disabledOps.delete(op.opId);
      }
    }
    return disabledOps;
  }

  /**
   * Loads the goals [newSyncedOps] affect, applies the ops, updates the root,
   * status and name indices, and queues the ops for local storage.
   *
   * With [asBase], the state also becomes the base as soon as it is built. A
   * caller that assigned it after the await would drop any goal a concurrent
   * `loadGoal` installed into the old base in between.
   */
  private async persistOps(
    receivedOps: AnyOp[],
    loadAffectedGoals = true,
    asBase = false,
  ): Promise<void> {
    // The store gets every op, so its cursor moves past quarantined ones;
    // memory gets only the rest.
    const newSyncedOps = this.withoutQuarantined(receivedOps);
    if (newSyncedOps.length === 0) {
      if (asBase) {
        this.baseState = this.computeStateFromBase(this.workingOps.values());
      }
      if (receivedOps.length > 0) this.storeReceivedOps(receivedOps);
      return;
    }

    // Prime the in-memory op and string caches before loading affected goals so
    // an incoming op already listed in goalOpsIndex resolves without a miss.
    this.localStore.cacheOps(newSyncedOps);

    const affectedGoalIds = await this.computeAffectedGoalIds(newSyncedOps);
    for (const goalId of affectedGoalIds) {
      this.touch(goalId);
    }

    if (loadAffectedGoals) {
      const loads: Promise<unknown>[] = [];
      for (const goalId of affectedGoalIds) {
        if (this.goalLoadState.get(goalId) === GoalLoadState.fullyLoaded) {
          continue;
        }
        this.goalLoadState.set(goalId, GoalLoadState.loading);
        loads.push(this.loadGoal(goalId));
      }
      const results = await Promise.allSettled(loads);
      for (const result of results) {
        if (result.status === "rejected") {
          throw result.reason;
        }
      }
    } else {
      for (const goalId of affectedGoalIds) {
        this.goalLoadState.set(goalId, GoalLoadState.fullyLoaded);
      }
    }

    const state = this.computeStateFromBase(
      this.workingOps.size === 0
        ? newSyncedOps
        : [...this.workingOps.values(), ...newSyncedOps],
    );
    if (asBase) {
      this.baseState = state;
      for (const op of newSyncedOps) {
        if (!this.emittedWorkingStateOpIds.has(op.id)) {
          this.emittedBaseStateOpIds.add(op.id);
        }
      }
    }

    this.updateGoalIndexes(affectedGoalIds, state);

    this.storeReceivedOps(receivedOps);
    this.maybeEvict();
  }

  /**
   * Stores [receivedOps]. Echoes of this client's ops stay unsynced and
   * acked until the batch is stored, so a batch that fails to store is
   * pulled again from before them (glass_goals#496). A failure stops storage
   * in the store and starts a clean re-fetch from its cursor.
   */
  private storeReceivedOps(receivedOps: AnyOp[]): void {
    const epoch = this.sessionEpoch;
    this.localStore.storeSyncedOps(receivedOps).then(
      () => {
        if (!this.disposed && epoch === this.sessionEpoch) {
          this.acknowledgeReceivedOps(receivedOps);
        }
      },
      (error: unknown) => this.onStorageFailure(error),
    );
  }

  /**
   * Brings the goal indexes and the goal names index up to date for
   * [goalIds] from [state]. A goal missing from [state] leaves them.
   */
  private updateGoalIndexes(
    goalIds: Iterable<string>,
    state: Map<string, Goal>,
  ): void {
    const affectedGoalIds = new Set(goalIds);
    const newIndexValues = new Map<string, Set<string>>();
    for (const indexKey of this.indexers.keys()) {
      newIndexValues.set(indexKey, this.localStore.getIndexGoalIds(indexKey));
    }
    for (const goalId of affectedGoalIds) {
      for (const [indexKey, indexer] of this.indexers) {
        const goal = state.get(goalId);
        const index = newIndexValues.get(indexKey)!;
        if (goal == null) {
          index.delete(goalId);
          continue;
        }
        if (indexer(goal)) {
          index.add(goal.id);
        } else {
          index.delete(goal.id);
        }
      }
    }
    for (const [indexKey, goalIds] of newIndexValues) {
      this.localStore.setIndexGoalIds(indexKey, goalIds);
    }

    for (const goalId of affectedGoalIds) {
      const goal = state.get(goalId);
      if (goal == null) {
        this.removeGoalName(goalId);
      } else {
        const normalizedText = goal.text.toLowerCase();
        if (normalizedText.length > 0) {
          this.removeGoalName(goalId);
          this.goalNamesIndex.set(normalizedText, goalId);
        }
      }
    }
    if (affectedGoalIds.size > 0) {
      this.saveGoalNamesIndex().catch(this.onError);
    }
  }

  private removeGoalName(goalId: string): void {
    for (const [name, id] of this.goalNamesIndex) {
      if (id === goalId) this.goalNamesIndex.delete(name);
    }
  }

  /**
   * Loads one goal from its indexed ops in the local store, unless it is
   * already loaded. Returns the goal, or null if the store has no ops for it.
   */
  async loadGoal(goalId: string): Promise<Goal | null> {
    if (this.goalLoadState.get(goalId) === GoalLoadState.fullyLoaded) {
      this.touch(goalId);
      return this.stateSubject.value.get(goalId) ?? null;
    }

    // Another load's eviction must not drop this goal's base entry between
    // installing it and marking the goal fully loaded.
    this.loadingCount.set(goalId, (this.loadingCount.get(goalId) ?? 0) + 1);
    let loading = true;
    const unprotect = () => {
      if (!loading) return;
      loading = false;
      const count = this.loadingCount.get(goalId)!;
      if (count <= 1) {
        this.loadingCount.delete(goalId);
      } else {
        this.loadingCount.set(goalId, count - 1);
      }
    };
    try {
      return await this.loadUnloadedGoal(goalId, unprotect);
    } finally {
      unprotect();
    }
  }

  private async loadUnloadedGoal(
    goalId: string,
    unprotect: () => void,
  ): Promise<Goal | null> {
    const opsToApply = await this.localStore.loadOpsForGoal(goalId);
    const baseStateCursor = this.baseStateCursor;
    if (opsToApply.length === 0) {
      this.goalLoadState.set(goalId, GoalLoadState.fullyLoaded);
      this.touch(goalId);
      return null;
    }

    const baseOps: AnyOp[] = [];
    const workingOps: AnyOp[] = [];
    for (const op of opsToApply) {
      if (
        baseStateCursor != null &&
        compareHlc(op.hlcTimestamp, baseStateCursor) <= 0
      ) {
        baseOps.push(op);
      } else {
        workingOps.push(op);
      }
    }

    if (baseOps.length > 0) {
      const loadedGoal = this.computeBaseGoal(goalId, baseOps, opsToApply);
      if (loadedGoal != null) {
        this.baseState.set(goalId, loadedGoal);
        this.loadedSinceEmit.add(goalId);
        for (const op of baseOps) this.emittedBaseStateOpIds.add(op.id);
      }
    }

    for (const op of workingOps) {
      this.workingOps.set(op.id, op);
    }
    if (this.localStore instanceof CachingLocalStore && baseStateCursor != null) {
      this.localStore.evictCachedOps(baseStateCursor);
    }

    const affectedIds = await this.computeAffectedGoalIds(opsToApply);
    affectedIds.add(goalId);
    const newState = this.computeAndEmitUnsyncedState("loadGoal", affectedIds);
    this.goalLoadState.set(goalId, GoalLoadState.fullyLoaded);
    this.touch(goalId);
    unprotect();
    this.maybeEvict();
    return newState.get(goalId) ?? null;
  }

  /** Loads [goalId] and pins it until the returned ref is disposed. */
  async loadGoalRef(goalId: string): Promise<GoalRef> {
    await this.loadGoal(goalId);
    this._pin(goalId);
    return new GoalRef(this, goalId);
  }

  /** Watches, pins and loads [goalIds], and any children they gain later. */
  watchGoals(goalIds: Iterable<string>): WatchedGoalSet {
    return new WatchedGoalSet(this, goalIds);
  }

  private reHlcOps(ops: AnyOp[]): AnyOp[] {
    const result: AnyOp[] = [];
    for (const op of ops) {
      if (!isDeltaOp(op) && !isDisableOp(op) && !isEnableOp(op)) {
        throw new Error(`Unknown op type encountered in reHlcOps: ${op.type}`);
      }
      // Increment first, like the Dart: the current HLC already stamps the
      // newest local op, which may still be unsynced.
      this.hlc = this.hlc.increment();
      result.push({ ...op, hlcTimestamp: this.hlc.pack() });
    }
    return result;
  }

  /**
   * Drops disabled ops. Like the Dart, a re-enabled op is keyed by its own id,
   * so a later disable finds it and enable ops sharing an HLC both apply.
   */
  private applyEnableAndDisableOps(ops: Iterable<AnyOp>): AnyOp[] {
    const opMap = new Map<string, AnyOp>();
    const disabledOpMap = new Map<string, AnyOp>();
    for (const op of [...ops].sort(byHlc)) {
      opMap.set(op.id, op);
      if (isDisableOp(op)) {
        const opToDisable = opMap.get(op.opId);
        if (opToDisable != null) {
          disabledOpMap.set(op.opId, opToDisable);
          opMap.delete(op.opId);
        }
      } else if (isEnableOp(op)) {
        const opToEnable = disabledOpMap.get(op.opId);
        if (opToEnable != null) {
          disabledOpMap.delete(op.opId);
          opMap.set(opToEnable.id, opToEnable);
        }
      }
    }
    return [...opMap.values()];
  }

  private async pull(): Promise<void> {
    if (this.persistenceService == null) {
      return;
    }
    let result: LoadOpsResp;
    let latestCursor = this.pullStartCursor();
    const batchSize = 4000;
    do {
      result = await this.persistenceService.load({
        cursor: latestCursor,
        limit: batchSize,
      });
      for (const op of result.ops) {
        this.hlc = this.hlc.receive(HLC.unpack(op.hlcTimestamp));
      }
      await this.persistOps(result.ops, true, true);
      if (result.ops.length >= batchSize) {
        await this.localStore.settled();
      }
      // Storage stopped: pulling further cannot store anything.
      const storageError = this.localStore.storageError;
      if (storageError != null) {
        throw new StorageFailedException(storageError);
      }
      if (
        result.cursor != null &&
        (latestCursor == null || compareHlc(result.cursor, latestCursor) > 0)
      ) {
        latestCursor = result.cursor;
      }
    } while (result.ops.length >= batchSize);
    this.localStore.lastSyncTime = new Date();
  }

  /**
   * Starts the pull before the oldest acked-but-unreceived op, so a push the
   * server accepted but never echoed is fetched again.
   */
  private pullStartCursor(): string | null {
    const cursor = this.localStore.cursor;
    const ackedOpIds = this.localStore.getAckedOpIds();
    if (cursor == null || ackedOpIds.size === 0) {
      return cursor;
    }
    let oldest: string | null = null;
    for (const op of this.localStore.getUnsyncedOps()) {
      if (!ackedOpIds.has(op.id)) continue;
      if (oldest == null || compareHlc(op.hlcTimestamp, oldest) < 0) {
        oldest = op.hlcTimestamp;
      }
    }
    if (oldest == null || compareHlc(oldest, cursor) > 0) {
      return cursor;
    }
    const oldestHlc = HLC.unpack(oldest);
    return new HLC(oldestHlc.timestamp - 1, 0, oldestHlc.clientId).pack();
  }

  private acknowledgeReceivedOps(ops: AnyOp[]): void {
    const receivedIds = new Set(ops.map((op) => op.id));
    const unsyncedOps = this.localStore.getUnsyncedOps();
    if (unsyncedOps.some((op) => receivedIds.has(op.id))) {
      void this.localStore.setUnsyncedOps(
        unsyncedOps.filter((op) => !receivedIds.has(op.id)),
      );
    }
    const ackedOpIds = this.localStore.getAckedOpIds();
    if ([...ackedOpIds].some((id) => receivedIds.has(id))) {
      void this.localStore.setAckedOpIds(
        [...ackedOpIds].filter((id) => !receivedIds.has(id)),
      );
    }
  }

  private async push(): Promise<void> {
    if (this.persistenceService == null) {
      return;
    }
    const ackedOpIds = this.localStore.getAckedOpIds();
    const sortedUnsyncedOps = this.localStore
      .getUnsyncedOps()
      .filter((op) => !ackedOpIds.has(op.id) && !this.pushingOpIds.has(op.id))
      .sort(byHlc);
    if (sortedUnsyncedOps.length === 0) {
      return;
    }
    const batches: AnyOp[][] = [];
    for (let i = 0; i < sortedUnsyncedOps.length; i += 1000) {
      batches.push(sortedUnsyncedOps.slice(i, i + 1000));
    }
    const pushingOpIds = sortedUnsyncedOps.map((op) => op.id);
    for (const id of pushingOpIds) this.pushingOpIds.add(id);
    try {
      for (const batch of batches) {
        const mappedOps = this.reHlcOps(batch);
        await this.persistenceService.save(mappedOps);
        const pushedOps = new Map(mappedOps.map((op) => [op.id, op]));
        const unsyncedOps = this.localStore.getUnsyncedOps();
        const unsyncedIds = new Set(unsyncedOps.map((op) => op.id));
        const ackedIds = [...pushedOps.keys()].filter((id) =>
          unsyncedIds.has(id),
        );
        await Promise.all([
          this.localStore.setAckedOpIds(
            new Set([
              ...[...this.localStore.getAckedOpIds()].filter((id) =>
                unsyncedIds.has(id),
              ),
              ...ackedIds,
            ]),
          ),
          this.localStore.setUnsyncedOps(
            unsyncedOps.map((op) => pushedOps.get(op.id) ?? op),
          ),
        ]);
      }
    } catch (error) {
      // Like the Dart, a failed push is logged; the ops stay unsynced and are
      // pushed again by the next sync.
      this.onError(error);
    } finally {
      for (const id of pushingOpIds) this.pushingOpIds.delete(id);
    }
  }

  /**
   * Pulls then pushes; concurrent calls run one after another.
   *
   * After a storage failure the client re-fetches from the store cursor on
   * its own; a sync waits for that. While halted (see `syncErrorSubject`) a
   * sync runs one clean re-fetch first, like `retrySync`. Rejects with a
   * `StorageFailedException` when that does not store everything.
   */
  async sync(): Promise<void> {
    if (!this.halted) {
      // A failure the client has not heard of yet starts the recovery now.
      if (this.localStore.storageError != null) {
        this.onStorageFailure(this.localStore.storageError);
      }
    }
    const recovery = this.recovery;
    if (recovery != null) {
      if (!(await recovery)) throw this.haltedError();
    } else if (this.halted) {
      if (!(await this.retrySync())) throw this.haltedError();
    }
    for (let round = 0; ; round++) {
      try {
        await this.syncOnce();
        return;
      } catch (error) {
        let recovery = this.recovery;
        if (recovery == null && error instanceof OpDecodeException) {
          recovery = this.onDecodeFailure(error);
        }
        if (recovery == null) throw error;
        // A storage failure during this sync started a recovery.
        if (!(await recovery)) throw this.haltedError();
        // Recovered. Run the sync once more so the push happens too.
        if (round >= 1) return;
      }
    }
  }

  private haltedError(): StorageFailedException {
    const error = this.syncErrorSubject.value ?? this.localStore.storageError;
    return error instanceof StorageFailedException
      ? error
      : new StorageFailedException(error);
  }

  private async syncOnce(): Promise<void> {
    const currentSyncFuture = this.syncFuture;
    let complete!: () => void;
    this.syncFuture = new Promise((resolve) => (complete = resolve));
    try {
      await currentSyncFuture;
      if (this.persistenceService != null) {
        await this.pull();
        await this.push();
        // sync() is the durability barrier: a restart on this store must
        // start from fully stored local state, so the store cursor may only
        // cover the ops above once they are actually stored and indexed
        // (#42).
        await this.localStore.settled();
      }
      this.computeAndEmitUnsyncedState("sync");
    } finally {
      complete();
    }
  }

  async logOut(): Promise<void> {
    // Stops a running recovery; the cleared store starts over.
    this.sessionEpoch++;
    this.halted = false;
    this.heldBatches = null;
    try {
      await this.localStore.clear();
    } catch (error) {
      this.onError(error);
    }
    // The cleared store has no quarantine list either.
    this.publishQuarantine();
    this.undoStack = [];
    this.redoStack = [];
    this.baseState = new Map();
    this.loadedSinceEmit.clear();
    this.pinCount.clear();
    this.lastAccessed.clear();
    this.goalSubjects.closeAll();
    this.goalNamesIndex.clear();
    this.hlc = HLC.now(this.localStore.clientId);
    this.stateSubject.add(new Map());
    this.syncSubject.add(null);
    if (!this.disposed) this.syncErrorSubject.add(null);
    this.syncFuture = Promise.resolve();
  }

  private async loadGoalNamesIndex(): Promise<void> {
    const indexData = await this.localStore.loadSearchIndex(
      GOAL_NAMES_INDEX_KEY,
    );
    this.goalNamesIndex = new Map();
    if (indexData == null) return;
    try {
      this.goalNamesIndex = new Map(Object.entries(JSON.parse(indexData)));
    } catch (error) {
      this.onError(error);
    }
  }

  private async saveGoalNamesIndex(): Promise<void> {
    await this.localStore.setSearchIndex(
      GOAL_NAMES_INDEX_KEY,
      JSON.stringify(Object.fromEntries(this.goalNamesIndex)),
    );
  }

  /** Ids of goals whose lowercased title contains [searchText]. */
  searchGoalsByName(searchText: string): string[] {
    if (searchText.length === 0) {
      return [];
    }
    const normalizedSearch = searchText.toLowerCase();
    const matchingGoalIds: string[] = [];
    for (const [goalName, goalId] of this.goalNamesIndex) {
      if (goalName.includes(normalizedSearch)) {
        matchingGoalIds.push(goalId);
      }
    }
    return matchingGoalIds;
  }
}

/** A pinned goal: kept resident until [dispose] is called. */
export class GoalRef {
  private disposed = false;

  /** @internal */
  constructor(
    private readonly client: SyncClient,
    readonly goalId: string,
  ) {}

  get goal(): Goal | null {
    return this.client.stateSubject.value.get(this.goalId) ?? null;
  }

  async dispose(): Promise<void> {
    if (this.disposed) return;
    this.disposed = true;
    this.client._unpin(this.goalId);
  }
}

/**
 * A pinned, loaded set of goals that follows their changes. A watched goal
 * that gains a child starts watching the child too.
 */
export class WatchedGoalSet {
  private readonly ids = new Set<string>();
  private readonly subs = new Map<string, () => void>();
  private readonly current = new Map<string, Goal>();
  private readonly output = new BehaviorSubject<Map<string, Goal>>(new Map());
  private disposed = false;

  /** @internal */
  constructor(
    private readonly client: SyncClient,
    initialIds: Iterable<string>,
  ) {
    this.setIds(initialIds);
  }

  /** Emits the current goals, then each change. */
  get stream(): BehaviorSubject<Map<string, Goal>> {
    return this.output;
  }

  get currentValue(): ReadonlyMap<string, Goal> {
    return new Map(this.current);
  }

  get watchedIds(): ReadonlySet<string> {
    return new Set(this.ids);
  }

  setIds(newIds: Iterable<string>): void {
    if (this.disposed) return;
    const newSet = new Set(newIds);
    const currentIds = new Set(this.ids);
    for (const id of newSet) {
      if (!currentIds.has(id)) this.addId(id);
    }
    for (const id of currentIds) {
      if (!newSet.has(id)) this.removeId(id);
    }
  }

  add(id: string): void {
    if (this.disposed || this.ids.has(id)) return;
    this.addId(id);
  }

  remove(id: string): void {
    if (this.disposed || !this.ids.has(id)) return;
    this.removeId(id);
  }

  private addId(id: string): void {
    this.ids.add(id);
    this.client._pin(id);
    const subject = this.client.goalSubjects.getOrCreate(
      id,
      () => this.client.stateSubject.value.get(id) ?? null,
    );
    const seed = subject.value;
    if (seed != null) {
      this.current.set(id, seed);
    }
    this.subs.set(
      id,
      subject.subscribe((goal) => {
        if (this.disposed) return;
        const previous = this.current.get(id);
        if (goal != null) {
          this.current.set(id, goal);
        } else {
          this.current.delete(id);
        }
        if (goal != null && previous != null) {
          const previousChildren = previous.subGoalIds;
          for (const childId of goal.subGoalIds) {
            if (!previousChildren.has(childId) && !this.ids.has(childId)) {
              this.addId(childId);
            }
          }
        }
        this.emit();
      }),
    );
    this.client.loadGoal(id).catch((error) => {
      console.error("[WatchedGoalSet] loadGoal failed", error);
    });
  }

  private removeId(id: string): void {
    this.ids.delete(id);
    this.subs.get(id)?.();
    this.subs.delete(id);
    this.current.delete(id);
    this.client._unpin(id);
    if (this.client._pinCountOf(id) === 0) {
      this.client.goalSubjects.close(id);
    }
    if (!this.disposed) {
      this.emit();
    }
  }

  private emit(): void {
    if (this.output.isClosed) return;
    this.output.add(new Map(this.current));
  }

  async dispose(): Promise<void> {
    if (this.disposed) return;
    this.disposed = true;
    for (const id of [...this.ids]) {
      this.removeId(id);
    }
    this.output.close();
  }
}

/** A clean re-fetch stopped because the client was disposed or logged out. */
class RefetchAborted extends Error {}
