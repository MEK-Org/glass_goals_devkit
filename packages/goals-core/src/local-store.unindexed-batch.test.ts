import { describe, expect, it } from "vitest";
import { AnyOp, DeltaOp, DisableOp } from "@thkp-eng/goals-types";
import { CachingLocalStore } from "./local-store";
import { GoalIndexEntry, MemorySyncRepository, SyncRepository } from "./sync-repository";

/**
 * MEK-Org/glass_goals#496: an op that reached syncedOps but never reached
 * goalOpsIndex for its goal. The store writes a batch's ops, then indexes
 * them, then moves the cursor. If the index step fails, a later batch that
 * succeeds moves the cursor past the failed batch, so its ops are never pulled
 * again and a cold load of their goal never sees them. Mirrors
 * goals_core/test/sync/local_store_unindexed_batch_test.dart.
 */

/** A repository whose next goal-index write fails, after the ops are written. */
class FailingIndexWriteRepository extends MemorySyncRepository {
  failNextIndexWrite = false;

  override async storeGoalIndexEntries(entries: Map<string, GoalIndexEntry>): Promise<void> {
    if (this.failNextIndexWrite) {
      this.failNextIndexWrite = false;
      throw new Error("index write failed");
    }
    await super.storeGoalIndexEntries(entries);
  }
}

const EXCERPT_ID = "excerpt";
const PARENT_ID = "parent";
const CREATED = Date.UTC(2026, 11, 1);

const contents = (id: string, hlc: string, goalId: string, text: string): DeltaOp => ({
  id,
  hlcTimestamp: hlc,
  version: 6,
  type: "delta",
  delta: {
    id: goalId,
    logEntry: { type: "documentContents", id: `${id}-entry`, creationTime: CREATED, text },
  },
});

// The shape of the MCP nest_text write: the new goal named under its parent,
// its contents, then the parent's contents, in one millisecond.
const EXCERPT_NAMED: DeltaOp = {
  id: "op_named",
  hlcTimestamp: "001796159368656:0002t:N7aN",
  version: 6,
  type: "delta",
  delta: {
    id: EXCERPT_ID,
    text: "Excerpt",
    logEntry: { type: "addParent", id: "op_named-entry", creationTime: CREATED, parentId: PARENT_ID },
  },
};
const EXCERPT_CONTENTS = contents(
  "op_excerpt_contents",
  "001796159368656:0002u:N7aN",
  EXCERPT_ID,
  "Excerpt text.",
);
const PARENT_CONTENTS = contents(
  "op_parent_contents",
  "001796159368656:0002x:N7aN",
  PARENT_ID,
  ':gg-goal{v=1 path="gg://x"}',
);
const LATER_OP = contents("op_later", "001796159369728:00035:N7aN", "elsewhere", "Later.");

/** The ops a store restarted over `repo` (fresh caches) returns for `goalId`. */
async function coldOpIds(repo: SyncRepository, goalId: string): Promise<string[]> {
  const restarted = new CachingLocalStore(repo);
  return (await restarted.loadOpsForGoal(goalId)).map((op) => op.id);
}

describe("CachingLocalStore unindexed batch (#496)", () => {
  it("indexes a batch whose index write failed once a later batch lands, across a restart", async () => {
    const repo = new FailingIndexWriteRepository();
    const store = new CachingLocalStore(repo);

    repo.failNextIndexWrite = true;
    const batch1 = [EXCERPT_NAMED, EXCERPT_CONTENTS, PARENT_CONTENTS];
    await expect(store.storeSyncedOps(batch1)).rejects.toThrow("index write failed");
    expect((await repo.loadOps(batch1.map((op) => op.id))).filter((op) => op != null)).toHaveLength(3);

    await store.storeSyncedOps([LATER_OP]);
    await store.settled();
    expect(repo.cursor).toBe(LATER_OP.hlcTimestamp);

    expect(await coldOpIds(repo, EXCERPT_ID)).toEqual(
      expect.arrayContaining(["op_named", "op_excerpt_contents"]),
    );
    expect(await coldOpIds(repo, PARENT_ID)).toEqual(
      expect.arrayContaining(["op_named", "op_parent_contents"]),
    );
  });

  it("still indexes a batch's other ops when a toggle's target is not loadable", async () => {
    const repo = new MemorySyncRepository();
    const store = new CachingLocalStore(repo);
    const disable: DisableOp = {
      id: "op_disable",
      hlcTimestamp: "001796159368656:0002v:N7aN",
      version: 6,
      type: "disable",
      opId: "op_not_here",
    };

    const batch1: AnyOp[] = [EXCERPT_NAMED, EXCERPT_CONTENTS, disable, PARENT_CONTENTS];
    await store.storeSyncedOps(batch1).catch(() => {});
    await store.storeSyncedOps([LATER_OP]);
    await store.settled();

    expect(await coldOpIds(repo, EXCERPT_ID)).toEqual(
      expect.arrayContaining(["op_named", "op_excerpt_contents"]),
    );
    expect(await coldOpIds(repo, PARENT_ID)).toEqual(
      expect.arrayContaining(["op_named", "op_parent_contents"]),
    );
  });

  it("holds the cursor before a batch that stays unindexed, so a restart pulls it again", async () => {
    const repo = new FailingIndexWriteRepository();
    const store = new CachingLocalStore(repo);
    const earlier = contents("op_earlier", "001796159360000:00001:N7aN", "elsewhere", "Before.");
    await store.storeSyncedOps([earlier]);
    expect(repo.cursor).toBe(earlier.hlcTimestamp);

    repo.failNextIndexWrite = true;
    await store.storeSyncedOps([EXCERPT_NAMED, EXCERPT_CONTENTS, PARENT_CONTENTS]).catch(() => {});
    repo.failNextIndexWrite = true;
    await store.storeSyncedOps([LATER_OP]).catch(() => {});
    await store.settled();

    expect(repo.cursor).toBe(earlier.hlcTimestamp);
  });

  it("indexes every op of a nest_text-shaped batch for its goals (control)", async () => {
    const repo = new MemorySyncRepository();
    const store = new CachingLocalStore(repo);
    await store.storeSyncedOps([EXCERPT_NAMED, EXCERPT_CONTENTS, PARENT_CONTENTS, LATER_OP]);
    await store.settled();

    expect(await coldOpIds(repo, EXCERPT_ID)).toEqual(["op_named", "op_excerpt_contents"]);
    expect(await coldOpIds(repo, PARENT_ID)).toEqual(["op_named", "op_parent_contents"]);
  });
});
