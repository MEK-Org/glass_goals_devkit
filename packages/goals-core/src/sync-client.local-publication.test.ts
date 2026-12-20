import { skip } from "rxjs";
import { expect, it } from "vitest";
import type { AnyOp } from "@thkp-eng/goals-types";
import { MemoryLocalStore } from "./local-store";
import { MemoryPersistenceService } from "./persistence";
import { SyncClient } from "./sync-client";

class GatedStore extends MemoryLocalStore {
  release!: () => void;
  private readonly gate = new Promise<void>((resolve) => {
    this.release = resolve;
  });

  override async setUnsyncedOps(ops: Iterable<AnyOp>) {
    await super.setUnsyncedOps(ops);
    await this.gate;
  }
}

it("publishes a fresh goal before its first write settles", async () => {
  const store = new GatedStore();
  const client = new SyncClient(null, store);
  await client.init();
  const id = "fresh";
  expect(client.stateSubject.value.has(id)).toBe(false);
  const edit = client.modifyGoal({ id, text: "new" });
  expect(client.stateSubject.value.get(id)?.text).toBe("new");
  expect(client.getRootGoalIds().has(id)).toBe(true);
  expect((await client.loadGoal(id))?.text).toBe("new");
  store.release();
  await edit;
  await client.undo();
  expect(client.stateSubject.value.has(id)).toBe(false);
  await client.redo();
  expect(client.stateSubject.value.get(id)?.text).toBe("new");
  client.dispose();
});

it("publishes loaded edits before the write settles, including undo and redo", async () => {
  const store = new GatedStore();
  const client = new SyncClient(null, store);
  await client.init();
  await client.loadGoal("g");
  const watch = client.watchGoals(["g"]);
  const seen: (string | undefined)[] = [];
  watch.stream.pipe(skip(1)).subscribe((goals) => seen.push(goals.get("g")?.text));
  const first = client.modifyGoal({ id: "g", text: "one" });
  expect(client.stateSubject.value.get("g")?.text).toBe("one");
  expect(watch.currentValue.get("g")?.text).toBe("one");
  expect(seen).toEqual(["one"]);
  const second = client.modifyGoal({ id: "g", text: "two" });
  expect(seen).toEqual(["one", "two"]);
  store.release();
  await Promise.all([first, second]);
  expect(seen).toEqual(["one", "two"]);
  const undo = client.undo();
  expect(seen.at(-1)).toBe("one");
  await undo;
  const redo = client.redo();
  expect(seen.at(-1)).toBe("two");
  await redo;
  await watch.dispose();
  client.dispose();
});

it("orders nested listener edits and watch removals", async () => {
  const client = new SyncClient();
  await client.init();
  await client.loadGoal("g");
  const watch = client.watchGoals(["g"]);
  let nested: Promise<void> | undefined;
  client.subscribe((goals) => {
    if (goals.get("g")?.text === "first") {
      nested = client.modifyGoal({ id: "g", text: "second" });
    }
  });
  watch.stream.subscribe((goals) => {
    if (goals.get("g")?.text === "second") watch.remove("g");
  });
  const seen: (string | undefined)[] = [];
  watch.stream.pipe(skip(1)).subscribe((goals) => seen.push(goals.get("g")?.text));
  const edit = client.modifyGoal({ id: "g", text: "first" });
  expect(seen).toEqual(["first", "second", undefined]);
  expect(client.stateSubject.value.get("g")?.text).toBe("second");
  await Promise.all([edit, nested]);
  await watch.dispose();
  client.dispose();
});

it("a failed pending write restores the store snapshot", async () => {
  class RollingBackStore extends MemoryLocalStore {
    override async setUnsyncedOps(ops: Iterable<AnyOp>) {
      const previous = this.getUnsyncedOps();
      await super.setUnsyncedOps(ops);
      await super.setUnsyncedOps(previous);
      throw new Error("disk full");
    }
  }
  const client = new SyncClient(null, new RollingBackStore());
  await client.init();
  await client.loadGoal("g");
  const watch = client.watchGoals(["g"]);
  const edit = client.modifyGoal({ id: "g", text: "temporary" });
  expect(watch.currentValue.get("g")?.text).toBe("temporary");
  await expect(edit).rejects.toThrow("disk full");
  expect(client.stateSubject.value.has("g")).toBe(false);
  expect(watch.currentValue.has("g")).toBe(false);
  await watch.dispose();
  client.dispose();
});

it("explicit sync cannot upload a visible edit before its write", async () => {
  const store = new GatedStore();
  const server = new MemoryPersistenceService();
  const client = new SyncClient(server, store);
  await client.init();
  await client.loadGoal("g");
  const edit = client.modifyGoal({ id: "g", text: "draft" });
  await client.sync();
  expect(server.ops).toHaveLength(0);
  store.release();
  await edit;
  expect(server.ops).toHaveLength(1);
  client.dispose();
});

it("replays the current watch, detaches subscribers and completes on disposal", async () => {
  const client = new SyncClient();
  await client.init();
  await client.modifyGoal({ id: "g", text: "before" });
  const watch = client.watchGoals(["g"]);
  const seen: (string | undefined)[] = [];
  const subscription = watch.stream.subscribe((goals) => {
    seen.push(goals.get("g")?.text);
  });
  expect(seen).toEqual(["before"]);
  subscription.unsubscribe();
  await client.modifyGoal({ id: "g", text: "after" });
  expect(seen).toEqual(["before"]);

  let completed = false;
  const active = watch.stream.subscribe({ complete: () => { completed = true; } });
  await watch.dispose();
  expect(completed).toBe(true);
  expect(active.closed).toBe(true);
  client.dispose();
});
