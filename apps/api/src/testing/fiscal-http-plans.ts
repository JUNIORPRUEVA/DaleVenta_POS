import { PrismaClient } from '@prisma/client';

/** Test data only. Never seed a shared database or infer production credentials. */
function assertDisposableFiscalDatabase() {
  const target = new URL(process.env.DATABASE_URL ?? '');
  if (target.hostname !== '127.0.0.1' ||
      !/^\/fullpos_(http|dosa_http|legacy_pos)_e2e_\d+$/.test(target.pathname)) {
    throw new Error('FISCAL_HTTP_PLANS_REQUIRE_DISPOSABLE_DATABASE');
  }
}

export async function seedFiscalHttpPlans(prisma: PrismaClient) {
  assertDisposableFiscalDatabase();
  await prisma.licensePlan.createMany({ data: [
    { code: 'basico', name: 'Básico ficticio', monthlyPrice: 1000,
      maxUsers: 1, maxProducts: 100, maxWarehouses: 1,
      multiWarehouse: false, wholesale: false, uom: true, ecf: false, taxes: false },
    // Explicit commercial precondition for fiscal tests, not a production plan.
    { code: 'fiscal-http-fixture', name: 'Fiscal HTTP ficticio', monthlyPrice: 0,
      maxUsers: 10, maxProducts: 1000, maxWarehouses: 10,
      multiWarehouse: true, wholesale: true, uom: true, ecf: true, taxes: true },
  ] });
}

export async function assignFiscalHttpPlan(prisma: PrismaClient, companyId: string) {
  assertDisposableFiscalDatabase();
  const plan = await prisma.licensePlan.findUniqueOrThrow({ where: { code: 'fiscal-http-fixture' } });
  await prisma.company.update({ where: { id: companyId }, data: {
    planCode: plan.code, planCatalogVersion: plan.version,
    maxUsers: plan.maxUsers, maxProducts: plan.maxProducts, maxWarehouses: plan.maxWarehouses,
  } });
}
