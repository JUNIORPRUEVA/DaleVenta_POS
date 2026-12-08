import { AuthService } from './auth.service';
import { buildEntitlements, isFeatureIncluded } from '../license/plans/license-entitlements.service';

jest.mock('../inventory/zero-config-inventory', () => ({
  provisionZeroConfigForNewCompany: jest.fn().mockResolvedValue(undefined),
}));

describe('registration catalog boundary', () => {
  const plan = { code: 'basico', name: 'Básico', version: 3, active: true, maxUsers: 1,
    maxProducts: 100, maxWarehouses: 1, multiWarehouse: false,
    ecf: false, taxes: false, wholesale: false, uom: true, ecfMonthlyQuota: null };
  const dto = { firstName: 'Prueba', email: 'registration@example.invalid', phone: '0000000000',
    password: 'synthetic-fixture-only', confirmPassword: 'synthetic-fixture-only', commercialName: 'Empresa ficticia' };
  function fixture(catalog: typeof plan | null = plan) {
    const tx = { licensePlan: { findUnique: jest.fn().mockResolvedValue(catalog) },
      company: { create: jest.fn().mockImplementation(async ({ data }) => ({ id: 'new-company', ...data })) },
      user: { create: jest.fn().mockResolvedValue({ id: 'new-user' }) },
      companyMember: { create: jest.fn() }, appConfig: { create: jest.fn() } };
    const db = { user: { findUnique: jest.fn().mockResolvedValue(null) },
      $transaction: jest.fn(async (fn: any) => fn(tx)) };
    const service = new AuthService(db as any, {} as any, {} as any, {} as any, {} as any, {} as any, {} as any);
    jest.spyOn(service as any, 'nextCompanySlug').mockResolvedValue('ficticia');
    jest.spyOn(service, 'login').mockResolvedValue({} as any);
    return { tx, service };
  }
  it('new registrations use catalog rights and limits, retaining the trial', async () => {
    const { tx, service } = fixture();
    await service.registerBusiness(dto);
    const data = tx.company.create.mock.calls[0][0].data;
    expect(data).toMatchObject({ planCode: 'basico', planCatalogVersion: 3,
      maxUsers: 1, maxProducts: 100, maxWarehouses: 1, licenseStatus: 'TRIAL' });
    expect(data.trialEndsAt.getTime() - data.trialStartedAt.getTime()).toBeGreaterThanOrEqual(7 * 86400000);
    expect(isFeatureIncluded(buildEntitlements(data, plan, null), 'ecf')).toBe(false);
  });
  it('missing catalog cannot create an unrestricted company', async () => {
    const { tx, service } = fixture(null);
    await expect(service.registerBusiness(dto)).rejects.toMatchObject({
      response: { code: 'REGISTRATION_PLAN_UNAVAILABLE' } });
    expect(tx.company.create).not.toHaveBeenCalled();
    expect(tx.user.create).not.toHaveBeenCalled();
  });
  it('existing unassigned companies keep legacy access', () => {
    const rights = buildEntitlements({ planCode: null, planCatalogVersion: null,
      maxUsers: 7, maxProducts: 500, maxWarehouses: 3 }, null, null);
    expect(rights.source).toBe('none');
    expect(isFeatureIncluded(rights, 'ecf')).toBe(true);
    expect(rights.maxUsers).toBe(7);
  });
  it('inactive catalog cannot be assigned to a new registration', async () => {
    const { tx, service } = fixture({ ...plan, active: false });
    await expect(service.registerBusiness(dto)).rejects.toMatchObject({
      response: { code: 'REGISTRATION_PLAN_UNAVAILABLE' } });
    expect(tx.company.create).not.toHaveBeenCalled();
  });
});
