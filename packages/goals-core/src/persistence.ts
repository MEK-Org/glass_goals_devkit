import { HLC } from "./hlc";
import { AnyOp } from "@thkp-eng/goals-types";
import { byHlc, compareHlc, extractEntryTextField } from "./op-utils";

export interface LoadOpsResp {
  ops: AnyOp[];
  /** The last document HLC for a nonempty page. */
  cursor: string | null;
}

// Server confirmation also lets the client retry queued uploads.
export type PersistenceChange = "documents" | "serverConfirmed";

export interface PersistenceService {
  save(ops: Iterable<AnyOp>): Promise<void>;
  load(options: {
    cursor?: string | null;
    limit?: number;
  }): Promise<LoadOpsResp>;
  loadString(entryId: string): Promise<string | null>;
  // returns the total number of ops that the user has access to until cursor
  count(options: { cursor?: string | null }): Promise<number>;
  // A notification requests a pull. Only load establishes coverage.
  subscribeChanges(
    cursor: string | null,
    callback: (change?: PersistenceChange) => void,
  ): () => void;
}

/**
 * Port of the Dart `MemoryPersistenceService`: an in-memory server for tests.
 * Saved ops are kept sorted by HLC; each save is published to subscribers on
 * a later macrotask, and `settled()` waits for every pending publish.
 */
export class MemoryPersistenceService implements PersistenceService {
  ops: AnyOp[] = [];
  strings = new Map<string, string>();
  maxHlc: string | null = null;
  private readonly listeners = new Set<(change?: PersistenceChange) => void>();
  private publishes: Promise<void>[] = [];

  constructor(ops: Iterable<AnyOp> = []) {
    this.ops = [...ops].sort(byHlc);
    this.maxHlc = this.ops.at(-1)?.hlcTimestamp ?? null;
  }

  async settled(): Promise<void> {
    const pending = this.publishes;
    this.publishes = [];
    await Promise.all(pending);
  }

  async load({
    cursor = null,
    limit,
  }: {
    cursor?: string | null;
    limit?: number;
  }): Promise<LoadOpsResp> {
    if (this.ops.length === 0) {
      return { ops: [], cursor: null };
    }
    const startIndex = this.ops.findIndex(
      (op) => cursor == null || compareHlc(op.hlcTimestamp, cursor) > 0,
    );
    let result = startIndex === -1 ? [] : this.ops.slice(startIndex);
    if (limit != null) {
      result = result.slice(0, limit);
    }
    return {
      ops: result,
      cursor: result.length > 0 ? result[result.length - 1].hlcTimestamp : cursor,
    };
  }

  async save(ops: Iterable<AnyOp>): Promise<void> {
    const saved = [...ops];
    const opMap = new Map(this.ops.map((op) => [op.hlcTimestamp, op]));
    for (const op of saved) {
      opMap.set(op.hlcTimestamp, op);
      const text = extractEntryTextField(op);
      if (text) {
        this.strings.set(text.entryId, text.text);
      }
      if (this.maxHlc == null || compareHlc(op.hlcTimestamp, this.maxHlc) > 0) {
        this.maxHlc = op.hlcTimestamp;
      }
    }
    this.ops = [...opMap.values()].sort(byHlc);
    this.publishes.push(
      new Promise((resolve) =>
        setTimeout(() => {
          for (const listener of this.listeners) listener("documents");
          resolve();
        }, 0),
      ),
    );
  }

  async count({ cursor }: { cursor?: string | null }): Promise<number> {
    return this.ops.filter(
      (op) => cursor == null || compareHlc(op.hlcTimestamp, cursor) <= 0,
    ).length;
  }

  async loadString(entryId: string): Promise<string | null> {
    return this.strings.get(entryId) ?? null;
  }

  subscribeChanges(
    _cursor: string | null,
    callback: (change?: PersistenceChange) => void,
  ): () => void {
    this.listeners.add(callback);
    return () => {
      this.listeners.delete(callback);
    };
  }
}

// 60 seconds for late writes and 30 seconds for clock skew.
export function historyBoundary(startMs: number): string {
  return new HLC(startMs - 90_000, 0, "").pack();
}

/** Page strictly forward in memory. Only the fixed safe prefix can reach disk. */
export async function* historyPages(
  service: PersistenceService,
  startMs: number,
  after: string | null = null,
  pageSize = 4000,
): AsyncGenerator<{ ops: AnyOp[]; checkpoint: string }> {
  if (!Number.isSafeInteger(pageSize) || pageSize <= 0) {
    throw new RangeError("pageSize must be a positive integer");
  }
  const fence = historyBoundary(startMs);
  let position = after != null && after > fence ? fence : after;
  for (;;) {
    const { ops, cursor }: LoadOpsResp = await service.load({
      cursor: position,
      limit: pageSize,
    });
    if (!ops.length) return;
    let previous = position;
    for (const op of ops) {
      if (previous != null && op.hlcTimestamp <= previous) {
        throw new Error(`History did not advance past ${previous}`);
      }
      previous = op.hlcTimestamp;
    }
    if (cursor == null || cursor !== previous) {
      throw new Error("Page cursor must match last HLC");
    }
    yield { ops, checkpoint: cursor > fence ? fence : cursor };
    if (ops.length < pageSize) return;
    position = cursor;
  }
}
