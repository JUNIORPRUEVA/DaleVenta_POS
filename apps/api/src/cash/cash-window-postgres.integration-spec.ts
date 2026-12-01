import { randomUUID } from "node:crypto";
import { PrismaService } from "../prisma/prisma.service";
import { CashService } from "./cash.service";
import { businessDateOf } from "./cash-operation-window";

const isolated = process.env.CASH_POSTGRES_TEST === "true" ? describe : describe.skip;

isolated("24-hour cash policy on isolated PostgreSQL", () => {
  let db: PrismaService;
  let cash: CashService;

  beforeAll(async () => {
    let target: URL;
    try { target = new URL(process.env.DATABASE_URL ?? ""); }
    catch { throw Error("ISOLATED_CASH_DATABASE_REQUIRED"); }
    if (!["postgres:", "postgresql:"].includes(target.protocol) ||
        target.hostname !== "127.0.0.1" || target.pathname !== "/fullpos_cash24h_test" ||
        target.port === "5432") throw Error("ISOLATED_CASH_DATABASE_REQUIRED");
    db = new PrismaService();
    await db.$connect();
    cash = new CashService(db, { emitCompany: () => {} } as any);
  });
  afterAll(async () => { await db?.$disconnect(); });

  async function tenant(ageHours: number) {
    const companyId = randomUUID();
    const user = { id: randomUUID(), companyId, role: "ADMIN" };
    await db.company.create({ data: { id: companyId, name: "Synthetic cash policy", slug: `cash-${companyId}` } });
    await db.user.create({ data: { id: user.id, companyId, email: `${user.id}@example.test`,
      passwordHash: randomUUID(), nombreCompleto: "Synthetic operator", telefono: "", edad: 18, role: "ADMIN" } });
    const openedAt = new Date(Date.now() - ageHours * 3_600_000);
    const daily = await db.cashboxDaily.create({ data: { companyId,
      businessDate: businessDateOf(openedAt), openedByUserId: user.id, openedAt } });
    const shift = await db.cashSession.create({ data: { companyId, openedByUserId: user.id,
      userName: "Synthetic operator", openedAt, businessDate: businessDateOf(openedAt),
      cashboxDailyId: daily.id, initialAmount: 0 } });
    return { user, shift, companyId, daily };
  }

  it("keeps a 15-hour shift operative, without replacing its identity or opening date", async () => {
    const a = await tenant(15);
    expect(await cash.gateState(a.user)).toMatchObject({ canOperate: true, requiresClosure: false });
    expect((await cash.startSession(a.user, { openingAmount: 0 })).shiftId).toBe(a.shift.id);
    expect((await cash.staleSessions(a.user)).items).toEqual([]);
    const persisted = await db.cashSession.findFirstOrThrow({ where: { id: a.shift.id, companyId: a.companyId } });
    expect(persisted.openedAt).toEqual(a.shift.openedAt);
    expect(persisted.businessDate).toBe(a.shift.businessDate);
    expect(await db.cashSession.count({ where: { companyId: a.companyId } })).toBe(1);
  });

  it("blocks new operations after 24h, keeps manual closing and allows a new shift", async () => {
    const a = await tenant(25);
    const state = await cash.gateState(a.user);
    expect(state).toMatchObject({ canOperate: false, requiresClosure: true });
    expect(state.activeSession?.shiftId).toBe(a.shift.id);
    await expect(cash.requireOpenSession(a.user.id, a.companyId, a.shift.id)).rejects.toThrow();
    // La recepción tardía no invalida una operación ocurrida dentro de la ventana.
    expect((await cash.requireOpenSession(a.user.id, a.companyId, a.shift.id,
      new Date(a.shift.openedAt.getTime() + 10 * 3_600_000))).id).toBe(a.shift.id);
    await expect(cash.startSession(a.user, { openingAmount: 0 })).rejects.toThrow();
    expect((await db.cashSession.findFirstOrThrow({ where: { id: a.shift.id, companyId: a.companyId } })).status).toBe("OPEN");
    const closes = await Promise.allSettled([1, 2].map(() => cash.closeSession(a.user, { sessionId: a.shift.id, closingAmount: 0 })));
    expect(closes.filter((r) => r.status === "fulfilled")).toHaveLength(1);
    expect(closes.filter((r) => r.status === "rejected")).toHaveLength(1);
    expect((await db.cashboxDaily.findFirstOrThrow({ where: { id: a.daily.id, companyId: a.companyId } })).status).toBe("CLOSED");
    const next = await cash.startSession(a.user, { openingAmount: 0, clientSessionId: randomUUID() });
    expect(next.shiftId).not.toBe(a.shift.id);
    expect((await db.cashboxDaily.findFirstOrThrow({ where: { id: a.daily.id, companyId: a.companyId } })).status).toBe("CLOSED");
    expect((await cash.gateState(a.user)).canOperate).toBe(true);
  });

  it("does not expose or operate another company's shift", async () => {
    const a = await tenant(2);
    const b = await tenant(25);
    expect((await cash.staleSessions(a.user)).items).toEqual([]);
    expect((await cash.staleSessions(b.user)).items.map((s) => s.shiftId)).toEqual([b.shift.id]);
    await expect(cash.requireOpenSession(a.user.id, a.companyId, b.shift.id)).rejects.toThrow();
    await expect(cash.closeSession(a.user, { sessionId: b.shift.id, closingAmount: 0 })).rejects.toThrow();
    expect((await cash.gateState(b.user)).activeSession?.shiftId).toBe(b.shift.id);
  });
});
