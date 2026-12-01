import {
  BadRequestException,
  ConflictException,
  Logger,
} from "@nestjs/common";
import { Prisma } from "@prisma/client";
import { LEGACY_UNPAGINATED_LIMIT } from "../common/pagination/page-pagination";
import { SalesService } from "./sales.service";

describe("SalesService tenant isolation", () => {
  const user = {
    id: "user-a",
    role: "ADMIN",
    companyId: "11111111-1111-1111-1111-111111111111",
  };

  function serviceWith(prisma: Record<string, unknown>) {
    prisma = { ecfElectronicDocument: { findMany: jest.fn().mockResolvedValue([]) }, ...prisma };
    return new SalesService(
      prisma as never,
      { get: jest.fn().mockReturnValue("") } as never,
      { emitCompany: jest.fn() } as never,
      {
        getCompanyFiscalSettings: jest.fn().mockResolvedValue({
          taxEnabled: false,
          defaultTaxRate: 0,
          pricesIncludeTax: false,
          ncfEnabled: false,
        }),
        resolvePriceMode: jest.fn().mockReturnValue("NO_TAX"),
        calculatorService: { calculate: jest.fn() },
      } as never,
    );
  }

  let warnSpy: jest.SpyInstance;

  beforeEach(() => {
    warnSpy = jest.spyOn(Logger.prototype, "warn").mockImplementation(() => {});
  });

  afterEach(() => {
    jest.restoreAllMocks();
    delete process.env.FINANCIAL_LEGACY_COMPAT;
  });

  it("projects legacy electronic identity from this tenant's documents without converting ordinary ITBIS sales", async () => {
    const prisma = {
      sale: { findMany: jest.fn().mockResolvedValue([
        { id: "ordinary", kind: "invoice", fiscalVoucherType: null, fiscalTaxEnabled: true, taxAmount: 18, totalSold: 118 },
        { id: "legacy-ecf", kind: "invoice", fiscalVoucherType: null, totalSold: 118 },
        { id: "normal", kind: "invoice", fiscalVoucherType: "NORMAL", totalSold: 118 },
      ]) },
      ecfElectronicDocument: { findMany: jest.fn().mockResolvedValue([{ sourceId: "legacy-ecf" }]) },
    };
    const rows = await serviceWith(prisma).listInvoices(user);
    expect(rows).toEqual(expect.arrayContaining([
      expect.objectContaining({ id: "ordinary", taxAmount: 18, hasElectronicFiscalDocument: false }),
      expect.objectContaining({ id: "legacy-ecf", hasElectronicFiscalDocument: true }),
      expect.objectContaining({ id: "normal", hasElectronicFiscalDocument: false }),
    ]));
    expect(prisma.ecfElectronicDocument.findMany).toHaveBeenCalledWith({ where: {
      companyId: user.companyId, sourceType: "SALE", sourceId: { in: ["ordinary", "legacy-ecf"] }, documentType: { in: ["E31", "E32"] },
    }, select: { sourceId: true } });
  });

  it("rejects clientId from another company when creating a sale", async () => {
    const prisma = {
      sale: { findFirst: jest.fn() },
      client: { findFirst: jest.fn().mockResolvedValue(null) },
    };
    const service = serviceWith(prisma);

    await expect(
      service.create(user as never, {
        customerId: "22222222-2222-4222-8222-222222222222",
        items: [
          {
            productName: "Servicio",
            qty: 1,
            priceSoldUnit: 100,
            costUnitSnapshot: 50,
          },
        ],
      }),
    ).rejects.toBeInstanceOf(BadRequestException);

    expect(prisma.client.findFirst).toHaveBeenCalledWith({
      where: {
        id: "22222222-2222-4222-8222-222222222222",
        companyId: user.companyId,
        isDeleted: false,
      },
      select: {
        nombre: true,
        telefono: true,
        taxId: true,
        businessName: true,
        direccion: true,
      },
    });
  });

  it("rejects productId from another company when creating a sale", async () => {
    const prisma = {
      sale: { findFirst: jest.fn() },
      product: { findMany: jest.fn().mockResolvedValue([]) },
      company: {
        findFirst: jest.fn().mockResolvedValue({ name: "Empresa A" }),
      },
      appConfig: { findFirst: jest.fn().mockResolvedValue(null) },
    };
    const service = serviceWith(prisma);

    await expect(
      service.create(user as never, {
        items: [
          {
            productId: "22222222-2222-4222-8222-222222222222",
            qty: 1,
            priceSoldUnit: 100,
          },
        ],
      }),
    ).rejects.toBeInstanceOf(BadRequestException);

    expect(prisma.product.findMany).toHaveBeenCalledWith({
      where: {
        id: { in: ["22222222-2222-4222-8222-222222222222"] },
        companyId: user.companyId,
        archivedAt: null,
      },
      select: {
        id: true,
        nombre: true,
        imagen: true,
        costo: true,
        stock: true,
        itemType: true,
        trackInventory: true,
        taxTreatment: true,
        taxRate: true,
        taxPriceMode: true,
        unitOfMeasure: {
          select: {
            code: true,
            name: true,
            symbol: true,
            allowDecimals: true,
            precision: true,
          },
        },
      },
    });
  });

  it("stores LOCAL product identity for local sale lines", () => {
    const service = serviceWith({} as any);
    const product = {
      id: "11111111-1111-4111-8111-111111111111",
      nombre: "Tela local",
      imagen: null,
      costo: 10,
      stock: 20,
      taxTreatment: "INHERIT",
      taxRate: null,
      taxPriceMode: null,
      unitOfMeasure: {
        code: "YARD",
        name: "Yarda",
        symbol: "yd",
        allowDecimals: true,
        precision: 3,
      },
    };

    const normalized = (service as any).normalizeItem(
      {
        productId: product.id,
        qty: 5.5,
        priceSoldUnit: 20,
      },
      0,
      new Map([[product.id, product]]),
    );

    expect(normalized).toMatchObject({
      productId: product.id,
      productSource: "LOCAL",
      sourceProductId: product.id,
      productNameSnapshot: "Tela local",
      unitCodeSnapshot: "YARD",
    });
  });

  it("rejects FULLPOS sale lines until writable stock is proven", async () => {
    const prisma = {
      sale: { findFirst: jest.fn().mockResolvedValue(null) },
      company: {
        findFirst: jest.fn().mockResolvedValue({ name: "Empresa A" }),
      },
      appConfig: { findFirst: jest.fn().mockResolvedValue(null) },
    };
    const service = serviceWith(prisma);

    await expect(
      service.create(
        user as never,
        {
          items: [
            {
              productName: "Tela FULLPOS",
              productSource: "FULLPOS",
              sourceProductId: "same-remote-id",
              qty: 5.5,
              priceSoldUnit: 20,
              costUnitSnapshot: 10,
            },
          ],
        } as never,
      ),
    ).rejects.toThrow("FULLPOS");
  });

  it("returns the existing sale for the same company and clientRequestId", async () => {
    const existingSale = {
      id: "33333333-3333-4333-8333-333333333333",
      companyId: user.companyId,
      clientRequestId: "sale-request-1",
      paymentMethod: "cash",
      items: [
        {
          productId: null,
          productSource: null,
          sourceProductId: null,
          productNameSnapshot: "Servicio",
          qty: new Prisma.Decimal(1),
          priceSoldUnit: new Prisma.Decimal(100),
        },
      ],
    };
    const prisma = {
      sale: { findFirst: jest.fn().mockResolvedValue(existingSale) },
    };
    const service = serviceWith(prisma);

    await expect(
      service.create(user as never, {
        clientRequestId: "sale-request-1",
        items: [
          {
            productName: "Servicio",
            qty: 1,
            priceSoldUnit: 100,
            costUnitSnapshot: 50,
          },
        ],
      }),
    ).resolves.toBe(existingSale);

    expect(prisma.sale.findFirst).toHaveBeenCalledWith({
      where: { companyId: user.companyId, clientRequestId: "sale-request-1" },
      include: expect.any(Object),
    });
  });

  it("rejects the same clientRequestId when the sale payload is different", async () => {
    const existingSale = {
      id: "33333333-3333-4333-8333-333333333333",
      companyId: user.companyId,
      clientRequestId: "sale-request-1",
      paymentMethod: "cash",
      totalSold: new Prisma.Decimal(100),
      items: [
        {
          productId: null,
          productSource: null,
          sourceProductId: null,
          productNameSnapshot: "Servicio",
          qty: new Prisma.Decimal(1),
          priceSoldUnit: new Prisma.Decimal(100),
        },
      ],
    };
    const prisma = {
      sale: { findFirst: jest.fn().mockResolvedValue(existingSale) },
    };
    const service = serviceWith(prisma);

    await expect(
      service.create(user as never, {
        clientRequestId: "sale-request-1",
        expectedTotalSold: 125,
        items: [
          {
            productName: "Servicio",
            qty: 1,
            priceSoldUnit: 125,
            costUnitSnapshot: 50,
          },
        ],
      }),
    ).rejects.toMatchObject({
      response: expect.objectContaining({
        code: "IDEMPOTENCY_PAYLOAD_MISMATCH",
      }),
    });
  });

  it("rejects sales.create without originCashSessionId before using current cash session", async () => {
    const prisma = { cashSession: { findFirst: jest.fn() } };
    const service = serviceWith(prisma);

    await expect(
      (service as any).resolveOriginCashSessionForSale(
        user,
        user.companyId,
        undefined,
      ),
    ).rejects.toBeInstanceOf(ConflictException);

    expect(prisma.cashSession.findFirst).not.toHaveBeenCalled();
  });

  it("bridges legacy sales.create with compat ON and logs legacy telemetry", async () => {
    process.env.FINANCIAL_LEGACY_COMPAT = "true";
    const sessionB = {
      id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
      companyId: user.companyId,
      openedByUserId: user.id,
      status: "OPEN",
      openedAt: new Date(Date.now() - 60_000),
      closedAt: null,
    };
    const prisma = {
      cashSession: { findFirst: jest.fn().mockResolvedValue(sessionB) },
    };
    const service = serviceWith(prisma);

    await expect(
      (service as any).resolveOriginCashSessionForSale(
        user,
        user.companyId,
        undefined,
        { platform: "windows", appVersion: "1.0.5+124", deviceId: "dev-a" },
        { clientRequestId: "sale_req_legacy" },
      ),
    ).resolves.toBe(sessionB);

    expect(prisma.cashSession.findFirst).toHaveBeenCalledWith({
      where: {
        openedByUserId: user.id,
        companyId: user.companyId,
        status: "OPEN",
        closedAt: null,
      },
      orderBy: { openedAt: "desc" },
    });
    const logged = warnSpy.mock.calls.map((call) => String(call[0])).join("\n");
    expect(logged).toContain("LEGACY_FINANCIAL_REQUEST");
    expect(logged).toContain("sales.create");
    expect(logged).toContain("sale_req_legacy");
  });

  it("rejects partial sales.create contract instead of falling back to legacy", async () => {
    process.env.FINANCIAL_LEGACY_COMPAT = "true";
    const prisma = { cashSession: { findFirst: jest.fn() } };
    const service = serviceWith(prisma);

    await expect(
      (service as any).resolveOriginCashSessionForSale(
        user,
        user.companyId,
        undefined,
        undefined,
        { originTerminalId: "22222222-2222-4222-8222-222222222222" },
      ),
    ).rejects.toMatchObject({
      response: expect.objectContaining({
        code: "INVALID_PARTIAL_FINANCIAL_REQUEST",
      }),
    });
    expect(prisma.cashSession.findFirst).not.toHaveBeenCalled();
  });

  it("processes sales.create only against the original open session", async () => {
    const sessionA = {
      id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
      companyId: user.companyId,
      openedByUserId: user.id,
      status: "OPEN",
      openedAt: new Date(Date.now() - 60_000),
      closedAt: null,
    };
    const prisma = {
      cashSession: { findFirst: jest.fn().mockResolvedValue(sessionA) },
    };
    const service = serviceWith(prisma);

    await expect(
      (service as any).resolveOriginCashSessionForSale(
        user,
        user.companyId,
        sessionA.id,
      ),
    ).resolves.toBe(sessionA);

    expect(prisma.cashSession.findFirst).toHaveBeenCalledWith({
      where: {
        id: sessionA.id,
        companyId: user.companyId,
        openedByUserId: user.id,
      },
    });
  });

  it("reproduces La Bomba: sale from closed A is not assigned to open B", async () => {
    const sessionA = {
      id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
      companyId: user.companyId,
      openedByUserId: user.id,
      status: "CLOSED",
      closedAt: new Date("2026-10-05T18:00:00Z"),
    };
    const sessionB = {
      id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
      companyId: user.companyId,
      openedByUserId: user.id,
      status: "OPEN",
      openedAt: new Date(Date.now() - 60_000),
      closedAt: null,
    };
    const prisma = {
      cashSession: {
        findFirst: jest.fn(async ({ where }: { where: { id: string } }) =>
          where.id === sessionA.id ? sessionA : sessionB,
        ),
      },
      sale: { create: jest.fn() },
    };
    const service = serviceWith(prisma);

    await expect(
      (service as any).resolveOriginCashSessionForSale(
        user,
        user.companyId,
        sessionA.id,
      ),
    ).rejects.toBeInstanceOf(ConflictException);

    expect(prisma.cashSession.findFirst).toHaveBeenCalledWith({
      where: {
        id: sessionA.id,
        companyId: user.companyId,
        openedByUserId: user.id,
      },
    });
    expect(prisma.sale.create).not.toHaveBeenCalled();
  });

  it("rejects refund replay from closed operation session A without using open B", async () => {
    const sessionA = {
      id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
      companyId: user.companyId,
      openedByUserId: user.id,
      status: "CLOSED",
      closedAt: new Date("2026-10-05T18:00:00Z"),
    };
    const sessionB = {
      id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
      companyId: user.companyId,
      openedByUserId: user.id,
      status: "OPEN",
      openedAt: new Date(Date.now() - 60_000),
      closedAt: null,
    };
    const prisma = {
      cashSession: {
        findFirst: jest.fn(async ({ where }: { where: { id: string } }) =>
          where.id === sessionA.id ? sessionA : sessionB,
        ),
      },
    };
    const service = serviceWith(prisma);

    await expect(
      (service as any).resolveOperationCashSession(
        user,
        user.companyId,
        sessionA.id,
        "REFUND",
      ),
    ).rejects.toMatchObject({
      response: expect.objectContaining({ code: "ORIGIN_SESSION_CLOSED" }),
    });

    expect(prisma.cashSession.findFirst).toHaveBeenCalledWith({
      where: {
        id: sessionA.id,
        companyId: user.companyId,
        openedByUserId: user.id,
      },
    });
  });

  it("rejects partial refund contract", async () => {
    process.env.FINANCIAL_LEGACY_COMPAT = "true";
    const prisma = {
      sale: { findFirst: jest.fn() },
      cashSession: { findFirst: jest.fn() },
      $transaction: jest.fn(),
    };
    const service = serviceWith(prisma);

    await expect(
      service.returnSale(user as never, "sale-refund", {
        operationCashSessionId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
      }),
    ).rejects.toMatchObject({
      response: expect.objectContaining({
        code: "INVALID_PARTIAL_FINANCIAL_REQUEST",
      }),
    });
    expect(prisma.cashSession.findFirst).not.toHaveBeenCalled();
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it("rejects legacy refund with compat OFF before resolving the current session", async () => {
    const prisma = {
      sale: { findFirst: jest.fn() },
      cashSession: { findFirst: jest.fn() },
      $transaction: jest.fn(),
    };
    const service = serviceWith(prisma);

    await expect(
      service.returnSale(user as never, "sale-refund", {}),
    ).rejects.toMatchObject({
      response: expect.objectContaining({
        code: "LEGACY_MISSING_SESSION",
      }),
    });
    expect(prisma.cashSession.findFirst).not.toHaveBeenCalled();
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it("bridges legacy refund with compat ON using current open operation session", async () => {
    process.env.FINANCIAL_LEGACY_COMPAT = "true";
    const sessionB = {
      id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
      companyId: user.companyId,
      openedByUserId: user.id,
      status: "OPEN",
      openedAt: new Date(Date.now() - 60_000),
      closedAt: null,
    };
    const returned = {
      id: "refund-legacy",
      items: [],
      cashSessionId: sessionB.id,
      saleDate: new Date("2026-10-05T17:00:00.000Z"),
    };
    const originalSale = {
      id: "sale-refund",
      isDeleted: false,
      kind: "invoice",
      cancelledAt: null,
      inventoryRestoredAt: null,
      items: [{id: "legacy-item", productId: null, productSource: null, productNameSnapshot: "Legacy service", qty: new Prisma.Decimal(1),
        unitCodeSnapshot: "UNIT", unitNameSnapshot: "Unidad", unitSymbolSnapshot: "u", unitPrecisionSnapshot: 0,
        priceSoldUnit: new Prisma.Decimal(100), subtotalSold: new Prisma.Decimal(100), subtotalCost: new Prisma.Decimal(0),
        grossAmount: new Prisma.Decimal(100), lineDiscountAmount: new Prisma.Decimal(0), taxableBase: new Prisma.Decimal(0),
        taxAmount: new Prisma.Decimal(0), exemptAmount: new Prisma.Decimal(100), taxRate: new Prisma.Decimal(0), inventoryTrackedSnapshot: false}],
      creditPayments: [],
      cashSessionId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
      customerId: null,
      paymentCashAmount: new Prisma.Decimal(100),
      paymentTransferAmount: new Prisma.Decimal(0),
      paymentMethod: "cash",
      totalSold: new Prisma.Decimal(100),
      creditAmount: new Prisma.Decimal(0),
      creditPaidAmount: new Prisma.Decimal(0),
      creditBalance: new Prisma.Decimal(0),
      fiscalTaxEnabled: false,
      fiscalPriceMode: "NO_TAX",
      fiscalVoucherType: null,
      issuerNameSnapshot: null,
      issuerTaxIdSnapshot: null,
      issuerAddressSnapshot: null,
      issuerPhoneSnapshot: null,
      issuerEmailSnapshot: null,
      fiscalCustomerTaxId: null,
      fiscalCustomerName: null,
      customerAddressSnapshot: null,
      customerPhoneSnapshot: null,
    };
    const tx = {
      saleItem: {groupBy: jest.fn().mockResolvedValue([]), findMany: jest.fn().mockResolvedValue([])},
      inventoryMovement: { groupBy: jest.fn().mockResolvedValue([]) },
      sale: {
        findFirst: jest.fn().mockResolvedValue(originalSale),
        create: jest.fn().mockResolvedValue(returned),
        findUniqueOrThrow: jest.fn().mockResolvedValue(returned),
      },
    };
    const prisma = {
      ecfElectronicDocument: { findFirst: jest.fn().mockResolvedValue(null) },
      sale: { findFirst: jest.fn() },
      cashSession: { findFirst: jest.fn().mockResolvedValue(sessionB) },
      $transaction: jest.fn(async (callback: (t: unknown) => unknown) =>
        callback(tx),
      ),
    };
    const service = serviceWith(prisma);

    const result = await service.returnSale(
      user as never,
      "sale-refund",
      {},
      { platform: "windows", appVersion: "1.0.5+124", deviceId: "dev-a" },
    );

    expect(result).toBe(returned);
    expect(tx.sale.create).toHaveBeenCalledWith({
      data: expect.objectContaining({
        cashSessionId: sessionB.id,
        kind: "refund",
      }),
      include: expect.any(Object),
    });
    const logged = warnSpy.mock.calls.map((call) => String(call[0])).join("\n");
    expect(logged).toContain("LEGACY_FINANCIAL_REQUEST");
    expect(logged).toContain("LEGACY_REFUND_CONTEXT_RESOLUTION");
  });

  it("returns existing credit payment by operationId without duplicating money", async () => {
    const existingPayment = {
      id: "payment-1",
      operationId: "credit.payment:duplicate",
      saleId: "sale-credit", userId: user.id,
      cashSessionId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
      cashAmount: new Prisma.Decimal(100), transferAmount: new Prisma.Decimal(0),
      paidAt: new Date("2026-10-05T17:00:00.000Z"),
      sale: { id: "sale-credit", items: [] },
    };
    const prisma = {
      saleCreditPayment: {
        findFirst: jest.fn().mockResolvedValue(existingPayment),
      },
      sale: { findFirst: jest.fn() },
      cashSession: { findFirst: jest.fn() },
      $transaction: jest.fn(),
    };
    const service = serviceWith(prisma);

    const result = await service.addCreditPayment(user as never, "sale-credit", {
      operationId: "credit.payment:duplicate",
      operationCashSessionId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
      paidAt: "2026-10-05T17:00:00.000Z",
      cashAmount: 100,
    });

    expect(result.payment).toBe(existingPayment);
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it("rejects partial credit payment contract", async () => {
    process.env.FINANCIAL_LEGACY_COMPAT = "true";
    const prisma = {
      saleCreditPayment: { findFirst: jest.fn() },
      sale: { findFirst: jest.fn() },
      cashSession: { findFirst: jest.fn() },
      $transaction: jest.fn(),
    };
    const service = serviceWith(prisma);

    await expect(
      service.addCreditPayment(user as never, "sale-credit", {
        operationId: "credit.payment:partial",
        cashAmount: 100,
      }),
    ).rejects.toMatchObject({
      response: expect.objectContaining({
        code: "INVALID_PARTIAL_FINANCIAL_REQUEST",
      }),
    });
    expect(prisma.sale.findFirst).not.toHaveBeenCalled();
  });

  it("rejects legacy credit payment with compat OFF before loading the sale", async () => {
    const prisma = {
      saleCreditPayment: { findFirst: jest.fn() },
      sale: { findFirst: jest.fn() },
      cashSession: { findFirst: jest.fn() },
      $transaction: jest.fn(),
    };
    const service = serviceWith(prisma);

    await expect(
      service.addCreditPayment(user as never, "sale-credit", {
        cashAmount: 100,
      }),
    ).rejects.toMatchObject({
      response: expect.objectContaining({
        code: "LEGACY_MISSING_SESSION",
      }),
    });
    expect(prisma.sale.findFirst).not.toHaveBeenCalled();
    expect(prisma.cashSession.findFirst).not.toHaveBeenCalled();
  });

  it("bridges legacy credit payment with compat ON without fake operationId", async () => {
    process.env.FINANCIAL_LEGACY_COMPAT = "true";
    const sessionB = {
      id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
      companyId: user.companyId,
      openedByUserId: user.id,
      status: "OPEN",
      openedAt: new Date(Date.now() - 60_000),
      closedAt: null,
    };
    const updatedSale = { id: "sale-credit", items: [] };
    const payment = { id: "payment-legacy", operationId: null };
    const tx = {
      saleCreditPayment: {
        create: jest.fn().mockResolvedValue(payment),
      },
      sale: {
        updateMany: jest.fn().mockResolvedValue({ count: 1 }),
        findFirstOrThrow: jest.fn().mockResolvedValue(updatedSale),
      },
    };
    const prisma = {
      sale: {
        findFirst: jest.fn().mockResolvedValue({
          id: "sale-credit",
          isDeleted: false,
          creditStatus: "open",
          creditBalance: new Prisma.Decimal(100),
          creditPaidAmount: new Prisma.Decimal(0),
          paymentCashAmount: new Prisma.Decimal(0),
          paymentTransferAmount: new Prisma.Decimal(0),
        }),
      },
      cashSession: { findFirst: jest.fn().mockResolvedValue(sessionB) },
      saleCreditPayment: { findFirst: jest.fn() },
      $transaction: jest.fn(async (callback: (t: unknown) => unknown) =>
        callback(tx),
      ),
    };
    const service = serviceWith(prisma);

    const result = await service.addCreditPayment(
      user as never,
      "sale-credit",
      { cashAmount: 100 },
      { platform: "pwa", appVersion: "1.0.5+124", deviceId: "dev-a" },
    );

    expect(result).toEqual({ payment, sale: updatedSale });
    expect(tx.saleCreditPayment.create).toHaveBeenCalledWith({
      data: expect.objectContaining({
        cashSessionId: sessionB.id,
        operationId: null,
      }),
    });
    const logged = warnSpy.mock.calls.map((call) => String(call[0])).join("\n");
    expect(logged).toContain("LEGACY_FINANCIAL_REQUEST");
    expect(logged).toContain("LEGACY_CREDIT_PAYMENT");
  });

  it("rejects credit payment replay from closed operation session A without using open B", async () => {
    const sessionA = {
      id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
      companyId: user.companyId,
      openedByUserId: user.id,
      status: "CLOSED",
      closedAt: new Date("2026-10-05T18:00:00Z"),
    };
    const sessionB = {
      id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
      companyId: user.companyId,
      openedByUserId: user.id,
      status: "OPEN",
      openedAt: new Date(Date.now() - 60_000),
      closedAt: null,
    };
    const prisma = {
      saleCreditPayment: { findFirst: jest.fn().mockResolvedValue(null) },
      sale: {
        findFirst: jest.fn().mockResolvedValue({
          id: "sale-credit",
          isDeleted: false,
          creditStatus: "open",
          creditBalance: new Prisma.Decimal(100),
          creditPaidAmount: new Prisma.Decimal(0),
          paymentCashAmount: new Prisma.Decimal(0),
          paymentTransferAmount: new Prisma.Decimal(0),
        }),
      },
      cashSession: {
        findFirst: jest.fn(async ({ where }: { where: { id: string } }) =>
          where.id === sessionA.id ? sessionA : sessionB,
        ),
      },
      $transaction: jest.fn(),
    };
    const service = serviceWith(prisma);

    await expect(
      service.addCreditPayment(user as never, "sale-credit", {
        operationId: "credit.payment:closed",
        operationCashSessionId: sessionA.id,
        paidAt: "2026-10-05T17:00:00.000Z",
        cashAmount: 100,
      }),
    ).rejects.toMatchObject({
      response: expect.objectContaining({ code: "ORIGIN_SESSION_CLOSED" }),
    });
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it("falls back to a compatible sale list instead of returning empty on schema mismatch", async () => {
    const fallbackSale = {
      id: "44444444-4444-4444-8444-444444444444",
      userId: user.id,
      customerId: null,
      saleDate: new Date("2026-08-20T12:00:00.000Z"),
      note: null,
      totalSold: 3300,
      totalCost: 0,
      totalProfit: 3300,
      commissionAmount: 330,
      paymentMethod: "cash",
      paymentCashAmount: 3300,
      paymentTransferAmount: 0,
      creditAmount: 0,
      creditPaidAmount: 0,
      creditBalance: 0,
      creditStatus: "none",
      kind: "invoice",
      status: "PAID",
      isDeleted: false,
      deletedAt: null,
    };
    const prisma = {
      sale: {
        findMany: jest
          .fn()
          .mockRejectedValueOnce({ code: "P2022" })
          .mockResolvedValueOnce([fallbackSale]),
      },
    };
    const service = serviceWith(prisma);

    const result = await service.listInvoices(
      user as never,
      "2026-08-01",
      "2026-08-20",
      undefined,
      true,
    );

    expect(result).toEqual([
      expect.objectContaining({
        ...fallbackSale,
        returnStatus: "ACTIVE",
        canReturn: true,
      }),
    ]);

    expect(prisma.sale.findMany).toHaveBeenCalledTimes(2);
    expect(prisma.sale.findMany).toHaveBeenLastCalledWith({
      where: {
        companyId: user.companyId,
        kind: "invoice",
        saleDate: {
          gte: new Date("2026-08-01T04:00:00.000Z"),
          lt: new Date("2026-08-21T04:00:00.000Z"),
        },
      },
      orderBy: [{ saleDate: "desc" }, { id: "desc" }],
      skip: 0,
      take: LEGACY_UNPAGINATED_LIMIT + 1,
      select: expect.objectContaining({
        id: true,
        totalSold: true,
        saleDate: true,
      }),
    });
  });

  it("listInvoices scopes by companyId and applies take when limit is provided", async () => {
    const prisma = {
      sale: { findMany: jest.fn().mockResolvedValue([]) },
    };
    const service = serviceWith(prisma);

    await service.listInvoices(
      user as never,
      "2026-08-01",
      "2026-08-20",
      undefined,
      false,
      20,
    );

    expect(prisma.sale.findMany).toHaveBeenCalledWith({
      where: {
        companyId: user.companyId,
        kind: "invoice",
        isDeleted: false,
        saleDate: {
          gte: new Date("2026-08-01T04:00:00.000Z"),
          lt: new Date("2026-08-21T04:00:00.000Z"),
        },
      },
      orderBy: [{ saleDate: "desc" }, { id: "desc" }],
      skip: 0,
      take: 21,
      include: expect.any(Object),
    });
  });

  it("listMine scopes by companyId and applies take when limit is provided", async () => {
    const prisma = {
      sale: { findMany: jest.fn().mockResolvedValue([]) },
    };
    const service = serviceWith(prisma);

    await service.listMine(
      user as never,
      "2026-08-01",
      "2026-08-20",
      undefined,
      false,
      20,
    );

    expect(prisma.sale.findMany).toHaveBeenCalledWith({
      where: {
        companyId: user.companyId,
        isDeleted: false,
        saleDate: {
          gte: new Date("2026-08-01T04:00:00.000Z"),
          lt: new Date("2026-08-21T04:00:00.000Z"),
        },
      },
      orderBy: [{ saleDate: "desc" }, { id: "desc" }],
      skip: 0,
      take: 21,
      include: expect.any(Object),
    });
  });

  it("listInvoices without limit preserves the legacy list and does NOT truncate it", async () => {
    const prisma = {
      sale: { findMany: jest.fn().mockResolvedValue([]) },
    };
    const service = serviceWith(prisma);

    const result = await service.listInvoices(
      user as never,
      "2026-08-01",
      "2026-08-20",
      undefined,
      false,
    );

    expect(result).toEqual([]);
    expect(prisma.sale.findMany).toHaveBeenCalledWith(
      expect.objectContaining({ skip: 0, take: LEGACY_UNPAGINATED_LIMIT + 1 }),
    );
  });

  it("listInvoices with explicit pagination returns page metadata for new clients", async () => {
    const prisma = {
      sale: {
        findMany: jest.fn().mockResolvedValue([
          { id: "invoice-a", kind: "invoice", isDeleted: false, items: [], refunds: [] },
          { id: "invoice-b", kind: "invoice", isDeleted: false, items: [], refunds: [] },
        ]),
      },
    };
    const service = serviceWith(prisma);

    const result = await service.listInvoices(
      user as never,
      undefined,
      undefined,
      undefined,
      false,
      1,
      2,
    );

    expect(result).toMatchObject({
      items: [expect.objectContaining({ id: "invoice-a" })],
      page: 2,
      limit: 1,
      hasMore: true,
      nextPage: 3,
    });
  });

  it("derives return summary for invoices without exposing refund documents", async () => {
    const invoice = {
      id: "invoice-1",
      companyId: user.companyId,
      userId: user.id,
      customerId: null,
      saleDate: new Date("2026-08-20T12:00:00.000Z"),
      totalSold: new Prisma.Decimal(100),
      kind: "invoice",
      isDeleted: false,
      items: [
        {
          id: "item-1",
          qty: new Prisma.Decimal(2),
        },
      ],
      refunds: [
        {
          id: "refund-1",
          kind: "refund",
          isDeleted: false,
          totalSold: new Prisma.Decimal(-50),
          items: [
            {
              refundedSaleItemId: "item-1",
              qty: new Prisma.Decimal(1),
              subtotalSold: new Prisma.Decimal(-50),
            },
          ],
        },
      ],
    };
    const prisma = {
      sale: { findMany: jest.fn().mockResolvedValue([invoice]) },
    };
    const service = serviceWith(prisma);

    const result = await service.listInvoices(user as never);

    expect(prisma.sale.findMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: expect.objectContaining({
          companyId: user.companyId,
          kind: "invoice",
          isDeleted: false,
        }),
      }),
    );
    expect(result).toEqual([
      expect.objectContaining({
        id: "invoice-1",
        returnStatus: "PARTIALLY_RETURNED",
        canReturn: true,
      }),
    ]);
    expect(result[0].returnedAmount.toString()).toBe("50");
    expect(result[0].returnableAmount.toString()).toBe("50");
  });

  it("marks effective invoice count contribution from derived return status", async () => {
    const invoice = (
      id: string,
      totalSold: number,
      qty: number,
      refundQty = 0,
      isDeleted = false,
      kind = "invoice",
    ) => ({
      id,
      companyId: user.companyId,
      userId: user.id,
      customerId: null,
      saleDate: new Date("2026-09-08T12:00:00.000Z"),
      totalSold: new Prisma.Decimal(totalSold),
      kind,
      status: isDeleted ? "CANCELLED" : "PAID",
      isDeleted,
      cancelledAt: isDeleted ? new Date("2026-09-08T13:00:00.000Z") : null,
      items: [{ id: `${id}-item`, qty: new Prisma.Decimal(qty) }],
      refunds:
        refundQty > 0
          ? [
              {
                id: `${id}-refund`,
                kind: "refund",
                isDeleted: false,
                totalSold: new Prisma.Decimal(-totalSold * (refundQty / qty)),
                items: [
                  {
                    refundedSaleItemId: `${id}-item`,
                    qty: new Prisma.Decimal(refundQty),
                    subtotalSold: new Prisma.Decimal(
                      -totalSold * (refundQty / qty),
                    ),
                  },
                ],
              },
            ]
          : [],
    });
    const rows = [
      invoice("active", 100, 1),
      invoice("partial", 600, 3, 1),
      invoice("full", 200, 1, 1),
      invoice("cancelled", 100, 1, 0, true),
      invoice("refund-doc", -100, 1, 0, false, "refund"),
    ];
    const prisma = {
      sale: { findMany: jest.fn().mockResolvedValue(rows) },
    };
    const service = serviceWith(prisma);

    const result = await service.listInvoices(user as never);

    expect(result).toEqual([
      expect.objectContaining({
        id: "active",
        returnStatus: "ACTIVE",
        contributesToInvoiceCount: true,
      }),
      expect.objectContaining({
        id: "partial",
        returnStatus: "PARTIALLY_RETURNED",
        contributesToInvoiceCount: true,
      }),
      expect.objectContaining({
        id: "full",
        returnStatus: "RETURNED",
        contributesToInvoiceCount: false,
      }),
      expect.objectContaining({
        id: "cancelled",
        returnStatus: "CANCELLED",
        contributesToInvoiceCount: false,
      }),
      expect.objectContaining({
        id: "refund-doc",
        contributesToInvoiceCount: false,
      }),
    ]);
  });

  describe("financial summary cancellation policy", () => {
    function money(value: number | string | null) {
      return value === null ? null : new Prisma.Decimal(value);
    }

    function aggregate(
      totalSold: number | string | null,
      totalCost: number | string | null,
      totalProfit: number | string | null,
      commissionAmount: number | string | null,
    ) {
      return {
        _sum: {
          totalSold: money(totalSold),
          totalCost: money(totalCost),
          totalProfit: money(totalProfit),
          commissionAmount: money(commissionAmount),
        },
      };
    }

    function summaryRow(
      userId: string,
      totalSold: number,
      totalProfit: number,
      commissionAmount: number,
    ) {
      return {
        userId,
        totalSold: new Prisma.Decimal(totalSold),
        totalProfit: new Prisma.Decimal(totalProfit),
        commissionAmount: new Prisma.Decimal(commissionAmount),
      };
    }

    it("reverses a prior-period cancelled sale in the cancellation period", async () => {
      const aggregateMock = jest
        .fn()
        .mockResolvedValueOnce(aggregate(null, null, null, null))
        .mockResolvedValueOnce(aggregate(null, null, null, null))
        .mockResolvedValueOnce(aggregate(1000, 700, 300, 30));
      const service = serviceWith({
        sale: {
          aggregate: aggregateMock,
          findMany: jest.fn().mockResolvedValue([]),
          groupBy: jest.fn().mockResolvedValue([]),
        },
      });

      const summary = await service.summaryMine(
        user as never,
        "2026-09-08",
        "2026-09-08",
      );

      expect(summary).toMatchObject({
        totalSales: 0,
        totalSold: -1000,
        totalCost: -700,
        totalProfit: -300,
        totalCommission: -30,
      });
      expect(aggregateMock.mock.calls[2][0].where).toMatchObject({
        companyId: user.companyId,
        kind: "invoice",
        isDeleted: true,
        deletedAt: {
          gte: new Date("2026-09-08T04:00:00.000Z"),
          lt: new Date("2026-09-09T04:00:00.000Z"),
        },
        saleDate: { lt: new Date("2026-09-08T04:00:00.000Z") },
      });
    });

    it("keeps an active non-cancelled sale summary unchanged", async () => {
      const service = serviceWith({
        sale: {
          aggregate: jest
            .fn()
            .mockResolvedValueOnce(aggregate(1000, 700, 300, 30))
            .mockResolvedValueOnce(aggregate(null, null, null, null))
            .mockResolvedValueOnce(aggregate(null, null, null, null)),
          findMany: jest.fn().mockResolvedValue([
            {
              id: "sale-active",
              totalSold: new Prisma.Decimal(1000),
              kind: "invoice",
              status: "PAID",
              isDeleted: false,
              cancelledAt: null,
              items: [{ id: "item-active", qty: new Prisma.Decimal(1) }],
              refunds: [],
            },
          ]),
          groupBy: jest.fn().mockResolvedValue([]),
        },
      });

      await expect(
        service.summaryMine(user as never, "2026-09-07", "2026-09-07"),
      ).resolves.toMatchObject({
        totalSales: 1,
        totalSold: 1000,
        totalCost: 700,
        totalProfit: 300,
        totalCommission: 30,
      });
    });

    it("does not double-reverse an idempotent cancellation represented by one cancelled sale row", async () => {
      const service = serviceWith({
        sale: {
          aggregate: jest
            .fn()
            .mockResolvedValueOnce(aggregate(null, null, null, null))
            .mockResolvedValueOnce(aggregate(null, null, null, null))
            .mockResolvedValueOnce(aggregate(1000, 700, 300, 30)),
          findMany: jest.fn().mockResolvedValue([]),
          groupBy: jest.fn().mockResolvedValue([]),
        },
      });

      await expect(
        service.summaryMine(user as never, "2026-09-08", "2026-09-08"),
      ).resolves.toMatchObject({
        totalSold: -1000,
        totalCost: -700,
        totalProfit: -300,
      });
    });

    it("scopes active refund and cancelled summary queries by companyId", async () => {
      const aggregateMock = jest
        .fn()
        .mockResolvedValueOnce(aggregate(100, 70, 30, 3))
        .mockResolvedValueOnce(aggregate(-20, -14, -6, 0))
        .mockResolvedValueOnce(aggregate(50, 35, 15, 1.5));
      const findManyMock = jest.fn().mockResolvedValue([]);
      const service = serviceWith({
        sale: {
          aggregate: aggregateMock,
          findMany: findManyMock,
          groupBy: jest.fn().mockResolvedValue([]),
        },
      });

      await service.summaryMine(user as never, "2026-09-08", "2026-09-08");

      for (const call of aggregateMock.mock.calls) {
        expect(call[0].where.companyId).toBe(user.companyId);
      }
      for (const call of findManyMock.mock.calls) {
        expect(call[0].where.companyId).toBe(user.companyId);
      }
    });

    it("reconciles summaryMine and summaryByUser for the same seller and period", async () => {
      const saleApi = {
        aggregate: jest
          .fn()
          .mockResolvedValueOnce(aggregate(1000, 700, 300, 30))
          .mockResolvedValueOnce(aggregate(-200, -140, -60, 0))
          .mockResolvedValueOnce(aggregate(100, 70, 30, 3)),
        groupBy: jest
          .fn()
          .mockResolvedValueOnce([
            {
              userId: user.id,
              _count: { _all: 1 },
              _sum: {
                totalSold: new Prisma.Decimal(1000),
                totalProfit: new Prisma.Decimal(300),
                commissionAmount: new Prisma.Decimal(30),
              },
            },
          ])
          .mockResolvedValueOnce([
            {
              userId: user.id,
              _sum: {
                totalSold: new Prisma.Decimal(-200),
                totalProfit: new Prisma.Decimal(-60),
                commissionAmount: new Prisma.Decimal(0),
              },
            },
          ])
          .mockResolvedValueOnce([
            {
              userId: user.id,
              _sum: {
                totalSold: new Prisma.Decimal(100),
                totalProfit: new Prisma.Decimal(30),
                commissionAmount: new Prisma.Decimal(3),
              },
            },
          ])
          .mockResolvedValueOnce([]),
        findMany: jest
          .fn()
          .mockResolvedValueOnce([
            {
              id: "sale-active",
              totalSold: new Prisma.Decimal(1000),
              kind: "invoice",
              status: "PAID",
              isDeleted: false,
              cancelledAt: null,
              items: [{ id: "item-active", qty: new Prisma.Decimal(1) }],
              refunds: [],
            },
          ])
          .mockResolvedValueOnce([])
          .mockResolvedValueOnce([summaryRow(user.id, 1000, 300, 30)])
          .mockResolvedValueOnce([summaryRow(user.id, -200, -60, 0)])
          .mockResolvedValueOnce([summaryRow(user.id, 100, 30, 3)])
          .mockResolvedValueOnce([])
          .mockResolvedValue([]),
      };
      const service = serviceWith({
        sale: saleApi,
        user: {
          findMany: jest
            .fn()
            .mockResolvedValue([
              {
                id: user.id,
                email: "user@demo.test",
                nombreCompleto: "User A",
              },
            ]),
        },
      });

      const mine = await service.summaryMine(
        user as never,
        "2026-09-08",
        "2026-09-08",
      );
      const byUser = await service.summaryByUser(
        user as never,
        "2026-09-08",
        "2026-09-08",
        user.id,
      );

      expect(byUser.totals.totalSold).toBeCloseTo(mine.totalSold);
      expect(byUser.totals.totalProfit).toBeCloseTo(mine.totalProfit);
      expect(byUser.totals.totalCommission).toBeCloseTo(mine.totalCommission);
      expect(saleApi.groupBy.mock.calls[0][0].where).toMatchObject({
        companyId: user.companyId,
        userId: user.id,
        kind: "invoice",
        isDeleted: false,
      });
    });

    function refundOffsetRow(
      saleId: string,
      totalSold: number,
      totalCost: number,
      totalProfit: number,
      commissionAmount = 0,
    ) {
      return {
        refundedSaleId: saleId,
        _sum: {
          totalSold: new Prisma.Decimal(totalSold),
          totalCost: new Prisma.Decimal(totalCost),
          totalProfit: new Prisma.Decimal(totalProfit),
          commissionAmount: new Prisma.Decimal(commissionAmount),
        },
      };
    }

    it("reverses only the remaining amount when a refunded sale is cancelled", async () => {
      // Prior-period sale of 600, refunded 200 and cancelled in this period.
      // Correct period net = -200 (refund) + -400 (remaining) = -600.
      // Reversing the whole 600 on top of the refund would report -800.
      const service = serviceWith({
        sale: {
          aggregate: jest
            .fn()
            .mockResolvedValueOnce(aggregate(null, null, null, null))
            .mockResolvedValueOnce(aggregate(-200, -140, -60, 0))
            .mockResolvedValueOnce(aggregate(600, 420, 180, 18)),
          findMany: jest
            .fn()
            .mockResolvedValueOnce([])
            .mockResolvedValue([{ id: "sale-cancelled", userId: user.id }]),
          groupBy: jest
            .fn()
            .mockResolvedValue([
              refundOffsetRow("sale-cancelled", -200, -140, -60),
            ]),
        },
      });

      const summary = await service.summaryMine(
        user as never,
        "2026-09-08",
        "2026-09-08",
      );

      expect(summary).toMatchObject({
        totalSold: -600,
        totalCost: -420,
        totalProfit: -180,
      });
    });

    it("reports zero when a sale is refunded and cancelled in the same period", async () => {
      // The gross sale never entered the period (isDeleted), so the period net
      // must be 0 instead of the orphan refund (-200).
      const service = serviceWith({
        sale: {
          aggregate: jest
            .fn()
            .mockResolvedValueOnce(aggregate(null, null, null, null))
            .mockResolvedValueOnce(aggregate(-200, -140, -60, 0))
            .mockResolvedValueOnce(aggregate(null, null, null, null)),
          findMany: jest
            .fn()
            .mockResolvedValueOnce([])
            .mockResolvedValue([{ id: "sale-same-period", userId: user.id }]),
          groupBy: jest
            .fn()
            .mockResolvedValue([
              refundOffsetRow("sale-same-period", -200, -140, -60),
            ]),
        },
      });

      const summary = await service.summaryMine(
        user as never,
        "2026-09-08",
        "2026-09-08",
      );

      expect(summary).toMatchObject({
        totalSold: 0,
        totalCost: 0,
        totalProfit: 0,
      });
    });
  });

  describe("profit snapshot regressions", () => {
    const product = {
      id: "11111111-1111-4111-8111-111111111111",
      nombre: "Producto historico",
      imagen: null,
      costo: new Prisma.Decimal(100),
      stock: new Prisma.Decimal(10),
      taxTreatment: "INHERIT",
      taxRate: null,
      taxPriceMode: null,
      unitOfMeasure: {
        code: "UNIT",
        name: "Unidad",
        symbol: "u",
        allowDecimals: false,
        precision: 0,
      },
    };

    it("keeps historical profit based on the sale-time cost snapshot", () => {
      const service = serviceWith({} as any);
      const normalized = (service as any).normalizeItem(
        { productId: product.id, qty: 2, priceSoldUnit: 150 },
        0,
        new Map([[product.id, product]]),
      );
      product.costo = new Prisma.Decimal(150);

      expect(normalized.costUnitSnapshot.toString()).toBe("100");
      expect(normalized.subtotalCost.toString()).toBe("200");
      expect(normalized.profit.toString()).toBe("100");
    });

    it("keeps a sale snapshot unchanged after a later purchase updates Product.costo", () => {
      const service = serviceWith({} as any);
      const normalized = (service as any).normalizeItem(
        { productId: product.id, qty: 1, priceSoldUnit: 150 },
        0,
        new Map([[product.id, { ...product, costo: new Prisma.Decimal(100) }]]),
      );
      const productAfterPurchase = {
        ...product,
        costo: new Prisma.Decimal(140),
      };

      expect(productAfterPurchase.costo.toString()).toBe("140");
      expect(normalized.costUnitSnapshot.toString()).toBe("100");
      expect(normalized.profit.toString()).toBe("50");
    });

    it("reconciles quick/manual sale and normal sale profit for the same economics", () => {
      const service = serviceWith({} as any);
      const normal = (service as any).normalizeItem(
        { productId: product.id, qty: 2, priceSoldUnit: 150 },
        0,
        new Map([[product.id, { ...product, costo: new Prisma.Decimal(100) }]]),
      );
      const quick = (service as any).normalizeItem(
        {
          productName: "Producto historico",
          qty: 2,
          priceSoldUnit: 150,
          costUnitSnapshot: 100,
        },
        0,
        new Map(),
      );

      expect(quick.subtotalSold.toString()).toBe(
        normal.subtotalSold.toString(),
      );
      expect(quick.subtotalCost.toString()).toBe(
        normal.subtotalCost.toString(),
      );
      expect(quick.profit.toString()).toBe(normal.profit.toString());
    });
  });
});
