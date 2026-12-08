import { seedFiscalHttpPlans, assignFiscalHttpPlan } from './fiscal-http-plans';

describe('fiscal HTTP fixture isolation', () => {
  const previous = process.env.DATABASE_URL;
  afterEach(() => {
    if (previous === undefined) delete process.env.DATABASE_URL;
    else process.env.DATABASE_URL = previous;
  });
  it.each([
    'postgresql://example.invalid/fullpos_http_e2e_123',
    'postgresql://127.0.0.1/ordinary_database',
  ])('refuses non-disposable targets before any database write', async (url) => {
    process.env.DATABASE_URL = url;
    const db = { licensePlan: { createMany: jest.fn(), findUniqueOrThrow: jest.fn() }, company: { update: jest.fn() } };
    await expect(seedFiscalHttpPlans(db as any)).rejects.toThrow('REQUIRE_DISPOSABLE_DATABASE');
    await expect(assignFiscalHttpPlan(db as any, 'company')).rejects.toThrow('REQUIRE_DISPOSABLE_DATABASE');
    expect(db.licensePlan.createMany).not.toHaveBeenCalled();
    expect(db.licensePlan.findUniqueOrThrow).not.toHaveBeenCalled();
    expect(db.company.update).not.toHaveBeenCalled();
  });
  it('keeps the registration baseline restricted and fiscal rights explicit', async () => {
    process.env.DATABASE_URL = 'postgresql://127.0.0.1/fullpos_http_e2e_123';
    const createMany = jest.fn();
    await seedFiscalHttpPlans({ licensePlan: { createMany } } as any);
    const plans = createMany.mock.calls[0][0].data;
    expect(plans.find((plan: any) => plan.code === 'basico')).toMatchObject({ ecf: false, taxes: false });
    expect(plans.find((plan: any) => plan.code === 'fiscal-http-fixture')).toMatchObject({ ecf: true, taxes: true });
  });
});
