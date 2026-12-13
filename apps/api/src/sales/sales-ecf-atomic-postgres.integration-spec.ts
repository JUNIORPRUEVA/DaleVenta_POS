import { randomUUID } from "node:crypto";
import { Prisma } from "@prisma/client";
import { ConfigService } from "@nestjs/config";
import { PrismaService } from "../prisma/prisma.service";
import { TaxService } from "../tax/tax.service";
import { TaxCalculationService } from "../tax/tax-calculation.service";
import { InventoryMutationService } from "../inventory/inventory-mutation.service";
import { EcfPreparationService } from "../ecf/documents/ecf-preparation.service";
import { isEcfEphemeralTestTarget } from "../ecf/ecf-local-target";
import { SalesService } from "./sales.service";
import * as fiscalMapper from "../ecf/fiscal-core/alanube-dom.mapper";
import { EcfDocumentValidationError } from "../ecf/fiscal-core/ecf-validator";
import { EcfSaleFiscalAdapter } from "../ecf/pos/ecf-sale-fiscal.adapter";
import { mapSaleSnapshotToEcfDocument } from "../ecf/pos/ecf-sale-adapter";
import { mapEcfToDosaDraft } from "../ecf/provider/dosa/dosa-ecf.mapper";
import { OpenSalesTicketsService } from "./open-sales-tickets.service";
import { PriceListsService } from "../price-lists/price-lists.service";
import { PricingEngineService } from "../price-lists/pricing-engine.service";
import { CotizacionesService } from "../cotizaciones/cotizaciones.service";
import { CashService } from "../cash/cash.service";
import { RecoveryReviewService } from "../recovery/recovery-review.service";
import { lockSaleRegistration } from "../recovery/sale-request-registration";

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
    delete process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED;
    process.env.DOSA_EMISSION_ENABLED = "true";
    process.env.DOSA_PRODUCTION_EMISSION_ENABLED = "true";
    process.env.DOSA_CONFIRMED_DGII_OUTCOMES_ENABLED = "true";
  });
  afterAll(async () => { process.env = env; await db?.$disconnect(); });
  test('opening reconciliation reads its original open/closed record and cannot see another company', async () => {
    const f=await fixture();
    const cash=new CashService(db, {emitCompany:jest.fn()} as any);
    const id=f.dto.originCashSessionId;
    expect(await cash.reconcileOpening(f.user as any,id,0)).toMatchObject({status:'CONFIRMED_OPEN',matchesExpected:true});
    expect(await cash.reconcileOpening(f.user as any,id,1)).toMatchObject({status:'MISMATCH'});
    const foreign=await fixture();
    expect(await cash.reconcileOpening(foreign.user as any,id,0)).toMatchObject({status:'NOT_FOUND',matchesExpected:false});
    await db.cashSession.update({where:{id},data:{status:'CLOSED',closedAt:new Date(),closedByUserId:f.user.id,closingAmount:0}});
    expect(await cash.reconcileOpening(f.user as any,id,0)).toMatchObject({status:'CONFIRMED_CLOSED'});
    expect(await db.cashSession.count({where:{companyId:f.companyId}})).toBe(1);
  });
  test('registered electronic sale auto-resolves its review without a second sale or cash movement', async () => {
    const f=await fixture();
    const sale=await sales.create(f.user,f.dto);
    const before=await db.cashMovement.count({where:{companyId:f.companyId}});
    const service=new RecoveryReviewService(db);
    const body={sourceActionId:`sales.attempt:${f.dto.clientRequestId}`,actionType:'sales.create' as const,
      operationId:f.dto.clientRequestId,originalSessionId:f.dto.originCashSessionId,
      expectedAmount:Number(sale.totalSold),payloadSummary:{clientRequestId:f.dto.clientRequestId,
        expectedTotalSold:Number(sale.totalSold),originCashSessionId:f.dto.originCashSessionId}};
    const proof=await service.submit(f.user as any,body);
    expect(proof).toMatchObject({status:'RESOLVED_REGISTERED',registeredEntityId:sale.id});
    expect(await service.submit(f.user as any,body)).toMatchObject({id:proof.id,status:'RESOLVED_REGISTERED'});
    expect(await db.sale.count({where:{companyId:f.companyId}})).toBe(1);
    expect(await db.cashMovement.count({where:{companyId:f.companyId}})).toBe(before);
    expect(await db.recoveryReviewEvent.count({where:{companyId:f.companyId,caseId:proof.id}})).toBe(2);
  });
  async function agedMissingCase(f:Awaited<ReturnType<typeof fixture>>) {
    const service=new RecoveryReviewService(db);
    const row=await service.submit(f.user as any,{sourceActionId:`sales.attempt:${f.dto.clientRequestId}`,
      actionType:'sales.create',operationId:f.dto.clientRequestId,expectedAmount:118,
      originalSessionId:f.dto.originCashSessionId,payloadSummary:{clientRequestId:f.dto.clientRequestId,
        expectedTotalSold:118,originCashSessionId:f.dto.originCashSessionId}},true);
    await db.recoveryReviewCase.update({where:{id:row.id},data:{createdAt:new Date(Date.now()-4*3600000)}});
    return {service,row};
  }
  test('three-hour technical closure blocks a late real fiscal checkout without ledger or sequence writes',async()=>{
    const f=await fixture();const {service,row}=await agedMissingCase(f);
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    const result=await service.reconcile(f.user as any);
    expect(result.items.find(item=>item.id===row.id)).toMatchObject({status:'RESOLVED_UNREGISTERED',
      financiallyConfirmed:false,registrationClosure:{lateSubmissionBlocked:true,clientRequestId:f.dto.clientRequestId}});
    await expect(sales.create(f.user,f.dto)).rejects.toMatchObject({response:{code:'SALE_ATTEMPT_CLOSED_UNREGISTERED'}});
    await expectUntouched(f);
    expect(await db.recoveryReviewEvent.count({where:{companyId:f.companyId,caseId:row.id,kind:'AUTO_UNREGISTERED_CLOSED'}})).toBe(1);
    expect(await service.submit(f.user as any,{sourceActionId:`sales.attempt:${f.dto.clientRequestId}`,
      actionType:'sales.create',operationId:f.dto.clientRequestId,expectedAmount:118,originalSessionId:f.dto.originCashSessionId,
      payloadSummary:{clientRequestId:f.dto.clientRequestId,expectedTotalSold:118,originCashSessionId:f.dto.originCashSessionId}}))
      .toMatchObject({id:row.id,status:'RESOLVED_UNREGISTERED'});
  });
  test('in-flight registration holds the shared lock and prevents a false negative closure',async()=>{
    const f=await fixture();const {service,row}=await agedMissingCase(f);
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    let unlock!:()=>void,ready!:()=>void;
    const gate=new Promise<void>(resolve=>{unlock=resolve;});
    const entered=new Promise<void>(resolve=>{ready=resolve;});
    const registration=db.$transaction(async tx=>{
      await lockSaleRegistration(tx,f.companyId,f.dto.clientRequestId);ready();await gate;
      return tx.sale.create({data:{companyId:f.companyId,userId:f.user.id,clientRequestId:f.dto.clientRequestId,
        cashSessionId:f.dto.originCashSessionId,totalSold:118,totalCost:0,totalProfit:118,commissionAmount:0}});
    },{timeout:10000});
    await entered;
    let sweepFinished=false;
    const sweep=service.reconcile(f.user as any).then(value=>{sweepFinished=true;return value;});
    try{
      await new Promise(resolve=>setTimeout(resolve,100));expect(sweepFinished).toBe(false);
    }finally{unlock();}
    const [sale]=await Promise.all([registration,sweep]);
    expect(['OPEN','RESOLVED_REGISTERED']).toContain((await db.recoveryReviewCase.findUniqueOrThrow({where:{id:row.id}})).status);
    expect(await db.sale.findFirst({where:{companyId:f.companyId,clientRequestId:f.dto.clientRequestId}})).toMatchObject({id:sale.id});
    expect(await new RecoveryReviewService(db).verify(f.user as any,row.id))
      .toMatchObject({status:'RESOLVED_REGISTERED',registeredEntityId:sale.id});
    expect(await db.recoveryReviewEvent.count({where:{companyId:f.companyId,caseId:row.id,kind:'AUTO_UNREGISTERED_CLOSED'}})).toBe(0);
  });
  test('disabled closure and the pre-three-hour window preserve missing attempts',async()=>{
    const f=await fixture();const {row}=await agedMissingCase(f);
    expect((await new RecoveryReviewService(db).reconcile(f.user as any)).items.find(item=>item.id===row.id)?.status).toBe('OPEN');
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    await db.recoveryReviewCase.update({where:{id:row.id},data:{createdAt:new Date(Date.now()-2*3600000)}});
    expect((await new RecoveryReviewService(db).reconcile(f.user as any)).items.find(item=>item.id===row.id)?.status).toBe('OPEN');
    expect(await db.recoveryReviewEvent.count({where:{companyId:f.companyId,caseId:row.id,kind:'AUTO_UNREGISTERED_CLOSED'}})).toBe(0);
  });
  test('two automatic closers share one durable decision and retain the late-request barrier',async()=>{
    const f=await fixture();const {row}=await agedMissingCase(f);
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    const results=await Promise.all([new RecoveryReviewService(db).reconcile(f.user as any),new RecoveryReviewService(db).reconcile(f.user as any)]);
    for(const result of results){const returned=result.items.find(item=>item.id===row.id);
      if(returned)expect(returned.status).toBe('RESOLVED_UNREGISTERED');}
    expect((await db.recoveryReviewCase.findUniqueOrThrow({where:{id:row.id}})).status).toBe('RESOLVED_UNREGISTERED');
    expect(await db.recoveryReviewEvent.count({where:{companyId:f.companyId,caseId:row.id,kind:'AUTO_UNREGISTERED_CLOSED'}})).toBe(1);
    await expect(sales.create(f.user,f.dto)).rejects.toMatchObject({response:{code:'SALE_ATTEMPT_CLOSED_UNREGISTERED'}});
    await expectUntouched(f);
  });
  test('a rolled-back registration releases the shared lock and can be closed without inventing a sale',async()=>{
    const f=await fixture();const {row}=await agedMissingCase(f);
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    await expect(db.$transaction(async tx=>{
      await lockSaleRegistration(tx,f.companyId,f.dto.clientRequestId);
      await tx.sale.create({data:{companyId:f.companyId,userId:f.user.id,clientRequestId:f.dto.clientRequestId,
        totalSold:118,totalCost:0,totalProfit:118,commissionAmount:0}});
      throw new Error('SYNTHETIC_ROLLBACK');
    })).rejects.toThrow('SYNTHETIC_ROLLBACK');
    expect((await new RecoveryReviewService(db).reconcile(f.user as any)).items.find(item=>item.id===row.id)?.status).toBe('RESOLVED_UNREGISTERED');
    await expectUntouched(f);
  });
  test('legacy cases require the source client to opt in without replacing their immutable snapshot',async()=>{
    const f=await fixture();const service=new RecoveryReviewService(db);
    const input={sourceActionId:`sales.attempt:${f.dto.clientRequestId}`,actionType:'sales.create' as const,
      operationId:f.dto.clientRequestId,expectedAmount:118,payloadSummary:{clientRequestId:f.dto.clientRequestId,expectedTotalSold:118}};
    const row=await service.submit(f.user as any,input);
    await db.recoveryReviewCase.update({where:{id:row.id},data:{createdAt:new Date(Date.now()-4*3600000)}});
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    expect((await new RecoveryReviewService(db).reconcile(f.user as any)).items.find(item=>item.id===row.id)?.status).toBe('OPEN');
    const upgraded=await service.submit(f.user as any,input,true);
    expect(upgraded).toMatchObject({id:row.id,snapshotHash:row.snapshotHash,status:'RESOLVED_UNREGISTERED'});
    expect(await db.recoveryReviewCase.count({where:{companyId:f.companyId}})).toBe(1);
    expect(await db.recoveryReviewEvent.count({where:{companyId:f.companyId,caseId:row.id,kind:'AUTO_CLOSE_CAPABLE',actorUserId:f.user.id}})).toBe(1);
    await expectUntouched(f);
  });
  test('registration closure preserves an outstanding declaration of externally received money',async()=>{
    const f=await fixture();const {row}=await agedMissingCase(f);
    const obligation=await db.saleReconciliationObligation.create({data:{companyId:f.companyId,
      clientRequestId:f.dto.clientRequestId,declarationHash:'f'.repeat(64),totalDeclared:118,
      declaredAtUtc:new Date(),paymentMethod:'transfer',status:'PENDING'}});
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    expect((await new RecoveryReviewService(db).reconcile(f.user as any)).items.find(item=>item.id===row.id)?.status).toBe('RESOLVED_UNREGISTERED');
    expect(await db.saleReconciliationObligation.findFirst({where:{companyId:f.companyId,id:obligation.id}}))
      .toMatchObject({status:'PENDING',totalDeclared:new Prisma.Decimal(118)});
    await expectUntouched(f);
  });
  test('an explicit administrative withdrawal also blocks its original late fiscal request',async()=>{
    const f=await fixture();const {row}=await agedMissingCase(f);
    const service=new RecoveryReviewService(db);
    expect(await service.decide(f.user as any,row.id,{decision:'NOT_PERFORMED',expectedVersion:row.version,
      note:'Synthetic verified withdrawal without registration'})).toMatchObject({status:'RESOLVED_NOT_PERFORMED'});
    await expect(sales.create(f.user,f.dto)).rejects.toMatchObject({response:{code:'SALE_ATTEMPT_CLOSED_UNREGISTERED'}});
    await expectUntouched(f);
  });
  test('after automatic closure the preserved ticket can complete one new fiscal attempt',async()=>{
    const f=await fixture(),ticket=randomUUID();
    const tickets=new OpenSalesTicketsService(db);
    await tickets.mergeState(f.user,{activeId:ticket,tickets:[{id:ticket,items:[{qty:1}]}]});
    const {row}=await agedMissingCase(f);
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    expect((await new RecoveryReviewService(db).reconcile(f.user as any)).items.find(item=>item.id===row.id)?.status).toBe('RESOLVED_UNREGISTERED');
    expect((await tickets.getState(f.user)).activeId).toBe(ticket);
    await expect(sales.create(f.user,{...f.dto,posTicketId:ticket})).rejects.toMatchObject({response:{code:'SALE_ATTEMPT_CLOSED_UNREGISTERED'}});
    const next={...f.dto,clientRequestId:randomUUID(),posTicketId:ticket};
    const sale=await sales.create(f.user,next);
    expect(sale.totalSold.toNumber()).toBe(118);
    expect((await sales.create(f.user,next)).id).toBe(sale.id);
    expect(await db.sale.count({where:{companyId:f.companyId}})).toBe(1);
    expect(await db.ecfElectronicDocument.count({where:{companyId:f.companyId,sourceId:sale.id}})).toBe(1);
    expect((await tickets.getState(f.user)).tickets.find((value:any)=>value.id===ticket).deletedAt).toBeTruthy();
  });
  test('a different source user cannot close another operators registration identity',async()=>{
    const f=await fixture(),secondId=randomUUID();
    await db.user.create({data:{id:secondId,companyId:f.companyId,email:`${secondId}@synthetic.test`,
      passwordHash:'synthetic-unused-hash',nombreCompleto:'Synthetic second user',telefono:'000',edad:30,role:'CAJERO'}});
    const second={...f.user,id:secondId,role:'CAJERO'};
    const row=await new RecoveryReviewService(db).submit(second as any,{sourceActionId:'second-source',actionType:'sales.create',
      operationId:f.dto.clientRequestId,expectedAmount:118,payloadSummary:{clientRequestId:f.dto.clientRequestId,expectedTotalSold:118}},true);
    await db.recoveryReviewCase.update({where:{id:row.id},data:{createdAt:new Date(Date.now()-4*3600000)}});
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    expect((await new RecoveryReviewService(db).reconcile(second as any)).items[0].status).toBe('RESOLVED_UNREGISTERED');
    const sale=await sales.create(f.user,f.dto);
    expect(sale.userId).toBe(f.user.id);
    expect(await db.sale.count({where:{companyId:f.companyId}})).toBe(1);
  });
  test('a journal handoff can reconcile the same original identity without replacing its immutable case',async()=>{
    const f=await fixture();const {row}=await agedMissingCase(f);
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    const service=new RecoveryReviewService(db);
    const input={sourceActionId:'new-offline-journal',actionType:'sales.create' as const,operationId:f.dto.clientRequestId,
      expectedAmount:118,originalSessionId:f.dto.originCashSessionId,payloadSummary:{clientRequestId:f.dto.clientRequestId,expectedTotalSold:118}};
    await expect(service.submit(f.user as any,input,true)).rejects.toMatchObject({status:409});
    await expect(service.reconcileRegistration(f.user as any,f.dto.clientRequestId,{...input,expectedAmount:119},true))
      .rejects.toMatchObject({status:409});
    await expect(service.reconcileRegistration({...f.user,id:randomUUID()} as any,f.dto.clientRequestId,input,true))
      .rejects.toMatchObject({status:404});
    const result=await service.reconcileRegistration(f.user as any,f.dto.clientRequestId,input,true);
    expect(result).toMatchObject({id:row.id,snapshotHash:row.snapshotHash,sourceActionId:row.sourceActionId,status:'RESOLVED_UNREGISTERED'});
    expect(await db.recoveryReviewCase.count({where:{companyId:f.companyId}})).toBe(1);
    await expect(sales.create(f.user,f.dto)).rejects.toMatchObject({response:{code:'SALE_ATTEMPT_CLOSED_UNREGISTERED'}});
    await expectUntouched(f);
  });
  test('historical manual decisions need a fresh locked absence check before yielding closure proof',async()=>{
    const f=await fixture();const {row}=await agedMissingCase(f);const service=new RecoveryReviewService(db);
    await service.decide(f.user as any,row.id,{decision:'NOT_PERFORMED',expectedVersion:row.version,
      note:'Synthetic historical withdrawal proof check'});
    const input={sourceActionId:'new-offline-journal',actionType:'sales.create' as const,operationId:f.dto.clientRequestId,
      expectedAmount:118,originalSessionId:f.dto.originCashSessionId,payloadSummary:{}};
    expect((await service.reconcileRegistration(f.user as any,f.dto.clientRequestId,input,true)).registrationClosure).toBeUndefined();
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    expect(await service.reconcileRegistration(f.user as any,f.dto.clientRequestId,input,true))
      .toMatchObject({status:'RESOLVED_NOT_PERFORMED',registrationClosure:{lateSubmissionBlocked:true}});
    // Simulate a legacy write that predates the guard, using only the isolated fixture.
    await db.sale.create({data:{companyId:f.companyId,userId:f.user.id,clientRequestId:f.dto.clientRequestId,
      cashSessionId:f.dto.originCashSessionId,totalSold:118,totalCost:0,totalProfit:118,commissionAmount:0}});
    expect((await service.reconcileRegistration(f.user as any,f.dto.clientRequestId,input,true)).registrationClosure).toBeUndefined();
  });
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
  it("a definitive totals rejection rolls back everything and leaves the same ticket retryable", async () => {
    const f = await fixture(); const ticket = randomUUID();
    const tickets = new OpenSalesTicketsService(db);
    await tickets.mergeState(f.user, { activeId: ticket, tickets: [{ id: ticket, items: [{ qty: 1 }] }] });
    const dto = { ...f.dto, posTicketId: ticket };
    const adapter = jest.spyOn(EcfSaleFiscalAdapter.prototype, "build").mockResolvedValueOnce({
      ok: false, code: "ECF_SALE_TOTALS_MISMATCH", message: "Synthetic local totals rejection",
    });
    try {
      await expect(sales.create(f.user, dto)).rejects.toMatchObject({
        response: expect.objectContaining({ code: "ECF_SALE_TOTALS_MISMATCH" }),
      });
    } finally { adapter.mockRestore(); }
    await expectUntouched(f);
    expect((await tickets.getState(f.user)).activeId).toBe(ticket);
    const sale = await sales.create(f.user, dto);
    expect(sale.fiscalVoucherType).toBe("E31");
    expect((await sales.create(f.user, dto)).id).toBe(sale.id);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId, operation: "SEND_TO_PROVIDER" } })).toBe(0);
  });
  it("scopes equal shared-ticket identifiers to their own companies", async () => {
    const a = await fixture(), b = await fixture(); const ticket = randomUUID();
    const first = await sales.create(a.user, { ...a.dto, posTicketId: ticket });
    const second = await sales.create(b.user, { ...b.dto, posTicketId: ticket });
    expect(first.id).not.toBe(second.id);
    expect(first.companyId).toBe(a.companyId); expect(second.companyId).toBe(b.companyId);
  });
  it("closes three partial returns exactly and keeps their financial components coherent", async () => {
    const f = await fixture();
    await db.product.update({ where: { id: f.product.id }, data: { taxRate: .16, taxTreatment: "TAXABLE", taxPriceMode: "TAX_ADDED" } });
    const sale = await sales.create(f.user, { ...f.dto, globalDiscountAmount: 1,
      items: [{ ...f.dto.items[0], qty: 3 }] });
    expect(Number(sale.totalSold)).toBe(346.84);
    const refunds = [];
    for (let n = 0; n < 3; n++) {
      const dto = { clientRequestId: randomUUID(), originalSaleCashSessionId: f.dto.originCashSessionId,
        operationCashSessionId: f.dto.originCashSessionId, operationOccurredAt: new Date().toISOString(),
        restoreInventory: true, items: [{ saleItemId: sale.items[0].id, qty: 1 }] };
      const refund = await sales.returnSale(f.user, sale.id, dto);
      expect((await sales.returnSale(f.user, sale.id, dto)).id).toBe(refund.id);
      expect(refund.taxableBase.plus(refund.exemptAmount).plus(refund.taxAmount).eq(refund.totalSold)).toBe(true);
      refunds.push(refund);
    }
    expect(refunds.map(row => row.totalSold.toFixed(2))).toEqual(["-115.61", "-115.62", "-115.61"]);
    expect(refunds.reduce((sum, row) => sum.plus(row.totalSold), new Prisma.Decimal(0)).toFixed(2)).toBe("-346.84");
    expect(refunds.reduce((sum, row) => sum.plus(row.taxAmount), new Prisma.Decimal(0)).toFixed(2)).toBe("-47.84");
    expect((await db.product.findFirstOrThrow({ where: { companyId: f.companyId, id: f.product.id } })).stock.toString()).toBe("10");
    expect(await db.sale.count({ where: { companyId: f.companyId, refundedSaleId: sale.id } })).toBe(3);
    await expect(sales.returnSale(f.user, sale.id, { originalSaleCashSessionId: f.dto.originCashSessionId,
      operationCashSessionId: f.dto.originCashSessionId, operationOccurredAt: new Date().toISOString(),
      items: [{ saleItemId: sale.items[0].id, qty: 1 }] })).rejects.toThrow();
    expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId, operation: "SEND_TO_PROVIDER" } })).toBe(0);
  });
  it("returns HTTP400 for a typed local mapping failure, rolls back and permits the original retry", async () => {
    const f = await fixture(); const ticket = randomUUID();
    const tickets = new OpenSalesTicketsService(db);
    await tickets.mergeState(f.user, { activeId: ticket, tickets: [{ id: ticket, items: [{ qty: 1 }] }] });
    const dto = { ...f.dto, posTicketId: ticket };
    const mapping = jest.spyOn(fiscalMapper, "mapEcfToAlanubeDom").mockImplementationOnce(() => {
      throw new EcfDocumentValidationError([{ code: "ECF_TOTAL_ITBIS_MISMATCH", field: "totals.itbisAmount",
        category: "MONEY_CONSISTENCY", message: "Synthetic mismatch" }]);
    });
    try {
      await expect(sales.create(f.user, dto)).rejects.toMatchObject({ status: 400,
        response: { code: "ECF_EMISSION_CONTRACT_BLOCKED" } });
    } finally { mapping.mockRestore(); }
    await expectUntouched(f);
    expect((await tickets.getState(f.user)).activeId).toBe(ticket);
    const sale = await sales.create(f.user, dto);
    expect((await sales.create(f.user, dto)).id).toBe(sale.id);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId, operation: "SEND_TO_PROVIDER" } })).toBe(0);
  });
  it("does not label unexpected preparation exceptions as definitive rejections", async () => {
    const f = await fixture(); const failure = new Error("Synthetic unknown local failure");
    const mapping = jest.spyOn(fiscalMapper, "mapEcfToAlanubeDom").mockImplementationOnce(() => { throw failure; });
    try { await expect(sales.create(f.user, f.dto)).rejects.toBe(failure); }
    finally { mapping.mockRestore(); }
    await expectUntouched(f);
  });
  it.each(["E31", "E32"])("commits mixed included-tax %s without changing the paid amount", async type => {
    const f = await fixture();
    await db.company.update({ where: { id: f.companyId }, data: { pricesIncludeTax: true } });
    await db.unitOfMeasure.update({ where: { id: f.product.unitOfMeasureId! }, data: { allowDecimals: true, precision: 2 } });
    const items = [];
    for (const [index, [qty, priceSoldUnit, taxRate]] of [ [.5, 33.33, .18], [100, 33.33, .16], [7, 33.33, .16], [2, .99, .18] ].entries()) {
      const product = await db.product.create({ data: { companyId: f.companyId, nombre: `Synthetic rate item ${index}`,
        categoria: "Synthetic QA", precio: priceSoldUnit, costo: 0, stock: 0, itemType: "PRODUCT", trackInventory: false,
        unitOfMeasureId: f.product.unitOfMeasureId, taxTreatment: "TAXABLE", taxRate, taxPriceMode: "TAX_INCLUDED" } });
      items.push({ productId: product.id, qty, priceSoldUnit, costUnitSnapshot: 0 });
    }
    const dto = { ...f.dto, fiscalVoucherType: type, expectedTotalSold: 3584.96, items };
    const sale = await sales.create(f.user, dto);
    expect(Number(sale.totalSold)).toBe(3584.96); expect(Number(sale.taxAmount)).toBe(494.74);
    expect((await sales.create(f.user, dto)).id).toBe(sale.id);
    const built = await new EcfSaleFiscalAdapter(db).build(f.user, { saleId: sale.id, documentType: type as "E31" | "E32" });
    expect(built.ok).toBe(true); if (!built.ok) throw Error(built.code);
    const mapped = mapEcfToDosaDraft(mapSaleSnapshotToEcfDocument(built.value.snapshot), {
      encf: `${type}0000000001`, paymentType: 1, incomeType: 1, sequenceDueDate: f.dto.sequenceDueDate });
    expect(mapped.ok).toBe(true); if (!mapped.ok) throw Error(mapped.blockedReason);
    expect(mapped.draft.body.encabezado.totales.TotalITBIS).toBe("494.74");
    expect(mapped.draft.body.encabezado.totales.MontoTotal).toBe("3584.96");
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId, operation: "SEND_TO_PROVIDER" } })).toBe(0);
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
  it.each([
    ["E31", true, 2250, 22000], ["E32", true, 2250, 22000],
    ["E31", false, 2250, 25960], ["E31", true, 0, 24250],
  ] as const)("prepares %s with included=%s and exact general discount %s", async (type, included, discount, total) => {
    const f = await fixture();
    await db.company.update({ where: { id: f.companyId }, data: { pricesIncludeTax: included } });
    const dto = { ...f.dto, posTicketId: randomUUID(), fiscalVoucherType: type,
      globalDiscountAmount: discount, expectedTotalSold: total,
      paymentMethod: "transfer" as const, paymentTransferAmount: total,
      items: [3500, 1500, 7500, 2500, 4900, 900, 250, 500, 2700].map((price, index) => ({
        productName: `Synthetic discounted line ${index}`, qty: 1, priceSoldUnit: price,
        costUnitSnapshot: 0, manualItemType: "PRODUCT" as const,
      })),
    };
    const sale = await sales.create(f.user, dto);
    expect(Number(sale.totalSold)).toBe(total);
    expect(Number(sale.discountAmount)).toBe(discount);
    expect(sale.items.every(item => Number(item.lineDiscountAmount) === 0)).toBe(true);
    expect((await sales.create(f.user, dto)).id).toBe(sale.id);
    const snapshot = await new EcfSaleFiscalAdapter(db).build(f.user, { saleId: sale.id, documentType: type });
    expect(snapshot.ok).toBe(true);
    if (!snapshot.ok) throw Error(snapshot.code);
    // These nine original tax-exclusive line prices sum to 20550.84;
    // the discounted base is 18644.07. Commercial discount stays 2250.
    const fiscalDiscount = included && discount > 0 ? 1906.77 : discount;
    expect(Number(snapshot.value.snapshot.totals.discountAmount)).toBe(fiscalDiscount);
    expect(snapshot.value.snapshot.lines.reduce((sum, line) => sum + Number(line.discountAmount), 0))
      .toBeCloseTo(fiscalDiscount, 2);
    if (included && discount > 0) {
      expect(snapshot.value.snapshot.lines.reduce((sum, line) => sum.plus(
        new Prisma.Decimal(line.quantity).mul(line.unitPrice)), new Prisma.Decimal(0)).toFixed(2)).toBe("20550.84");
    }
    const draft = mapEcfToDosaDraft(mapSaleSnapshotToEcfDocument(snapshot.value.snapshot),
      { encf: `${type}0000000001`, paymentType: 1, incomeType: 1, sequenceDueDate: f.dto.sequenceDueDate });
    expect(draft.ok).toBe(true);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId, sourceId: sale.id } })).toBe(1);
    expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId, operation: "SEND_TO_PROVIDER" } })).toBe(0);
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
    const replayDto = dto;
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

  it("NO_TAX subtracts the general discount without rewriting the commercial unit price", async () => {
    const f = await fixture();
    await db.company.update({ where: { id: f.companyId }, data: { taxEnabled: false } });
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    const dto = { ...f.dto, fiscalVoucherType: "NORMAL", globalDiscountAmount: 10,
      expectedTotalSold: 170, items: [{ productId: f.product.id, qty: 2,
        priceSoldUnit: 90, originalUnitPriceSnapshot: 100 }] };
    const sale = await sales.create(f.user, dto);
    expect(Number(sale.totalSold)).toBe(170);
    expect(Number(sale.taxAmount)).toBe(0);
    expect(Number(sale.discountAmount)).toBe(30);
    expect(Number(sale.items[0].priceSoldUnit)).toBe(90);
    expect(Number(sale.items[0].grossAmount)).toBe(200);
    expect(Number(sale.items[0].lineDiscountAmount)).toBe(20);
    expect(Number(sale.items[0].subtotalSold)).toBe(170);
    expect((await sales.create(f.user, dto)).id).toBe(sale.id);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(0);
  });

  it("NO_TAX rejects a mismatched expected total before sale, cash or inventory effects", async () => {
    const f = await fixture();
    await db.company.update({ where: { id: f.companyId }, data: { taxEnabled: false } });
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    await expect(sales.create(f.user, { ...f.dto, fiscalVoucherType: "NORMAL",
      globalDiscountAmount: 10, expectedTotalSold: 150,
      items: [{ productId: f.product.id, qty: 2, priceSoldUnit: 90 }] }))
      .rejects.toMatchObject({ response: { code: "SALE_TOTAL_MISMATCH" } });
    await expectUntouched(f);
  });

  it.each([[0.03, 0.03, 0.21], [0.02, 0.02, 0.14]])(
    "allocates added ITBIS for six RD$%s lines and prepares a reconciled electronic document",
    async (unitPrice, tax, total) => {
      const f = await fixture();
      const dto = { ...f.dto, expectedTotalSold: total,
        items: Array.from({ length: 6 }, (_, i) => ({ productName: `Synthetic small line ${i}`,
          manualItemType: "PRODUCT" as const, qty: 1, priceSoldUnit: unitPrice, costUnitSnapshot: 0 })) };
      const sale = await sales.create(f.user, dto);
      expect(Number(sale.totalSold)).toBe(total);
      expect(Number(sale.taxAmount)).toBe(tax);
      expect(sale.items.reduce((sum, line) => sum + Number(line.taxAmount), 0)).toBeCloseTo(tax, 8);
      expect(sale.items.every(line => Number(line.taxAmount) >= 0)).toBe(true);
      expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId, sourceId: sale.id } })).toBe(1);
      expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId, operation: "SEND_TO_PROVIDER" } })).toBe(0);
      expect((await sales.create(f.user, dto)).id).toBe(sale.id);
    },
  );

  it.each([
    ["E31", 3, 0], ["E31", 100, 0], ["E31", 3, 5], ["E31", 100, 5],
    ["E32", 3, 0], ["E32", 100, 0], ["E32", 3, 5], ["E32", 100, 5],
  ])("persists %s quantity %s and discount %s with a coherent final provider body", async (type, quantity, discount) => {
    const f = await fixture();
    await db.company.update({ where: { id: f.companyId }, data: { pricesIncludeTax: true } });
    const dto = { ...f.dto, fiscalVoucherType: String(type), globalDiscountAmount: Number(discount),
      items: [{ productName: "Synthetic manual line", manualItemType: "PRODUCT" as const,
        qty: Number(quantity), priceSoldUnit: 100, costUnitSnapshot: 0 }] };
    const sale = await sales.create(f.user, dto);
    expect(Number(sale.totalSold)).toBe(Number(quantity) * 100 - Number(discount));
    const adapted = await new EcfSaleFiscalAdapter(db).build(f.user,
      { saleId: sale.id, documentType: type as "E31" | "E32" });
    expect(adapted.ok).toBe(true); if (!adapted.ok) return;
    const mapped = mapEcfToDosaDraft(mapSaleSnapshotToEcfDocument(adapted.value.snapshot),
      { encf: `${type}0000000001`, paymentType: 1, incomeType: 1, sequenceDueDate: "2027-12-31" });
    expect(mapped.ok).toBe(true); if (!mapped.ok) return;
    const items = mapped.draft.body.detallesItems;
    for (const line of items) {
      expect(new Prisma.Decimal(line.cantidadItem).mul(line.precioUnitarioItem).toFixed(2)).toBe(line.montoItem);
    }
    const discounts = mapped.draft.body.descuentosORecargos?.descuentoORecargo ?? [];
    const net = items.reduce((s, l) => s.plus(l.montoItem), new Prisma.Decimal(0))
      .minus(discounts.reduce((s, d) => s.plus(d.montoDescuentooRecargo), new Prisma.Decimal(0)));
    expect(net.toFixed(2)).toBe(adapted.value.snapshot.totals.taxableBase);
    expect((await sales.create(f.user, dto)).id).toBe(sale.id);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId, operation: "SEND_TO_PROVIDER" } })).toBe(0);
  });

  it("an unrepresentable fiscal unit price rolls back all effects and permits correction", async () => {
    const f = await fixture();
    await db.company.update({ where: { id: f.companyId }, data: { pricesIncludeTax: true } });
    const manual = { productName: "Synthetic large quantity", manualItemType: "PRODUCT" as const,
      qty: 1000, priceSoldUnit: 100, costUnitSnapshot: 0 };
    await expect(sales.create(f.user, { ...f.dto, items: [manual] })).rejects.toMatchObject({
      status: 400,
      response: { code: "ECF_LINE_AMOUNT_NOT_REPRESENTABLE" },
    });
    await expectUntouched(f);
    const sale = await sales.create(f.user, { ...f.dto, items: [{ ...manual, qty: 100 }] });
    expect(Number(sale.totalSold)).toBe(10000);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
  });

  it.each(["E31", "E32"])("rejects three-decimal %s quantities before financial effects or fiscal allocation", async type => {
    const f = await fixture();
    await db.unitOfMeasure.update({ where: { id: f.product.unitOfMeasureId! },
      data: { allowDecimals: true, precision: 3, category: "WEIGHT" } });
    await expect(sales.create(f.user, { ...f.dto, fiscalVoucherType: type,
      items: [{ ...f.dto.items[0], qty: 1.234 }] }))
      .rejects.toMatchObject({ response: { code: "ECF_QUANTITY_PRECISION_UNSUPPORTED" } });
    await expectUntouched(f);
    expect((await db.ecfSequence.findFirstOrThrow({ where: { companyId: f.companyId, documentType: type } })).nextNumber).toBe(1);
  });

  it("keeps permitted three-decimal quantities in a normal sale", async () => {
    const f = await fixture();
    await db.unitOfMeasure.update({ where: { id: f.product.unitOfMeasureId! },
      data: { allowDecimals: true, precision: 3, category: "WEIGHT" } });
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    const sale = await sales.create(f.user, { ...f.dto, fiscalVoucherType: "NORMAL",
      items: [{ ...f.dto.items[0], qty: 1.234 }] });
    expect(Number(sale.items[0].qty)).toBe(1.234);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(0);
  });

  it("rejects sub-cent commercial unit prices before writing and accepts the explicit cents result", async () => {
    const f = await fixture();
    await db.company.update({ where: { id: f.companyId }, data: { taxEnabled: false } });
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    const dto = { ...f.dto, fiscalVoucherType: "NORMAL", items: [{ productName: "Synthetic discounted item",
      manualItemType: "PRODUCT" as const, qty: 100, originalUnitPriceSnapshot: 0.99,
      priceSoldUnit: 0.9405, costUnitSnapshot: 0 }] };
    await expect(sales.create(f.user, dto)).rejects.toMatchObject({
      response: { code: "SALE_UNIT_PRICE_PRECISION_UNSUPPORTED" },
    });
    await expectUntouched(f);
    const corrected = { ...dto, expectedTotalSold: 94, items: [{ ...dto.items[0], priceSoldUnit: 0.94 }] };
    const sale = await sales.create(f.user, corrected);
    expect(Number(sale.totalSold)).toBe(94);
    expect(Number(sale.items[0].priceSoldUnit)).toBe(0.94);
    expect(Number(sale.items[0].grossAmount)).toBe(99);
    expect(Number(sale.items[0].lineDiscountAmount)).toBe(5);
    expect((await sales.create(f.user, corrected)).id).toBe(sale.id);
  });

  it("a final unit price increase keeps commercial gross at least equal to the charged amount", async () => {
    const f = await fixture();
    await db.company.update({ where: { id: f.companyId }, data: { taxEnabled: false } });
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    const sale = await sales.create(f.user, { ...f.dto, fiscalVoucherType: "NORMAL", expectedTotalSold: 240,
      items: [{ productId: f.product.id, qty: 2, priceSoldUnit: 120, originalUnitPriceSnapshot: 100 }] });
    expect(Number(sale.totalSold)).toBe(240);
    expect(Number(sale.items[0].originalUnitPriceSnapshot)).toBe(120);
    expect(Number(sale.items[0].grossAmount)).toBe(240);
    expect(Number(sale.items[0].lineDiscountAmount)).toBe(0);
    expect(Number(sale.items[0].subtotalSold)).toBe(240);
  });

  async function wholesaleFixture() {
    const f = await fixture();
    const plan = await db.licensePlan.create({ data: { code: `QA-${randomUUID().slice(0, 24)}`,
      name: "Synthetic wholesale entitlement", monthlyPrice: 0, maxUsers: 10,
      maxProducts: 100, maxWarehouses: 2, wholesale: true, ecf: true, taxes: true } });
    await db.company.update({ where: { id: f.companyId }, data: {
      planCode: plan.code, planCatalogVersion: plan.version, wholesalePriceListsEnabled: true, taxEnabled: false,
    } });
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    const list = await db.priceList.create({ data: { companyId: f.companyId, name: "Synthetic wholesale list" } });
    const rule = await db.priceListProductRule.create({ data: { companyId: f.companyId,
      priceListId: list.id, productId: f.product.id, mode: "FIXED_PRICE", fixedPrice: 80, minQuantity: 2 } });
    const customer = await db.client.create({ data: { companyId: f.companyId, ownerId: f.user.id,
      nombre: "Synthetic wholesale buyer", telefono: "", defaultPriceListId: list.id } });
    const service = new SalesService(db, new ConfigService({}), { emitCompany: jest.fn() } as any,
      new TaxService(db, new TaxCalculationService()), new InventoryMutationService(db), undefined, undefined,
      new PriceListsService(db, new PricingEngineService()));
    return { ...f, list, rule, customer, service };
  }

  async function quotationFixture(globalDiscountAmount = 0) {
    const f = await fixture();
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    const redis = { get: jest.fn().mockResolvedValue(null), set: jest.fn().mockResolvedValue(undefined),
      delByPattern: jest.fn().mockResolvedValue(undefined), isEnabled: jest.fn().mockReturnValue(false) };
    const quote = await new CotizacionesService(db, new ConfigService({}), redis as any, {} as any,
      new TaxService(db, new TaxCalculationService())).create(f.user, {
        customerName: "Synthetic concurrency buyer", customerPhone: "8095550112", globalDiscountAmount,
        items: [{ productId: f.product.id, qty: 1, unitPrice: 100 }],
      });
    return { ...f, quote };
  }

  it.each(["NORMAL", "E31"])("serializes two distinct concurrent %s checkouts for one quotation", async type => {
    const f = await quotationFixture();
    const original = { ...f.dto, sourceQuotationId: f.quote.id, fiscalVoucherType: type, expectedTotalSold: 118 };
    const outcomes = await Promise.allSettled([1, 2].map(() => sales.create(f.user,
      { ...original, clientRequestId: randomUUID(), posTicketId: randomUUID() })));
    expect(outcomes.filter(result => result.status === "fulfilled")).toHaveLength(1);
    const rejected = outcomes.find(result => result.status === "rejected") as PromiseRejectedResult;
    expect(rejected.reason.response.code).toBe("SOURCE_QUOTATION_ALREADY_INVOICED");
    expect(await db.sale.count({ where: { companyId: f.companyId, sourceQuotationId: f.quote.id } })).toBe(1);
    expect(await db.inventoryMovement.count({ where: { companyId: f.companyId } })).toBe(1);
    expect((await db.product.findFirstOrThrow({ where: { companyId: f.companyId, id: f.product.id } })).stock.toString()).toBe("9");
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(type === "E31" ? 1 : 0);
  });

  it("replays an exact conversion but rejects a different request identity with a known sale reference", async () => {
    const f = await quotationFixture();
    const dto = { ...f.dto, fiscalVoucherType: "NORMAL", sourceQuotationId: f.quote.id, expectedTotalSold: 118 };
    const sale = await sales.create(f.user, dto);
    expect((await sales.create(f.user, dto)).id).toBe(sale.id);
    await expect(sales.create(f.user, { ...dto, clientRequestId: randomUUID() })).rejects.toMatchObject({
      response: { code: "SOURCE_QUOTATION_ALREADY_INVOICED", saleId: sale.id },
    });
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
  });

  it("blocks inconsistent historical quotation snapshots without rewriting them or charging", async () => {
    const f = await quotationFixture();
    await db.cotizacion.update({ where: { id: f.quote.id }, data: { total: 100 } });
    await expect(sales.create(f.user, { ...f.dto, fiscalVoucherType: "NORMAL", sourceQuotationId: f.quote.id,
      expectedTotalSold: 100 })).rejects.toMatchObject({ response: { code: "SOURCE_QUOTATION_TOTALS_MISMATCH" } });
    await expectUntouched(f);
    expect(Number((await db.cotizacion.findFirstOrThrow({ where: { id: f.quote.id, companyId: f.companyId } })).total)).toBe(100);
  });

  it("rejects a quotation that changed after preparation before reserving stock or numbering", async () => {
    const f = await quotationFixture();
    let edited = false;
    const concurrent = db.$extends({ query: { cotizacion: {
      async findFirst({ args, query }) {
        const result = await query(args);
        if (!edited && args.include?.items && result) {
          edited = true;
          await db.cotizacion.update({ where: { id: f.quote.id },
            data: { note: "Synthetic concurrent edit", updatedAt: new Date(f.quote.updatedAt.getTime() + 1000) } });
        }
        return result;
      },
    } } });
    const service = new SalesService(concurrent as unknown as PrismaService, new ConfigService({}),
      { emitCompany: jest.fn() } as any, new TaxService(db, new TaxCalculationService()), new InventoryMutationService(db));
    await expect(service.create(f.user, { ...f.dto, fiscalVoucherType: "NORMAL", sourceQuotationId: f.quote.id,
      expectedTotalSold: 118 })).rejects.toMatchObject({ response: { code: "SOURCE_QUOTATION_CHANGED" } });
    await expectUntouched(f);
  });

  it("rejects a replay that changes general discount or explicit payment amounts", async () => {
    const f = await fixture();
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    const dto = { ...f.dto, fiscalVoucherType: "NORMAL", expectedTotalSold: 118, globalDiscountAmount: 0, cashReceived: 118 };
    const sale = await sales.create(f.user, dto);
    for (const change of [{ globalDiscountAmount: 20 }, { cashReceived: 200 }]) {
      await expect(sales.create(f.user, { ...dto, ...change })).rejects.toMatchObject({
        response: { code: "IDEMPOTENCY_PAYLOAD_MISMATCH" },
      });
    }
    expect((await sales.create(f.user, dto)).id).toBe(sale.id);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
  });

  it.each([false, true])("replays normalized cash and clamped discounts without another charge (free=%s)", async free => {
    const f = await fixture();
    await db.company.update({ where: { id: f.companyId }, data: { taxEnabled: false } });
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    const dto = { ...f.dto, fiscalVoucherType: "NORMAL", globalDiscountAmount: free ? 999 : 0,
      paymentCashAmount: free ? 0 : 1, expectedTotalSold: free ? 0 : 100 };
    const first = await sales.create(f.user, dto);
    expect(Number(first.paymentCashAmount)).toBe(free ? 0 : 100);
    expect((await sales.create(f.user, dto)).id).toBe(first.id);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.inventoryMovement.count({ where: { companyId: f.companyId } })).toBe(1);
  });

  it.each([false, true])("replays an initial credit request after a real collection (legacy=%s)", async legacy => {
    const f = await fixture();
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    const customer = await db.client.create({ data: { id: randomUUID(), companyId: f.companyId, ownerId: f.user.id,
      nombre: "Synthetic credit buyer", telefono: "8095550190" } });
    const dto = { ...f.dto, fiscalVoucherType: "NORMAL", customerId: customer.id,
      paymentMethod: "credit" as const, paymentCashAmount: 10, creditAmount: 0, expectedTotalSold: 118 };
    const first = await sales.create(f.user, dto);
    expect(Number(first.creditAmount)).toBe(108);
    expect((await sales.create(f.user, dto)).id).toBe(first.id);
    if (legacy) await db.$executeRaw`UPDATE "Sale" SET "initial_request_snapshot" = NULL WHERE id = ${first.id}::uuid`;
    const snapshot = (await db.sale.findFirstOrThrow({ where: { id: first.id } })).initialRequestSnapshot;
    const collected = await sales.addCreditPayment(f.user, first.id, {
      operationId: randomUUID(), operationCashSessionId: f.dto.originCashSessionId,
      paidAt: new Date().toISOString(), cashAmount: 20, transferAmount: 0,
    });
    expect(Number(collected.sale.paymentCashAmount)).toBe(30);
    expect(Number(collected.sale.creditBalance)).toBe(88);
    expect((await sales.create(f.user, dto)).id).toBe(first.id);
    expect((await db.sale.findFirstOrThrow({ where: { id: first.id } })).initialRequestSnapshot).toEqual(snapshot);
    expect(await db.saleCreditPayment.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    await expect(sales.create(f.user, { ...dto, paymentCashAmount: 30 })).rejects.toMatchObject({
      response: { code: "IDEMPOTENCY_PAYLOAD_MISMATCH" },
    });
    await sales.returnSale(f.user, first.id, {
      clientRequestId: randomUUID(), originalSaleCashSessionId: f.dto.originCashSessionId,
      operationCashSessionId: f.dto.originCashSessionId, operationOccurredAt: new Date().toISOString(),
      reason: "Synthetic local replay regression", restoreInventory: true,
    });
    expect((await sales.create(f.user, dto)).id).toBe(first.id);
    expect((await db.sale.findFirstOrThrow({ where: { id: first.id } })).initialRequestSnapshot).toEqual(snapshot);
    expect(await db.sale.count({ where: { companyId: f.companyId, kind: "invoice" } })).toBe(1);
    expect(await db.sale.count({ where: { companyId: f.companyId, kind: "refund" } })).toBe(1);
  });

  it.each([false, true])("replays a confirmed conversion after its quotation is deleted (legacy=%s)", async legacy => {
    const f = await quotationFixture(5);
    const dto = { ...f.dto, fiscalVoucherType: "NORMAL", sourceQuotationId: f.quote.id, expectedTotalSold: 112.10 };
    const first = await sales.create(f.user, dto);
    if (legacy) await db.$executeRaw`UPDATE "Sale" SET "initial_request_snapshot" = NULL WHERE id = ${first.id}::uuid`;
    await db.cotizacion.delete({ where: { id: f.quote.id } });
    expect((await db.sale.findFirstOrThrow({ where: { id: first.id } })).sourceQuotationId).toBeNull();
    expect((await sales.create(f.user, dto)).id).toBe(first.id);
    if (!legacy) await expect(sales.create(f.user, { ...dto, sourceQuotationId: randomUUID() })).rejects.toMatchObject({
      response: { code: "IDEMPOTENCY_PAYLOAD_MISMATCH" },
    });
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.inventoryMovement.count({ where: { companyId: f.companyId } })).toBe(1);
  });

  it("rejects changing the original price reference on a confirmed request", async () => {
    const f = await fixture();
    const dto = { ...f.dto, items: [{ ...f.dto.items[0], originalUnitPriceSnapshot: 100 }] };
    const first = await sales.create(f.user, dto);
    await expect(sales.create(f.user, { ...dto,
      items: [{ ...dto.items[0], originalUnitPriceSnapshot: 120 }] })).rejects.toMatchObject({
      response: { code: "IDEMPOTENCY_PAYLOAD_MISMATCH" },
    });
    expect((await sales.create(f.user, dto)).id).toBe(first.id);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
  });

  it("does not treat unsupported initial evidence as a new or legacy charge", async () => {
    const f = await fixture();
    const first = await sales.create(f.user, f.dto);
    await db.sale.update({ where: { id: first.id }, data: { initialRequestSnapshot: { version: 99 } } });
    await expect(sales.create(f.user, f.dto)).rejects.toMatchObject({
      response: { code: "SALE_REPLAY_EVIDENCE_UNAVAILABLE", saleId: first.id },
    });
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.inventoryMovement.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId } })).toBe(1);
  });

  it("persists fractional costs and row profits using the same rounded amounts as the header", async () => {
    const f = await fixture();
    await db.company.update({ where: { id: f.companyId }, data: { taxEnabled: false } });
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    const sale = await sales.create(f.user, { ...f.dto, fiscalVoucherType: "NORMAL", expectedTotalSold: 2,
      items: [1, 2].map(index => ({ productName: `Synthetic fractional ${index}`, qty: .1, priceSoldUnit: 10,
        costUnitSnapshot: 1.15, unitCodeSnapshot: "YARD", unitNameSnapshot: "Yarda", unitSymbolSnapshot: "yd", unitPrecisionSnapshot: 2 })) });
    expect(Number(sale.totalCost)).toBe(.24);
    expect(Number(sale.totalProfit)).toBe(1.76);
    for (const row of sale.items) {
      expect(Number(row.subtotalCost)).toBe(.12);
      expect(Number(row.profit)).toBe(.88);
    }
  });

  it("normalizes a manual unit cost to stored cents before multiplying quantity", async () => {
    const f = await fixture();
    await db.company.update({ where: { id: f.companyId }, data: { taxEnabled: false } });
    await db.ecfCompanyConfiguration.update({ where: { companyId: f.companyId }, data: { allowSalesWithoutEcf: true } });
    const sale = await sales.create(f.user, { ...f.dto, fiscalVoucherType: "NORMAL", expectedTotalSold: 20,
      items: [{ productName: "Synthetic cost precision", qty: 2, priceSoldUnit: 10, costUnitSnapshot: 1.155 }] });
    expect(Number(sale.items[0].costUnitSnapshot)).toBe(1.16);
    expect(Number(sale.items[0].subtotalCost)).toBe(2.32);
    expect(Number(sale.totalCost)).toBe(2.32);
    expect(Number(sale.totalProfit)).toBe(17.68);
  });

  it.each([["NO_TAX", 0, 190], [null, 34.2, 224.2]] as const)(
    "keeps explicit product mode %s distinct from inherited tax in sale and quotation",
    async (mode, tax, total) => {
      const f = await fixture();
      await db.product.update({ where: { id: f.product.id }, data: { taxPriceMode: mode } });
      const dto = { ...f.dto, expectedTotalSold: total, globalDiscountAmount: 10,
        items: [{ productId: f.product.id, qty: 2, priceSoldUnit: 100 }] };
      const sale = await sales.create(f.user, dto);
      expect(Number(sale.totalSold)).toBe(total);
      expect(Number(sale.taxAmount)).toBe(tax);
      expect(Number(sale.exemptAmount)).toBe(mode === "NO_TAX" ? 190 : 0);
      expect(Number(sale.taxableBase)).toBe(mode === "NO_TAX" ? 0 : 190);
      const saved = await db.saleItem.findFirstOrThrow({ where: { saleId: sale.id, sale: { companyId: f.companyId } } });
      expect(saved.taxExempt).toBe(mode === "NO_TAX");
      expect(Number(saved.exemptAmount)).toBe(mode === "NO_TAX" ? 190 : 0);
      expect((await sales.create(f.user, dto)).id).toBe(sale.id);
      expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
      expect(await db.ecfElectronicDocument.count({ where: { companyId: f.companyId, sourceId: sale.id } })).toBe(1);
      expect(await db.ecfElectronicDocumentAttempt.count({ where: { companyId: f.companyId, operation: "SEND_TO_PROVIDER" } })).toBe(0);
      const redis = { get: jest.fn().mockResolvedValue(null), set: jest.fn().mockResolvedValue(undefined),
        del: jest.fn().mockResolvedValue(undefined), delByPattern: jest.fn().mockResolvedValue(undefined),
        isEnabled: jest.fn().mockReturnValue(false) };
      const quotes = new CotizacionesService(db, new ConfigService({}), redis as any, {} as any,
        new TaxService(db, new TaxCalculationService()));
      const quote = await quotes.create(f.user, { customerName: "Synthetic tax mode buyer", customerPhone: "8095550100",
        globalDiscountAmount: 10, items: [{ productId: f.product.id, qty: 2, unitPrice: 100 }] });
      expect(Number(quote.total)).toBe(total);
      expect(Number(quote.taxAmount)).toBe(tax);
      expect(quote.items[0].taxPriceMode).toBe(mode ?? "TAX_ADDED");
    },
  );

  it("persists an authorized manual price of 70 over the real wholesale rule of 80 and replays once", async () => {
    const f = await wholesaleFixture();
    const dto = { ...f.dto, fiscalVoucherType: "NORMAL", customerId: f.customer.id, expectedTotalSold: 140,
      items: [{ productId: f.product.id, qty: 2, priceSoldUnit: 70, originalUnitPriceSnapshot: 100,
        manualUnitPriceOverride: true }] };
    const sale = await f.service.create(f.user, dto);
    expect(Number(sale.totalSold)).toBe(140);
    expect(sale.priceListId).toBe(f.list.id);
    const line = sale.items[0];
    expect(Number(line.priceSoldUnit)).toBe(70);
    expect(Number(line.originalUnitPriceSnapshot)).toBe(100);
    expect(Number(line.grossAmount)).toBe(200);
    expect(Number(line.lineDiscountAmount)).toBe(60);
    expect(line.appliedPricingSnapshot).toMatchObject({ manualUnitPriceOverride: true,
      resolvedListUnitPrice: "80", priceListId: f.list.id, ruleId: f.rule.id });
    expect((await f.service.create(f.user, dto)).id).toBe(sale.id);
    expect(await db.sale.count({ where: { companyId: f.companyId } })).toBe(1);
    expect(await db.inventoryMovement.count({ where: { companyId: f.companyId } })).toBe(1);
    expect((await db.product.findFirstOrThrow({ where: { companyId: f.companyId, id: f.product.id } })).stock.toString()).toBe("8");
  });

  it("rejects a wholesale price of 70 without explicit manual intent before any financial effect", async () => {
    const f = await wholesaleFixture();
    await expect(f.service.create(f.user, { ...f.dto, fiscalVoucherType: "NORMAL", customerId: f.customer.id,
      expectedTotalSold: 140, items: [{ productId: f.product.id, qty: 2, priceSoldUnit: 70 }] }))
      .rejects.toThrow("no coincide con la lista aplicada");
    await expectUntouched(f);
  });

  it("creates and updates an authorized manual wholesale quotation without losing its server pricing trace", async () => {
    const f = await wholesaleFixture();
    const redis = { get: jest.fn().mockResolvedValue(null), set: jest.fn().mockResolvedValue(undefined),
      del: jest.fn().mockResolvedValue(undefined), delByPattern: jest.fn().mockResolvedValue(undefined),
      isEnabled: jest.fn().mockReturnValue(false) };
    const quotes = new CotizacionesService(db, new ConfigService({}), redis as any, {} as any,
      new TaxService(db, new TaxCalculationService()), undefined,
      new PriceListsService(db, new PricingEngineService()));
    const item = { productId: f.product.id, qty: 2, unitPrice: 70, originalUnitPriceSnapshot: 100,
      manualUnitPriceOverride: true };
    const quote = await quotes.create(f.user, { customerId: f.customer.id,
      customerName: "Synthetic wholesale buyer", customerPhone: "8095550100", items: [item] });
    expect(Number(quote.total)).toBe(140);
    expect(quote.priceListId).toBe(f.list.id);
    expect(Number(quote.items[0].unitPrice)).toBe(70);
    expect(quote.items[0].appliedPricingSnapshot).toMatchObject({ manualUnitPriceOverride: true,
      resolvedListUnitPrice: "80", priceListId: f.list.id, ruleId: f.rule.id });
    const updated = await quotes.update(f.user, quote.id, { items: [{ ...item, qty: 3 }] });
    expect(Number(updated.total)).toBe(210);
    expect(updated.priceListId).toBe(f.list.id);
    expect(Number(updated.items[0].unitPrice)).toBe(70);
    expect(Number(updated.items[0].qty)).toBe(3);
    expect(updated.items[0].appliedPricingSnapshot).toMatchObject({ manualUnitPriceOverride: true,
      resolvedListUnitPrice: "80", priceListId: f.list.id, ruleId: f.rule.id });
    await expect(quotes.update(f.user, quote.id, { items: [{ productId: f.product.id, qty: 3, unitPrice: 70 }] }))
      .rejects.toThrow("no coincide con la lista aplicada");
    const preserved = await db.cotizacion.findFirstOrThrow({ where: { id: quote.id, companyId: f.companyId }, include: { items: true } });
    expect(Number(preserved.total)).toBe(210);
    expect(preserved.items[0].appliedPricingSnapshot).toMatchObject({ manualUnitPriceOverride: true, resolvedListUnitPrice: "80" });
    expect(await db.cotizacion.count({ where: { companyId: f.companyId } })).toBe(1);
    await expectUntouched(f);
  });
});
