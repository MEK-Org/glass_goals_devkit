import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { AnyOp, DeltaOp } from "@thkp-eng/goals-types";
import { HLC } from "./hlc";
import { CachingLocalStore } from "./local-store";
import { byHlc, compareHlc } from "./op-utils";
import { LoadOpsResp, PersistenceService } from "./persistence";
import * as persistence from "./persistence";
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
  private readonly listeners = new Set<{
    callback: (ops: AnyOp[], cursor: string) => void;
    onError?: (error: unknown) => void;
  }>();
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
    onError?: (error: unknown) => void,
  ): () => void {
    const listener = { callback, onError };
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  /** Publishes a new batch to the live stream. */
  deliver(ops: AnyOp[]): void {
    this.history.push(...ops);
    this.publish(ops);
  }

  /** Sends ops the server already holds down the live stream again. */
  publish(ops: AnyOp[]): void {
    const cursor = [...ops].sort(byHlc).at(-1)!.hlcTimestamp;
    for (const listener of this.listeners) listener.callback(ops, cursor);
  }

  /** Fails the live stream with [error]. */
  streamError(error: unknown): void {
    for (const listener of this.listeners) listener.onError?.(error);
  }
}

/**
 * Fails to store any batch holding `failOpId`, `failuresLeft` times, or every
 * batch while `failAll` is set.
 */
class FaultyRepository extends MemorySyncRepository {
  failOpId: string | null = null;
  failuresLeft = 0;
  failures = 0;
  failAll = false;

  override async storeSyncedOps(ops: Iterable<AnyOp>): Promise<void> {
    const batch = [...ops];
    if (
      this.failAll ||
      (this.failuresLeft > 0 && batch.some((op) => op.id === this.failOpId))
    ) {
      if (!this.failAll) this.failuresLeft--;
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

/**
 * The quarantine API, read through a cast like the recovery API so this file
 * compiles against a SyncClient without it.
 */
interface QuarantineRecord {
  readonly opId: string;
  readonly hlcTimestamp: string;
  readonly error: string;
  readonly rawOp?: unknown;
  readonly resumeCursor?: string | null;
}
interface QuarantineApi {
  readonly quarantinedOps: readonly QuarantineRecord[] | undefined;
  quarantineFailingOpAndResume(): Promise<QuarantineRecord | null>;
  clearQuarantinedOps(): Promise<void>;
}
const quarantine = (client: SyncClient) => client as unknown as QuarantineApi;
const quarantinedIds = (client: SyncClient) =>
  (quarantine(client).quarantinedOps ?? []).map((record) => record.opId);

type OpDecodeCtor = new (
  opId: string,
  hlcTimestamp: string,
  cause?: unknown,
) => Error;

/** A server holding one op it cannot decode until the client skips it. */
class DecodingServer extends FakeServer {
  skipped = new Set<string>();

  constructor(
    seed: AnyOp[],
    private readonly badOp: AnyOp,
    private readonly Decode: OpDecodeCtor,
    { live = false }: { live?: boolean } = {},
  ) {
    super(live ? seed : [...seed, badOp]);
  }

  /**
   * Makes a `live` server's bad op, and [later] ops, readable, and fails the
   * live stream on the bad op the way a listener that cannot decode it would.
   */
  breakStream(later: AnyOp[] = []): void {
    void this.save([this.badOp, ...later]);
    this.streamError(
      new this.Decode(
        this.badOp.id,
        this.badOp.hlcTimestamp,
        new Error("unreadable doc"),
      ),
    );
  }

  setQuarantinedOpIds(opIds: ReadonlySet<string>): void {
    this.skipped = new Set(opIds);
  }

  override async load(options: {
    cursor?: string | null;
    limit?: number;
  }): Promise<LoadOpsResp> {
    const resp = await super.load(options);
    if (!resp.ops.some((op) => op.id === this.badOp.id)) return resp;
    if (!this.skipped.has(this.badOp.id)) {
      throw new this.Decode(
        this.badOp.id,
        this.badOp.hlcTimestamp,
        new Error("unreadable doc"),
      );
    }
    return {
      ops: resp.ops.filter((op) => op.id !== this.badOp.id),
      cursor: resp.cursor,
    };
  }
}

describe("SyncClient poison op quarantine (glass_goals#496)", () => {
  /** Halts on `bad`, which can never be stored, delivered between p1 and p2. */
  async function haltOnPoison() {
    const setup = await setUp();
    const { server, repo, client } = setup;
    const loadsBefore = server.loadCount;
    const p1 = textOp("p1", "g", "one");
    const bad = textOp("bad", "h", "poison");
    const p2 = textOp("p2", "k", "two");
    repo.failOpId = bad.id;
    repo.failuresLeft = Number.POSITIVE_INFINITY;
    server.deliver([p1, bad, p2]);
    await waitFor(() => recovery(client).isSyncHalted === true, "the client to halt");
    // Never quarantines on its own.
    expect(server.loadCount - loadsBefore).toBe(2);
    expect(quarantinedIds(client)).toEqual([]);
    return { ...setup, p1, bad, p2 };
  }

  it("quarantines only the op that keeps failing, on request, and moves on", async () => {
    const { server, repo, store, client, bad, p2 } = await haltOnPoison();

    const record = await quarantine(client).quarantineFailingOpAndResume();
    expect(record?.opId).toBe(bad.id);
    expect(record?.hlcTimestamp).toBe(bad.hlcTimestamp);
    expect(record?.error).toMatch(/disk full/);
    expect(record?.rawOp).toMatchObject({ id: bad.id });
    expect(quarantinedIds(client)).toEqual([bad.id]);
    await store.settled();
    expect(await repo.storedIds()).toEqual(["s0", "p1", "p2"]);
    expect(repo.cursor).toBe(p2.hlcTimestamp);
    expect(recovery(client).syncError).toBeNull();
    expect(recovery(client).isSyncHalted).toBe(false);
    expect(client.getGoals().get("h")?.text).toBeUndefined();

    // The live stream resumes.
    const p3 = textOp("p3", "g", "three");
    server.deliver([p3]);
    await waitFor(() => repo.cursor === p3.hlcTimestamp, "the live stream to resume");
    client.dispose();

    // A restart on the same store stays unblocked and keeps the record.
    const restarted = new SyncClient(server, new CachingLocalStore(repo));
    await restarted.init();
    expect(recovery(restarted).isSyncHalted).toBe(false);
    expect(quarantinedIds(restarted)).toEqual([bad.id]);
    expect((await restarted.loadGoal("g"))?.text).toBe("three");
    expect((await restarted.loadGoal("k"))?.text).toBe("two");
    restarted.dispose();
    expect(unhandled).toEqual([]);
  });

  it("quarantines at most one op when every op fails, then halts again", async () => {
    const { server, repo, client, seedCursor } = await setUp();
    const p1 = textOp("p1", "g", "one");
    const p2 = textOp("p2", "h", "two");
    const p3 = textOp("p3", "k", "three");
    repo.failAll = true;
    server.deliver([p1, p2, p3]);
    await waitFor(() => recovery(client).isSyncHalted === true, "the client to halt");
    expect(repo.cursor).toBe(seedCursor);

    const record = await quarantine(client).quarantineFailingOpAndResume();
    expect(record?.opId).toBe(p1.id);
    expect(quarantinedIds(client)).toEqual([p1.id]);
    expect(recovery(client).isSyncHalted).toBe(true);
    expect(String(recovery(client).syncError)).toMatch(/disk full/);
    expect(await repo.storedIds()).toEqual(["s0"]);
    // Past the quarantined op only.
    expect(repo.cursor).toBe(p1.hlcTimestamp);

    client.dispose();
    expect(unhandled).toEqual([]);
  });

  it("replays a quarantined op after clearQuarantinedOps once it can be stored", async () => {
    const { repo, store, client, bad, p2 } = await haltOnPoison();
    expect((await quarantine(client).quarantineFailingOpAndResume())?.opId).toBe(bad.id);

    repo.failuresLeft = 0;
    await quarantine(client).clearQuarantinedOps();
    expect(quarantinedIds(client)).toEqual([]);
    await client.sync();
    await store.settled();
    expect(await repo.storedIds()).toEqual(["s0", "p1", "bad", "p2"]);
    expect(repo.cursor).toBe(p2.hlcTimestamp);
    client.dispose();

    expect(await offlineTexts(repo, ["g", "h", "k"])).toEqual({
      g: "one",
      h: "poison",
      k: "two",
    });
    expect(unhandled).toEqual([]);
  });

  it("quarantines an op the server cannot decode", async () => {
    const Decode = (persistence as unknown as Record<string, unknown>)
      .OpDecodeException as OpDecodeCtor | undefined;
    expect(Decode, "OpDecodeException is exported").toBeDefined();

    const s0 = textOp("s0", "g", "zero");
    const p1 = textOp("p1", "g", "one");
    const bad = textOp("bad", "h", "unreadable");
    const p2 = textOp("p2", "k", "two");
    const server = new DecodingServer([s0, p1, p2], bad, Decode!);
    const repo = new FaultyRepository();
    const store = new CachingLocalStore(repo);
    const errors: unknown[] = [];
    const client = new SyncClient(server, store, {
      onError: (error) => errors.push(error),
    });
    await client.init();
    await waitFor(() => recovery(client).isSyncHalted === true, "the client to halt");
    // The first pull and two re-fetches, then nothing.
    expect(server.loadCount).toBe(3);
    expect(recovery(client).syncError).toBeInstanceOf(Decode!);
    expect(quarantinedIds(client)).toEqual([]);

    const record = await quarantine(client).quarantineFailingOpAndResume();
    expect(record?.opId).toBe(bad.id);
    expect(record?.hlcTimestamp).toBe(bad.hlcTimestamp);
    expect(server.skipped).toEqual(new Set([bad.id]));
    await store.settled();
    expect(await repo.storedIds()).toEqual(["s0", "p1", "p2"]);
    expect(repo.cursor).toBe(p2.hlcTimestamp);
    expect(recovery(client).isSyncHalted).toBe(false);
    expect(recovery(client).syncError).toBeNull();
    client.dispose();

    // A restart tells the server what to skip before it pulls.
    server.skipped = new Set();
    const restarted = new SyncClient(server, new CachingLocalStore(repo));
    await restarted.init();
    expect(server.skipped).toEqual(new Set([bad.id]));
    expect(recovery(restarted).isSyncHalted).toBe(false);
    expect(quarantinedIds(restarted)).toEqual([bad.id]);
    restarted.dispose();
    expect(unhandled).toEqual([]);
  });

  it("drops a quarantined op's goal from the goal indexes", async () => {
    const { server, repo, store, client, bad } = await haltOnPoison();
    // The poison op created a root goal named "poison" in memory.
    expect(client.getRootGoalIds()).toContain("h");
    expect(client.searchGoalsByName("poison")).toEqual(["h"]);

    expect((await quarantine(client).quarantineFailingOpAndResume())?.opId).toBe(
      bad.id,
    );
    await store.settled();
    expect(store.getIndexGoalIds("rootGoals").has("h")).toBe(false);
    expect(client.getRootGoalIds()).not.toContain("h");
    expect(client.getRootGoalIds()).toContain("k");
    expect(client.searchGoalsByName("poison")).toEqual([]);
    expect(client.searchGoalsByName("two")).toEqual(["k"]);
    client.dispose();

    // A restart on the same store does not bring them back.
    const restarted = new SyncClient(server, new CachingLocalStore(repo));
    await restarted.init();
    expect(restarted.getRootGoalIds()).not.toContain("h");
    expect(restarted.searchGoalsByName("poison")).toEqual([]);
    expect(restarted.searchGoalsByName("two")).toEqual(["k"]);
    restarted.dispose();
    expect(unhandled).toEqual([]);
  });

  async function decodeCtor(): Promise<OpDecodeCtor> {
    const Decode = (persistence as unknown as Record<string, unknown>)
      .OpDecodeException as OpDecodeCtor | undefined;
    expect(Decode, "OpDecodeException is exported").toBeDefined();
    return Decode!;
  }

  /** A client synced to s0 and p1 whose server cannot decode `bad` later. */
  async function liveDecodingSetUp() {
    const Decode = await decodeCtor();
    const s0 = textOp("s0", "g", "zero");
    const p1 = textOp("p1", "g", "one");
    const bad = textOp("bad", "h", "unreadable");
    const server = new DecodingServer([s0, p1], bad, Decode, { live: true });
    const repo = new FaultyRepository();
    const store = new CachingLocalStore(repo);
    const errors: unknown[] = [];
    const client = new SyncClient(server, store, {
      onError: (error) => errors.push(error),
    });
    await client.init();
    await store.settled();
    expect(repo.cursor).toBe(p1.hlcTimestamp);
    expect(server.loadCount).toBe(1);
    return { Decode, server, repo, store, client, errors, p1, bad };
  }

  it("recovers from an op the live stream cannot decode", async () => {
    const { Decode, server, repo, store, client, errors, p1, bad } =
      await liveDecodingSetUp();
    const p2 = textOp("p2", "k", "two");

    server.breakStream([p2]);
    // Two re-fetches from the cursor, then a halt the user can act on.
    await waitFor(() => recovery(client).isSyncHalted === true, "the client to halt");
    expect(server.loadCount).toBe(3);
    expect(recovery(client).syncError).toBeInstanceOf(Decode);
    expect(errors).toContainEqual(expect.any(Decode));
    expect(repo.cursor).toBe(p1.hlcTimestamp);

    const record = await quarantine(client).quarantineFailingOpAndResume();
    expect(record?.opId).toBe(bad.id);
    await store.settled();
    expect(await repo.storedIds()).toEqual(["s0", "p1", "p2"]);
    expect(repo.cursor).toBe(p2.hlcTimestamp);
    expect(recovery(client).isSyncHalted).toBe(false);
    expect(client.getGoals().get("k")?.text).toBe("two");
    client.dispose();
    expect(unhandled).toEqual([]);
  });

  it("moves the cursor past an undecodable last op, and back on clear", async () => {
    const { server, repo, store, client, p1, bad } = await liveDecodingSetUp();

    server.breakStream();
    await waitFor(() => recovery(client).isSyncHalted === true, "the client to halt");
    const record = await quarantine(client).quarantineFailingOpAndResume();
    expect(record?.opId).toBe(bad.id);
    expect(record?.resumeCursor).toBe(p1.hlcTimestamp);
    await store.settled();
    // Nothing after the bad op is stored, yet the cursor moves past it.
    expect(await repo.storedIds()).toEqual(["s0", "p1"]);
    expect(repo.cursor).toBe(bad.hlcTimestamp);
    expect(recovery(client).isSyncHalted).toBe(false);

    await quarantine(client).clearQuarantinedOps();
    expect(quarantinedIds(client)).toEqual([]);
    expect(repo.cursor).toBe(p1.hlcTimestamp);
    client.dispose();
    expect(unhandled).toEqual([]);
  });
});

describe("SyncClient echo acknowledgement (glass_goals#496)", () => {
  it("keeps an echoed own op unsynced and acked until its batch is stored", async () => {
    const { server, repo, store, client } = await setUp();
    await client.modifyGoal({ id: "m", text: "mine" });
    // Pushed: the server holds it, and it stays unsynced and acked until the
    // echo is stored.
    const [echo] = store.getUnsyncedOps();
    expect(echo?.id).toBeDefined();
    expect(store.getAckedOpIds()).toEqual(new Set([echo.id]));

    // A later server op moves the cursor past the echo before it arrives.
    const echoHlc = HLC.unpack(echo.hlcTimestamp);
    const later: DeltaOp = {
      id: "later",
      hlcTimestamp: new HLC(echoHlc.timestamp + 1000, 0, "server").pack(),
      version: 6,
      type: "delta",
      delta: { id: "g", text: "later" },
    };
    server.deliver([later]);
    await waitFor(() => repo.cursor === later.hlcTimestamp, "the later op to be stored");
    await store.settled();

    // The echo fails to store once; the re-fetch waits on the server.
    repo.failOpId = echo.id;
    repo.failuresLeft = 1;
    let release!: () => void;
    server.loadGate = new Promise((resolve) => (release = resolve));
    const loadsBefore = server.loadCount;
    server.publish([echo]);
    await waitFor(() => server.loadCount > loadsBefore, "a re-fetch to start");
    expect(repo.failures).toBe(1);
    expect(await repo.storedIds()).not.toContain(echo.id);
    expect(store.getUnsyncedOps().map((op) => op.id)).toEqual([echo.id]);
    expect(store.getAckedOpIds()).toEqual(new Set([echo.id]));

    // The re-fetch starts before the echo, stores it, and only then clears it.
    release();
    await waitFor(() => recovery(client).isRecoveringSync === false, "recovery to end");
    await store.settled();
    expect(recovery(client).isSyncHalted).toBe(false);
    expect(await repo.storedIds()).toContain(echo.id);
    expect(store.getUnsyncedOps()).toEqual([]);
    expect(store.getAckedOpIds()).toEqual(new Set());
    expect(repo.cursor).toBe(later.hlcTimestamp);
    client.dispose();

    expect(await offlineTexts(repo, ["m", "g"])).toEqual({ m: "mine", g: "later" });
    expect(unhandled).toEqual([]);
  });
});
