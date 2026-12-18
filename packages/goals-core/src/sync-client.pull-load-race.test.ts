import { describe, expect, it } from "vitest";
import { AnyOp, DeltaOp } from "@thkp-eng/goals-types";
import { MemoryLocalStore } from "./local-store";
import { Goal } from "./model";
import { MemoryPersistenceService } from "./persistence";
import { SyncClient } from "./sync-client";

// MEK-Org/glass_goals_devkit#70: a pull used to put its ops straight into
// the base and only then hand them to the store, which indexed them later.
// A goal read from the store in between came back without them, and nothing
// else in memory still held them (they were not working ops, and receiving
// them cleared them from the unsynced ops). A load that installed such a
// read dropped the pulled edit for the rest of the session.
//
// The pull now stores its ops, and waits for that, before memory changes.
// These tests pin the orderings that used to lose the edit.

const hlc = (t: number) => `${String(t).padStart(15, "0")}:00000:srv`;

const text = (id: string, t: number, goalId: string, value: string): DeltaOp => ({
  id,
  hlcTimestamp: hlc(t),
  version: 6,
  type: "delta",
  delta: { id: goalId, text: value },
});

const addParent = (id: string, t: number, goalId: string, parentId: string): DeltaOp => ({
  id,
  hlcTimestamp: hlc(t),
  version: 6,
  type: "delta",
  delta: {
    id: goalId,
    logEntry: { type: "addParent", id: `e-${id}`, creationTime: t, parentId },
  },
});

const history: AnyOp[] = [
  text("a1", 1000, "alpha", "Alpha"),
  text("c1", 1001, "child", "Child"),
  addParent("cp", 1002, "child", "alpha"),
  text("o1", 1003, "other", "Other"),
];

/** The edits a reloaded session pulls: newer than the store's cursor. */
const childEdit = text("c2", 2000, "child", "Child edited");
const alphaEdit = text("a2", 2001, "alpha", "Alpha edited");

const pause = (ms: number) => new Promise((r) => setTimeout(r, ms));

async function settle(persistence: MemoryPersistenceService) {
  for (let i = 0; i < 3; i++) {
    await persistence.settled();
    await pause(40);
  }
}

/**
 * Stores the history through a producer session, so it sits before the
 * cursor, then puts the two edits on the server only.
 */
async function seed(store: MemoryLocalStore): Promise<MemoryPersistenceService> {
  const persistence = new MemoryPersistenceService();
  await persistence.save(history);
  await settle(persistence);
  const producer = new SyncClient(persistence, store);
  await producer.init();
  await settle(persistence);
  producer.dispose();
  expect(store.cursor).toBe(hlc(1003));

  await persistence.save([childEdit, alphaEdit]);
  await settle(persistence);
  return persistence;
}

/**
 * Starts `callers` loads of `raceGoalId` from inside the pull's own load of
 * it, as a view restoring its goals does while init is still pulling. Their
 * store reads finish once the pull has installed its ops and handed them to
 * the store, before the store has indexed them.
 */
class RacingLocalStore extends MemoryLocalStore {
  client: SyncClient | null = null;
  readonly concurrentLoads: Promise<Goal | null>[] = [];
  raceReads = 0;
  private releases: (() => void)[] = [];

  constructor(
    private readonly raceGoalId = "child",
    private readonly callers = 1,
  ) {
    super();
  }

  override loadOpsForGoal(goalId: string): Promise<AnyOp[]> {
    const ops = super.loadOpsForGoal(goalId);
    if (goalId !== this.raceGoalId || this.client == null) return ops;
    this.raceReads++;
    if (this.raceReads === 1) {
      for (let i = 0; i < this.callers; i++) {
        this.concurrentLoads.push(this.client.loadGoal(goalId));
      }
      return ops;
    }
    if (this.raceReads > 1 + this.callers) return ops;
    return new Promise((resolve, reject) => {
      ops.then((loaded) => {
        let done = false;
        const release = () => {
          if (done) return;
          done = true;
          resolve(loaded);
        };
        this.releases.push(release);
        // Never hold longer than this, so a client that waits on a held
        // read fails its expectations instead of hanging.
        setTimeout(release, 500);
      }, reject);
    });
  }

  override async storeSyncedOps(ops: Iterable<AnyOp>): Promise<void> {
    const releases = this.releases;
    this.releases = [];
    await super.storeSyncedOps(ops);
    // Let persistOps finish installing the base on this microtask before the
    // held pre-save read resolves, reproducing the #70 stale-read race.
    queueMicrotask(() => {
      for (const release of releases) release();
    });
  }
}

/**
 * Holds every op batch the client stores until `open`, so a test can act
 * while a pull is waiting for the store.
 */
class GatedStorageLocalStore extends MemoryLocalStore {
  gate: Promise<void> | null = null;
  onHeld: (() => void) | null = null;
  private openGate: (() => void) | null = null;

  hold(): void {
    this.gate = new Promise((resolve) => (this.openGate = resolve));
  }

  open(): void {
    this.gate = null;
    this.openGate?.();
    this.openGate = null;
  }

  override async storeSyncedOps(ops: Iterable<AnyOp>): Promise<void> {
    const batch = [...ops];
    const held = this.gate;
    if (held != null) {
      this.cacheOps(batch);
      const callback = this.onHeld;
      this.onHeld = null;
      callback?.();
      await held;
    }
    return super.storeSyncedOps(batch);
  }

  override async settled(): Promise<void> {
    const held = this.gate;
    if (held != null) await held;
    return super.settled();
  }
}

async function expectEdited(client: SyncClient) {
  expect(client.stateSubject.value.get("child")?.text).toBe("Child edited");
  expect(client.stateSubject.value.get("alpha")?.text).toBe("Alpha edited");
  expect((await client.loadGoal("child"))?.text).toBe("Child edited");
  expect((await client.loadGoal("alpha"))?.text).toBe("Alpha edited");
  expect(client.stateSubject.value.get("child")?.superGoalIds).toEqual(
    new Set(["alpha"]),
  );
}

describe("SyncClient — a goal load racing a pull that installs the base (#70)", () => {
  it("fast reload: pulled echoes of unsynced edits survive a concurrent load of the edited child", async () => {
    const store = new RacingLocalStore();
    const persistence = await seed(store);
    // The previous session pushed both edits but closed before their echoes
    // came back, so the store still lists them as unsynced.
    await store.setUnsyncedOps([childEdit, alphaEdit]);

    const client = new SyncClient(persistence, store);
    store.client = client;
    await client.init();
    const concurrent = await Promise.all(store.concurrentLoads);
    await settle(persistence);

    expect(store.raceReads).toBeGreaterThanOrEqual(1);
    expect(store.getUnsyncedOps()).toEqual([]);
    expect(concurrent.map((goal) => goal?.text)).toEqual(["Child edited"]);
    await expectEdited(client);
    client.dispose();
  }, 30_000);

  it("remote-only: a pulled edit survives a concurrent load of its goal", async () => {
    const store = new RacingLocalStore();
    const persistence = await seed(store);
    expect(store.getUnsyncedOps()).toEqual([]);

    const client = new SyncClient(persistence, store);
    store.client = client;
    await client.init();
    const concurrent = await Promise.all(store.concurrentLoads);
    await settle(persistence);

    expect(concurrent.map((goal) => goal?.text)).toEqual(["Child edited"]);
    await expectEdited(client);
    client.dispose();
  }, 30_000);

  it("several concurrent loads of the pulled goal all keep the edit", async () => {
    const store = new RacingLocalStore("child", 3);
    const persistence = await seed(store);

    const client = new SyncClient(persistence, store);
    store.client = client;
    await client.init();
    const concurrent = await Promise.all(store.concurrentLoads);
    await settle(persistence);

    expect(concurrent.map((goal) => goal?.text)).toEqual([
      "Child edited",
      "Child edited",
      "Child edited",
    ]);
    await expectEdited(client);
    client.dispose();
  }, 30_000);

  it("goals loaded and evicted while the store is still saving a pull show the edit once it is saved", async () => {
    const store = new GatedStorageLocalStore();
    const persistence = await seed(store);

    const client = new SyncClient(persistence, store, { residentSoftCap: 2 });
    const reloads: Promise<Goal | null>[] = [];
    let acted!: () => void;
    const actedDone = new Promise<void>((resolve) => (acted = resolve));
    store.hold();
    store.onHeld = () => {
      // The pull is waiting for the store, so memory does not show its edits
      // yet. Loading three goals under a cap of two loads, evicts and
      // reloads them from the store in the meantime.
      void (async () => {
        const other = client.loadGoal("other");
        await pause(60);
        reloads.push(client.loadGoal("child"), client.loadGoal("alpha"), other);
        await pause(150);
        store.open();
        acted();
      })();
    };

    await client.init();
    await actedDone;
    const reloaded = await Promise.all(reloads);
    await settle(persistence);

    // Loads that finished before the save show what the device had.
    expect(reloaded.map((goal) => goal?.text)).toEqual([
      "Child",
      "Alpha",
      "Other",
    ]);
    expect(client.stateSubject.value.get("child")?.text).toBe("Child edited");
    expect(client.stateSubject.value.get("alpha")?.text).toBe("Alpha edited");
    expect((await client.loadGoal("child"))?.text).toBe("Child edited");
    expect((await client.loadGoal("alpha"))?.text).toBe("Alpha edited");
    client.dispose();
  }, 30_000);
});
