import { randomUUID } from "node:crypto";
import { ConfigService } from "@nestjs/config";
import { PrismaService } from "../prisma/prisma.service";
import { TaxService } from "../tax/tax.service";
import { TaxCalculationService } from "../tax/tax-calculation.service";
import { InventoryMutationService } from "../inventory/inventory-mutation.service";
import { EcfPreparationService } from "../ecf/documents/ecf-preparation.service";
import { isEcfEphemeralTestTarget } from "../ecf/ecf-local-target";
import { SalesService } from "./sales.service";
import * as fiscalMapper from "../ecf/fiscal-core/alanube-dom.mapper";
import { EcfSaleFiscalAdapter } from "../ecf/pos/ecf-sale-fiscal.adapter";
import { mapSaleSnapshotToEcfDocument } from "../ecf/pos/ecf-sale-adapter";
import { mapEcfToDosaDraft } from "../ecf/provider/dosa/dosa-ecf.mapper";
import { OpenSalesTicketsService } from "./open-sales-tickets.service";

const local = process.env.ECF_POSTGRES_UAT === "true" ? describe : describe.skip;
local("atomic electronic checkout on owned PostgreSQL, with no external emission", () => {
  let db: PrismaService;
  let sales: SalesService;
  const env = { ...process.env };
  beforeAll(async () => {
    if (!isEcfEphemeralTestTarget() || process.env.ALANUBE_ENABLE_REAL_CALLS !== "false") throw Error("OWNED_EPHEMERAL_DATABASE_REQUIRED");
    db = new PrismaService(); await db.$connect();
    sales = new SalesService(db, new ConfigService({}), { emitCompany: jest.fn() } as any,
      new TaxService(db, new TaxCalculationService()), new InventoryMutationService(db));
  });
  beforeEach(() => {
    process.env.DOSA_EMISSION_ENABLED = "true";
    process.env.DOSA_PRODUCTION_EMISSION_ENABLED = "true";
    process.env.DOSA_CONFIRMED_DGII_OUTCOMES_ENABLED = "true";
  });
  afterAll(async () => { process.env = env; await db?.$disconnect(); });
  async function fixture(capacity = 10) {
    const companyId = randomUUID(), userId = randomUUID();
    await db.company.create({ data: { id: companyId, name: "Synthetic atomic checkout", slug: `atomic-${companyId}`, taxEnabled: true, defaultTaxRate: 0.18, pricesIncludeTax: false } });
    await db.appConfig.create({ data: { id: randomUUID(), companyId, companyName: "Synthetic issuer", rnc: "101000001", address: "Synthetic local address" } });
    await db.user.create({ data: { id: userId, companyId, email: `${userId}@synthetic.test`, passwordHash: "synthetic-unused-hash", nombreCompleto: "Synthetic operator", telefono: "0000000000", edad: 30, role: "ADMIN" } });
    const user = { id: userId, companyId, role: "ADMIN" };
    await db.ecfCompanyConfiguration.create({ data: { companyId, provider: "DOSA", enabled: true, environment: "PRODUCTION", productionEnabled: true, certificationStatus: "PRODUCTION_READY", allowedTypes: ["E31", "E32", "E34"] } });
    await db.ecfDosaCompanyCredential.create({ data: { companyId, rnc: "101000001", environment: "production", status: "ACTIVE", source: "WEBHOOK", keyVersion: 1,
      ciphertext: "synthetic-never-opened", iv: "synthetic", authTag: "synthetic", fingerprint: "a".repeat(64), present: { apiKeyProduccion: true } } });
    for (const documentType of ["E31", "E32"]) {
      await db.ecfDgiiAuthorizedSequence.create({ data: { companyId, environment: "PRODUCTION", documentType, authorizationNumber: "SYNTHETIC", rangeFrom: 1, rangeTo: 10, approvedQuantity: 10, declarationVersion: "local-test", expiresAt: documentType === "E31" ? new Date("2027-12-31T23:59:59.999Z") : null } });
      await db.ecfSequence.create({ data: { companyId, environment: "PRODUCTION", documentType, prefix: documentType, startNumber: 1, nextNumber: 1, endNumber: capacity } });
    }
    const warehouse = await db.warehouse.create({ data: { companyId, name: "Synthetic warehouse", code: "W1", isDefault: true } });
    const terminal = await db.terminal.create({ data: { companyId, name: "Synthetic terminal", code: "T1", defaultWarehouseId: warehouse.id, isDefault: true } });
    const session = await db.cashSession.create({ data: { companyId, openedByUserId: userId, terminalId: terminal.id, initialAmount: 0, status: "OPEN" } });
    const unit = await db.unitOfMeasure.create({ data: { id: randomUUID(), companyId, code: "UNIT", name: "Unidad", symbol: "u", category: "COUNT" } });
    const product = await db.product.create({ data: { companyId, nombre: "Synthetic tracked product", categoria: "Synthetic QA", precio: 100, costo: 50, stock: 10, itemType: "PRODUCT", trackInventory: true, unitOfMeasureId: unit.id } });
    await db.warehouseStock.create({ data: { companyId, warehouseId: warehouse.id, productId: product.id, quantity: 10 } });
    const dto = { clientRequestId: randomUUID(), originCashSessionId: session.id, originTerminalId: terminal.id, terminalId: terminal.id, saleOccurredAt: new Date().toISOString(), fiscalVoucherType: "E31", sequenceDueDate: "2027-12-31",
      fiscalCustomerTaxId: "130000000", fiscalCustomerName: "Synthetic buyer", paymentMethod: "cash" as const,
      items: [{ productId: product.id, qty: 1, priceSoldUnit: 100, costUnitSnapshot: 50 }] };
    return { companyId, user, dto, product, warehouse };
  }
  async function expectUntouched(f: Awaited<ReturnType<typeof fixture>>) {
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.cashMovement.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.inventoryMovement.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.ecfSequenceAuditLog.count({ where: { companyId: f.companyId } })).toBe(0);
    expect((await db.product.findFirstOrThrow({ where: { companyId: f.companyId, id: f.product.id } })).stock.toString()).toBe("10");
    expect((await db.ecfSequence.findFirstOrThrow({ where: { companyId: f.companyId, documentType: "E31" } })).nextNumber).toBe(1);
  }
  it("serializes initial ticket writes even when the company state row does not exist", async () => {
    const f = await fixture();
    const delayed = db.$extends({ query: { openSalesTicketState: {
      async findUnique({ args, query }) {
        const value = await query(args);
        // Enlarge the real race window after the read, not a mock transaction.
        await new Promise(resolve => setTimeout(resolve, 50));
        return value;
      },
    } } });
    const tickets = new OpenSalesTicketsService(delayed as unknown as PrismaService);
    const stamp = new Date().toISOString();
    const rows = Array.from({ length: 8 }, (_, index) => ({
      id: `device-${index}`, title: `Device ${index}`, updatedAt: stamp,
      items: [{ qty: 1 }],
    }));
    await Promise.all(rows.map(row => tickets.mergeState(f.user, { tickets: [row] })));
    await Promise.all(rows.slice(0, 4).map(row => tickets.replaceState(f.user, { tickets: [row] })));
    const saved = await tickets.getState(f.user);
    expect(saved.tickets.map((row: any) => row.id).sort())
      .toEqual(rows.map(row => row.id).sort());
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(0);
  });

  it.each(["DOSA_EMISSION_ENABLED", "DOSA_PRODUCTION_EMISSION_ENABLED", "DOSA_CONFIRMED_DGII_OUTCOMES_ENABLED"])("rejects %s=false before financial or inventory writes", async key => {
    const f = await fixture(); process.env[key] = "false";
    await expect(sales.create(f.user, f.dto)).rejects.toThrow(); await expectUntouched(f);
  });
  it.each(["E31", "E32", "NORMAL"])("settles a shared %s ticket only once across devices and survives a lost response", async type => {
    const f = await fixture();
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    const ticket = `shared-${randomUUID()}`;
    const tickets = new OpenSalesTicketsService(db);
    await tickets.mergeState(f.user, { activeId: ticket, tickets: [
      { id: ticket, updatedAt: new Date().toISOString(), items: [{ qty: 1 }] },
    ] });
    const drafts = [0, 1].map(() => ({ ...f.dto, fiscalVoucherType: type,
      clientRequestId: `pos_${randomUUID()}`, posTicketId: ticket, deviceFingerprint: randomUUID() }));
    const results = await Promise.allSettled(drafts.map(dto => sales.create(f.user, dto)));
    expect(results.filter(r => r.status === "fulfilled")).toHaveLength(1);
    const failure = results.find(r => r.status === "rejected") as PromiseRejectedResult;
    expect(failure.reason.getResponse()).toMatchObject({ code: "POS_TICKET_ALREADY_SETTLED" });
    const winnerIndex = results.findIndex(r => r.status === "fulfilled");
    const sale = (results[winnerIndex] as PromiseFulfilledResult<any>).value;
    const replay = await sales.create(f.user, drafts[winnerIndex]);
    expect(replay.id).toBe(sale.id);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.inventoryMovement.count({ where: { companyId: f.companyId } })).toBe(1);
    expect((await db.product.findFirstOrThrow({ where: { companyId: f.companyId, id: f.product.id } })).stock.toString()).toBe("9");
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(type === "NORMAL" ? 0 : 1);
    if (type !== "NORMAL") {
      expect((await db.ecfSequence.findFirstOrThrow({ where: { companyId: f.companyId, documentType: type } })).nextNumber).toBe(2);
    }
    const closed = await tickets.getState(f.user);
    expect((closed.tickets as any[]).find(row => row.id === ticket).deletedAt).toBeTruthy();
    // A stale device with a future clock cannot reopen a settled account.
    const merged = await tickets.mergeState(f.user, { tickets: [
      { id: ticket, updatedAt: "2099-01-01T00:00:00Z", items: [{ qty: 1 }] },
    ] });
    expect((merged.tickets as any[]).find(row => row.id === ticket).deletedAt).toBeTruthy();
    expect(merged.activeId).toBeNull();
    await expect(sales.create(f.user, { ...drafts[0], clientRequestId: `pos_${randomUUID()}` }))
      .rejects.toThrow("ya fue cobrado");
  });
  it("keeps the shared ticket open when fiscal preparation rolls back, then allows the original retry", async () => {
    const f = await fixture(); const ticket = randomUUID();
    const tickets = new OpenSalesTicketsService(db);
    await tickets.mergeState(f.user, { activeId: ticket, tickets: [{ id: ticket, items: [{ qty: 1 }] }] });
    const dto = { ...f.dto, posTicketId: ticket };
    await db.appConfig.updateMany({ where: { companyId: f.companyId }, data: { address: "" } });
    await expect(sales.create(f.user, dto)).rejects.toThrow();
    await expectUntouched(f);
    expect((await tickets.getState(f.user)).activeId).toBe(ticket);
    await db.appConfig.updateMany({ where: { companyId: f.companyId }, data: { address: "Synthetic local address" } });
    expect((await sales.create(f.user, dto)).posTicketId).toBe(ticket);
  });
  it("rolls back all financial effects if the atomic shared-ticket close fails", async () => {
    const f = await fixture();
    const close = jest.spyOn(OpenSalesTicketsService.prototype, "closeSettledTicketInTransaction")
      .mockRejectedValueOnce(new Error("Injected local ticket-state write failure"));
    try { await expect(sales.create(f.user, { ...f.dto, posTicketId: randomUUID() })).rejects.toThrow("ticket-state"); }
    finally { close.mockRestore(); }
    await expectUntouched(f);
  });
  it("scopes equal shared-ticket identifiers to their own companies", async () => {
    const a = await fixture(), b = await fixture(); const ticket = randomUUID();
    const first = await sales.create(a.user, { ...a.dto, posTicketId: ticket });
    const second = await sales.create(b.user, { ...b.dto, posTicketId: ticket });
    expect(first.id).not.toBe(second.id);
    expect(first.companyId).toBe(a.companyId); expect(second.companyId).toBe(b.companyId);
  });
  it("prevents two authorized users from settling the same company ticket twice", async () => {
    const f = await fixture(); const secondId = randomUUID();
    await db.user.create({ data: { id: secondId, companyId: f.companyId,
      email: `${secondId}@synthetic.test`, passwordHash: "synthetic-unused-hash", nombreCompleto: "Second synthetic operator",
      telefono: "0000000000", edad: 30, role: "ADMIN" } });
    const ticket = randomUUID();
    const secondSession = await db.cashSession.create({ data: { companyId: f.companyId,
      openedByUserId: secondId, terminalId: f.dto.terminalId, initialAmount: 0, status: "OPEN" } });
    const results = await Promise.allSettled([
      sales.create(f.user, { ...f.dto, posTicketId: ticket }),
      sales.create({ ...f.user, id: secondId }, { ...f.dto, originCashSessionId: secondSession.id,
        clientRequestId: randomUUID(), posTicketId: ticket }),
    ]);
    expect(results.filter(row => row.status === "fulfilled")).toHaveLength(1);
    expect((results.find(row => row.status === "rejected") as PromiseRejectedResult).reason.getResponse())
      .toMatchObject({ code: "POS_TICKET_ALREADY_SETTLED" });
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(1);
  });
  it("blocks obsolete new POS requests before writes but preserves confirmed legacy replays", async () => {
    const f = await fixture();
    const dto = { ...f.dto, clientRequestId: `pos_${randomUUID()}` };
    await expect(sales.create(f.user, dto)).rejects.toThrow("Actualiza FullPOS");
    await expectUntouched(f);
    // A previously confirmed non-POS identity remains readable by its old contract.
    const first = await sales.create(f.user, f.dto);
    const oldKey = `pos_${randomUUID()}`;
    await db.sale.update({ where: { id: first.id, companyId: f.companyId }, data: { clientRequestId: oldKey } });
    const replay = await sales.create(f.user, { ...f.dto, clientRequestId: oldKey }, { platform: "windows", appVersion: "1.0.8" });
    expect(replay.id).toBe(first.id);
    expect(replay.posTicketId).toBeNull();
  });
  it("rejects a cashier without fiscal permission even with a valid cash session", async () => {
    const f = await fixture();
    await expect(sales.create({ ...f.user, role: "CAJERO", userPermissions: {} }, f.dto)).rejects.toThrow("permiso");
    await expectUntouched(f);
  });
  it("requires explicit production activation for this certified company", async () => {
    const f = await fixture();
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { productionEnabled: false } });
    await expect(sales.create(f.user, f.dto)).rejects.toThrow(); await expectUntouched(f);
  });
  it("requires this company's production credential, not its TEST key", async () => {
    const f = await fixture();
    await db.ecfDosaCompanyCredential.updateMany({ where: { companyId: f.companyId }, data: { present: { apiKeyTest: true } } });
    await expect(sales.create(f.user, f.dto)).rejects.toThrow(); await expectUntouched(f);
  });
  it("rolls back sale, stock and numbering when fiscal validation fails after local sale construction", async () => {
    const f = await fixture();
    await db.appConfig.updateMany({ where: { companyId: f.companyId }, data: { address: "" } });
    await expect(sales.create(f.user, f.dto)).rejects.toThrow(); await expectUntouched(f);
  });
  it.each(["E31", "E32"])("commits one %s and one sale, and replays both without another allocation", async type => {
    const f = await fixture(); const dto = { ...f.dto, fiscalVoucherType: type };
    const first = await sales.create(f.user, dto), second = await sales.create(f.user, dto);
    expect(first.id).toBe(second.id);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId, sourceId: first.id } })).toBe(1);
    expect(await db.ecfSequenceAuditLog.count({ where: { companyId: f.companyId, type, action: "ALLOCATED" } })).toBe(1);
    expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId, operation: "SEND_TO_PROVIDER" } })).toBe(0);
    const preparation = new EcfPreparationService(db);
    const input = { saleId: first.id, paymentType: 1 as const, incomeType: 1 as const, sequenceDueDate: dto.sequenceDueDate };
    expect((type === "E31" ? await preparation.prepareFromSale(f.user, { ...input, documentType: "E31" }) : await preparation.prepareConsumoFromSale(f.user, { ...input, documentType: "E32" })).ok).toBe(true);
    expect((await db.ecfSequence.findFirstOrThrow({ where: { companyId: f.companyId, documentType: type } })).nextNumber).toBe(2);
  });
  it("also rolls back numbering when mapping fails after allocation", async () => {
    const f = await fixture();
    const mapping = jest.spyOn(fiscalMapper, "mapEcfToAlanubeDom").mockReturnValueOnce({ schemaValidation: { ok: false } } as never);
    try { await expect(sales.create(f.user, f.dto)).rejects.toMatchObject({
      response: { code: "ECF_EMISSION_CONTRACT_BLOCKED", message: expect.stringContaining("No se registró la venta") },
    }); }
    finally { mapping.mockRestore(); }
    await expectUntouched(f);
  });
  it("uses the own declared expiry without a checkout date and leaves the legacy range's metadata intact", async () => {
    const f = await fixture();
    const { sequenceDueDate, ...withoutDate } = f.dto;
    const sale = await sales.create(f.user, withoutDate);
    expect(sale.ncfExpirationDate?.toISOString()).toBe("2027-12-31T23:59:59.999Z");
    const document = await db.ecfElectronicDocument.findFirstOrThrow({where:{companyId:f.companyId,sourceId:sale.id}});
    expect((document.payloadSummary as any).emission.payload.idDoc.sequenceDueDate).toBe(sequenceDueDate);
    const range = await db.ecfSequence.findFirstOrThrow({where:{companyId:f.companyId,documentType:"E31",environment:"PRODUCTION"}});
    expect(range.validUntil).toBeNull();expect(range.startNumber).toBe(1);expect(range.endNumber).toBe(10);expect(range.nextNumber).toBe(2);
  });
  it.each(["PRODUCT", "SERVICE"] as const)("prepares a manual %s without touching stock and retains idempotency", async manualItemType => {
    const f = await fixture();
    const dto = { ...f.dto, items: [{ productName: "Synthetic manual line", qty: 1, priceSoldUnit: 100, costUnitSnapshot: 0, manualItemType }] };
    const sale = await sales.create(f.user, dto);
    const replay = await sales.create(f.user, dto);
    expect(replay.id).toBe(sale.id);
    expect(sale.items[0].itemTypeSnapshot).toBe(manualItemType);
    expect(sale.items[0].inventoryTrackedSnapshot).toBe(false);
    expect(await db.ecfElectronicDocument.count({where:{companyId:f.companyId,sourceId:sale.id}})).toBe(1);
    expect(await db.inventoryMovement.count({where:{companyId:f.companyId}})).toBe(0);
    expect(await db.ecfSequenceAuditLog.count({where:{companyId:f.companyId,action:"ALLOCATED"}})).toBe(1);
    const snapshot = await new EcfSaleFiscalAdapter(db).build(f.user,
      {saleId:sale.id,documentType:"E31"});
    expect(snapshot.ok).toBe(true);
    if (!snapshot.ok) throw Error(snapshot.code);
    const json = mapEcfToDosaDraft(mapSaleSnapshotToEcfDocument(snapshot.value.snapshot),
      {encf:"E310000000001",paymentType:1,incomeType:1,sequenceDueDate:f.dto.sequenceDueDate});
    expect(json.ok).toBe(true);
    if (!json.ok) throw Error(json.blockedReason);
    expect(json.draft.body.detallesItems[0].indicadorBienoServicio).toBe(manualItemType === "PRODUCT" ? 1 : 2);
    expect(await db.ecfElectronicDocumentAttempt.count({where:{companyId:f.companyId,operation:"SEND_TO_PROVIDER"}})).toBe(0);
  });
  it("rejects an old client's unclassified manual E31 before creating financial records", async () => {
    const f = await fixture();
    await expect(sales.create(f.user, { ...f.dto, items: [{ productName: "Unclassified", qty: 1, priceSoldUnit: 100, costUnitSnapshot: 0 }] }))
      .rejects.toThrow("Producto o Servicio");
    await expectUntouched(f);
  });
  it.each([23000, 23300])("keeps a manual RD$%s checkout fiscal after rejection and correction, with included tax", async amount => {
    for (const manualItemType of ["PRODUCT", "SERVICE"] as const) {
      const f = await fixture();
      await db.company.update({ where: { id: f.companyId }, data: { pricesIncludeTax: true } });
      const ticket = randomUUID();
      const tickets = new OpenSalesTicketsService(db);
      await tickets.mergeState(f.user, { activeId: ticket, tickets: [{ id: ticket, items: [{ qty: 1 }] }] });
      const dto = { ...f.dto, posTicketId: ticket, paymentMethod: "transfer" as const,
        paymentTransferAmount: amount, expectedTotalSold: amount,
        items: [{ productName: "Synthetic camera system", qty: 1, priceSoldUnit: amount,
          costUnitSnapshot: 0, manualItemType }] };
      await db.appConfig.updateMany({ where: { companyId: f.companyId }, data: { address: "" } });
      await expect(sales.create(f.user, dto)).rejects.toThrow();
      await expectUntouched(f);
      expect((await tickets.getState(f.user)).activeId).toBe(ticket);
      await db.appConfig.updateMany({ where: { companyId: f.companyId }, data: { address: "Synthetic local address" } });
      const sale = await sales.create(f.user, dto);
      expect(sale.fiscalVoucherType).toBe("E31");
      expect(Number(sale.totalSold)).toBe(amount);
      expect(Number(sale.taxAmount)).toBeCloseTo(amount - amount / 1.18, 2);
      expect(sale.items[0].itemTypeSnapshot).toBe(manualItemType);
      expect(sale.items[0].inventoryTrackedSnapshot).toBe(false);
      expect((await sales.create(f.user, dto)).id).toBe(sale.id);
      expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
      expect(await db.inventoryMovement.count({ where: { companyId: f.companyId } })).toBe(0);
      expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId, sourceId: sale.id } })).toBe(1);
      expect(await db.ecfSequenceAuditLog.count({ where: { companyId: f.companyId, action: "ALLOCATED" } })).toBe(1);
      expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId, operation: "SEND_TO_PROVIDER" } })).toBe(0);
      const snapshot = await new EcfSaleFiscalAdapter(db).build(f.user, { saleId: sale.id, documentType: "E31" });
      expect(snapshot.ok).toBe(true);
      if (!snapshot.ok) throw Error(snapshot.code);
      const draft = mapEcfToDosaDraft(mapSaleSnapshotToEcfDocument(snapshot.value.snapshot),
        { encf: "E310000000001", paymentType: 1, incomeType: 1, sequenceDueDate: f.dto.sequenceDueDate });
      expect(draft.ok).toBe(true);
      if (!draft.ok) throw Error(draft.blockedReason);
      expect(draft.draft.body.detallesItems[0].indicadorBienoServicio).toBe(manualItemType === "PRODUCT" ? 1 : 2);
      expect((await tickets.getState(f.user)).activeId).toBeNull();
    }
  });
  it("continues to allow a normal manual sale without fiscal classification", async () => {
    const f = await fixture();
    await db.ecfCompanyConfiguration.update({where:{companyId:f.companyId},
      data:{allowSalesWithoutEcf:true}});
    const sale = await sales.create(f.user, { ...f.dto, fiscalVoucherType: "NORMAL",
      items: [{ productName: "Normal manual", qty: 1, priceSoldUnit: 100, costUnitSnapshot: 0 }] });
    expect(sale.fiscalVoucherType).toBe("NORMAL");
    expect(sale.taxAmount.toString()).toBe("18");
    expect(await db.ecfElectronicDocument.count({where:{companyId:f.companyId}})).toBe(0);
  });
  it("rejects a client date different from its own authorization before any business effect", async () => {
    const f = await fixture();
    await expect(sales.create(f.user,{...f.dto,sequenceDueDate:"2030-12-31"})).rejects.toThrow("coincidir");
    await expectUntouched(f);
  });
  it.each([null,new Date("2000-01-01")])("blocks missing/expired declared E31 dates (%s) without allocating", async expiresAt => {
    const f = await fixture();
    await db.ecfDgiiAuthorizedSequence.updateMany({where:{companyId:f.companyId,environment:"PRODUCTION",documentType:"E31"},data:{expiresAt}});
    await expect(sales.create(f.user,f.dto)).rejects.toThrow();await expectUntouched(f);
  });
  it("concurrent checkouts cannot leave an unprepared sale when the final number is consumed", async () => {
    const f = await fixture(1);
    const attempts = await Promise.allSettled([sales.create(f.user, f.dto),
      sales.create(f.user, { ...f.dto, clientRequestId: randomUUID() })]);
    expect(attempts.filter(attempt => attempt.status === "fulfilled")).toHaveLength(1);
    expect(attempts.filter(attempt => attempt.status === "rejected")).toHaveLength(1);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId, documentType: "E31" } })).toBe(1);
    expect((await db.product.findFirstOrThrow({ where: { companyId: f.companyId, id: f.product.id } })).stock.toString()).toBe("9");
    expect((await db.ecfSequence.findFirstOrThrow({ where: { companyId: f.companyId, documentType: "E31" } })).nextNumber).toBe(2);
  });
  it("legacy ordinary payloads and explicit NORMAL keep ITBIS without any fiscal allocation", async () => {
    const f = await fixture(); process.env.DOSA_EMISSION_ENABLED = "false";
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { enabled: false } });
    const legacy = await sales.create(f.user, { ...f.dto, fiscalVoucherType: undefined });
    const normal = await sales.create(f.user, { ...f.dto, clientRequestId: randomUUID(), fiscalVoucherType: "NORMAL" });
    expect(legacy.fiscalVoucherType).toBeNull(); expect(normal.fiscalVoucherType).toBe("NORMAL");
    expect(normal.taxAmount.toString()).toBe("18"); expect(legacy.totalSold.toString()).toBe("118");
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.ecfSequenceAuditLog.count({ where: { companyId: f.companyId } })).toBe(0);
  });
  it.each(["E31", "E32"])("a stock rejection with %s leaves no fiscal effect", async (type) => {
    // El rechazo por existencias debe ser identico con o sin comprobante: no
    // puede quedarse un documento, un intento de emision ni una secuencia
    // consumida. Se alinea stock y almacen a 0 para forzar el rechazo real.
    const f = await fixture();
    await db.product.update({ where: { id: f.product.id }, data: { stock: 0 } });
    await db.warehouseStock.updateMany({ where: { companyId: f.companyId }, data: { quantity: 0 } });
    const rejection = await sales.create(f.user, { ...f.dto, fiscalVoucherType: type }).then(
      () => null,
      (error: { getResponse?: () => unknown }) => error,
    );
    expect((rejection!.getResponse as () => any)()).toMatchObject({
      code: "INSUFFICIENT_WAREHOUSE_STOCK",
    });
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.ecfSequenceAuditLog.count({ where: { companyId: f.companyId } })).toBe(0);
    expect((await db.ecfSequence.findFirstOrThrow({ where: { companyId: f.companyId, documentType: type } })).nextNumber).toBe(1);
  });
  it("a stock rejection leaves no sale, payment, cash, inventory or fiscal effect", async () => {
    // El incidente que originó la reparación: existencias insuficientes.
    // `Product.stock` y el almacén se alinean a 0 para que el rechazo sea el de
    // inventario y no el de inventario descuadrado.
    const f = await fixture();
    await db.product.update({ where: { id: f.product.id }, data: { stock: 0 } });
    await db.warehouseStock.updateMany({ where: { companyId: f.companyId }, data: { quantity: 0 } });
    const rejection = await sales.create(f.user, f.dto).then(
      () => null,
      (error: { getResponse?: () => unknown }) => error,
    );
    expect(rejection).not.toBeNull();
    expect((rejection!.getResponse as () => any)()).toMatchObject({
      code: "INSUFFICIENT_WAREHOUSE_STOCK",
    });
    // Nada quedó registrado, en NINGUNA tabla con efectos.
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.saleItem.count({ where: { sale: { companyId: f.companyId } } })).toBe(0);
    expect(await db.cashMovement.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.inventoryMovement.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.ecfSequenceAuditLog.count({ where: { companyId: f.companyId } })).toBe(0);
    expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId } })).toBe(0);
    // El inventario no se movió ni quedó negativo.
    expect((await db.product.findFirstOrThrow({ where: { id: f.product.id } })).stock.toString()).toBe("0");
    expect((await db.warehouseStock.findFirstOrThrow({ where: { companyId: f.companyId } })).quantity.toString()).toBe("0");
    expect((await db.ecfSequence.findFirstOrThrow({ where: { companyId: f.companyId, documentType: "E31" } })).nextNumber).toBe(1);
  });
  it("replaying the same clientRequestId with different items is a conflict, not a second sale", async () => {
    const f = await fixture();
    const first = await sales.create(f.user, f.dto);
    const replay = await sales.create(f.user, {
      ...f.dto,
      items: [{ ...f.dto.items[0], qty: 2 }],
    }).then(
      () => null,
      (error: { getResponse?: () => unknown }) => error,
    );
    expect((replay!.getResponse as () => any)()).toMatchObject({
      code: "IDEMPOTENCY_PAYLOAD_MISMATCH",
      saleId: first.id,
    });
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.saleItem.count({ where: { sale: { companyId: f.companyId } } })).toBe(1);
    expect(await db.inventoryMovement.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(1);
    expect((await db.ecfSequence.findFirstOrThrow({ where: { companyId: f.companyId, documentType: "E31" } })).nextNumber).toBe(2);
  });
  it.each([false, true])("keeps buyer identity and manual classification immutable on replay (quotation=%s)", async fromQuotation => {
    const f = await fixture();
    const quotation = fromQuotation ? await db.cotizacion.create({ data: {
      companyId: f.companyId, createdByUserId: f.user.id, customerName: "Synthetic buyer",
      customerPhone: "", subtotal: 100, itbisAmount: 18, total: 118,
      fiscalTaxEnabled: true, fiscalPriceMode: "TAX_ADDED", taxableBase: 100, taxAmount: 18,
      items: { create: { productNameSnapshot: "Synthetic manual", qty: 1, unitPrice: 100,
        originalUnitPriceSnapshot: 100, costUnitSnapshot: 0, lineTotal: 118,
        grossAmount: 100, taxableBase: 100, taxRate: 0.18, taxAmount: 18, taxPriceMode: "TAX_ADDED" } },
    } }) : null;
    const dto = { ...f.dto, posTicketId: randomUUID(),
      ...(quotation ? { sourceQuotationId: quotation.id } : {}),
      items: [{ productName: "Synthetic manual", qty: 1, priceSoldUnit: 100,
        costUnitSnapshot: 0, manualItemType: "PRODUCT" as const }] };
    const first = await sales.create(f.user, dto);
    const replayDto = quotation ? { ...dto, clientRequestId: randomUUID() } : dto;
    for (const changed of [
      { ...replayDto, fiscalCustomerTaxId: "131000000" },
      { ...replayDto, fiscalCustomerName: "Different synthetic buyer" },
      { ...replayDto, items: [{ ...dto.items[0], manualItemType: "SERVICE" as const }] },
    ]) {
      await expect(sales.create(f.user, changed)).rejects.toMatchObject({
        response: expect.objectContaining({ code: "IDEMPOTENCY_PAYLOAD_MISMATCH" }),
      });
    }
    expect((await sales.create(f.user, replayDto)).id).toBe(first.id);
    const { fiscalCustomerTaxId, fiscalCustomerName, ...legacy } = replayDto;
    const { manualItemType, ...legacyItem } = dto.items[0];
    expect((await sales.create(f.user, { ...legacy, items: [legacyItem] })).id).toBe(first.id);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfSequenceAuditLog.count({ where: { companyId: f.companyId, action: "ALLOCATED" } })).toBe(1);
    expect(await db.inventoryMovement.count({ where: { companyId: f.companyId } })).toBe(0);
  });
  it("keeps a linked customer's historical fiscal snapshot on an identical legacy replay", async () => {
    const f = await fixture();
    const customer = await db.client.create({ data: { companyId: f.companyId, ownerId: f.user.id,
      nombre: "Stored synthetic customer", telefono: "", taxId: "131000000" } });
    const dto = { ...f.dto, customerId: customer.id, fiscalCustomerName: "Ignored free-form name" };
    const first = await sales.create(f.user, dto);
    expect(first.fiscalCustomerTaxId).toBe("131000000");
    expect(first.fiscalCustomerName).toBe("Stored synthetic customer");
    await db.client.update({ where: { id: customer.id, companyId: f.companyId },
      data: { nombre: "Later synthetic name", taxId: "132000000" } });
    const replay = await sales.create(f.user, dto);
    expect(replay.id).toBe(first.id);
    expect(replay.fiscalCustomerTaxId).toBe("131000000");
    expect(replay.fiscalCustomerName).toBe("Stored synthetic customer");
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(1);
  });
  it("two terminals selling the last unit: exactly one sale, no negative stock", async () => {
    const f = await fixture();
    await db.product.update({ where: { id: f.product.id }, data: { stock: 1 } });
    await db.warehouseStock.updateMany({ where: { companyId: f.companyId }, data: { quantity: 1 } });
    const attempts = await Promise.allSettled([
      sales.create(f.user, { ...f.dto, clientRequestId: randomUUID() }),
      sales.create(f.user, { ...f.dto, clientRequestId: randomUUID() }),
    ]);
    expect(attempts.filter((attempt) => attempt.status === "fulfilled")).toHaveLength(1);
    const rejected = attempts.filter(
      (attempt): attempt is PromiseRejectedResult => attempt.status === "rejected",
    );
    expect(rejected).toHaveLength(1);
    expect((rejected[0].reason.getResponse as () => any)()).toMatchObject({
      code: "INSUFFICIENT_WAREHOUSE_STOCK",
    });
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.inventoryMovement.count({ where: { companyId: f.companyId } })).toBe(1);
    expect((await db.product.findFirstOrThrow({ where: { id: f.product.id } })).stock.toString()).toBe("0");
    expect((await db.warehouseStock.findFirstOrThrow({ where: { companyId: f.companyId } })).quantity.toString()).toBe("0");
  });
  it("two companies with the same clientRequestId never see each other's sale", async () => {
    const a = await fixture();
    const b = await fixture();
    const shared = randomUUID();
    const saleA = await sales.create(a.user, { ...a.dto, clientRequestId: shared });
    const saleB = await sales.create(b.user, { ...b.dto, clientRequestId: shared });
    expect(saleA.id).not.toBe(saleB.id);
    expect(await db.sale.count({ where: { companyId: a.companyId, clientRequestId: shared } })).toBe(1);
    expect(await db.sale.count({ where: { companyId: b.companyId, clientRequestId: shared } })).toBe(1);

    const { SaleAttemptReconciliationService } = await import(
      "./sale-attempt-reconciliation.service"
    );
    const reconciliation = new SaleAttemptReconciliationService(db);
    const checkA = await reconciliation.reconcile(a.user as any, shared);
    const checkB = await reconciliation.reconcile(b.user as any, shared);
    expect(checkA.sale?.id).toBe(saleA.id);
    expect(checkB.sale?.id).toBe(saleB.id);

    // Un intento que solo existe en A no aparece al consultarlo desde B.
    const onlyA = randomUUID();
    await sales.create(a.user, { ...a.dto, clientRequestId: onlyA });
    const invisibleFromB = await reconciliation.reconcile(b.user as any, onlyA);
    expect(invisibleFromB.status).toBe("NOT_FOUND");
    expect(invisibleFromB.sale).toBeNull();
  });
});
