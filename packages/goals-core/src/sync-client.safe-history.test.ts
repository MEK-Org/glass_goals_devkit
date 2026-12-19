import { describe, expect, it, vi } from "vitest";
import type { AnyOp, DeltaOp } from "@thkp-eng/goals-types";
import { HLC } from "./hlc";
import { CachingLocalStore } from "./local-store";
import {
  historyBoundary,
  historyPages,
  MemoryPersistenceService,
  type PersistenceChange,
} from "./persistence";
import { SyncClient } from "./sync-client";
import { MemorySyncRepository } from "./sync-repository";

const start = Date.UTC(2026, 11, 19, 12);
const fence = historyBoundary(start);
function edit(seconds: number, count = 0): DeltaOp {
  const id = `${seconds}-${count}`;
  return {
    id,
    version: 6,
    type: "delta",
    hlcTimestamp: new HLC(start + seconds * 1000, count, "peer").pack(),
    delta: { id, text: id },
  } as DeltaOp;
}

class History extends MemoryPersistenceService {
  notify: (change?: PersistenceChange) => void = () => {};
  reads: (string | null)[] = [];
  afterRead?: () => void;

  override subscribeChanges(_cursor: string | null, notify: (change?: PersistenceChange) => void) {
    this.notify = notify;
    return () => {
      this.notify = () => {};
    };
  }

  override async load(options: { cursor?: string | null; limit?: number }) {
    this.reads.push(options.cursor ?? null);
    if (this.reads.length > 30) throw new Error("pagination loop");
    const page = await super.load(options);
    const hook = this.afterRead;
    this.afterRead = undefined;
    hook?.();
    return page;
  }
}

describe("safe inbound history", () => {
  it("holds the original fence through a long scan and replays a late insert on restart", async () => {
    const server = new History([edit(-60), edit(-30), edit(-10), edit(-1)]);
    const repo = new MemorySyncRepository();
    let now = start;
    const open = () =>
      new SyncClient(server, new CachingLocalStore(repo), {
        clock: () => now,
        pageSize: 2,
      });
    server.afterRead = () => {
      server.ops.splice(1, 0, edit(-45));
      now += 300_000;
    };
    const first = open();
    await first.init();
    expect(server.reads).toEqual([
      null,
      edit(-30).hlcTimestamp,
      edit(-1).hlcTimestamp,
    ]);
    expect(repo.cursor).toBe(fence);
    expect(await repo.loadAllSyncedOps()).toHaveLength(4);
    first.dispose();
    const second = open();
    await second.init();
    expect(server.reads[3]).toBe(fence);
    expect(await repo.loadAllSyncedOps()).toHaveLength(5);
    expect(repo.cursor).toBe(edit(-1).hlcTimestamp);
    expect((await second.loadGoal(edit(-45).id))?.text).toBe(edit(-45).id);
    second.dispose();
  });

  it("coalesces pokes without uploading or rewriting recent documents", async () => {
    const server = new History();
    const repo = new MemorySyncRepository();
    const write = vi.spyOn(repo, "storeSyncedOps");
    const push = vi.spyOn(server, "save");
    const client = new SyncClient(server, new CachingLocalStore(repo), {
      clock: () => start,
    });
    await client.init();
    await repo.setUnsyncedOps([edit(-3)]);
    server.ops = [edit(-5)];
    server.afterRead = () => {
      server.ops.unshift(edit(-20));
      for (let i = 0; i < 50; i++) server.notify();
    };
    server.notify();
    await client.syncFuture;
    await client.syncFuture;
    expect(server.reads).toEqual([null, null, fence]);
    expect(
      write.mock.calls.map(([ops]) => [...ops].map((op) => op.id)),
    ).toEqual([[edit(-5).id], [edit(-20).id]]);
    expect(push).not.toHaveBeenCalled();
    client.dispose();
  });

  it("upgrades a queued pull to a single sync on confirmation", async () => {
    const server = new History();
    const repo = new MemorySyncRepository();
    const push = vi.spyOn(server, "save");
    const client = new SyncClient(server, new CachingLocalStore(repo), {
      clock: () => start,
    });
    await client.init();
    await repo.setUnsyncedOps([edit(-3)]);
    server.notify();
    server.notify("serverConfirmed");
    server.notify();
    await client.syncFuture;
    expect(server.reads).toHaveLength(2);
    expect(push).toHaveBeenCalledTimes(1);
    client.dispose();
  });

  it("refetches a reordered page once after a transient failure", async () => {
    const server = new History();
    const repo = new MemorySyncRepository();
    const client = new SyncClient(server, new CachingLocalStore(repo), {
      clock: () => start, pageSize: 2,
    });
    await client.init();
    server.ops = [edit(-20), edit(-10)];
    server.afterRead = () => server.ops.unshift(edit(-30));
    vi.spyOn(repo, "storeSyncedOps").mockRejectedValueOnce(new Error("disk"));
    server.notify();
    await client.syncFuture;
    expect(server.reads).toEqual([null, null, null, edit(-20).hlcTimestamp]);
    expect((await repo.loadAllSyncedOps()).map(op => op.id)).toEqual(
      server.ops.map(op => op.id),
    );
    expect(client.pullPaused).toBe(false);
    expect(repo.cursor).toBe(fence);
    client.dispose();
  });

  it("holds a failed page and its pending acknowledgement until explicit sync", async () => {
    const server = new History();
    const repo = new MemorySyncRepository();
    const errors: unknown[] = [];
    const client = new SyncClient(server, new CachingLocalStore(repo), {
      clock: () => start,
      onError: (e) => errors.push(e),
    });
    await client.init();
    const pending = edit(-20);
    await repo.setUnsyncedOps([pending]);
    await repo.setAckedOpIds([pending.id]);
    server.ops = [pending];
    vi.spyOn(repo, "storeGoalIndexEntries")
      .mockRejectedValueOnce(new Error("disk"))
      .mockRejectedValueOnce(new Error("disk"));
    server.notify();
    await client.syncFuture;
    expect(errors).toHaveLength(1);
    server.ops.push(edit(-15));
    server.notify("serverConfirmed");
    await client.syncFuture;
    expect(server.reads).toHaveLength(3);
    expect(client.pullPaused).toBe(true);
    expect(repo.cursor).toBeNull();
    expect(repo.getUnsyncedOps()).toEqual([pending]);
    expect(repo.getAckedOpIds()).toEqual(new Set([pending.id]));
    await client.sync();
    expect(client.pullPaused).toBe(false);
    expect(repo.cursor).toBe(fence);
    expect(repo.getUnsyncedOps()).toEqual([]);
    expect(repo.getAckedOpIds().size).toBe(0);
    expect((await repo.loadGoalIndexEntry(pending.id))?.opIds).toEqual([
      pending.id,
    ]);
    expect(await repo.loadAllSyncedOps()).toHaveLength(2);
    client.dispose();
  });

  it("rewinds a legacy cursor and rejects non-advancing history before writing", async () => {
    const server = new History([edit(-10), edit(-10)]);
    const repo = new MemorySyncRepository();
    repo.cursor = edit(-1).hlcTimestamp;
    const client = new SyncClient(server, new CachingLocalStore(repo), {
      clock: () => start,
    });
    await expect(client.init()).rejects.toThrow("did not advance");
    expect(server.reads).toEqual([fence]);
    expect(repo.cursor).toBe(fence);
    expect(await repo.loadAllSyncedOps()).toEqual([]);
    client.dispose();
  });

  it("pages past 4000 recent operations using the exact last HLC", async () => {
    const ops: AnyOp[] = Array.from({ length: 4001 }, (_, i) => edit(-10, i));
    const server = new History(ops);
    const sizes = [];
    for await (const page of historyPages(server, start)) {
      sizes.push(page.ops.length);
      expect(page.checkpoint).toBe(fence);
    }
    expect(server.reads).toEqual([null, ops[3999].hlcTimestamp]);
    expect(sizes).toEqual([4000, 1]);
  });
});
