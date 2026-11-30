import { describe, expect, it } from "vitest";
import { AnyOp, DeltaOp, LogEntry } from "@thkp-eng/goals-types";
import { HLC } from "./hlc";
import { MemoryLocalStore } from "./local-store";
import { MemoryPersistenceService } from "./persistence";
import { SyncClient } from "./sync-client";

// Regressions for glass_goals_devkit#38: an op restored by an Enable op must
// keep its own id, so a later Disable of that op (the next Undo) finds it.
// The Dart suite (goals_core/test/sync/sync_client_undo_redo_test.dart)
// covers the same cases against the Dart SyncClient.

async function freshClient(): Promise<SyncClient> {
  const client = new SyncClient(null);
  await client.init();
  return client;
}

const textOf = (client: SyncClient, goalId: string) =>
  client.getGoals().get(goalId)?.text;

const noteTexts = (client: SyncClient, goalId: string) =>
  (client.getGoals().get(goalId)?.log ?? [])
    .filter((e) => e.type === "note")
    .map((e) => (e as unknown as { text: string }).text);

describe("SyncClient undo/redo keeps op identity (#38)", () => {
  it("undo after redo restores the earlier value", async () => {
    const client = await freshClient();
    await client.modifyGoal({ id: "g", text: "Original" });
    await client.modifyGoal({ id: "g", text: "Changed" });

    await client.undo();
    expect(textOf(client, "g")).toBe("Original");
    await client.redo();
    expect(textOf(client, "g")).toBe("Changed");
    await client.undo();
    expect(textOf(client, "g")).toBe("Original");
  });

  it("survives repeated undo/redo cycles", async () => {
    const client = await freshClient();
    await client.modifyGoal({ id: "g", text: "Original" });
    await client.modifyGoal({ id: "g", text: "Changed" });

    for (let cycle = 0; cycle < 4; cycle++) {
      await client.undo();
      expect(textOf(client, "g"), `undo, cycle ${cycle}`).toBe("Original");
      await client.redo();
      expect(textOf(client, "g"), `redo, cycle ${cycle}`).toBe("Changed");
    }

    // Unwind past the creation, then rewind both actions.
    await client.undo();
    expect(textOf(client, "g")).toBe("Original");
    await client.undo();
    expect(client.getGoals().has("g")).toBe(false);
    await client.redo();
    expect(textOf(client, "g")).toBe("Original");
    await client.redo();
    expect(textOf(client, "g")).toBe("Changed");
    await client.undo();
    expect(textOf(client, "g")).toBe("Original");
  });

  it("unwinds and rewinds interleaved edits to several goals", async () => {
    const client = await freshClient();
    await client.modifyGoal({ id: "a", text: "a1" });
    await client.modifyGoal({ id: "b", text: "b1" });
    await client.modifyGoal({ id: "a", text: "a2" });
    await client.modifyGoals([
      { id: "a", text: "a3" },
      { id: "b", text: "b2" },
    ]);

    const state = () => [textOf(client, "a") ?? null, textOf(client, "b") ?? null];
    const history: Array<Array<string | null>> = [
      ["a1", null],
      ["a1", "b1"],
      ["a2", "b1"],
      ["a3", "b2"],
    ];
    expect(state()).toEqual(history[3]);

    // Two full unwind/rewind passes: the second only works when every
    // re-enabled op is still addressable by its own id.
    for (let pass = 0; pass < 2; pass++) {
      for (let i = 2; i >= 0; i--) {
        await client.undo();
        expect(state(), `pass ${pass} undo to ${i}`).toEqual(history[i]);
      }
      await client.undo();
      expect(client.getGoals().has("a"), `pass ${pass} all undone`).toBe(false);
      for (let i = 0; i <= 3; i++) {
        await client.redo();
        expect(state(), `pass ${pass} redo to ${i}`).toEqual(history[i]);
      }
    }

    // A partial zig-zag in the middle of the stack.
    await client.undo();
    await client.undo();
    expect(state()).toEqual(history[1]);
    await client.redo();
    expect(state()).toEqual(history[2]);
    await client.undo();
    expect(state()).toEqual(history[1]);
    await client.redo();
    await client.redo();
    expect(state()).toEqual(history[3]);
  });

  it("toggles a metadata log entry through repeated undo/redo", async () => {
    const client = await freshClient();
    await client.modifyGoal({ id: "g", text: "Doc" });
    await client.modifyGoal({
      id: "g",
      logEntry: {
        id: "note-1",
        creationTime: 1,
        type: "note",
        text: "a note",
      } as unknown as LogEntry,
    });
    expect(noteTexts(client, "g")).toEqual(["a note"]);

    for (let cycle = 0; cycle < 3; cycle++) {
      await client.undo();
      expect(noteTexts(client, "g"), `undo, cycle ${cycle}`).toEqual([]);
      await client.redo();
      expect(noteTexts(client, "g"), `redo, cycle ${cycle}`).toEqual(["a note"]);
    }
    await client.undo();
    expect(noteTexts(client, "g")).toEqual([]);
    expect(textOf(client, "g")).toBe("Doc");
  });
});

describe("Enable/Disable of working ops keeps HLC order and identity (#38)", () => {
  const at = (timestamp: number) => new HLC(timestamp, 0, "remote").pack();
  const text = (id: string, value: string, timestamp: number): DeltaOp => ({
    hlcTimestamp: at(timestamp),
    id,
    version: 6,
    type: "delta",
    delta: { id: "g", text: value },
  });
  const toggle = (
    type: "disable" | "enable",
    id: string,
    opId: string,
    timestamp: number,
  ) => ({ hlcTimestamp: at(timestamp), id, version: 6, type, opId }) as AnyOp;

  it("applies a re-enabled op at its own HLC and lets it be disabled again", async () => {
    const client = await freshClient();
    await client.applyOps([
      text("zero", "zero", 1),
      text("one", "one", 2),
      text("two", "two", 3),
    ]);
    expect(textOf(client, "g")).toBe("two");

    // Re-enabling an older op while a newer one is live: the older op keeps
    // its place in HLC order, so the newer op still wins.
    await client.applyOps([toggle("disable", "d1", "one", 4)]);
    expect(textOf(client, "g")).toBe("two");
    await client.applyOps([toggle("enable", "e1", "one", 5)]);
    expect(textOf(client, "g")).toBe("two");

    await client.applyOps([toggle("disable", "d2", "two", 6)]);
    expect(textOf(client, "g")).toBe("one");
    // The re-enabled op must still be found by its own id.
    await client.applyOps([toggle("disable", "d3", "one", 7)]);
    expect(textOf(client, "g")).toBe("zero");
    await client.applyOps([toggle("enable", "e2", "two", 8)]);
    expect(textOf(client, "g")).toBe("two");
    await client.applyOps([toggle("enable", "e3", "one", 9)]);
    expect(textOf(client, "g")).toBe("two");
    await client.applyOps([toggle("disable", "d4", "two", 10)]);
    expect(textOf(client, "g")).toBe("one");
  });

  it("gives the same result when the toggles arrive in one batch", async () => {
    const ops = [
      text("zero", "zero", 1),
      text("one", "one", 2),
      text("two", "two", 3),
      toggle("disable", "d1", "one", 4),
      toggle("enable", "e1", "one", 5),
      toggle("disable", "d2", "two", 6),
      toggle("disable", "d3", "one", 7),
    ];
    const inOrder = await freshClient();
    await inOrder.applyOps(ops);
    const reversed = await freshClient();
    await reversed.applyOps([...ops].reverse());
    expect(textOf(inOrder, "g")).toBe("zero");
    expect(textOf(reversed, "g")).toBe("zero");
  });
});

describe("undo/redo replays the same after a restart (#38)", () => {
  /**
   * Lets the echo of every pushed op reach the local store before a restart,
   * like the Dart twin's settle pump (sync_client_undo_redo_test.dart): the
   * client sets the store cursor before it persists an echo, and the caching
   * store batches on a 10 ms timer, so a single settled() can stop a client
   * mid-echo.
   */
  async function settle(persistence: MemoryPersistenceService): Promise<void> {
    for (let i = 0; i < 4; i++) {
      await persistence.settled();
      await new Promise((resolve) => setTimeout(resolve, 40));
    }
  }

  async function restarted(
    persistence: MemoryPersistenceService,
    store: MemoryLocalStore,
  ): Promise<SyncClient> {
    await settle(persistence);
    const client = new SyncClient(persistence, store);
    await client.init();
    await client.loadGoal("g");
    await settle(persistence);
    return client;
  }

  /**
   * A fresh client that pulls the whole recorded history from a new server.
   * The memory server keeps only its latest saved batch, so it is seeded
   * from every op the first client stored.
   */
  async function replayedFromScratch(
    store: MemoryLocalStore,
  ): Promise<SyncClient> {
    const history = new MemoryPersistenceService(await store.getAllOps());
    return restarted(history, new MemoryLocalStore());
  }

  it("keeps undo after redo undone across a restart", async () => {
    const persistence = new MemoryPersistenceService();
    const store = new MemoryLocalStore();
    const client = new SyncClient(persistence, store);
    await client.init();
    await client.modifyGoal({ id: "g", text: "Original" });
    await client.modifyGoal({ id: "g", text: "Changed" });
    await client.undo();
    await client.redo();
    await client.undo();
    expect(textOf(client, "g")).toBe("Original");
    await client.redo();
    await client.undo();
    expect(textOf(client, "g")).toBe("Original");
    await settle(persistence);
    await client.dispose();

    const reopened = await restarted(persistence, store);
    expect(textOf(reopened, "g")).toBe("Original");
    await reopened.dispose();

    // A fresh store replays the full history from the server.
    const replayed = await replayedFromScratch(store);
    expect(textOf(replayed, "g")).toBe("Original");
    await replayed.dispose();
  });

  it("keeps a redone value across a restart after repeated cycles", async () => {
    const persistence = new MemoryPersistenceService();
    const store = new MemoryLocalStore();
    const client = new SyncClient(persistence, store);
    await client.init();
    await client.modifyGoal({ id: "g", text: "Original" });
    await client.modifyGoal({ id: "g", text: "Changed" });
    for (let cycle = 0; cycle < 3; cycle++) {
      await client.undo();
      await client.redo();
    }
    expect(textOf(client, "g")).toBe("Changed");
    await settle(persistence);
    await client.dispose();

    const reopened = await restarted(persistence, store);
    expect(textOf(reopened, "g")).toBe("Changed");
    await reopened.dispose();

    const replayed = await replayedFromScratch(store);
    expect(textOf(replayed, "g")).toBe("Changed");
    await replayed.dispose();
  });
});

// glass_goals#447: sync() pulls with the working ops folded into the base
// state. An undo of a synced working op then has to take the per-goal
// recompute, or the disabled entry stays in the writer's own state. A text
// change looked fine only because re-applying the creation op overwrote it.
// The Dart twin is in sync_client_undo_redo_test.dart.
describe("undo/redo of a synced op after sync() (glass_goals#447)", () => {
  async function settle(persistence: MemoryPersistenceService): Promise<void> {
    for (let i = 0; i < 4; i++) {
      await persistence.settled();
      await new Promise((resolve) => setTimeout(resolve, 40));
    }
  }

  const note = (id: string, text: string) =>
    ({ id, creationTime: 1, type: "note", text }) as unknown as LogEntry;

  async function syncedClient(): Promise<{
    client: SyncClient;
    persistence: MemoryPersistenceService;
    store: MemoryLocalStore;
  }> {
    const persistence = new MemoryPersistenceService();
    const store = new MemoryLocalStore();
    const client = new SyncClient(persistence, store);
    await client.init();
    return { client, persistence, store };
  }

  /**
   * Prints the base cursor, the store cursor and every stored op in HLC
   * order, so a run shows the ordering the toggle detector saw.
   */
  async function diag(
    label: string,
    client: SyncClient,
    store: MemoryLocalStore,
  ): Promise<void> {
    const ops = [...(await store.getAllOps())].sort((a, b) =>
      a.hlcTimestamp < b.hlcTimestamp ? -1 : a.hlcTimestamp > b.hlcTimestamp ? 1 : 0,
    );
    const describe = (op: AnyOp) => {
      const o = op as unknown as {
        type: string;
        opId?: string;
        delta?: { logEntry?: { id: string } };
      };
      if (o.type === "disable") return `dO>${o.opId}`;
      if (o.type === "enable") return `eO>${o.opId}`;
      if (o.type === "delta") {
        const entry = o.delta?.logEntry;
        return entry == null ? "text" : `entry:${entry.id}`;
      }
      return o.type;
    };
    const base = (client as unknown as { baseStateCursor: string | null })
      .baseStateCursor;
    console.log(
      `[447-DIAG] ${label} base=${base} store=${store.cursor} ` +
        `unsynced=${store.getUnsyncedOps().length} ops=[` +
        ops.map((op) => `${op.id}@${op.hlcTimestamp}:${describe(op)}`).join(" ") +
        "]",
    );
  }

  const loadedNotes = async (client: SyncClient, goalId: string) =>
    ((await client.loadGoal(goalId))?.log ?? [])
      .filter((e) => e.type === "note")
      .map((e) => (e as unknown as { text: string }).text);

  it("undoes and redoes a synced log entry after sync()", async () => {
    const { client, persistence, store } = await syncedClient();
    await client.modifyGoal({ id: "g", text: "Doc" });
    await client.modifyGoal({ id: "g", logEntry: note("note-1", "a note") });
    await settle(persistence);
    await client.sync();
    await settle(persistence);
    expect(noteTexts(client, "g")).toEqual(["a note"]);

    await diag("one.beforeUndo", client, store);
    await client.undo();
    await diag("one.afterUndo", client, store);
    expect(noteTexts(client, "g")).toEqual([]);
    expect(await loadedNotes(client, "g")).toEqual([]);
    await client.redo();
    await diag("one.afterRedo", client, store);
    expect(noteTexts(client, "g")).toEqual(["a note"]);
    expect(await loadedNotes(client, "g")).toEqual(["a note"]);
    await client.undo();
    expect(noteTexts(client, "g")).toEqual([]);
    expect(textOf(client, "g")).toBe("Doc");
    await client.dispose();
  });

  it("undoes and redoes a synced log entry after sync() on a reopened store", async () => {
    const persistence = new MemoryPersistenceService();
    const store = new MemoryLocalStore();
    const first = new SyncClient(persistence, store);
    await first.init();
    await first.modifyGoal({ id: "g", text: "Doc" });
    await settle(persistence);
    await first.dispose();

    // Reopened, the base cursor is the stored cursor, so the note sits
    // after it.
    const client = new SyncClient(persistence, store);
    await client.init();
    await client.loadGoal("g");
    await client.modifyGoal({ id: "g", logEntry: note("note-1", "a note") });
    await settle(persistence);
    await client.sync();
    await settle(persistence);
    expect(noteTexts(client, "g")).toEqual(["a note"]);

    await diag("reopened.beforeUndo", client, store);
    await client.undo();
    await diag("reopened.afterUndo", client, store);
    expect(noteTexts(client, "g")).toEqual([]);
    expect(await loadedNotes(client, "g")).toEqual([]);
    await client.redo();
    await diag("reopened.afterRedo", client, store);
    expect(noteTexts(client, "g")).toEqual(["a note"]);
    expect(await loadedNotes(client, "g")).toEqual(["a note"]);
    expect(textOf(client, "g")).toBe("Doc");
    await client.dispose();
  });

  it("undoes the second of two synced log entries after sync()", async () => {
    const { client, persistence, store } = await syncedClient();
    await client.modifyGoal({ id: "g", text: "Doc" });
    await client.modifyGoal({ id: "g", logEntry: note("note-1", "first") });
    await settle(persistence);
    await client.sync();
    await client.modifyGoal({ id: "g", logEntry: note("note-2", "second") });
    await settle(persistence);
    await client.sync();
    await settle(persistence);
    expect([...noteTexts(client, "g")].sort()).toEqual(["first", "second"]);

    await diag("two.beforeUndo", client, store);
    await client.undo();
    await diag("two.afterUndo", client, store);
    expect(noteTexts(client, "g")).toEqual(["first"]);
    expect(await loadedNotes(client, "g")).toEqual(["first"]);
    await client.redo();
    expect([...noteTexts(client, "g")].sort()).toEqual(["first", "second"]);
    await client.dispose();
  });

  it("control: undoes a synced text change after sync()", async () => {
    const { client, persistence, store } = await syncedClient();
    await client.modifyGoal({ id: "g", text: "Original" });
    await client.modifyGoal({ id: "g", text: "Changed" });
    await settle(persistence);
    await client.sync();
    await settle(persistence);

    await diag("control.beforeUndo", client, store);
    await client.undo();
    await diag("control.afterUndo", client, store);
    expect(textOf(client, "g")).toBe("Original");
    await client.redo();
    expect(textOf(client, "g")).toBe("Changed");
    await client.dispose();
  });

  // A peer with its listener paused gets the note and its undo by pull
  // alone. The first pull folds the note into the base; a toggle pulled
  // later must recompute the goal, as one from the listener does.

  /** Keeps every op it was ever sent, so a later pull finds earlier saves. */
  class HistoryPersistence extends MemoryPersistenceService {
    readonly history = new Map<string, AnyOp>();
    override async save(ops: Iterable<AnyOp>): Promise<void> {
      const saved = [...ops];
      for (const op of saved) this.history.set(op.id, op);
      await super.save(saved);
    }
  }

  /** A peer's view of [server] with its live listener paused. */
  class QuietPeerPersistence extends MemoryPersistenceService {
    constructor(private readonly server: HistoryPersistence) {
      super();
    }
    override async load(options: { cursor?: string | null; limit?: number }) {
      this.ops = [...this.server.history.values()].sort((a, b) =>
        a.hlcTimestamp < b.hlcTimestamp ? -1 : a.hlcTimestamp > b.hlcTimestamp ? 1 : 0,
      );
      return super.load(options);
    }
    override loadString(entryId: string) {
      return this.server.loadString(entryId);
    }
    override save(ops: Iterable<AnyOp>) {
      return this.server.save(ops);
    }
    override subscribeJSON(): () => void {
      return () => {};
    }
  }

  async function writerAndQuietPeer<S extends MemoryLocalStore = MemoryLocalStore>(
    peerStore: S = new MemoryLocalStore() as S,
  ) {
    const server = new HistoryPersistence();
    const writer = new SyncClient(server, new MemoryLocalStore());
    await writer.init();
    await writer.modifyGoal({ id: "g", text: "Doc" });
    await writerSyncs(writer, server);

    const peer = new SyncClient(new QuietPeerPersistence(server), peerStore);
    await peer.init();
    await peer.sync();
    expect((await peer.loadGoal("g"))?.text).toBe("Doc");
    return { writer, peer, server, peerStore };
  }

  async function writerSyncs(
    writer: SyncClient,
    server: MemoryPersistenceService,
  ): Promise<void> {
    await settle(server);
    await writer.sync();
    await settle(server);
  }

  /**
   * The peer's emitted and loaded goal is present, so an absent goal cannot
   * pass for an absent note, and both list exactly [want].
   */
  async function expectPeerNotes(
    peer: SyncClient,
    want: string[],
    step: string,
  ): Promise<void> {
    expect(textOf(peer, "g"), `${step}: emitted goal present`).toBe("Doc");
    expect((await peer.loadGoal("g"))?.text, `${step}: loaded goal present`).toBe(
      "Doc",
    );
    expect(noteTexts(peer, "g"), `${step}: emitted notes`).toEqual(want);
    expect(await loadedNotes(peer, "g"), `${step}: loaded notes`).toEqual(want);
  }

  it("a resident peer pulls a note, then its undo and redo", async () => {
    const { writer, peer, server, peerStore } = await writerAndQuietPeer();

    await writer.modifyGoal({ id: "g", logEntry: note("note-1", "a note") });
    await writerSyncs(writer, server);
    await peer.sync();
    await expectPeerNotes(peer, ["a note"], "note pulled");

    await writer.undo();
    await writerSyncs(writer, server);
    await peer.sync();
    await diag("pullFirst.afterUndo", peer, peerStore);
    await expectPeerNotes(peer, [], "undo pulled");

    await writer.redo();
    await writerSyncs(writer, server);
    await peer.sync();
    await diag("pullFirst.afterRedo", peer, peerStore);
    await expectPeerNotes(peer, ["a note"], "redo pulled");

    // Control: a fresh client replays the same ops to the same state.
    const fresh = new SyncClient(
      new QuietPeerPersistence(server),
      new MemoryLocalStore(),
    );
    await fresh.init();
    await expectPeerNotes(fresh, ["a note"], "fresh replay");
    await writer.dispose();
    await peer.dispose();
    await fresh.dispose();
  });

  it("a resident peer pulls a note with its undo, then the redo", async () => {
    const { writer, peer, server, peerStore } = await writerAndQuietPeer();

    await writer.modifyGoal({ id: "g", logEntry: note("note-1", "a note") });
    await writer.undo();
    await writerSyncs(writer, server);
    await peer.sync();
    await expectPeerNotes(peer, [], "note+undo pulled");

    await writer.redo();
    await writerSyncs(writer, server);
    await peer.sync();
    await diag("pullTogether.afterRedo", peer, peerStore);
    await expectPeerNotes(peer, ["a note"], "redo pulled");

    await writer.undo();
    await writerSyncs(writer, server);
    await peer.sync();
    await expectPeerNotes(peer, [], "second undo pulled");
    await writer.dispose();
    await peer.dispose();
  });

  // Another client on the same device can write a synced toggle row into the
  // shared repository before this resident client pulls it. The row is
  // readable by id, but this client has not applied it, so its pull must
  // still recompute the goal (MEK-Org/glass_goals_devkit#59 review).

  /**
   * Writes the newest toggle the writer saved into [peerStore]'s repository
   * only, leaving the peer's cursor and state untouched.
   */
  async function shareToggleRow(
    server: HistoryPersistence,
    peerStore: MemoryLocalStore,
  ): Promise<AnyOp> {
    const toggles = [...server.history.values()]
      .filter((op) => op.type === "disable" || op.type === "enable")
      .sort((a, b) =>
        a.hlcTimestamp < b.hlcTimestamp ? -1 : a.hlcTimestamp > b.hlcTimestamp ? 1 : 0,
      );
    const toggle = toggles[toggles.length - 1];
    const cursor = peerStore.cursor;
    await peerStore.repo.storeSyncedOps([toggle]);
    expect(peerStore.cursor, "shared row leaves the cursor").toBe(cursor);
    expect(
      (await peerStore.loadOpsById([toggle.id]))[0]?.id,
      "shared row is readable by id",
    ).toBe(toggle.id);
    return toggle;
  }

  it("a resident peer pulls an undo another client already stored", async () => {
    const { writer, peer, server, peerStore } = await writerAndQuietPeer();

    await writer.modifyGoal({ id: "g", logEntry: note("note-1", "a note") });
    await writerSyncs(writer, server);
    await peer.sync();
    await expectPeerNotes(peer, ["a note"], "note pulled");

    await writer.undo();
    await writerSyncs(writer, server);
    const undo = await shareToggleRow(server, peerStore);
    expect(undo.type).toBe("disable");
    await expectPeerNotes(peer, ["a note"], "undo row shared");

    await peer.sync();
    await diag("sharedRow.afterUndo", peer, peerStore);
    await expectPeerNotes(peer, [], "undo pulled");

    const fresh = new SyncClient(
      new QuietPeerPersistence(server),
      new MemoryLocalStore(),
    );
    await fresh.init();
    await expectPeerNotes(fresh, [], "fresh replay");
    await writer.dispose();
    await peer.dispose();
    await fresh.dispose();
  });

  it("a resident peer pulls a redo another client already stored", async () => {
    const { writer, peer, server, peerStore } = await writerAndQuietPeer();

    await writer.modifyGoal({ id: "g", logEntry: note("note-1", "a note") });
    await writerSyncs(writer, server);
    await peer.sync();
    await writer.undo();
    await writerSyncs(writer, server);
    await peer.sync();
    await expectPeerNotes(peer, [], "undo pulled");

    await writer.redo();
    await writerSyncs(writer, server);
    const redo = await shareToggleRow(server, peerStore);
    expect(redo.type).toBe("enable");
    await expectPeerNotes(peer, [], "redo row shared");

    await peer.sync();
    await diag("sharedRow.afterRedo", peer, peerStore);
    await expectPeerNotes(peer, ["a note"], "redo pulled");

    const fresh = new SyncClient(
      new QuietPeerPersistence(server),
      new MemoryLocalStore(),
    );
    await fresh.init();
    await expectPeerNotes(fresh, ["a note"], "fresh replay");
    await writer.dispose();
    await peer.dispose();
    await fresh.dispose();
  });

  // A pull can fail after it has read a toggle: another goal in the same
  // batch fails to load, so the cursor stays before the batch, or the
  // recompute itself fails a read after the store cursor already covers the
  // toggle's row. The ordinary retry must still bring the resident goal
  // current (MEK-Org/glass_goals_devkit#59 review).

  /** Fails, or holds until released, the next read of an armed goal's ops. */
  class FlakyReadStore extends MemoryLocalStore {
    readonly failNext = new Set<string>();
    readonly failed: string[] = [];
    private readonly holds = new Map<
      string,
      { reached: () => void; gate: Promise<void> }
    >();

    /**
     * Holds the next read of [goalId]'s ops: `reached` resolves once that
     * read is waiting, and `release` lets it go on.
     */
    holdNext(goalId: string): { reached: Promise<void>; release: () => void } {
      let reached!: () => void;
      let release!: () => void;
      const reachedPromise = new Promise<void>((resolve) => (reached = resolve));
      const gate = new Promise<void>((resolve) => (release = resolve));
      this.holds.set(goalId, { reached, gate });
      return { reached: reachedPromise, release };
    }

    override async loadOpsForGoal(goalId: string): Promise<AnyOp[]> {
      const hold = this.holds.get(goalId);
      if (hold != null) {
        this.holds.delete(goalId);
        hold.reached();
        await hold.gate;
      }
      if (this.failNext.delete(goalId)) {
        this.failed.push(goalId);
        throw new Error(`injected read failure: ${goalId}`);
      }
      return super.loadOpsForGoal(goalId);
    }
  }

  for (const kind of ["undo", "redo"] as const) {
    const before = kind === "undo" ? ["a note"] : [];
    const after = kind === "undo" ? [] : ["a note"];

    /**
     * The writer adds a note, (for a redo) undoes it, and the peer pulls
     * both, so the note is folded into the peer's base.
     */
    async function residentPeer() {
      const peerStore = new FlakyReadStore();
      const { writer, peer, server } = await writerAndQuietPeer(peerStore);
      await writer.modifyGoal({ id: "g", logEntry: note("note-1", "a note") });
      await writerSyncs(writer, server);
      if (kind === "redo") {
        await writer.undo();
        await writerSyncs(writer, server);
      }
      await peer.sync();
      await expectPeerNotes(peer, before, "setup pulled");
      return { writer, peer, server, peerStore };
    }

    async function toggle(writer: SyncClient): Promise<void> {
      if (kind === "undo") {
        await writer.undo();
      } else {
        await writer.redo();
      }
    }

    async function expectFreshReplay(server: HistoryPersistence) {
      const fresh = new SyncClient(
        new QuietPeerPersistence(server),
        new MemoryLocalStore(),
      );
      await fresh.init();
      await expectPeerNotes(fresh, after, "fresh replay");
      await fresh.dispose();
    }

    it(`a resident peer retries a pulled ${kind} after another goal fails to load`, async () => {
      const { writer, peer, server, peerStore } = await residentPeer();

      await toggle(writer);
      await writer.modifyGoal({ id: "h", text: "Other" });
      await writerSyncs(writer, server);
      const cursor = peerStore.cursor;

      peerStore.failNext.add("h");
      await expect(peer.sync(), "first pull").rejects.toThrow(
        "injected read failure: h",
      );
      expect(peerStore.failed, "the other goal's read failed").toEqual(["h"]);
      await peerStore.settled();
      expect(peerStore.cursor, "cursor stays before the batch").toBe(cursor);

      await peer.sync();
      await diag(`retryBatch.${kind}`, peer, peerStore);
      await expectPeerNotes(peer, after, `${kind} after retry`);
      expect((await peer.loadGoal("h"))?.text, "other goal loaded").toBe("Other");

      await expectFreshReplay(server);
      await writer.dispose();
      await peer.dispose();
    });

    it(`a resident peer retries a pulled ${kind} whose recompute failed`, async () => {
      const { writer, peer, server, peerStore } = await residentPeer();

      await toggle(writer);
      await writerSyncs(writer, server);
      const pulledToggle = [...server.history.values()]
        .filter((op) => op.type === "disable" || op.type === "enable")
        .sort((a, b) =>
          a.hlcTimestamp < b.hlcTimestamp ? -1 : a.hlcTimestamp > b.hlcTimestamp ? 1 : 0,
        )
        .pop()!;

      peerStore.failNext.add("g");
      await expect(peer.sync(), "first pull").rejects.toThrow(
        "injected read failure: g",
      );
      expect(peerStore.failed, "the recompute's read failed").toEqual(["g"]);
      await peerStore.settled();
      expect(
        peerStore.cursor! >= pulledToggle.hlcTimestamp,
        "store cursor covers the toggle's row",
      ).toBe(true);

      await peer.sync();
      await diag(`retryRecompute.${kind}`, peer, peerStore);
      await expectPeerNotes(peer, after, `${kind} after retry`);

      await expectFreshReplay(server);
      await writer.dispose();
      await peer.dispose();
    });

    // A pull queues the toggle, then waits on another goal's read before it
    // stores the batch. A delivery that finishes meanwhile must not take the
    // toggle's recompute from a store that lacks its row.
    it(`a resident peer keeps a pulled ${kind} queued while another delivery recomputes`, async () => {
      const { writer, peer, server, peerStore } = await residentPeer();

      await toggle(writer);
      await writer.modifyGoal({ id: "h", text: "Other" });
      await writerSyncs(writer, server);
      const pulledToggle = [...server.history.values()]
        .filter((op) => op.type === "disable" || op.type === "enable")
        .sort((a, b) =>
          a.hlcTimestamp < b.hlcTimestamp ? -1 : a.hlcTimestamp > b.hlcTimestamp ? 1 : 0,
        )
        .pop()!;

      const held = peerStore.holdNext("h");
      const pull = peer.sync();
      await held.reached;

      const watched: DeltaOp = {
        hlcTimestamp: new HLC(Date.now() + 1, 0, "watch").pack(),
        id: "watched-edit",
        version: 6,
        type: "delta",
        delta: { id: "u", text: "Watched" },
      };
      await peer.applyOps([watched]);
      expect(textOf(peer, "u"), "the other delivery finished").toBe("Watched");
      expect(
        (await peerStore.repo.loadOps([pulledToggle.id]))[0] ?? null,
        "the toggle's row is not stored yet",
      ).toBeNull();
      expect(noteTexts(peer, "g"), "notes while the pull waits").toEqual(before);

      held.release();
      await pull;
      await diag(`watchDuringPull.${kind}`, peer, peerStore);
      await expectPeerNotes(peer, after, `${kind} after the pull`);
      expect((await peer.loadGoal("h"))?.text, "other goal loaded").toBe("Other");
      expect(textOf(peer, "u"), "watched edit kept").toBe("Watched");

      await expectFreshReplay(server);
      await writer.dispose();
      await peer.dispose();
    });
  }
});
