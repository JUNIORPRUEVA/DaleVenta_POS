import {
  ConflictException,
  NotFoundException,
} from "@nestjs/common";
import { Prisma } from "@prisma/client";
import { currentBusinessDay } from "../common/utils/business-time.util";
import { CashService } from "./cash.service";

/**
 * Pruebas del invariante multi-dispositivo del turno de caja:
 *  - UN solo turno abierto por (usuario + empresa).
 *  - Doble apertura concurrente: el reintento SERIALIZABLE devuelve el turno
 *    existente en lugar de crear un segundo.
 *  - Doble cierre / cerrar un turno ya cerrado: respuesta controlada, nunca
 *    duplica movimientos ni rompe saldo.
 * La fuente de verdad es la base de datos; la empresa sale del JWT
 * (requireTenant), nunca del payload del cliente.
 */
describe("CashService multi-device consistency", () => {
  const user = {
    id: "user-a",
    role: "ADMIN",
    companyId: "11111111-1111-1111-1111-111111111111",
  };

  const existingSession = {
    id: "1111aaaa-1111-4111-8111-111111111111",
    openedByUserId: user.id,
    cashboxDailyId: null,
    openedAt: new Date(Date.now() - 60 * 60 * 1000),
    status: "OPEN",
    userName: "Cajero",
    businessDate: currentBusinessDay(),
    note: null,
  };

  function buildEmptyTx() {
    return {
      cashSession: {
        findFirst: jest.fn(),
        create: jest.fn(),
        updateMany: jest.fn(),
        findFirstOrThrow: jest.fn(),
      },
      cashboxDaily: {
        findFirst: jest.fn(),
        create: jest.fn(),
        update: jest.fn(),
      },
    };
  }

  function buildHarness(
    overrides: {
      tx?: ReturnType<typeof buildEmptyTx> & {
        cashSession?: Record<string, unknown>;
        cashboxDaily?: Record<string, unknown>;
      };
      transaction?: unknown;
      prisma?: Record<string, unknown>;
    } = {},
  ) {
    const tx = overrides.tx ?? buildEmptyTx();
    const prisma = {
      user: {
        findUnique: jest
          .fn()
          .mockResolvedValue({ nombreCompleto: "Cajero", email: "c@x.com", blocked: false }),
      },
      cashSession: {
        findFirst: jest.fn(),
        findMany: jest.fn().mockResolvedValue([]),
        count: jest.fn().mockResolvedValue(0),
        aggregate: jest
          .fn()
          .mockResolvedValue({
            _count: { _all: 0 },
            _sum: { closingAmount: 0, initialAmount: 0 },
          }),
      },
      cashboxDaily: { findFirst: jest.fn(), create: jest.fn(), update: jest.fn(), updateMany: jest.fn() },
      cashMovement: { create: jest.fn(), findMany: jest.fn().mockResolvedValue([]) },
      sale: { findMany: jest.fn().mockResolvedValue([]) },
      saleCreditPayment: { findMany: jest.fn().mockResolvedValue([]) },
      $transaction:
        overrides.transaction ??
        jest.fn((callback: (t: unknown) => unknown) => callback({ ...tx })),
      ...(overrides.prisma ?? {}),
    };
    const realtime = { emitCompany: jest.fn() };
    const service = new CashService(prisma as never, realtime as never);
    return { prisma, realtime, service };
  }

  it("abrir turno con uno ya abierto devuelve el existente y NO crea otro", async () => {
    const tx = buildEmptyTx();
    (tx.cashSession.findFirst as jest.Mock).mockResolvedValue(existingSession);
    const { service, realtime } = buildHarness({ tx });

    const result = await service.startSession(user, { openingAmount: 1000 });

    expect(result.shiftId).toBe("1111aaaa-1111-4111-8111-111111111111");
    expect(tx.cashSession.create).not.toHaveBeenCalled();
    expect(tx.cashboxDaily.create).not.toHaveBeenCalled();
    expect(realtime.emitCompany).toHaveBeenCalledWith(
      user.companyId,
      "cash.event",
      expect.objectContaining({ type: "cash.session.opened" }),
    );
  });

  it("abrir turno no reutiliza un turno legacy ambiguo como turno actual", async () => {
    const legacyOpen = {
      ...existingSession,
      id: "6666aaaa-6666-4666-8666-666666666666",
      openedAt: new Date("2026-09-17T02:31:17.443Z"),
      businessDate: "2026-09-16",
    };
    const operativeOpen = {
      id: "7777aaaa-7777-4777-8777-777777777777",
      openedByUserId: "user-b",
      openedAt: new Date("2026-10-08T13:42:33.109Z"),
    };
    const tx = buildEmptyTx();
    (tx.cashSession.findFirst as jest.Mock)
      .mockResolvedValueOnce(legacyOpen)
      .mockResolvedValueOnce(operativeOpen);
    const { service } = buildHarness({ tx });

    await expect(
      service.startSession(user, { openingAmount: 1000 }),
    ).rejects.toBeInstanceOf(ConflictException);
    expect(tx.cashSession.create).not.toHaveBeenCalled();
    expect(tx.cashboxDaily.create).not.toHaveBeenCalled();
  });

  it("doble apertura concurrente: conflicto P2034 se reintenta y devuelve el existente", async () => {
    let attempts = 0;
    const transaction = jest.fn((callback: (t: unknown) => unknown) => {
      attempts += 1;
      if (attempts === 1) {
        // Segundo dispositivo compite en el mismo instante: la transacción
        // SERIALIZABLE aborta (P2034) en lugar de crear un segundo turno.
        throw new Prisma.PrismaClientKnownRequestError("write conflict", {
          code: "P2034",
          clientVersion: "5.22.0",
          meta: {},
        });
      }
      const tx = buildEmptyTx();
      (tx.cashSession.findFirst as jest.Mock).mockResolvedValue(existingSession);
      return callback({ ...tx });
    });
    const { service } = buildHarness({ transaction });

    const result = await service.startSession(user, { openingAmount: 1000 });

    expect(attempts).toBe(2);
    expect(result.shiftId).toBe("1111aaaa-1111-4111-8111-111111111111");
  });

  it("abrir turno sin turno previo crea cashbox + cashSession", async () => {
    const tx = buildEmptyTx();
    (tx.cashSession.findFirst as jest.Mock).mockResolvedValue(null);
    (tx.cashboxDaily.findFirst as jest.Mock).mockResolvedValue(null);
    (tx.cashboxDaily.create as jest.Mock).mockResolvedValue({
      id: "cashbox-1",
      companyId: user.companyId,
      businessDate: "2026-08-22",
    });
    (tx.cashSession.create as jest.Mock).mockResolvedValue({
      ...existingSession,
      id: "shift-2",
    });
    const { service } = buildHarness({ tx });

    const result = await service.startSession(user, { openingAmount: 1000 });

    expect(result.shiftId).toBe("shift-2");
    expect(tx.cashboxDaily.create).toHaveBeenCalledTimes(1);
    expect(tx.cashSession.create).toHaveBeenCalledTimes(1);
  });

  it("cerrar un turno que ya no existe lanza NotFound controlado (no 500)", async () => {
    const { prisma, service } = buildHarness();
    // resolveCloseTargetById: la sesión identificada no existe.
    (prisma.cashSession.findFirst as jest.Mock).mockResolvedValue(null);

    await expect(
      service.closeSession(user, {
        sessionId: "1111aaaa-1111-4111-8111-111111111111",
        closingAmount: 1000,
      }),
    ).rejects.toBeInstanceOf(NotFoundException);
  });

  it("cerrar un turno ya cerrado lanza Conflict y no duplica el cierre", async () => {
    const tx = buildEmptyTx();
    (tx.cashSession.findFirst as jest.Mock).mockResolvedValue(existingSession);
    // updateMany con count 0: el turno ya no estaba OPEN (otro dispositivo lo cerró).
    (tx.cashSession.updateMany as jest.Mock).mockResolvedValue({ count: 0 });

    const prismaExtra = {
      cashSession: { findFirst: jest.fn().mockResolvedValue(existingSession) },
    };
    const { service } = buildHarness({ tx, prisma: prismaExtra });

    await expect(
      service.closeSession(user, {
        sessionId: "1111aaaa-1111-4111-8111-111111111111",
        closingAmount: 1000,
      }),
    ).rejects.toBeInstanceOf(ConflictException);
  });

  it("requiere empresa del JWT (tenant) para toda operación", async () => {
    const { service } = buildHarness();
    await expect(
      service.startSession({ id: "user-a", role: "ADMIN", companyId: "  " }, {
        openingAmount: 1000,
      }),
    ).rejects.toThrow(/sin empresa/i);
  });

  it("devuelve el turno legacy MARCADO como vencido (cerrable) en lugar de 409", async () => {
    const legacyOpen = {
      ...existingSession,
      id: "2222aaaa-2222-4222-8222-222222222222",
      openedAt: new Date("2026-09-17T02:31:17.443Z"),
      businessDate: "2026-09-16",
    };
    const { prisma, service } = buildHarness();
    (prisma.cashboxDaily.findFirst as jest.Mock).mockResolvedValue(null);
    // Sólo el turno propio del usuario: el turno operativo del día pertenece a
    // otro empleado y no entra en la consulta por usuario.
    (prisma.cashSession.findMany as jest.Mock).mockResolvedValue([legacyOpen]);

    const state = await service.gateState(user);

    expect(state.activeSession?.shiftId).toBe(legacyOpen.id);
    expect(state.staleBusinessDate).toBe(true);
    expect(state.requiresClosure).toBe(true);
    expect(state.canOperate).toBe(false);
  });

  it("permite consultar el resumen del turno vencido PROPIO sin mezclar el turno de otro empleado", async () => {
    const legacyOpen = {
      ...existingSession,
      id: "4444aaaa-4444-4444-8444-444444444444",
      openedAt: new Date("2026-09-17T02:31:17.443Z"),
      businessDate: "2026-09-16",
    };
    const operativeOpen = {
      id: "5555aaaa-5555-4555-8555-555555555555",
      openedByUserId: "user-b",
      openedAt: new Date("2026-10-08T13:42:33.109Z"),
    };
    const { prisma, service } = buildHarness();
    (prisma.cashSession.findFirst as jest.Mock)
      .mockResolvedValueOnce(legacyOpen)
      .mockResolvedValueOnce(operativeOpen);

    // Hotfix: las LECTURAS de caja no aplican la ventana operativa (sin esto el
    // cliente 145 no puede cerrar su turno vencido). Sigue sin resumir el turno
    // de otro empleado: se resuelve siempre por el turno del usuario.
    const summary = await service.summary(user);

    expect(summary.sessionId).toBe(legacyOpen.id);
    expect(prisma.cashSession.findFirst).toHaveBeenCalledWith(
      expect.objectContaining({
        where: expect.objectContaining({ openedByUserId: user.id }),
      }),
    );
  });
});
