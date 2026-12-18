import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { AnyOp } from "@thkp-eng/goals-types";
import { MemoryLocalStore } from "./local-store";
import { MemoryPersistenceService } from "./persistence";
import { SyncClient } from "./sync-client";

// Dispatching an op runs synchronously through to the emitted state. Upload
// and storage come afterwards and never hold the edit back. The Dart suite
// (goals_core/test/sync/sync_client_synchronous_dispatch_test.dart) covers
// the same cases against the Dart SyncClient.

/** A server whose uploads can be held open, as on a stuck connection. */
class HeldUploads extends MemoryPersistenceService {
  saveCalls = 0;
  private held: Promise<void> | null = null;
  private open: (() => void) | null = null;

  hold(): void {
    this.held = new Promise((resolve) => (this.open = resolve));
  }

  release(): void {
    this.open?.();
    this.held = null;
    this.open = null;
  }

  override async save(ops: Iterable<AnyOp>): Promise<void> {
    this.saveCalls++;
    const batch = [...ops];
    if (this.held != null) await this.held;
    await super.save([...this.ops, ...batch]);
  }
}

describe("synchronous dispatch", () => {
  let server: HeldUploads;
  let client: SyncClient;

  beforeEach(async () => {
    server = new HeldUploads();
    client = new SyncClient(server, new MemoryLocalStore());
    await client.init();
    await client.modifyGoal({ id: "g", text: "before" });
  });

  afterEach(() => {
    server.release();
    client.dispose();
  });

  const shown = () => client.stateSubject.value.get("g")?.text;

  it("an edit is in the emitted state before anything is awaited", () => {
    void client.modifyGoal({ id: "g", text: "after" });

    expect(shown()).toBe("after");
  });

  it("the upload starts in the same turn as the edit", async () => {
    const before = server.saveCalls;
    let sawEdit = false;
    const unsubscribe = client.subscribe((state) => {
      if (state.get("g")?.text === "after") sawEdit = true;
    });

    void client.modifyGoal({ id: "g", text: "after" });

    expect(server.saveCalls - before).toBe(1);
    // Listeners are told on a microtask, as with a Dart stream.
    await Promise.resolve();
    expect(sawEdit).toBe(true);
    unsubscribe();
  });

  it("an edit shows and its future resolves while the upload is stuck", async () => {
    server.hold();

    await Promise.race([
      client.modifyGoal({ id: "g", text: "after" }),
      new Promise((_, reject) =>
        setTimeout(() => reject(new Error("modifyGoal waited for the upload")), 2000),
      ),
    ]);

    expect(shown()).toBe("after");
    expect(JSON.stringify(server.ops)).not.toContain("after");
  });

  it("undo and redo show at once while the upload is stuck", () => {
    server.hold();
    void client.modifyGoal({ id: "g", text: "after" });
    expect(shown()).toBe("after");

    void client.undo();
    expect(shown()).toBe("before");

    void client.redo();
    expect(shown()).toBe("after");
  });

  it("a held upload is delivered once it is released", async () => {
    server.hold();
    await client.modifyGoal({ id: "g", text: "after" });
    server.release();
    await client.sync();

    const other = new SyncClient(server, new MemoryLocalStore());
    await other.init();
    expect((await other.loadGoal("g"))?.text).toBe("after");
    other.dispose();
  });
});
