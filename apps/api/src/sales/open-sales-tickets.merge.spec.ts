import {
  mergeOpenTicketDocuments,
  resolveOpenTicketActiveId,
  TOMBSTONE_RETENTION_MS,
} from "./open-sales-tickets.merge";

const ticket = (
  id: string,
  options: {
    updatedAt?: string;
    createdAt?: string;
    deletedAt?: string;
    items?: unknown[];
    client?: string;
  } = {},
) => ({
  id,
  title: `Ticket ${id}`,
  createdAt: options.createdAt ?? "2026-12-01T10:00:00.000Z",
  updatedAt: options.updatedAt,
  deletedAt: options.deletedAt,
  items: options.items ?? [{ productId: "p-1", qty: 1 }],
  selectedClientName: options.client ?? "Sin cliente",
});

describe("mergeOpenTicketDocuments", () => {
  it("keeps tickets that only exist on the server instead of overwriting the list", () => {
    const existing = [ticket("a"), ticket("b"), ticket("c")];
    const incoming = [ticket("a")];
    const merged = mergeOpenTicketDocuments(existing, incoming);
    expect(merged.map((row) => row.id).sort()).toEqual(["a", "b", "c"]);
  });

  it("adds new local tickets to the server list", () => {
    const merged = mergeOpenTicketDocuments(
      [ticket("server")],
      [ticket("local")],
    );
    expect(merged.map((row) => row.id).sort()).toEqual(["local", "server"]);
  });

  it("keeps the newest version of a ticket edited on two devices", () => {
    const current = ticket("a", { updatedAt: "2026-12-07T10:00:00.000Z" });
    const newer = ticket("a", {
      updatedAt: "2026-12-07T10:05:00.000Z",
      items: [{ productId: "p-1", qty: 9 }],
    });
    const merged = mergeOpenTicketDocuments([current], [newer]);
    expect(merged).toHaveLength(1);
    expect((merged[0].items as unknown[]).length).toBe(1);
    expect(merged[0].updatedAt).toBe("2026-12-07T10:05:00.000Z");
  });

  it("does not let an older copy win over a newer local edit", () => {
    const older = ticket("a", { updatedAt: "2026-12-07T10:00:00.000Z" });
    const newer = ticket("a", {
      updatedAt: "2026-12-07T10:10:00.000Z",
      items: [{ productId: "p-1", qty: 2 }],
    });
    const merged = mergeOpenTicketDocuments([newer], [older]);
    expect(merged[0].updatedAt).toBe("2026-12-07T10:10:00.000Z");
  });

  it("propagates a deletion without resurrecting the ticket", () => {
    const active = ticket("a", { updatedAt: "2026-12-07T10:00:00.000Z" });
    const tombstone = ticket("a", {
      deletedAt: "2026-12-07T10:01:00.000Z",
      updatedAt: "2026-12-07T10:01:00.000Z",
    });
    const server = mergeOpenTicketDocuments([active], [tombstone]);
    expect(server).toHaveLength(1);
    expect(server[0].deletedAt).toBe("2026-12-07T10:01:00.000Z");

    // Otro equipo que aún tiene la versión activa no la resucita.
    const other = mergeOpenTicketDocuments(server, [active]);
    expect(other[0].deletedAt).toBe("2026-12-07T10:01:00.000Z");
  });

  it("resurrects a ticket when a newer edit happens after the deletion", () => {
    const tombstone = ticket("a", {
      deletedAt: "2026-12-07T10:00:00.000Z",
      updatedAt: "2026-12-07T10:00:00.000Z",
    });
    const edited = ticket("a", {
      updatedAt: "2026-12-07T10:05:00.000Z",
      items: [{ productId: "p-2", qty: 3 }],
    });
    const merged = mergeOpenTicketDocuments([tombstone], [edited]);
    expect(merged[0].deletedAt).toBeUndefined();
    expect(merged[0].updatedAt).toBe("2026-12-07T10:05:00.000Z");
  });

  it("prefers the copy with real content when legacy tickets have no updatedAt", () => {
    const empty = { ...ticket("a"), items: [], selectedClientName: "Sin cliente", updatedAt: undefined };
    const full = ticket("a", { client: "Cliente real" });
    expect(mergeOpenTicketDocuments([empty], [full])[0].selectedClientName).toBe("Cliente real");
    expect(mergeOpenTicketDocuments([full], [empty])[0].selectedClientName).toBe("Cliente real");
  });

  it("prunes tombstones older than the retention window", () => {
    const old = new Date(Date.now() - TOMBSTONE_RETENTION_MS - 1000).toISOString();
    const recent = new Date(Date.now() - 1000).toISOString();
    const merged = mergeOpenTicketDocuments(
      [ticket("old", { deletedAt: old, updatedAt: old }), ticket("recent", { deletedAt: recent, updatedAt: recent })],
      [],
    );
    expect(merged.map((row) => row.id)).toEqual(["recent"]);
  });

  it("ignores rows without a usable id", () => {
    const merged = mergeOpenTicketDocuments([{ title: "sin id" }], [ticket("a")]);
    expect(merged.map((row) => row.id)).toEqual(["a"]);
  });

  it("drops empty device tickets so they do not inflate the shared list", () => {
    const pristine = {
      id: "empty-device",
      title: "Ticket 1",
      items: [],
      selectedClientName: "Sin cliente",
      createdAt: "2026-12-07T09:00:00.000Z",
    };
    const merged = mergeOpenTicketDocuments([pristine], [ticket("real")]);
    expect(merged.map((row) => row.id)).toEqual(["real"]);
  });

  it("keeps a ticket with a selected client even without items", () => {
    const withClient = {
      id: "client-only",
      title: "Ticket 2",
      items: [],
      selectedClientId: "client-1",
      selectedClientName: "Cliente real",
      createdAt: "2026-12-07T09:00:00.000Z",
    };
    const merged = mergeOpenTicketDocuments([], [withClient]);
    expect(merged.map((row) => row.id)).toEqual(["client-only"]);
  });
});

describe("resolveOpenTicketActiveId", () => {
  const tickets = [ticket("a"), ticket("b"), ticket("gone", { deletedAt: "2026-12-07T10:00:00.000Z" })];

  it("keeps the preferred ticket when it is still active", () => {
    expect(resolveOpenTicketActiveId("b", tickets)).toBe("b");
  });

  it("falls back when the preferred ticket was deleted", () => {
    expect(resolveOpenTicketActiveId("gone", tickets)).toBe("a");
  });

  it("returns null when every ticket is a tombstone", () => {
    expect(
      resolveOpenTicketActiveId(
        "gone",
        [ticket("gone", { deletedAt: "2026-12-07T10:00:00.000Z" })],
      ),
    ).toBeNull();
  });
});
