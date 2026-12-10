import { OpenSalesTicketsService } from "./open-sales-tickets.service";

const COMPANY_ID = "11111111-1111-4111-8111-111111111111";
const USER = {
  id: "22222222-2222-4222-8222-222222222222",
  companyId: COMPANY_ID,
  role: "ADMIN",
  email: "fixture@fullpos.test",
};

const buildService = (existingTickets: unknown[], activeTicketId: string | null, settledIds: string[] = []) => {
  const saved: Array<Record<string, unknown>> = [];
  const tx = {
    $queryRaw: jest.fn().mockResolvedValue([]),
    sale: { findMany: jest.fn().mockResolvedValue(settledIds.map(posTicketId =>
      ({ posTicketId, createdAt: new Date("2026-12-10T12:00:00Z") }))) },
    openSalesTicketState: {
      findUnique: jest.fn().mockResolvedValue(
        existingTickets.length
          ? { tickets: existingTickets, activeTicketId }
          : null,
      ),
      upsert: jest.fn().mockImplementation(({ create, update }) => {
        const data = existingTickets.length ? update : create;
        saved.push(data);
        return Promise.resolve({
          activeTicketId: data.activeTicketId,
          updatedByUserId: data.updatedByUserId,
          updatedAt: new Date("2026-12-07T12:00:00.000Z"),
        });
      }),
    },
  };
  const prisma = { $transaction: (fn: (client: typeof tx) => unknown) => fn(tx) };
  return {
    service: new OpenSalesTicketsService(prisma as never),
    saved,
  };
};

describe("OpenSalesTicketsService.mergeState", () => {
  it("does not trust a client flag claiming that an unpaid ticket was settled", async () => {
    const { service } = buildService([], null);
    const result = await service.mergeState(USER as never, { tickets: [
      { id: "unpaid", items: [{ qty: 1 }], closedBySale: true },
    ] });
    expect(result.tickets[0].closedBySale).toBeUndefined();
    expect(result.tickets[0].deletedAt).toBeUndefined();
  });
  it("uses the database settlement even when an old client sends a future edit", async () => {
    const { service } = buildService([], null, ["paid"]);
    const result = await service.mergeState(USER as never, { tickets: [
      { id: "paid", updatedAt: "2099-01-01T00:00:00Z", items: [{ qty: 1 }] },
    ] });
    expect(result.tickets[0]).toMatchObject({ id: "paid", closedBySale: true,
      deletedAt: "2026-12-10T12:00:00.000Z" });
    expect(result.activeId).toBeNull();
  });
  it("preserves server tickets when a legacy PUT sends an empty snapshot", async () => {
    const { service, saved } = buildService([
      { id: "server", items: [{ qty: 1 }], updatedAt: "2026-12-07T10:00:00Z" },
    ], "server");
    await service.replaceState(USER as never, { tickets: [], activeId: null });
    expect((saved[0].tickets as Array<{ id: string }>).map(t => t.id)).toEqual(["server"]);
  });

  it("does not resurrect a deleted ticket through an older app's PUT", async () => {
    const { service, saved } = buildService([
      { id: "deleted", deletedAt: "2026-12-09T10:00:00Z", updatedAt: "2026-12-09T10:00:00Z" },
    ], null);
    await service.replaceState(USER as never, {
      tickets: [{ id: "deleted", createdAt: "2026-12-07T10:00:00Z", items: [{ qty: 1 }] }],
    });
    expect((saved[0].tickets as Array<Record<string, unknown>>)[0].deletedAt).toBe("2026-12-09T10:00:00Z");
  });

  it("merges with the stored list instead of replacing it", async () => {
    const { service, saved } = buildService(
      [
        {
          id: "server-ticket",
          title: "Ticket servidor",
          items: [{ productId: "p-1", qty: 1 }],
          selectedClientName: "Sin cliente",
          createdAt: "2026-12-07T09:00:00.000Z",
          updatedAt: "2026-12-07T09:00:00.000Z",
        },
      ],
      "server-ticket",
    );

    const result = await service.mergeState(USER as never, {
      activeId: "local-ticket",
      tickets: [
        {
          id: "local-ticket",
          title: "Ticket local",
          items: [{ productId: "p-2", qty: 2 }],
          selectedClientName: "Sin cliente",
          createdAt: "2026-12-07T09:30:00.000Z",
          updatedAt: "2026-12-07T09:30:00.000Z",
        },
      ],
    });

    const ids = (saved[0].tickets as Array<{ id: string }>)
      .map((ticket) => ticket.id)
      .sort();
    expect(ids).toEqual(["local-ticket", "server-ticket"]);
    expect(result.activeId).toBe("local-ticket");
  });

  it("keeps the newest version of a ticket edited on two devices", async () => {
    const { service, saved } = buildService(
      [
        {
          id: "shared",
          title: "Compartido",
          items: [{ productId: "p-1", qty: 1 }],
          selectedClientName: "Sin cliente",
          createdAt: "2026-12-07T09:00:00.000Z",
          updatedAt: "2026-12-07T10:00:00.000Z",
          note: "servidor",
        },
      ],
      "shared",
    );

    await service.mergeState(USER as never, {
      activeId: "shared",
      tickets: [
        {
          id: "shared",
          title: "Compartido",
          items: [{ productId: "p-1", qty: 4 }],
          selectedClientName: "Sin cliente",
          createdAt: "2026-12-07T09:00:00.000Z",
          updatedAt: "2026-12-07T10:05:00.000Z",
          note: "local",
        },
      ],
    });

    const merged = saved[0].tickets as Array<Record<string, unknown>>;
    expect(merged).toHaveLength(1);
    expect(merged[0].note).toBe("local");
  });

  it("does not resurrect a ticket deleted on another device", async () => {
    const { service, saved } = buildService(
      [
        {
          id: "gone",
          title: "Borrado",
          items: [],
          deletedAt: "2026-12-07T10:00:00.000Z",
          updatedAt: "2026-12-07T10:00:00.000Z",
        },
      ],
      null,
    );

    const result = await service.mergeState(USER as never, {
      activeId: "gone",
      tickets: [
        {
          id: "gone",
          title: "Borrado",
          items: [{ productId: "p-1", qty: 1 }],
          selectedClientName: "Sin cliente",
          createdAt: "2026-12-07T09:00:00.000Z",
          updatedAt: "2026-12-07T09:30:00.000Z",
        },
      ],
    });

    const merged = saved[0].tickets as Array<Record<string, unknown>>;
    expect(merged[0].deletedAt).toBe("2026-12-07T10:00:00.000Z");
    expect(result.activeId).toBeNull();
  });

  it("sanitizes a ticket without timestamps before merging", async () => {
    const { service, saved } = buildService([], null);

    await service.mergeState(USER as never, {
      activeId: "manual",
      tickets: [
        {
          id: "manual",
          title: "Manual",
          items: [{ productId: "p-1", qty: 1 }],
        },
      ],
    });

    const stored = (saved[0].tickets as Array<Record<string, unknown>>)[0];
    expect(stored.companyId).toBe(COMPANY_ID);
    expect(typeof stored.updatedAt).toBe("string");
    expect(stored.deletedAt).toBeUndefined();
  });

  it("rewrites a companyId injected in the payload with the authenticated company", async () => {
    const { service, saved } = buildService([], null);

    await service.mergeState(USER as never, {
      activeId: "manual",
      tickets: [
        {
          id: "manual",
          companyId: "99999999-9999-4999-8999-999999999999",
          title: "Manual",
          items: [{ productId: "p-1", qty: 1 }],
        },
      ],
    });

    const stored = (saved[0].tickets as Array<Record<string, unknown>>)[0];
    expect(stored.companyId).toBe(COMPANY_ID);
  });

  it("ignores stored rows that belong to another company", async () => {
    const { service, saved } = buildService(
      [
        {
          id: "own",
          companyId: COMPANY_ID,
          items: [{ productId: "p-1", qty: 1 }],
          updatedAt: "2026-12-07T09:00:00.000Z",
        },
        {
          id: "foreign",
          companyId: "99999999-9999-4999-8999-999999999999",
          items: [{ productId: "p-2", qty: 1 }],
          updatedAt: "2026-12-07T09:00:00.000Z",
        },
      ],
      "own",
    );

    await service.mergeState(USER as never, { activeId: "own", tickets: [] });

    const merged = saved[0].tickets as Array<{ id: string }>;
    expect(merged.map((ticket) => ticket.id)).toEqual(["own"]);
  });
});
