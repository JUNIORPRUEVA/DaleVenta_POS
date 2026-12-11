import { PrismaClient } from '@prisma/client';
import { randomUUID } from 'node:crypto';
import { LicenseEntitlementsService, ecfQuotaMonth } from './license-entitlements.service';
import { EcfService } from '../../ecf/ecf.service';
import { TaxService } from '../../tax/tax.service';
import { TaxCalculationService } from '../../tax/tax-calculation.service';
import { LicenseService } from '../license.service';
import { CrmLicenseService } from '../crm-license.service';
import { LicenseActivationService } from '../orders/license-activation.service';
import { WarehousesService } from '../../warehouses/warehouses.service';
import { CompanyActivityService } from '../company-activity.service';
import { EcfDocumentIdempotencyService } from '../../ecf/documents/ecf-document-idempotency.service';
import { validE31WithItbis } from '../../ecf/fiscal-core/ecf-fixtures';
import { AuthService } from '../../auth/auth.service';

const url = process.env.PLAN_ENTITLEMENT_FIXTURE_URL;
(url ? describe : describe.skip)('plan protection: isolated PostgreSQL', () => {
  let db: PrismaClient, company: any, other: any, user: any, plan: any;
  let entitlements: LicenseEntitlementsService, ecf: EcfService, taxes: TaxService, crm: CrmLicenseService;
  beforeAll(async () => {
    const target = new URL(url!);
    if (target.hostname !== '127.0.0.1' || target.port !== '56711' || target.pathname !== '/crm_license_fixture' || target.search || target.hash) throw Error('unsafe_fixture_target');
    db = new PrismaClient({ datasources: { db: { url } } });
    await db.$connect();
    entitlements = new LicenseEntitlementsService(db as any);
    taxes = new TaxService(db as any, new TaxCalculationService());
    ecf = new EcfService(db as any, {} as any, taxes);
    const license = new LicenseService(db as any, {} as any, { emitCompany: jest.fn() } as any);
    crm = new CrmLicenseService(db as any, license, { get: () => 'true' } as any);
  });
  beforeEach(async () => {
    const code = 'test-' + randomUUID().slice(0, 8);
    plan = await db.licensePlan.create({ data: { code, name: 'Básico ficticio', monthlyPrice: 1000,
      maxUsers: 1, maxProducts: 100, maxWarehouses: 1, uom: true } });
    company = await db.company.create({ data: { name: code, slug: code, planCode: code, planCatalogVersion: 1,
      maxUsers: 1, maxProducts: 100, maxWarehouses: 1,
      licenseStatus: 'ACTIVE', licenseKey: randomUUID(), licenseExpiresAt: new Date(Date.now() + 30 * 86400000) } });
    other = await db.company.create({ data: { name: code + '-other', slug: code + '-other', planCode: code } });
    const account = await db.user.create({ data: { companyId: company.id, email: code + '@example.invalid',
      passwordHash: 'synthetic-not-a-login', nombreCompleto: 'Administrador ficticio', telefono: '', edad: 30, role: 'ADMIN' } });
    user = { id: account.id, role: 'ADMIN', companyId: company.id };
    await db.ecfCompanyConfiguration.create({ data: { companyId: company.id, provider: 'DOSA', enabled: false } });
  });
  afterAll(async () => db?.$disconnect());
  it('registers a restricted new trial without altering an existing unassigned company', async () => {
    await db.licensePlan.upsert({ where: { code: 'basico' }, update: {}, create: {
      code: 'basico', name: 'Básico ficticio', monthlyPrice: 1000,
      maxUsers: 1, maxProducts: 100, maxWarehouses: 1, uom: true } });
    const legacy = await db.company.create({ data: { name: 'Anterior', slug: randomUUID() } });
    const auth = new AuthService(db as any, {} as any, {} as any, {} as any, {} as any, {} as any, {} as any);
    jest.spyOn(auth, 'login').mockResolvedValue({} as any);
    const email = randomUUID() + '@example.invalid';
    await auth.registerBusiness({ firstName: 'Ficticio', email, phone: '0000000000', commercialName: randomUUID(),
      password: 'synthetic-fixture-only', confirmPassword: 'synthetic-fixture-only' });
    const registered = await db.user.findUniqueOrThrow({ where: { email } });
    const created = await db.company.findUniqueOrThrow({ where: { id: registered.companyId! } });
    expect(created).toMatchObject({ planCode: 'basico', licenseStatus: 'TRIAL', maxUsers: 1 });
    await expect(entitlements.assertFeatureAllowed(created.id, 'ecf')).rejects.toMatchObject({ status: 403 });
    await expect(entitlements.assertFeatureAllowed(legacy.id, 'ecf')).resolves.toMatchObject({ source: 'none' });
    expect(await db.company.findUnique({ where: { id: legacy.id } })).toEqual(legacy);
  });
  const command = async (fields: Record<string, unknown>) => {
    const current = await db.company.findUniqueOrThrow({ where: { id: company.id } });
    return crm.command(company.id, { operationId: randomUUID(), serviceId: randomUUID(), expectedVersion: current.updatedAt.toISOString(),
      actorId: 'usr_' + 'a'.repeat(24), action: 'update', reason: 'Concesión de prueba aislada', fields });
  };
  it('blocks both activation routes without changing fiscal or tax state', async () => {
    await expect(ecf.updateConfig(user, { enabled: true })).rejects.toMatchObject({ status: 403 });
    await expect(taxes.updateFiscalSettings(user, { taxEnabled: true, ncfEnabled: true })).rejects.toMatchObject({ status: 403 });
    expect((await db.ecfCompanyConfiguration.findUniqueOrThrow({ where: { companyId: company.id } })).enabled).toBe(false);
    expect((await db.company.findUniqueOrThrow({ where: { id: company.id } })).taxEnabled).toBe(false);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: company.id } })).toBe(0);
  });
  it('CRM grants free e-CF including taxes, preserving plan, period and other tenant', async () => {
    await command({ allowEcf: true });
    await expect(entitlements.assertFeatureAllowed(company.id, 'taxes')).resolves.toMatchObject({ overrideApplied: true });
    await expect(ecf.updateConfig(user, { enabled: true })).resolves.toMatchObject({ enabled: true });
    await expect(entitlements.assertFeatureAllowed(other.id, 'ecf')).rejects.toMatchObject({ status: 403 });
    const after = await db.company.findUniqueOrThrow({ where: { id: company.id } });
    expect(after.planCode).toBe(company.planCode);
    expect(after.licenseExpiresAt).toEqual(company.licenseExpiresAt);
    expect(await db.ecfSequence.count({ where: { companyId: company.id } })).toBe(0);
  });
  it('expired grants stop authorizing and a new grant does not revive unrelated old extras', async () => {
    await db.licenseCompanyOverride.create({ data: { companyId: company.id, allowEcf: true,
      allowWholesale: true, extraUsers: 8, expiresAt: new Date(Date.now() - 1000) } });
    await expect(ecf.updateConfig(user, { enabled: true })).rejects.toMatchObject({ status: 403 });
    await command({ allowEcf: true });
    const result = await entitlements.getEntitlements(company.id);
    expect(result.features).toMatchObject({ ecf: true, taxes: true, wholesale: false });
    expect(result.maxUsers).toBe(1);
  });
  it('paid plan application disables the real e-CF flag but does not erase its certification', async () => {
    await db.ecfCompanyConfiguration.update({ where: { companyId: company.id }, data: { enabled: true } });
    const original = await db.ecfCompanyConfiguration.findUniqueOrThrow({ where: { companyId: company.id } });
    const activation = new LicenseActivationService(db as any);
    const result = await activation.applyPlan({ companyId: company.id, planCode: plan.code, months: 1 });
    const after = await db.ecfCompanyConfiguration.findUniqueOrThrow({ where: { companyId: company.id } });
    expect(after.enabled).toBe(false);
    expect(after.environment).toBe(original.environment);
    expect(after.certificationStatus).toBe(original.certificationStatus);
    expect(result.turnedOff).toContain('ecfEnabled');
  });
  it('a valid administrative e-CF extra survives applying a plan without e-CF', async () => {
    await command({ allowEcf: true });
    await ecf.updateConfig(user, { enabled: true });
    await new LicenseActivationService(db as any).applyPlan({ companyId: company.id, planCode: plan.code, months: 1 });
    expect((await db.ecfCompanyConfiguration.findUniqueOrThrow({ where: { companyId: company.id } })).enabled).toBe(true);
    await expect(entitlements.assertFeatureAllowed(company.id, 'ecf')).resolves.toMatchObject({ overrideApplied: true });
  });
  it('concurrent warehouse reactivation cannot exceed the granted active limit', async () => {
    await command({ allowMultiWarehouse: true, maxWarehouses: 2 });
    await db.company.update({ where: { id: company.id }, data: { multiWarehouseEnabled: true } });
    await db.warehouse.create({ data: { companyId: company.id, name: 'Principal', code: 'MAIN', isActive: true } });
    const inactive = await Promise.all(['A', 'B'].map(code => db.warehouse.create({ data: {
      companyId: company.id, name: code, code, isActive: false } })));
    const service = new WarehousesService(db as any, {} as any, entitlements);
    const results = await Promise.allSettled(inactive.map(row => service.activate(user, row.id)));
    expect(results.filter(r => r.status === 'fulfilled')).toHaveLength(1);
    expect(await db.warehouse.count({ where: { companyId: company.id, isActive: true } })).toBe(2);
  });
  it('reports latest versions per installation only for the requested company', async () => {
    const now = new Date();
    await db.telemetryOutbox.createMany({ data: [
      { companyId: company.id, version: '1.0.8+152', when: new Date(+now - 1000) },
      { companyId: company.id, version: '1.0.9+154', when: now },
      { companyId: other.id, version: 'private-other-company', when: now },
    ].map(row => ({ eventId: randomUUID(), companyId: row.companyId, eventType: 'MODULE_USED',
      occurredAt: row.when, payload: { device_id: 'client-fixture-installation', platform: 'windows',
        app_version: row.version, metadata: { client_version_reported: true } } })) });
    const license = new LicenseService(db as any, {} as any, {} as any);
    const activity = new CompanyActivityService(db as any, { get: () => 'false' } as any, license);
    const report = await activity.report(company.id, now);
    expect(report.devices).toHaveLength(1);
    expect(report.devices[0].appVersion).toBe('1.0.9+154');
    expect(JSON.stringify(report.devices)).not.toContain('private-other-company');
  });
  it('reserves the last monthly slot atomically and a retry consumes no second slot', async () => {
    await db.licensePlan.update({ where: { id: plan.id }, data: { ecf: true, ecfMonthlyQuota: 1 } });
    const service = new EcfDocumentIdempotencyService(db as any);
    const input = () => ({ companyId: company.id, userId: user.id, environment: 'PRODUCTION' as const,
      sourceType: 'SALE' as const, sourceId: randomUUID(), document: validE31WithItbis });
    const first = input(), second = input();
    const results = await Promise.allSettled([service.prepareLocalDocument(first), service.prepareLocalDocument(second)]);
    expect(results.filter(r => r.status === 'fulfilled')).toHaveLength(1);
    const index = results[0].status === 'fulfilled' ? 0 : 1;
    const retry = await service.prepareLocalDocument(index === 0 ? first : second);
    expect(retry.id).toBe((results[index] as PromiseFulfilledResult<any>).value.id);
    expect(await db.ecfElectronicDocument.count({ where: { companyId: company.id } })).toBe(1);
    // TEST uses separate fiscal numbering and never takes the production slot.
    await expect(service.prepareLocalDocument({ ...input(), environment: 'SANDBOX' })).resolves.toBeDefined();
  });
  it('E34 counts; final rejection frees its reservation while an unknown result retains it', async () => {
    await db.licensePlan.update({ where: { id: plan.id }, data: { ecf: true, ecfMonthlyQuota: 1 } });
    const service = new EcfDocumentIdempotencyService(db as any);
    const input = { companyId: company.id, userId: user.id, environment: 'PRODUCTION' as const,
      sourceType: 'SALE' as const, sourceId: randomUUID(), document: { ...validE31WithItbis, type: 'E34' as const } };
    const credit = await service.prepareLocalDocument(input);
    await db.ecfElectronicDocument.update({ where: { id: credit.id }, data: { status: 'UNKNOWN_RESULT' } });
    await expect(service.prepareLocalDocument({ ...input, sourceId: randomUUID() })).rejects.toMatchObject({ status: 403 });
    await db.ecfElectronicDocument.update({ where: { id: credit.id }, data: { status: 'DGII_REJECTED' } });
    await expect(service.prepareLocalDocument({ ...input, sourceId: randomUUID() })).resolves.toBeDefined();
  });
  it('counts acceptance in the current RD month and carries pending reservations across months', async () => {
    await db.licensePlan.update({ where: { id: plan.id }, data: { ecf: true, ecfMonthlyQuota: 1 } });
    const now = new Date(), old = new Date(ecfQuotaMonth(now).from.getTime() - 86400000);
    const accepted = await db.ecfElectronicDocument.create({ data: { companyId: company.id, environment: 'PRODUCTION',
      documentType: 'E32', status: 'DGII_ACCEPTED', createdAt: old, payloadFingerprint: 'a'.repeat(64), idempotencyKey: randomUUID() } });
    await db.ecfElectronicDocumentStatusLog.create({ data: { companyId: company.id, documentId: accepted.id,
      statusAfter: 'DGII_ACCEPTED', createdAt: old } });
    const rights = await entitlements.getEntitlements(company.id);
    await expect(entitlements.assertEcfMonthlySlot(company.id, 'PRODUCTION', db as any, rights, now)).resolves.toBeUndefined();
    const pending = await db.ecfElectronicDocument.create({ data: { companyId: company.id, environment: 'PRODUCTION',
      documentType: 'E32', status: 'UNKNOWN_RESULT', createdAt: old, payloadFingerprint: 'b'.repeat(64), idempotencyKey: randomUUID() } });
    await expect(entitlements.assertEcfMonthlySlot(company.id, 'PRODUCTION', db as any, rights, now)).rejects.toMatchObject({ status: 403 });
    await db.ecfElectronicDocument.update({ where: { id: pending.id }, data: { status: 'DGII_ACCEPTED' } });
    await db.ecfElectronicDocumentStatusLog.create({ data: { companyId: company.id, documentId: pending.id,
      statusAfter: 'DGII_ACCEPTED', createdAt: now } });
    await expect(entitlements.assertEcfMonthlySlot(company.id, 'PRODUCTION', db as any, rights, now)).rejects.toMatchObject({ status: 403 });
  });
});
