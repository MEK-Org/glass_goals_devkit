import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { AnyOp } from "@thkp-eng/goals-types";
import { CachingLocalStore, MemoryLocalStore } from "./local-store";
import { MemoryPersistenceService } from "./persistence";
import { SyncClient } from "./sync-client";
import { MemorySyncRepository } from "./sync-repository";

// Pulled ops are saved on the device before memory changes, so a goal read
// from the device can never be behind what memory already shows. The Dart
// suite (goals_core/test/sync/sync_client_store_first_test.dart) covers the
// same cases against the Dart SyncClient.

/** A server that keeps every saved op. */
class Server extends MemoryPersistenceService {
  override async save(ops: Iterable<AnyOp>): Promise<void> {
    await super.save([...this.ops, ...ops]);
  }
}

/** A device store whose writes can be held, as when saving is slow. */
class Device extends MemorySyncRepository {
  readonly storedOpIds = new Set<string>();
  private held: Promise<void> | null = null;
  private open: (() => void) | null = null;

  holdWrites(): void {
    this.held = new Promise((resolve) => (this.open = resolve));
  }

  releaseWrites(): void {
    this.open?.();
    this.held = null;
    this.open = null;
  }

  /** The tab went away: writes still waiting never happen. */
  dropHeldWrites(): void {
    this.held = null;
    this.open = null;
  }

  override async storeSyncedOps(ops: Iterable<AnyOp>): Promise<void> {
    const batch = [...ops];
    if (this.held != null) await this.held;
    await super.storeSyncedOps(batch);
    for (const op of batch) this.storedOpIds.add(op.id);
  }
}

const wait = (ms = 100) => new Promise((resolve) => setTimeout(resolve, ms));

describe("pulled ops are stored before memory changes", () => {
  let server: Server;
  let laptop: SyncClient;
  let device: Device;
  let phone: SyncClient | null = null;

  async function openPhone(): Promise<SyncClient> {
    const store = new CachingLocalStore(device);
    await store.init();
    const client = (phone = new SyncClient(server, store));
    await client.init();
    return client;
  }

  const shown = (client: SyncClient) =>
    client.stateSubject.value.get("milk")?.text;

  beforeEach(async () => {
    server = new Server();
    device = new Device();
    laptop = new SyncClient(server, new MemoryLocalStore());
    await laptop.init();
    await laptop.modifyGoal({ id: "milk", text: "Milk" });
    await laptop.sync();
  });

  afterEach(() => {
    device.releaseWrites();
    phone?.dispose();
    phone = null;
    laptop.dispose();
  });

  it("a pulled edit is on the device by the time it is shown", async () => {
    const client = await openPhone();
    await client.loadGoal("milk");
    await client.sync();

    let storedWhenShown: Set<string> | null = null;
    const unsubscribe = client.subscribe((state) => {
      if (state.get("milk")?.text === "Oat milk") {
        storedWhenShown ??= new Set(device.storedOpIds);
      }
    });

    device.holdWrites();
    await laptop.modifyGoal({ id: "milk", text: "Oat milk" });
    await laptop.sync();
    await wait();
    const rename = server.ops[server.ops.length - 1];

    // The device has not saved the edit yet, so memory does not show it.
    expect(device.storedOpIds.has(rename.id)).toBe(false);
    expect(shown(client)).toBe("Milk");

    device.releaseWrites();
    await wait();

    expect(shown(client)).toBe("Oat milk");
    expect(storedWhenShown).not.toBeNull();
    expect(storedWhenShown!.has(rename.id)).toBe(true);
    unsubscribe();
  });

  it("a tab closed before a pulled edit was saved pulls it again", async () => {
    let client = await openPhone();
    await client.loadGoal("milk");
    await client.sync();

    device.holdWrites();
    await laptop.modifyGoal({ id: "milk", text: "Oat milk" });
    await laptop.sync();
    await wait();
    client.dispose();

    // The held write is lost with the tab.
    device.dropHeldWrites();
    client = await openPhone();
    await client.loadGoal("milk");
    await wait();

    expect(shown(client)).toBe("Oat milk");
  });
});
