import { describe, expect, it } from "vitest";
import { CachingLocalStore } from "./local-store";
import { SyncClient } from "./sync-client";

/**
 * TypeScript port of the reproduction in
 * https://github.com/MEK-Org/glass_goals_devkit/issues/91: after a reload
 * over unsynced ops, the first `loadGoal` of a resident child takes the
 * empty indexed-op path.
 *
 * The Dart client is fixed in the same PR. The TypeScript fix is tracked
 * separately, so the first-read expectation is marked `it.fails`: it records
 * that TypeScript reproduces today and must be flipped to `it` with the fix.
 */
async function reloadOverUnsyncedOps() {
  const writer = new SyncClient();
  await writer.init();
  await writer.modifyGoal({ id: "ch3", text: "Chapter" });
  await writer.modifyGoal({
    id: "source",
    text: "Source",
    logEntry: {
      type: "addParent",
      id: "p_source",
      parentId: "ch3",
      creationTime: Date.UTC(2026, 0, 1),
    },
  });
  await writer.modifyGoal({
    id: "source",
    logEntry: {
      type: "documentContents",
      id: "d_source",
      text: "![source](gg://a/authoritative.pdf)",
      creationTime: Date.UTC(2026, 0, 1),
    },
  });

  const reader = new SyncClient(
    null,
    new CachingLocalStore((writer.localStore as CachingLocalStore).repo),
  );
  await reader.init();
  return { writer, reader };
}

describe("first loadGoal of a goal with only unsynced ops (#91)", () => {
  it("has the child resident, and a second read returns it", async () => {
    const { writer, reader } = await reloadOverUnsyncedOps();
    expect(reader.localStore.getUnsyncedOps()).toHaveLength(3);
    await reader.loadGoal("ch3");
    expect(reader.stateSubject.value.get("source")?.id).toBe("source");

    await reader.loadGoal("source");
    const second = await reader.loadGoal("source");
    expect(second?.id).toBe("source");
    expect(second).toBe(reader.stateSubject.value.get("source"));
    expect(await reader.loadGoal("missing")).toBeNull();

    reader.dispose();
    writer.dispose();
  });

  it.fails("returns the resident child on the first read", async () => {
    const { writer, reader } = await reloadOverUnsyncedOps();
    await reader.loadGoal("ch3");
    try {
      const first = await reader.loadGoal("source");
      expect(first?.id).toBe("source");
    } finally {
      reader.dispose();
      writer.dispose();
    }
  });
});
