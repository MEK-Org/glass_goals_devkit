import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { AnyOp, DeltaOp } from "@thkp-eng/goals-types";
import { HLC } from "./hlc";
import { CachingLocalStore } from "./local-store";
import { byHlc, compareHlc } from "./op-utils";
import { LoadOpsResp, PersistenceService } from "./persistence";
import { MemorySyncRepository } from "./sync-repository";
import { SyncClient } from "./sync-client";

/**
 * glass_goals#496: a batch the local store fails to store must not let a
 * later batch move the cursor past it. Storage fails closed, and the client
 * re-fetches from the store cursor at most twice before it halts and reports
 * the error; a manual retry resumes it.
 *
 * The recovery API is read through a cast so this file also compiles against
 * a SyncClient without it, where these tests fail on behavior.
 */
interface RecoveryApi {
  readonly syncError: unknown;
  readonly isSyncHalted: boolean | undefined;
  readonly isRecoveringSync: boolean | undefined;
  retrySync(): Promise<boolean>;
}
const recovery = (client: SyncClient) => client as unknown as RecoveryApi;
const storageErrorOf = (store: CachingLocalStore) =>
  (store as unknown as { storageError: unknown }).storageError;

let clock = 1_700_000_000_000;
const nextHlc = () => new HLC((clock += 1000), 0, "server").pack();
const textOp = (id: string, goalId: string, text: string): DeltaOp => ({
  id,
  hlcTimestamp: nextHlc(),
  version: 6,
  type: "delta",
  delta: { id: goalId, text },
});

/** A server that keeps every op and counts loads; loads can be held. */
class FakeServer implements PersistenceService {
  private readonly history: AnyOp[] = [];
  private readonly listeners = new Set<(ops: AnyOp[], cursor: string) => void>();
  loadCount = 0;
  loadGate: Promise<void> | null = null;

  constructor(seed: AnyOp[]) {
    this.history.push(...seed);
  }

  async save(ops: Iterable<AnyOp>): Promise<void> {
    this.history.push(...ops);
  }

  async load({
    cursor = null,
    limit,
  }: {
    cursor?: string | null;
    limit?: number;
  }): Promise<LoadOpsResp> {
    this.loadCount++;
    if (this.loadGate != null) await this.loadGate;
    let ops = [...this.history]
      .sort(byHlc)
      .filter((op) => cursor == null || compareHlc(op.hlcTimestamp, cursor) > 0);
    if (limit != null) ops = ops.slice(0, limit);
    return {
      ops,
      cursor: ops.length === 0 ? cursor : ops[ops.length - 1].hlcTimestamp,
    };
  }

  async loadString(): Promise<string | null> {
    return null;
  }

  async count(): Promise<number> {
    return this.history.length;
  }

  subscribeJSON(
    _cursor: string | null,
    callback: (ops: AnyOp[], cursor: string) => void,
  ): () => void {
    this.listeners.add(callback);
    return () => this.listeners.delete(callback);
  }

  /** Publishes a new batch to the live stream. */
  deliver(ops: AnyOp[]): void {
    this.history.push(...ops);
    const cursor = [...ops].sort(byHlc).at(-1)!.hlcTimestamp;
    for (const listener of this.listeners) listener(ops, cursor);
  }
}

/** Fails to store any batch holding `failOpId`, `failuresLeft` times. */
class FaultyRepository extends MemorySyncRepository {
  failOpId: string | null = null;
  failuresLeft = 0;
  failures = 0;

  override async storeSyncedOps(ops: Iterable<AnyOp>): Promise<void> {
    const batch = [...ops];
    if (
      this.failuresLeft > 0 &&
      batch.some((op) => op.id === this.failOpId)
    ) {
      this.failuresLeft--;
      this.failures++;
      throw new Error("disk full");
    }
    await super.storeSyncedOps(batch);
  }

  async storedIds(): Promise<string[]> {
    return (await this.loadAllSyncedOps()).sort(byHlc).map((op) => op.id);
  }
}

const flush = async (rounds = 20) => {
  for (let i = 0; i < rounds; i++) {
    await new Promise((resolve) => setTimeout(resolve, 0));
  }
};

async function waitFor(
  condition: () => boolean | Promise<boolean>,
  what: string,
  timeoutMs = 2000,
): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!(await condition())) {
    if (Date.now() > deadline) throw new Error(`Timed out waiting for ${what}`);
    await new Promise((resolve) => setTimeout(resolve, 2));
  }
}

/** A restart that reads only the local store: no server to fill gaps. */
async function offlineTexts(
  repo: FaultyRepository,
  goalIds: string[],
): Promise<Record<string, string | undefined>> {
  const client = new SyncClient(null, new CachingLocalStore(repo));
  await client.init();
  const texts: Record<string, string | undefined> = {};
  for (const goalId of goalIds) {
    texts[goalId] = (await client.loadGoal(goalId))?.text;
  }
  client.dispose();
  return texts;
}

interface Setup {
  server: FakeServer;
  repo: FaultyRepository;
  store: CachingLocalStore;
  client: SyncClient;
  errors: unknown[];
  seedCursor: string;
}

async function setUp(): Promise<Setup> {
  const seed = textOp("s0", "g", "zero");
  const server = new FakeServer([seed]);
  const repo = new FaultyRepository();
  const store = new CachingLocalStore(repo);
  const errors: unknown[] = [];
  const client = new SyncClient(server, store, {
    onError: (error) => errors.push(error),
  });
  await client.init();
  await store.settled();
  expect(repo.cursor).toBe(seed.hlcTimestamp);
  return { server, repo, store, client, errors, seedCursor: seed.hlcTimestamp };
}

let unhandled: unknown[] = [];
const onUnhandled = (reason: unknown) => unhandled.push(reason);
beforeEach(() => {
  unhandled = [];
  process.on("unhandledRejection", onUnhandled);
});
afterEach(() => {
  process.off("unhandledRejection", onUnhandled);
});

describe("SyncClient storage failure recovery (glass_goals#496)", () => {
  it.each([1, 2])(
    "recovers from a batch that fails to store %i time(s) without moving the cursor past it",
    async (failures) => {
      const { server, repo, store, client } = await setUp();
      const loadsBefore = server.loadCount;
      const b1 = textOp("b1", "g", "one");
      const b2 = textOp("b2", "h", "two");
      repo.failOpId = b1.id;
      repo.failuresLeft = failures;

      server.deliver([b1]);
      server.deliver([b2]);
      await waitFor(
        async () => (await repo.storedIds()).includes(b1.id),
        "the failed batch to be stored by a re-fetch",
      );
      await waitFor(() => recovery(client).isRecoveringSync === false, "recovery to end");
      await store.settled();

      expect(repo.failures).toBe(failures);
      const refetches = server.loadCount - loadsBefore;
      expect(refetches).toBeGreaterThanOrEqual(1);
      expect(refetches).toBeLessThanOrEqual(2);
      expect(await repo.storedIds()).toEqual(["s0", "b1", "b2"]);
      expect(repo.cursor).toBe(b2.hlcTimestamp);
      expect(recovery(client).syncError).toBeNull();
      expect(recovery(client).isSyncHalted).toBe(false);
      expect(client.getGoals().get("g")?.text).toBe("one");

      // The live stream resumes.
      const b3 = textOp("b3", "g", "three");
      server.deliver([b3]);
      await waitFor(() => repo.cursor === b3.hlcTimestamp, "the live batch to be stored");
      client.dispose();

      // A restart sees the failed batch's ops and the later ones.
      expect(await offlineTexts(repo, ["g", "h"])).toEqual({ g: "three", h: "two" });
      expect(unhandled).toEqual([]);
    },
  );

  it("halts after two re-fetches when storage keeps failing", async () => {
    const { server, repo, store, client, errors, seedCursor } = await setUp();
    const loadsBefore = server.loadCount;
    const b1 = textOp("b1", "g", "one");
    const b2 = textOp("b2", "h", "two");
    repo.failOpId = b1.id;
    repo.failuresLeft = Number.POSITIVE_INFINITY;

    server.deliver([b1]);
    server.deliver([b2]);
    // The later batch must not move the cursor past the failed one.
    await flush();
    expect(repo.cursor).toBe(seedCursor);

    await waitFor(() => recovery(client).isSyncHalted === true, "the client to halt");
    expect(server.loadCount - loadsBefore).toBe(2);
    expect(repo.failures).toBe(3);
    expect(repo.cursor).toBe(seedCursor);
    expect(await repo.storedIds()).toEqual(["s0"]);

    // Later live batches neither move the cursor nor trigger reads.
    server.deliver([textOp("b3", "g", "three")]);
    await flush();
    expect(repo.cursor).toBe(seedCursor);
    expect(server.loadCount - loadsBefore).toBe(2);

    await expect(store.settled()).rejects.toThrow(/disk full/);
    expect(String(recovery(client).syncError)).toMatch(/disk full/);
    expect(errors.map(String)).toContainEqual(expect.stringMatching(/disk full/));
    // The unstored op stays in the client's state.
    expect(client.getGoals().get("g")?.text).toBe("one");
    expect(client.stateSubject.isClosed).toBe(false);

    client.dispose();
    expect(unhandled).toEqual([]);
  });

  it("resumes on a manual retry once storage works again", async () => {
    const { server, repo, store, client } = await setUp();
    const b1 = textOp("b1", "g", "one");
    const b2 = textOp("b2", "h", "two");
    repo.failOpId = b1.id;
    repo.failuresLeft = Number.POSITIVE_INFINITY;
    server.deliver([b1]);
    server.deliver([b2]);
    await waitFor(() => recovery(client).isSyncHalted === true, "the client to halt");

    // A sync while halted is one clean pull, not a retry storm.
    const loadsBeforeSync = server.loadCount;
    await expect(client.sync()).rejects.toThrow();
    expect(server.loadCount - loadsBeforeSync).toBe(1);
    expect(recovery(client).isSyncHalted).toBe(true);

    repo.failuresLeft = 0;
    expect(await recovery(client).retrySync()).toBe(true);
    await store.settled();
    expect(await repo.storedIds()).toEqual(["s0", "b1", "b2"]);
    expect(repo.cursor).toBe(b2.hlcTimestamp);
    expect(recovery(client).syncError).toBeNull();
    expect(recovery(client).isSyncHalted).toBe(false);

    const b3 = textOp("b3", "g", "three");
    server.deliver([b3]);
    await waitFor(() => repo.cursor === b3.hlcTimestamp, "the live stream to resume");
    await client.sync();
    client.dispose();

    expect(await offlineTexts(repo, ["g", "h"])).toEqual({ g: "three", h: "two" });
    expect(unhandled).toEqual([]);
  });

  it("takes in a batch holding orphan and non-delta toggles", async () => {
    const { server, repo, store, client, errors } = await setUp();
    const delta = textOp("b1", "g", "kept");
    const orphan = {
      id: "t1",
      hlcTimestamp: nextHlc(),
      version: 6,
      type: "disable",
      opId: "never-stored",
    } as AnyOp;
    const toggleOfToggle = {
      id: "t2",
      hlcTimestamp: nextHlc(),
      version: 6,
      type: "enable",
      opId: "t1",
    } as AnyOp;
    const sibling = textOp("b2", "h", "later");

    server.deliver([delta, orphan, toggleOfToggle, sibling]);
    await waitFor(
      () => repo.cursor === sibling.hlcTimestamp,
      "the mixed batch to be stored",
    );
    await store.settled();
    expect(storageErrorOf(store) ?? null).toBeNull();
    expect(recovery(client).isSyncHalted).toBe(false);
    expect(errors).toEqual([]);
    client.dispose();

    expect(await offlineTexts(repo, ["g", "h"])).toEqual({ g: "kept", h: "later" });
    expect(unhandled).toEqual([]);
  });

  it("disposes cleanly while a re-fetch is running", async () => {
    const { server, repo, client, errors } = await setUp();
    repo.failOpId = "b1";
    repo.failuresLeft = Number.POSITIVE_INFINITY;
    let release!: () => void;
    server.loadGate = new Promise((resolve) => (release = resolve));
    server.deliver([textOp("b1", "g", "one")]);
    await waitFor(() => recovery(client).isRecoveringSync === true, "a re-fetch to start");

    client.dispose();
    const errorsAtDispose = errors.length;
    release();
    await flush();
    expect(recovery(client).isRecoveringSync).toBe(false);
    expect(errors.length).toBe(errorsAtDispose);
    expect(unhandled).toEqual([]);
  });

  it("logs out cleanly while halted and while a re-fetch is running", async () => {
    const { server, repo, store, client } = await setUp();
    repo.failOpId = "b1";
    repo.failuresLeft = Number.POSITIVE_INFINITY;
    server.deliver([textOp("b1", "g", "one")]);
    await waitFor(() => recovery(client).isSyncHalted === true, "the client to halt");

    await client.logOut();
    expect(recovery(client).isSyncHalted).toBe(false);
    expect(recovery(client).syncError).toBeNull();
    expect(storageErrorOf(store)).toBeNull();

    // The cleared store pulls everything again. Then fail on a new batch, and
    // log out while its re-fetch waits on the server.
    repo.failOpId = "b2";
    await client.sync();
    expect(await repo.storedIds()).toEqual(["s0", "b1"]);
    let release!: () => void;
    server.loadGate = new Promise((resolve) => (release = resolve));
    server.deliver([textOp("b2", "g", "two")]);
    await waitFor(() => recovery(client).isRecoveringSync === true, "a re-fetch to start");
    await client.logOut();
    release();
    await flush();
    expect(recovery(client).isRecoveringSync).toBe(false);
    expect(recovery(client).isSyncHalted).toBe(false);
    expect(recovery(client).syncError).toBeNull();

    server.loadGate = null;
    repo.failuresLeft = 0;
    await client.sync();
    expect(storageErrorOf(store)).toBeNull();
    client.dispose();
    expect(unhandled).toEqual([]);
  });
});

describe("CachingLocalStore toggles without a delta target (glass_goals#496)", () => {
  it("indexes the rest of a batch holding orphan and non-delta toggles", async () => {
    const repo = new MemorySyncRepository();
    const store = new CachingLocalStore(repo);
    const delta = textOp("d1", "g", "kept");
    const orphan = {
      id: "t1",
      hlcTimestamp: nextHlc(),
      version: 6,
      type: "disable",
      opId: "never-stored",
    } as AnyOp;
    const toggleOfToggle = {
      id: "t2",
      hlcTimestamp: nextHlc(),
      version: 6,
      type: "enable",
      opId: "t1",
    } as AnyOp;
    const sibling = textOp("d2", "g", "later");

    await store.storeSyncedOps([delta, orphan, toggleOfToggle, sibling]);
    await store.settled();

    expect(storageErrorOf(store) ?? null).toBeNull();
    expect(repo.cursor).toBe(sibling.hlcTimestamp);
    const restarted = new CachingLocalStore(repo);
    expect((await restarted.loadOpsForGoal("g")).map((op) => op.id).sort()).toEqual([
      "d1",
      "d2",
    ]);
  });
});
