import { randomUUID } from "node:crypto";
import { ConfigService } from "@nestjs/config";
import { PrismaService } from "../prisma/prisma.service";
import { TaxService } from "../tax/tax.service";
import { TaxCalculationService } from "../tax/tax-calculation.service";
import { PriceListsService } from "../price-lists/price-lists.service";
import { PricingEngineService } from "../price-lists/pricing-engine.service";
import { InventoryMutationService } from "../inventory/inventory-mutation.service";
import { SalesService } from "../sales/sales.service";
import { isEcfEphemeralTestTarget } from "../ecf/ecf-local-target";
import { CotizacionesService } from "./cotizaciones.service";

const local = process.env.ECF_POSTGRES_UAT === "true" ? describe : describe.skip;
local("quotation financial edits on owned disposable PostgreSQL", () => {
  let db: PrismaService;
  const previousEnvironment = { ...process.env };
  beforeAll(async () => {
    if (!isEcfEphemeralTestTarget() || process.env.ALANUBE_ENABLE_REAL_CALLS !== "false") {
      throw Error("OWNED_EPHEMERAL_DATABASE_REQUIRED");
    }
    db = new PrismaService(); await db.$connect();
  });
  beforeEach(() => {
    process.env.DOSA_EMISSION_ENABLED = "true";
    process.env.DOSA_PRODUCTION_EMISSION_ENABLED = "true";
    process.env.DOSA_CONFIRMED_DGII_OUTCOMES_ENABLED = "true";
  });
  afterAll(async () => { process.env = previousEnvironment; await db?.$disconnect(); });

  function quotes(telemetry?: unknown, database: PrismaService = db) {
    const redis = { get: jest.fn().mockResolvedValue(null), set: jest.fn().mockResolvedValue(undefined),
      delByPattern: jest.fn().mockResolvedValue(undefined), isEnabled: jest.fn().mockReturnValue(false) };
    return new CotizacionesService(database, new ConfigService({}), redis as any, {} as any,
      new TaxService(database, new TaxCalculationService()), telemetry as any,
      new PriceListsService(database, new PricingEngineService()));
  }
  function sales() {
    return new SalesService(db, new ConfigService({}), { emitCompany: jest.fn() } as any,
      new TaxService(db, new TaxCalculationService()), new InventoryMutationService(db), undefined, undefined,
      new PriceListsService(db, new PricingEngineService()));
  }
  async function fixture(mode: "NO_TAX" | "TAX_ADDED" | "TAX_INCLUDED" = "NO_TAX") {
    const companyId = randomUUID(), userId = randomUUID();
    await db.company.create({ data: { id: companyId, name: "Synthetic quotation finance", slug: `qafin-${companyId}`,
      taxEnabled: mode !== "NO_TAX", pricesIncludeTax: mode === "TAX_INCLUDED", defaultTaxRate: 0.18 } });
    await db.appConfig.create({ data: { id: randomUUID(), companyId, companyName: "Synthetic issuer",
      rnc: "101000001", address: "Synthetic local address" } });
    await db.user.create({ data: { id: userId, companyId, email: `${userId}@synthetic.test`, passwordHash: "synthetic-unused-hash",
      nombreCompleto: "Synthetic quotation operator", telefono: "0000000000", edad: 30, role: "ADMIN" } });
    const user = { id: userId, companyId, role: "ADMIN" };
    const warehouse = await db.warehouse.create({ data: { companyId, name: "Synthetic warehouse", code: "W1", isDefault: true } });
    const terminal = await db.terminal.create({ data: { companyId, name: "Synthetic terminal", code: "T1", defaultWarehouseId: warehouse.id, isDefault: true } });
    const session = await db.cashSession.create({ data: { companyId, openedByUserId: userId, terminalId: terminal.id, initialAmount: 0, status: "OPEN" } });
    const unit = await db.unitOfMeasure.create({ data: { id: randomUUID(), companyId, code: "KG", name: "Kilogramo", symbol: "kg", category: "WEIGHT", allowDecimals: true, precision: 2 } });
    const product = await db.product.create({ data: { companyId, nombre: "Synthetic quotation product", categoria: "Synthetic QA",
      precio: 100, costo: 50, stock: 10, itemType: "PRODUCT", trackInventory: true, unitOfMeasureId: unit.id } });
    await db.warehouseStock.create({ data: { companyId, warehouseId: warehouse.id, productId: product.id, quantity: 10 } });
    const customer = await db.client.create({ data: { companyId, ownerId: userId, nombre: "Synthetic quotation buyer", telefono: "8095550110" } });
    const dto = { customerId: customer.id, customerName: customer.nombre, customerPhone: customer.telefono,
      items: [{ productId: product.id, qty: 1, unitPrice: mode === "TAX_INCLUDED" ? 118 : 100 }] };
    const checkout = { clientRequestId: randomUUID(), originCashSessionId: session.id, originTerminalId: terminal.id,
      terminalId: terminal.id, saleOccurredAt: new Date().toISOString(), fiscalVoucherType: "NORMAL", paymentMethod: "cash" as const,
      items: [{ productId: product.id, qty: 1, priceSoldUnit: dto.items[0].unitPrice }] };
    return { companyId, user, dto, product, customer, checkout };
  }
  async function enableElectronic(f: Awaited<ReturnType<typeof fixture>>) {
    await db.ecfCompanyConfiguration.create({ data: { companyId: f.companyId, provider: "DOSA", enabled: true,
      environment: "PRODUCTION", productionEnabled: true, certificationStatus: "PRODUCTION_READY", allowedTypes: ["E31", "E32"] } });
    await db.ecfDosaCompanyCredential.create({ data: { companyId: f.companyId, rnc: "101000001", environment: "production", status: "ACTIVE",
      source: "WEBHOOK", keyVersion: 1, ciphertext: "synthetic-never-opened", iv: "synthetic", authTag: "synthetic",
      fingerprint: "a".repeat(64), present: { apiKeyProduccion: true } } });
    await db.ecfDgiiAuthorizedSequence.create({ data: { companyId: f.companyId, environment: "PRODUCTION", documentType: "E31",
      authorizationNumber: "SYNTHETIC", rangeFrom: 1, rangeTo: 10, approvedQuantity: 10, declarationVersion: "local-test",
      expiresAt: new Date("2027-12-31T23:59:59.999Z") } });
    await db.ecfSequence.create({ data: { companyId: f.companyId, environment: "PRODUCTION", documentType: "E31", prefix: "E31", startNumber: 1, nextNumber: 1, endNumber: 10 } });
    await db.client.update({ where: { id: f.customer.id, companyId: f.companyId }, data: { taxId: "130000000" } });
  }
  function assertFinancialRows(quote: any) {
    const sum = (name: string) => quote.items.reduce((total: number, line: any) => total + Number(line[name] ?? 0), 0);
    expect(sum("lineTotal")).toBeCloseTo(Number(quote.total), 8);
    expect(sum("taxableBase")).toBeCloseTo(Number(quote.taxableBase), 8);
    expect(sum("taxAmount")).toBeCloseTo(Number(quote.taxAmount), 8);
    expect(sum("exemptAmount")).toBeCloseTo(Number(quote.exemptAmount), 8);
    if (quote.totalCost != null) {
      expect(sum("subtotalCost")).toBeCloseTo(Number(quote.totalCost), 8);
      expect(sum("profit")).toBeCloseTo(Number(quote.totalProfit), 8);
      expect(Number(quote.totalProfit)).toBeCloseTo(Number(quote.taxableBase) + Number(quote.exemptAmount) - Number(quote.totalCost), 8);
    }
  }

  it.each(["NO_TAX", "TAX_ADDED", "TAX_INCLUDED"] as const)("discount-only edit reconciles every %s line and preserves its id/cost", async mode => {
    const f = await fixture(mode), service = quotes();
    const before = await service.create(f.user, { ...f.dto, globalDiscountAmount: 10 });
    await db.product.update({ where: { id: f.product.id, companyId: f.companyId }, data: { costo: 99, taxRate: 0.16 } });
    const updated = await service.update(f.user, before.id, { globalDiscountAmount: 20 });
    const expected = mode === "NO_TAX" ? 80 : mode === "TAX_ADDED" ? 94.4 : 98;
    expect(Number(updated.total)).toBe(expected);
    expect(updated.items[0].id).toBe(before.items[0].id);
    expect(Number(updated.items[0].costUnitSnapshot)).toBe(50);
    expect(Number(updated.items[0].unitPrice)).toBe(f.dto.items[0].unitPrice);
    if (mode === "NO_TAX") expect(Number(updated.subtotal)).toBe(100);
    assertFinancialRows(updated);
    const sale = await sales().create(f.user, { ...f.checkout, sourceQuotationId: updated.id, expectedTotalSold: expected });
    expect(Number(sale.totalSold)).toBe(expected);
    expect(Number(sale.totalProfit)).toBe(Number(updated.totalProfit));
    expect(sale.items.reduce((sum, line) => sum + Number(line.subtotalSold), 0)).toBeCloseTo(expected, 8);
  });
  it("an edited quotation prepares one coherent E31 without external emission", async () => {
    const f = await fixture("TAX_ADDED"), service = quotes(); await enableElectronic(f);
    const quote = await service.create(f.user, { ...f.dto, globalDiscountAmount: 10 });
    const updated = await service.update(f.user, quote.id, { globalDiscountAmount: 20 });
    const sale = await sales().create(f.user, { ...f.checkout, sourceQuotationId: quote.id,
      fiscalVoucherType: "E31", expectedTotalSold: 94.4, sequenceDueDate: "2027-12-31" });
    expect(Number(sale.totalProfit)).toBe(Number(updated.totalProfit));
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId, sourceId: sale.id } })).toBe(1);
    expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId, operation: "SEND_TO_PROVIDER" } })).toBe(0);
  });
  it.each(["foreign", "deleted"])("rejects a %s customer on header-only edits without changing the quotation", async kind => {
    const f = await fixture(), other = await fixture(), service = quotes();
    if (kind === "deleted") await db.client.update({ where: { id: f.customer.id, companyId: f.companyId }, data: { isDeleted: true } });
    const quote = await service.create(other.user, other.dto);
    const id = kind === "foreign" ? f.customer.id : (await db.client.create({ data: { companyId: other.companyId, ownerId: other.user.id,
      nombre: "Synthetic deleted buyer", telefono: "8095550111", isDeleted: true } })).id;
    await expect(service.update(other.user, quote.id, { customerId: id })).rejects.toThrow("no pertenece");
    expect((await db.cotizacion.findFirstOrThrow({ where: { id: quote.id, companyId: other.companyId } })).customerId).toBe(other.customer.id);
  });
  async function wholesale() {
    const f = await fixture();
    const plan = await db.licensePlan.create({ data: { code: `QF-${randomUUID().slice(0, 24)}`, name: "Synthetic wholesale plan",
      monthlyPrice: 0, maxUsers: 10, maxProducts: 100, maxWarehouses: 2, wholesale: true, taxes: true, ecf: true } });
    await db.company.update({ where: { id: f.companyId }, data: { planCode: plan.code, planCatalogVersion: plan.version, wholesalePriceListsEnabled: true } });
    const lists = await Promise.all([80, 60].map(async price => {
      const list = await db.priceList.create({ data: { companyId: f.companyId, name: `Synthetic list ${price}` } });
      await db.priceListProductRule.create({ data: { companyId: f.companyId, priceListId: list.id, productId: f.product.id,
        mode: "FIXED_PRICE", fixedPrice: price, minQuantity: 1 } });
      return list;
    }));
    await db.client.update({ where: { id: f.customer.id, companyId: f.companyId }, data: { defaultPriceListId: lists[0].id } });
    const second = await db.client.create({ data: { companyId: f.companyId, ownerId: f.user.id, nombre: "Synthetic second buyer",
      telefono: "8095550112", defaultPriceListId: lists[1].id } });
    return { ...f, lists, second };
  }
  it("a header-only explicit list selection reprices stored lines and persists that list", async () => {
    const f = await wholesale(), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, items: [{ productId: f.product.id, qty: 2, unitPrice: 80 }] });
    const updated = await service.update(f.user, quote.id, { priceListId: f.lists[1].id, priceListManualOverride: true });
    expect(updated.priceListId).toBe(f.lists[1].id); expect(updated.priceListManualOverride).toBe(true);
    expect(updated.items[0].id).toBe(quote.items[0].id); expect(Number(updated.items[0].unitPrice)).toBe(60);
    expect(Number(updated.total)).toBe(120); assertFinancialRows(updated);
  });
  it("a customer-only edit uses the new default list when the quotation is automatic", async () => {
    const f = await wholesale(), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, items: [{ productId: f.product.id, qty: 2, unitPrice: 80 }] });
    const updated = await service.update(f.user, quote.id, { customerId: f.second.id });
    expect(updated.priceListId).toBe(f.lists[1].id); expect(updated.priceListManualOverride).toBe(false);
    expect(Number(updated.total)).toBe(120); assertFinancialRows(updated);
  });
  it("manual list selection remains explicit when changing the customer", async () => {
    const f = await wholesale(), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, priceListId: f.lists[1].id, priceListManualOverride: true,
      items: [{ productId: f.product.id, qty: 2, unitPrice: 60 }] });
    const updated = await service.update(f.user, quote.id, { customerId: f.second.id });
    expect(updated.priceListId).toBe(f.lists[1].id); expect(Number(updated.total)).toBe(120);
  });
  it("clears old pricing traces when the new customer has no default list", async () => {
    const f = await wholesale(), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, items: [{ productId: f.product.id, qty: 2, unitPrice: 80 }] });
    await db.client.update({ where: { id: f.second.id, companyId: f.companyId }, data: { defaultPriceListId: null } });
    const updated = await service.update(f.user, quote.id, { customerId: f.second.id });
    expect(updated.priceListId).toBeNull(); expect(Number(updated.total)).toBe(200);
    expect(updated.items[0].appliedPriceListId).toBeNull(); expect(updated.items[0].appliedPricingSnapshot).toBeNull();
    assertFinancialRows(updated);
  });
  it("switching off a manual list selection returns to the current customer's default", async () => {
    const f = await wholesale(), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, priceListId: f.lists[1].id, priceListManualOverride: true,
      items: [{ productId: f.product.id, qty: 2, unitPrice: 60 }] });
    const updated = await service.update(f.user, quote.id, { priceListManualOverride: false });
    expect(updated.priceListId).toBe(f.lists[0].id); expect(updated.priceListManualOverride).toBe(false);
    expect(Number(updated.total)).toBe(160); assertFinancialRows(updated);
  });
  it("preserves a manual unit price on a new customer list and validates current discount authority", async () => {
    const f = await wholesale(), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, items: [{ productId: f.product.id, qty: 2, unitPrice: 70, manualUnitPriceOverride: true }] });
    await expect(service.update({ ...f.user, role: "VENDEDOR", userPermissions: {}, adminAuthorized: true }, quote.id,
      { customerId: f.second.id })).rejects.toThrow("permiso");
    const updated = await service.update(f.user, quote.id, { customerId: f.second.id });
    expect(Number(updated.total)).toBe(140);
    expect(updated.items[0].appliedPricingSnapshot).toMatchObject({ manualUnitPriceOverride: true, resolvedListUnitPrice: "60" });
  });
  it("rejects a forbidden header-only manual list selection", async () => {
    const f = await wholesale(), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, items: [{ productId: f.product.id, qty: 2, unitPrice: 80 }] });
    await expect(service.update({ ...f.user, role: "VENDEDOR", userPermissions: {} }, quote.id,
      { priceListId: f.lists[1].id, priceListManualOverride: true })).rejects.toThrow("permiso");
    expect((await db.cotizacion.findFirstOrThrow({ where: { id: quote.id, companyId: f.companyId } })).priceListId).toBe(f.lists[0].id);
  });
  it("rounds fractional line costs before totals and keeps cost/profit unchanged on conversion", async () => {
    const f = await fixture(), service = quotes();
    await db.product.update({ where: { id: f.product.id, companyId: f.companyId }, data: { costo: 1.15 } });
    const quote = await service.create(f.user, { ...f.dto, items: [0, 1].map(() => ({ productId: f.product.id, qty: 0.1, unitPrice: 10 })) });
    expect(Number(quote.totalCost)).toBe(0.24); expect(Number(quote.totalProfit)).toBe(1.76); assertFinancialRows(quote);
    expect(quote.items.every(line => Number(line.subtotalCost) === 0.12 && Number(line.profit) === 0.88)).toBe(true);
    const sale = await sales().create(f.user, { ...f.checkout, sourceQuotationId: quote.id,
      items: [0, 1].map(() => ({ productId: f.product.id, qty: 0.1, priceSoldUnit: 10 })) });
    expect(Number(sale.totalCost)).toBe(0.24); expect(Number(sale.totalProfit)).toBe(1.76);
  });
  it("keeps unknown cost/profit unknown after a discount edit", async () => {
    const f = await fixture(), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, items: [{ productName: "Synthetic unknown-cost line", qty: 1, unitPrice: 100 }] });
    const updated = await service.update(f.user, quote.id, { globalDiscountAmount: 20 });
    expect(updated.totalCost).toBeNull(); expect(updated.totalProfit).toBeNull(); expect(updated.items[0].profit).toBeNull();
    assertFinancialRows(updated);
  });
  it("a note-only edit freezes historical costs, taxes and item identity", async () => {
    const f = await fixture("TAX_ADDED"), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, globalDiscountAmount: 10 });
    await db.company.update({ where: { id: f.companyId }, data: { taxEnabled: false } });
    await db.product.update({ where: { id: f.product.id, companyId: f.companyId }, data: { costo: 99, taxRate: 0.16 } });
    const updated = await service.update(f.user, quote.id, { note: "Synthetic note" });
    expect(updated.items).toEqual(quote.items); expect(updated.total).toEqual(quote.total); expect(updated.totalProfit).toEqual(quote.totalProfit);
    expect(updated.fiscalTaxEnabled).toBe(true);
  });
  it("rolls back the header and every edited snapshot if the transaction fails", async () => {
    const f = await fixture("TAX_ADDED"), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, globalDiscountAmount: 10 });
    const failing = quotes({ enqueueBusinessEvent: jest.fn().mockRejectedValue(new Error("Synthetic rollback")) });
    await expect(failing.update(f.user, quote.id, { globalDiscountAmount: 20 })).rejects.toThrow("Synthetic rollback");
    const saved = await db.cotizacion.findFirstOrThrow({ where: { id: quote.id, companyId: f.companyId }, include: { items: { orderBy: { createdAt: "asc" } } } });
    expect(Number(saved.total)).toBe(106.2); expect(saved.items).toEqual(quote.items);
  });
  function delayInitialQuoteRead(quoteId: string) {
    let notifyRead!: () => void, release!: () => void;
    const read = new Promise<void>(resolve => { notifyRead = resolve; });
    const gate = new Promise<void>(resolve => { release = resolve; });
    let delayed = false;
    const database = db.$extends({ query: { cotizacion: {
      async findFirst({ args, query }) {
        const result = await query(args);
        if (!delayed && args.where?.id === quoteId && args.include?.items) {
          delayed = true; notifyRead(); await gate;
        }
        return result;
      },
    } } });
    return { read, release, database: database as unknown as PrismaService };
  }
  it("a stale note-only edit preserves the concurrently committed financial snapshot", async () => {
    const f = await fixture("TAX_ADDED"), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, globalDiscountAmount: 10 });
    const delayed = delayInitialQuoteRead(quote.id);
    const note = quotes(undefined, delayed.database).update(f.user, quote.id, { note: "Synthetic later note" });
    await delayed.read;
    try { await service.update(f.user, quote.id, { globalDiscountAmount: 20 }); }
    finally { delayed.release(); }
    const updated = await note;
    const saved = await db.cotizacion.findFirstOrThrow({ where: { id: quote.id, companyId: f.companyId }, include: { items: true } });
    expect(updated.note).toBe("Synthetic later note"); expect(saved.note).toBe("Synthetic later note");
    expect(Number(updated.total)).toBe(94.4); expect(Number(saved.total)).toBe(94.4);
    expect(Number(saved.globalDiscountAmount)).toBe(20); expect(Number(saved.totalProfit)).toBe(30);
    expect(saved.items[0].id).toBe(quote.items[0].id); assertFinancialRows(saved);
  });
  it("a stale discount-only edit receives a typed conflict and preserves the winner's rows", async () => {
    const f = await fixture("TAX_ADDED"), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, globalDiscountAmount: 10 });
    const delayed = delayInitialQuoteRead(quote.id);
    const later = quotes(undefined, delayed.database).update(f.user, quote.id, { globalDiscountAmount: 30 });
    await delayed.read;
    try { await service.update(f.user, quote.id, { globalDiscountAmount: 20 }); }
    finally { delayed.release(); }
    await expect(later).rejects.toMatchObject({ status: 409, response: { code: "QUOTATION_VERSION_CONFLICT" } });
    const saved = await db.cotizacion.findFirstOrThrow({ where: { id: quote.id, companyId: f.companyId }, include: { items: true } });
    expect(Number(saved.total)).toBe(94.4); expect(Number(saved.globalDiscountAmount)).toBe(20);
    expect(saved.items[0].id).toBe(quote.items[0].id); assertFinancialRows(saved);
  });
  it("a stale edit after item replacement conflicts before touching obsolete item IDs", async () => {
    const f = await fixture("TAX_ADDED"), service = quotes();
    const quote = await service.create(f.user, { ...f.dto, globalDiscountAmount: 10 });
    const delayed = delayInitialQuoteRead(quote.id);
    const later = quotes(undefined, delayed.database).update(f.user, quote.id, { globalDiscountAmount: 20 });
    await delayed.read;
    try { await service.update(f.user, quote.id, { items: [{ productId: f.product.id, qty: 1, unitPrice: 200 }] }); }
    finally { delayed.release(); }
    await expect(later).rejects.toMatchObject({ status: 409, response: { code: "QUOTATION_VERSION_CONFLICT" } });
    const saved = await db.cotizacion.findFirstOrThrow({ where: { id: quote.id, companyId: f.companyId }, include: { items: true } });
    expect(Number(saved.total)).toBe(224.2); expect(Number(saved.items[0].unitPrice)).toBe(200);
    expect(saved.items[0].id).not.toBe(quote.items[0].id); assertFinancialRows(saved);
  });
});
