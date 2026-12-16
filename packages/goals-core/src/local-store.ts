import { AnyOp, DeltaOp } from "@thkp-eng/goals-types";
import {
  byHlc,
  compareHlc,
  extractEntryTextField,
  getAffectedGoalIdsFromDeltaOp,
  isDeltaOp,
  isDisableOp,
  isEnableOp,
  relationshipParentId,
} from "./op-utils";
import {
  GoalIndexEntry,
  MemorySyncRepository,
  SyncRepository,
} from "./sync-repository";

/**
 * Port of `LocalStore` in `goals_core/lib/src/sync/local_store.dart`: the
 * client's local op storage, indexed per goal so a goal can be loaded without
 * reading the full history.
 */
/**
 * Thrown by `LocalStore.settled`, and by `LocalStore.storeSyncedOps` for a
 * batch it rejected, while op storage is stopped after a failed batch. See
 * `LocalStore.storageError`.
 */
export class StorageFailedException extends Error {
  constructor(readonly cause: unknown) {
    super(`op storage stopped after a failed batch: ${String(cause)}`);
    this.name = "StorageFailedException";
  }
}

/** The `SyncRepository` search index key the quarantine list is kept under. */
export const QUARANTINED_OPS_KEY = "quarantinedOps";

/**
 * A remote op the user chose to skip after sync halted on it
 * (glass_goals#496). Quarantined ops are neither stored nor indexed, and the
 * cursor moves past them.
 */
export interface QuarantinedOp {
  readonly opId: string;
  readonly hlcTimestamp: string;
  /** The error the op failed with. */
  readonly error: string;
  /** When it was quarantined, as an ISO-8601 string. */
  readonly quarantinedAt: string;
  /**
   * The store cursor when the op was quarantined. `clearQuarantinedOps`
   * moves the cursor back here so the next sync pulls the op again. Null
   * when nothing had been stored yet.
   */
  readonly resumeCursor: string | null;
  /** The op as it was received, when the client had it. */
  readonly rawOp?: unknown;
}

export interface LocalStore {
  cursor: string | null;
  lastSyncTime: Date | null;
  readonly clientId: string;
  /**
   * The number of times we've had to do a full sync because we were missing
   * ops; should be 0 in normal operation.
   */
  readonly fullSyncCount: number;

  init(): Promise<void>;
  incrementFullSyncCount(): void;

  setUnsyncedOps(ops: Iterable<AnyOp>): Promise<void>;
  /** Unsynced ops, deduped by id and sorted by HLC. */
  getUnsyncedOps(): AnyOp[];

  /**
   * Ids of unsynced ops whose push the server accepted. They remain unsynced
   * until the server sends them back, and are not pushed again.
   */
  getAckedOpIds(): Set<string>;
  setAckedOpIds(opIds: Iterable<string>): Promise<void>;

  storeSyncedOps(ops: Iterable<AnyOp>): Promise<void>;

  /** Populates in-memory op and string caches without writing to the repository. */
  cacheOps(ops: Iterable<AnyOp>): void;

  /**
   * Resolves once every op batch queued by `storeSyncedOps` so far has been
   * written to the repository, including batches queued while waiting.
   *
   * Rejects with a `StorageFailedException` instead while `storageError` is
   * set: some batch was not stored, so the queued ops are not all durable.
   */
  settled(): Promise<void>;

  /**
   * The error that stopped op storage, or null while storage is healthy.
   *
   * Once a batch fails to be stored or indexed, storage fails closed: every
   * batch already queued behind it and every later `storeSyncedOps` call is
   * rejected without writing anything or moving `cursor`, so no later batch
   * can move the cursor past the failed one (glass_goals#496). The ops after
   * `cursor` are then pulled again from the server, after
   * `clearStorageError`.
   */
  readonly storageError: unknown;

  /**
   * Lets storage resume after a failure. Call it right before pulling again
   * from `cursor`. Batches queued before the call are still rejected.
   */
  clearStorageError(): void;

  /** The quarantined ops, oldest first. Persisted with the store. */
  getQuarantinedOps(): QuarantinedOp[];

  /**
   * Adds [record] to the quarantine list. From then on `storeSyncedOps`
   * skips the op but still moves the cursor past it.
   */
  quarantineOp(record: QuarantinedOp): Promise<void>;

  /**
   * Empties the quarantine list and moves the cursor back to the earliest
   * record's `resumeCursor`, so the next sync pulls those ops again.
   */
  clearQuarantinedOps(): Promise<void>;

  getIndexGoalIds(key: string): Set<string>;
  setIndexGoalIds(key: string, goalIds: Set<string>): void;

  loadSearchIndex(indexKey: string): Promise<string | null>;
  setSearchIndex(indexKey: string, indexData: string): Promise<void>;

  getAllOps(): Promise<AnyOp[]>;

  getOpsById(opIds: Iterable<string>): AnyOp[];
  loadOpsById(opIds: Iterable<string>): Promise<Array<AnyOp | null>>;

  loadString(key: string): Promise<string | null>;
  setString(key: string, value: string): Promise<void>;

  clear(): Promise<void>;

  loadOpsForGoal(goalId: string): Promise<AnyOp[]>;
}

export class CacheMissException extends Error {
  constructor(message: string) {
    super(`CacheMissException: ${message}`);
    this.name = "CacheMissException";
  }
}

/**
 * Port of the Dart `LruCache` (`goals_core/lib/src/util/lru_cache.dart`).
 * Reads and writes renew an entry's expiry. Once the cache holds more than
 * [cullingThreshold] entries, entries whose expiry has passed are dropped,
 * oldest first; unexpired entries are kept even past the threshold.
 */
class LruCache<V> {
  // Insertion order is expiry order: every touch re-inserts with a later one.
  private readonly entries = new Map<string, { value: V; expiry: number }>();

  constructor(
    private readonly cullingThreshold: number,
    private readonly maxAgeMs: number,
  ) {}

  get(key: string): V | null {
    const entry = this.entries.get(key);
    if (entry != null) {
      this.entries.delete(key);
      entry.expiry = Date.now() + this.maxAgeMs;
      this.entries.set(key, entry);
      return entry.value;
    }
    this.cull();
    return null;
  }

  put(key: string, value: V): void {
    this.entries.delete(key);
    this.entries.set(key, { value, expiry: Date.now() + this.maxAgeMs });
    this.cull();
  }

  clear(): void {
    this.entries.clear();
  }

  private cull(): void {
    if (this.entries.size <= this.cullingThreshold) return;
    for (const [key, entry] of this.entries) {
      if (entry.expiry >= Date.now()) break;
      this.entries.delete(key);
    }
  }
}

interface Deferred<T> {
  promise: Promise<T>;
  resolve(value: T): void;
  reject(error: unknown): void;
}

function deferred<T>(): Deferred<T> {
  let resolve!: (value: T) => void;
  let reject!: (error: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

function randomString(length: number): string {
  const chars =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
  let result = "";
  for (let i = 0; i < length; i++) {
    result += chars[Math.floor(Math.random() * chars.length)];
  }
  return result;
}

/**
 * Port of `CachingLocalStore`: an in-memory op cache and goal index over a
 * [SyncRepository]. Every stored op is indexed for each goal whose cold load
 * needs it: both ends of a relationship op, every historical parent of a
 * SetParent's child, and the goals of an Enable/Disable op's target.
 *
 * Like the Dart, op reads are batched: requests arriving within 10 ms of each
 * other (30 ms at most from the first) share one `repo.loadOps` call, and
 * goal index reads pending together share one `repo.loadGoalIndexEntries`
 * call. Concurrent requests for the same id share one read.
 */
export class CachingLocalStore implements LocalStore {
  protected readonly goalOpsIndexCache = new Map<string, GoalIndexEntry>();
  protected readonly opCache = new Map<string, AnyOp>();
  private readonly stringCache = new LruCache<string>(1000, 10 * 60 * 1000);
  /** Serializes op storage, like the Dart's `_opStorageQueue`. */
  private opStorageQueue: Promise<void> = Promise.resolve();
  private pendingStorage = 0;
  /** See `storageError`; `undefined` while storage is healthy. */
  private latchedError: { error: unknown } | undefined;
  /**
   * Bumped by `clearStorageError` and `clear`. A batch queued under an
   * earlier generation is rejected when it reaches the front of the queue.
   */
  private storageGeneration = 0;
  /** The quarantine list, read from the repository on first use. */
  private quarantine: Map<string, QuarantinedOp> | null = null;
  /** Serializes batched op reads, like the Dart's `_opReadQueue`. */
  private opReadQueue: Promise<void> = Promise.resolve();
  private readonly opLoadRequests = new Map<string, Deferred<AnyOp | null>>();
  private batchTimer: ReturnType<typeof setTimeout> | null = null;
  private batchStartTime: number | null = null;
  /** Serializes goal index reads, like the Dart's `_goalIndexReadQueue`. */
  private goalIndexReadQueue: Promise<void> = Promise.resolve();
  private readonly goalIndexLoadRequests = new Map<
    string,
    Deferred<GoalIndexEntry | null>
  >();
  private goalIndexWriteChain: Promise<void> = Promise.resolve();

  private synchronizedGoalIndexWrite(action: () => Promise<void>): Promise<void> {
    const run = this.goalIndexWriteChain.then(action, action);
    this.goalIndexWriteChain = run.then(
      () => {},
      () => {},
    );
    return run;
  }

  constructor(readonly repo: SyncRepository) {}

  clearCaches(): void {
    this.stringCache.clear();
    this.opCache.clear();
    this.goalOpsIndexCache.clear();
  }

  evictCachedOps(before?: string | null): void {
    if (before == null) {
      this.opCache.clear();
      return;
    }
    for (const [id, op] of this.opCache) {
      if (compareHlc(op.hlcTimestamp, before) < 0) this.opCache.delete(id);
    }
  }

  get clientId(): string {
    let clientId = this.repo.clientId;
    if (clientId == null) {
      clientId = randomString(4);
      this.repo.clientId = clientId;
    }
    return clientId;
  }

  get cursor(): string | null {
    return this.repo.cursor;
  }

  set cursor(value: string | null) {
    if (value !== this.repo.cursor) {
      this.repo.cursor = value;
    }
  }

  get fullSyncCount(): number {
    return this.repo.fullSyncCount;
  }

  get lastSyncTime(): Date | null {
    return this.repo.lastSyncTime;
  }

  set lastSyncTime(value: Date | null) {
    this.repo.lastSyncTime = value;
  }

  incrementFullSyncCount(): void {
    this.repo.fullSyncCount++;
  }

  getUnsyncedOps(): AnyOp[] {
    return this.repo.getUnsyncedOps();
  }

  getAckedOpIds(): Set<string> {
    return this.repo.getAckedOpIds();
  }

  setAckedOpIds(opIds: Iterable<string>): Promise<void> {
    return this.repo.setAckedOpIds(opIds);
  }

  async init(): Promise<void> {
    await this.repo.init();
  }

  async setUnsyncedOps(ops: Iterable<AnyOp>): Promise<void> {
    const opMap = new Map<string, AnyOp>();
    for (const op of ops) {
      opMap.set(op.id, op);
      // Eagerly store the text in the string box
      const text = extractEntryTextField(op);
      if (text) {
        this.stringCache.put(text.entryId, text.text);
        void this.repo.storeString(text.entryId, text.text);
      }
    }
    await this.repo.setUnsyncedOps([...opMap.values()].sort(byHlc));
  }

  private async getGoalIndexBatch(): Promise<void> {
    // Answer requests whose entry was cached after they were made.
    for (const [goalId, request] of [...this.goalIndexLoadRequests]) {
      const cached = this.goalOpsIndexCache.get(goalId);
      if (cached) {
        this.goalIndexLoadRequests.delete(goalId);
        request.resolve(cached);
      }
    }

    const goalIdsToLoad = [...this.goalIndexLoadRequests.keys()];
    if (goalIdsToLoad.length === 0) {
      return;
    }

    let entries: Map<string, GoalIndexEntry | null>;
    try {
      entries = await this.repo.loadGoalIndexEntries(goalIdsToLoad);
    } catch (error) {
      for (const goalId of goalIdsToLoad) {
        this.goalIndexLoadRequests.get(goalId)?.reject(error);
        this.goalIndexLoadRequests.delete(goalId);
      }
      return;
    }

    for (const goalId of goalIdsToLoad) {
      // Defensive, unlike the Dart: never replace an entry indexed while the
      // read was pending, since the repository copy may predate it.
      const entry =
        this.goalOpsIndexCache.get(goalId) ?? entries.get(goalId) ?? null;
      if (entry) {
        this.goalOpsIndexCache.set(goalId, entry);
      }
      this.goalIndexLoadRequests.get(goalId)?.resolve(entry);
      this.goalIndexLoadRequests.delete(goalId);
    }
  }

  private queuedGoalIndexGet(goalId: string): Promise<GoalIndexEntry | null> {
    const existing = this.goalIndexLoadRequests.get(goalId);
    if (existing) {
      return existing.promise;
    }
    const request = deferred<GoalIndexEntry | null>();
    this.goalIndexLoadRequests.set(goalId, request);
    this.goalIndexReadQueue = this.goalIndexReadQueue.then(() =>
      this.getGoalIndexBatch(),
    );
    return request.promise;
  }

  private async getGoalIndexEntry(goalId: string): Promise<GoalIndexEntry | null> {
    const cached = this.goalOpsIndexCache.get(goalId);
    if (cached) return cached;
    const entry = await this.queuedGoalIndexGet(goalId);
    // Another load may have indexed this goal while the read was pending.
    const current = this.goalOpsIndexCache.get(goalId);
    if (current) return current;
    if (entry) {
      this.goalOpsIndexCache.set(goalId, entry);
    }
    return entry;
  }

  private async computeNewGoalIndexEntry(
    goalId: string,
    op: AnyOp,
  ): Promise<GoalIndexEntry | null> {
    const currEntry = await this.getGoalIndexEntry(goalId);
    const indexedOpIds = new Set(currEntry?.opIds ?? []);
    if (indexedOpIds.has(op.id)) {
      return null;
    }
    indexedOpIds.add(op.id);
    return { opIds: [...indexedOpIds] };
  }

  /**
   * When a parent relationship is introduced out of order or late (e.g.
   * AddParent arrives after a subsequent SetParent was already stored), ensure
   * any later SetParent operations (and their EnableOp/DisableOp) targeting
   * this child are also indexed for [parentId] so cold reload of [parentId]
   * observes the detach.
   */
  private async indexLaterSetParentsForParent(
    parentId: string,
    childId: string,
    afterHlc: string,
    addedOpIds: Map<string, Set<string>>,
  ): Promise<void> {
    const childOps = await this.loadOpsForGoal(childId);
    const laterSetParentOps = childOps.filter(
      (childOp): childOp is DeltaOp =>
        isDeltaOp(childOp) &&
        childOp.delta.logEntry?.type === "setParent" &&
        compareHlc(childOp.hlcTimestamp, afterHlc) > 0,
    );
    if (laterSetParentOps.length === 0) {
      return;
    }

    const laterSetParentOpIds = new Set(laterSetParentOps.map((o) => o.id));
    const opsToIndex: AnyOp[] = [...laterSetParentOps];
    for (const childOp of childOps) {
      if (
        (isEnableOp(childOp) || isDisableOp(childOp)) &&
        laterSetParentOpIds.has(childOp.opId)
      ) {
        opsToIndex.push(childOp);
      }
    }

    for (const opToIndex of opsToIndex) {
      const newEntry = await this.computeNewGoalIndexEntry(parentId, opToIndex);
      if (newEntry) {
        this.goalOpsIndexCache.set(parentId, newEntry);
        let ids = addedOpIds.get(parentId);
        if (ids == null) {
          ids = new Set();
          addedOpIds.set(parentId, ids);
        }
        ids.add(opToIndex.id);
      }
    }
  }

  /**
   * Returns every goal whose cold load needs [op]. A SetParent records the
   * replacement parent but detaches all earlier parents. Keep it indexed for
   * each historical parent of its child so loading one of those old parents
   * can replay the detach instead of resurrecting a stale child row.
   */
  private async indexGoalIdsForSetParent(op: DeltaOp): Promise<Set<string>> {
    const goalIds = new Set(getAffectedGoalIdsFromDeltaOp(op));
    const childOps = await this.loadOpsForGoal(op.delta.id);
    for (const childOp of childOps) {
      if (!isDeltaOp(childOp)) continue;
      const parentId = relationshipParentId(childOp.delta.logEntry);
      if (parentId != null) goalIds.add(parentId);
    }
    return goalIds;
  }

  async loadOpsForGoal(goalId: string): Promise<AnyOp[]> {
    const entry = await this.getGoalIndexEntry(goalId);
    const indexedOpIds = entry?.opIds ?? [];
    if (indexedOpIds.length === 0) {
      return [];
    }
    const loadedOps = await Promise.all(
      indexedOpIds.map((opId) => this.getOp(opId)),
    );
    const result: AnyOp[] = [];
    const missingOpIds: string[] = [];
    for (let i = 0; i < loadedOps.length; i++) {
      const op = loadedOps[i];
      if (op == null) {
        missingOpIds.push(indexedOpIds[i]!);
      } else {
        result.push(op);
      }
    }
    if (missingOpIds.length === 0) {
      return result;
    }
    await this.synchronizedGoalIndexWrite(async () => {
      const stillMissing: string[] = [];
      for (const opId of missingOpIds) {
        let op = this.opCache.get(opId) ?? null;
        if (op == null) {
          op = (await this.repo.loadOps([opId]))[0] ?? null;
        }
        if (op == null) {
          stillMissing.push(opId);
        } else {
          this.opCache.set(opId, op);
          result.push(op);
        }
      }
      if (stillMissing.length === 0) {
        return;
      }
      const currentEntry =
        this.goalOpsIndexCache.get(goalId) ??
        (await this.repo.loadGoalIndexEntry(goalId));
      if (currentEntry == null) {
        return;
      }
      const missing = new Set(stillMissing);
      const prunedOpIds = currentEntry.opIds.filter((id) => !missing.has(id));
      if (prunedOpIds.length === currentEntry.opIds.length) {
        return;
      }
      const cleanedEntry = { ...currentEntry, opIds: prunedOpIds };
      this.goalOpsIndexCache.set(goalId, cleanedEntry);
      await this.repo.storeGoalIndexEntry(goalId, cleanedEntry);
    });
    return result;
  }

  private async getOpBatch(): Promise<void> {
    // Answer requests whose op was cached after they were made.
    for (const [opId, request] of [...this.opLoadRequests]) {
      const cached = this.opCache.get(opId);
      if (cached) {
        this.opLoadRequests.delete(opId);
        request.resolve(cached);
      }
    }

    const opsToLoad = [...this.opLoadRequests.keys()];
    if (opsToLoad.length === 0) {
      return;
    }

    let ops: Array<AnyOp | null>;
    try {
      ops = await this.repo.loadOps(opsToLoad);
    } catch (error) {
      for (const opId of opsToLoad) {
        this.opLoadRequests.get(opId)?.reject(error);
        this.opLoadRequests.delete(opId);
      }
      return;
    }

    opsToLoad.forEach((opId, i) => {
      this.opLoadRequests.get(opId)?.resolve(ops[i] ?? null);
      this.opLoadRequests.delete(opId);
    });
  }

  private executeBatch(): void {
    this.batchTimer = null;
    this.batchStartTime = null;
    this.opReadQueue = this.opReadQueue.then(() => this.getOpBatch());
  }

  private scheduleBatch(): void {
    this.batchStartTime ??= Date.now();
    if (this.batchTimer != null) clearTimeout(this.batchTimer);
    const elapsed = Date.now() - this.batchStartTime;
    const delay = Math.max(0, Math.min(10, 30 - elapsed));
    this.batchTimer = setTimeout(() => this.executeBatch(), delay);
  }

  private queuedOpGet(opId: string): Promise<AnyOp | null> {
    const existing = this.opLoadRequests.get(opId);
    if (existing) {
      return existing.promise;
    }
    const request = deferred<AnyOp | null>();
    this.opLoadRequests.set(opId, request);
    this.scheduleBatch();
    return request.promise;
  }

  private async getOp(opId: string): Promise<AnyOp | null> {
    const cached = this.opCache.get(opId);
    if (cached) return cached;
    const op = await this.queuedOpGet(opId);
    if (op == null) return null;
    this.opCache.set(opId, op);
    return op;
  }

  cacheOps(ops: Iterable<AnyOp>): void {
    const quarantined = this.loadQuarantine();
    for (const op of ops) {
      if (quarantined.has(op.id)) continue;
      this.opCache.set(op.id, op);
      const text = extractEntryTextField(op);
      if (text) this.stringCache.put(text.entryId, text.text);
    }
  }

  get storageError(): unknown {
    return this.latchedError?.error ?? null;
  }

  clearStorageError(): void {
    this.latchedError = undefined;
    this.storageGeneration++;
  }

  getQuarantinedOps(): QuarantinedOp[] {
    return [...this.loadQuarantine().values()];
  }

  async quarantineOp(record: QuarantinedOp): Promise<void> {
    const next = new Map(this.loadQuarantine());
    next.set(record.opId, record);
    await this.repo.setSearchIndex(
      QUARANTINED_OPS_KEY,
      JSON.stringify([...next.values()]),
    );
    this.quarantine = next;
    this.opCache.delete(record.opId);
  }

  async clearQuarantinedOps(): Promise<void> {
    const records = this.getQuarantinedOps();
    if (records.length === 0) return;
    // A batch still queued could otherwise move the cursor past the rewind.
    await this.drainStorageQueue();
    await this.repo.setSearchIndex(QUARANTINED_OPS_KEY, "[]");
    this.quarantine = new Map();
    // The earliest resume cursor; null (pull everything) wins.
    let rewind: string | null = records[0].resumeCursor;
    for (const record of records) {
      const resume = record.resumeCursor;
      if (rewind == null || resume == null) {
        rewind = null;
        break;
      }
      if (compareHlc(resume, rewind) < 0) rewind = resume;
    }
    const cursor = this.repo.cursor;
    if (cursor != null && (rewind == null || compareHlc(rewind, cursor) < 0)) {
      this.cursor = rewind;
    }
  }

  private loadQuarantine(): Map<string, QuarantinedOp> {
    if (this.quarantine != null) return this.quarantine;
    const quarantine = new Map<string, QuarantinedOp>();
    const json = this.repo.loadSearchIndex(QUARANTINED_OPS_KEY);
    if (json) {
      try {
        const parsed: unknown = JSON.parse(json);
        for (const value of Array.isArray(parsed) ? parsed : []) {
          const record = quarantinedOpFromJson(value);
          if (record != null) quarantine.set(record.opId, record);
        }
      } catch (error) {
        console.warn("[LocalStore] ignoring an unreadable quarantine list:", error);
      }
    }
    this.quarantine = quarantine;
    return quarantine;
  }

  /** Waits for every queued batch, whether it was stored or not. */
  private async drainStorageQueue(): Promise<void> {
    let queue: Promise<void>;
    do {
      queue = this.opStorageQueue;
      await queue;
    } while (queue !== this.opStorageQueue);
  }

  async storeSyncedOps(ops: Iterable<AnyOp>): Promise<void> {
    const batch = [...ops];
    const latched = this.latchedError;
    if (latched) {
      this.evictBatchOps(batch);
      throw new StorageFailedException(latched.error);
    }

    // Synchronously update the caches.
    this.cacheOps(batch);

    // Queue storage behind any earlier batch.
    this.pendingStorage++;
    const generation = this.storageGeneration;
    const run = this.opStorageQueue.then(async () => {
      // A batch queued behind one that failed must not be stored: it would
      // move the cursor past the failed batch's ops.
      const latched = this.latchedError;
      if (latched || generation !== this.storageGeneration) {
        this.evictBatchOps(batch);
        throw new StorageFailedException(latched?.error ?? null);
      }
      try {
        await this.doOpStorage(batch);
      } catch (error) {
        this.latchedError ??= { error };
        this.evictBatchOps(batch);
        throw error;
      }
    });
    this.opStorageQueue = run
      .catch(() => {})
      .finally(() => {
        this.pendingStorage--;
      });
    await run;
  }

  /**
   * Drops `ops` from the op cache after their batch was not stored, so a
   * read sees what the repository holds instead of ops that never reached
   * it. An entry a later batch has cached since (a clean re-fetch of the
   * same op) is left alone.
   */
  private evictBatchOps(ops: AnyOp[]): void {
    for (const op of ops) {
      if (this.opCache.get(op.id) === op) {
        this.opCache.delete(op.id);
      }
    }
  }

  async getAllOps(): Promise<AnyOp[]> {
    const opMap = new Map<string, AnyOp>();
    const allOps = [
      ...(await this.repo.loadAllSyncedOps()),
      ...this.repo.getUnsyncedOps(),
    ];
    for (const op of allOps) {
      opMap.set(op.hlcTimestamp, op);
    }
    return [...opMap.values()];
  }

  async loadString(key: string): Promise<string | null> {
    return this.stringCache.get(key) ?? (await this.repo.loadString(key));
  }

  async setString(key: string, value: string): Promise<void> {
    this.stringCache.put(key, value);
    await this.repo.storeString(key, value);
  }

  /**
   * Resolves once every op batch queued by `storeSyncedOps` so far has been
   * written to the repository, including batches queued while waiting.
   * Rejects while `storageError` is set.
   */
  async settled(): Promise<void> {
    await this.drainStorageQueue();
    const latched = this.latchedError;
    if (latched) throw new StorageFailedException(latched.error);
  }

  private async doOpStorage(ops: AnyOp[]): Promise<void> {
    const allOps = [...ops].sort(byHlc);
    // Quarantined ops are skipped, but the cursor still moves past them so a
    // later pull does not stop on them again (glass_goals#496).
    const quarantined = this.loadQuarantine();
    const sortedOps =
      quarantined.size === 0
        ? allOps
        : allOps.filter((op) => !quarantined.has(op.id));
    const stringsToWrite = new Map<string, string>();
    const addedOpIds = new Map<string, Set<string>>();
    const opsToWrite: AnyOp[] = [];
    let maxHlc: string | null = null;
    for (const op of allOps) {
      if (maxHlc == null || compareHlc(op.hlcTimestamp, maxHlc) > 0) {
        maxHlc = op.hlcTimestamp;
      }
    }
    for (const op of sortedOps) {
      const text = extractEntryTextField(op);
      if (text) {
        stringsToWrite.set(text.entryId, text.text);
        opsToWrite.push(text.stripped);
      } else {
        opsToWrite.push(op);
      }
    }

    try {
      if (sortedOps.length > 0) {
        await this.storeAndIndexBatch(
          sortedOps,
          stringsToWrite,
          opsToWrite,
          addedOpIds,
        );
      }
    } catch (error) {
      // The batch's entries in the index cache may hold op ids that never
      // reached the repository. Drop them; the next read loads the durable
      // entry.
      for (const goalId of addedOpIds.keys()) {
        this.goalOpsIndexCache.delete(goalId);
      }
      throw error;
    }

    // Echoed ops leave unsyncedOps and ackedOpIds only once they are stored
    // and indexed, so a failed batch never loses one: the next pull starts
    // before an acked op that is still unsynced. Read and write in one step
    // so no other update to either is clobbered.
    const batchOpIds = new Set(allOps.map((op) => op.id));
    const unsyncedOps = this.repo.getUnsyncedOps();
    const ackedOpIds = [...this.repo.getAckedOpIds()];
    const writes: Promise<void>[] = [];
    if (unsyncedOps.some((op) => batchOpIds.has(op.id))) {
      writes.push(
        this.setUnsyncedOps(unsyncedOps.filter((op) => !batchOpIds.has(op.id))),
      );
    }
    if (ackedOpIds.some((id) => batchOpIds.has(id))) {
      writes.push(
        this.setAckedOpIds(ackedOpIds.filter((id) => !batchOpIds.has(id))),
      );
    }
    await Promise.all(writes);

    // Only now that the ops are stored and indexed does the cursor cover
    // them; a stop before this point pulls them again on restart (#42).
    // Keep the cursor monotonic so a late older-HLC batch never rewinds it.
    if (
      maxHlc != null &&
      (this.repo.cursor == null || compareHlc(maxHlc, this.repo.cursor) > 0)
    ) {
      this.repo.cursor = maxHlc;
    }
  }

  private async storeAndIndexBatch(
    sortedOps: AnyOp[],
    stringsToWrite: Map<string, string>,
    opsToWrite: AnyOp[],
    addedOpIds: Map<string, Set<string>>,
  ): Promise<void> {
    await this.repo.storeStrings(stringsToWrite);
    await this.repo.storeSyncedOps(opsToWrite);

    // Index the ops for their goals
    for (const op of sortedOps) {
      if (isDeltaOp(op)) {
        const isSetParent = op.delta.logEntry?.type === "setParent";
        if (isSetParent) {
          const goalsWithSetParents = this.repo.getIndexGoalIds("goalsWithSetParents");
          if (!goalsWithSetParents.has(op.delta.id)) {
            goalsWithSetParents.add(op.delta.id);
            await this.repo.setIndexGoalIds("goalsWithSetParents", goalsWithSetParents);
          }
        }

        const affectedGoalIds = isSetParent
          ? await this.indexGoalIdsForSetParent(op)
          : getAffectedGoalIdsFromDeltaOp(op);
        for (const goalId of affectedGoalIds) {
          const newEntry = await this.computeNewGoalIndexEntry(goalId, op);
          if (newEntry) {
            this.goalOpsIndexCache.set(goalId, newEntry);
            let ids = addedOpIds.get(goalId);
            if (ids == null) {
              ids = new Set();
              addedOpIds.set(goalId, ids);
            }
            ids.add(op.id);
          }
        }

        const entryType = op.delta.logEntry?.type;
        const introducedParentId =
          entryType === "addParent" || entryType === "setParent"
            ? relationshipParentId(op.delta.logEntry)
            : null;
        if (
          introducedParentId != null &&
          this.repo.getIndexGoalIds("goalsWithSetParents").has(op.delta.id)
        ) {
          await this.indexLaterSetParentsForParent(
            introducedParentId,
            op.delta.id,
            op.hlcTimestamp,
            addedOpIds,
          );
        }
      } else if (isEnableOp(op) || isDisableOp(op)) {
        const affectedOp = await this.getOp(op.opId);
        // A toggle whose target is missing, or is not a DeltaOp, has no goal
        // to be indexed for. Throwing here would fail the whole batch on
        // every retry, since the same toggle is pulled again; skip it and
        // index the rest (glass_goals#496).
        if (affectedOp == null || !isDeltaOp(affectedOp)) {
          console.warn(
            `Enable/Disable Op ${op.id} targets ${op.opId}, which is ${
              affectedOp == null ? "not stored" : `a ${affectedOp.type}, not a DeltaOp`
            }; skipping indexing`,
          );
          continue;
        }
        const affectedGoalIds =
          affectedOp.delta.logEntry?.type === "setParent"
            ? await this.indexGoalIdsForSetParent(affectedOp)
            : getAffectedGoalIdsFromDeltaOp(affectedOp);
        for (const goalId of affectedGoalIds) {
          const newEntry = await this.computeNewGoalIndexEntry(goalId, op);
          if (newEntry) {
            this.goalOpsIndexCache.set(goalId, newEntry);
            let ids = addedOpIds.get(goalId);
            if (ids == null) {
              ids = new Set();
              addedOpIds.set(goalId, ids);
            }
            ids.add(op.id);
          }
        }
      }
    }

    if (addedOpIds.size > 0) {
      await this.synchronizedGoalIndexWrite(async () => {
        const entriesToWrite = new Map<string, GoalIndexEntry>();
        for (const [goalId, ids] of addedOpIds) {
          const durableEntry = await this.repo.loadGoalIndexEntry(goalId);
          const durableOpIds = durableEntry?.opIds ?? [];
          const mergedOpIds = [...durableOpIds];
          for (const opId of ids) {
            if (!mergedOpIds.includes(opId)) {
              mergedOpIds.push(opId);
            }
          }
          const mergedEntry: GoalIndexEntry = {
            ...durableEntry,
            opIds: mergedOpIds,
          };
          this.goalOpsIndexCache.set(goalId, mergedEntry);
          if (mergedOpIds.length !== durableOpIds.length) {
            entriesToWrite.set(goalId, mergedEntry);
          }
        }
        if (entriesToWrite.size > 0) {
          await this.repo.storeGoalIndexEntries(entriesToWrite);
        }
      });
    }
  }

  async clear(): Promise<void> {
    // Any batch still queued from before is stale: it is rejected when it
    // reaches the front of the queue instead of being written after the
    // repository is cleared.
    this.storageGeneration++;
    await this.drainStorageQueue();
    await this.repo.clear();
    this.clearCaches();
    this.quarantine = null;
    // A cleared store starts over; a latched failure from the old data must
    // not block it.
    this.latchedError = undefined;
  }

  async loadOpsById(opIds: Iterable<string>): Promise<Array<AnyOp | null>> {
    return Promise.all([...opIds].map((opId) => this.getOp(opId)));
  }

  getIndexGoalIds(key: string): Set<string> {
    return this.repo.getIndexGoalIds(key);
  }

  setIndexGoalIds(key: string, goalIds: Set<string>): void {
    void this.repo.setIndexGoalIds(key, goalIds);
  }

  async loadSearchIndex(indexKey: string): Promise<string | null> {
    return this.repo.loadSearchIndex(indexKey);
  }

  async setSearchIndex(indexKey: string, indexData: string): Promise<void> {
    await this.repo.setSearchIndex(indexKey, indexData);
  }

  getOpsById(opIds: Iterable<string>): AnyOp[] {
    return [...opIds].map((id) => {
      const op = this.opCache.get(id);
      if (!op) throw new CacheMissException(`Op ${id} is not cached`);
      return op;
    });
  }
}

function quarantinedOpFromJson(value: unknown): QuarantinedOp | null {
  if (value == null || typeof value !== "object") return null;
  const json = value as Record<string, unknown>;
  if (typeof json.opId !== "string" || typeof json.hlcTimestamp !== "string") {
    return null;
  }
  return {
    opId: json.opId,
    hlcTimestamp: json.hlcTimestamp,
    error: typeof json.error === "string" ? json.error : "",
    quarantinedAt:
      typeof json.quarantinedAt === "string" ? json.quarantinedAt : "",
    resumeCursor:
      typeof json.resumeCursor === "string" ? json.resumeCursor : null,
    ...(json.rawOp !== undefined ? { rawOp: json.rawOp } : {}),
  };
}

/** Port of `MemoryLocalStore`: a caching store over a memory repository. */
export class MemoryLocalStore extends CachingLocalStore {
  constructor() {
    super(new MemorySyncRepository());
  }

  get cachedOps(): ReadonlyMap<string, AnyOp> {
    return this.opCache;
  }

  get goalIndex(): ReadonlyMap<string, GoalIndexEntry> {
    return this.goalOpsIndexCache;
  }

  get goalNameIndex(): Record<string, string> {
    return JSON.parse(this.repo.loadSearchIndex("goalNamesIndex") ?? "{}");
  }
}
