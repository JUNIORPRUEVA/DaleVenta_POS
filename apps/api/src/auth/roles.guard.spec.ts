import { ForbiddenException } from "@nestjs/common";
import { Role } from "@prisma/client";
import jwt from "jsonwebtoken";
import { ITEM_FLAG_PERMISSION_KEY, PERMISSIONS_KEY, ROLES_KEY } from "./roles.decorator";
import { RolesGuard } from "./roles.guard";

function contextFor(
  user: {
    id: string;
    role: Role;
    companyId: string;
    userPermissions?: Record<string, boolean>;
  },
  headers: Record<string, string> = {},
  body: unknown = {},
  requestMetadata: Record<string, unknown> = {},
) {
  return {
    getHandler: jest.fn(),
    getClass: jest.fn(),
    switchToHttp: () => ({
      getRequest: () => ({ user, headers, body, ...requestMetadata }),
    }),
  } as any;
}

function guardWith({
  roles,
  permissions,
  userPermissions,
  conditional,
}: {
  roles: Role[];
  permissions: string[];
  userPermissions?: Record<string, boolean>;
  conditional?: { permission: string; flag: string };
}) {
  const reflector = {
    getAllAndOverride: jest.fn((key: string) => {
      if (key === ROLES_KEY) return roles;
      if (key === PERMISSIONS_KEY) return permissions;
      if (key === ITEM_FLAG_PERMISSION_KEY) return conditional;
      return undefined;
    }),
  };
  const config = { get: jest.fn().mockReturnValue("test-secret") };
  const prisma = {
    sale: { findFirst: jest.fn().mockResolvedValue(null) },
    user: {
      findFirst: jest.fn().mockResolvedValue({
        userPermissions: userPermissions ?? {},
      }),
    },
  };

  return {
    guard: new RolesGuard(reflector as any, config as any, prisma as any),
    prisma,
  };
}

describe("RolesGuard scoped PIN bundles and confirmed replays", () => {
  const user = () => ({ id: "user-1", role: Role.CAJERO, companyId: "company-1", userPermissions: {} }) as any;
  const token = (permission: string, extra = {}, expiresIn = 600) => jwt.sign({
    sub: "user-1", companyId: "company-1", tokenType: "admin-authorization", permissions: [permission], ...extra,
  }, "test-secret", { expiresIn });
  const setup = () => guardWith({ roles: [], permissions: [], conditional: { permission: "applyDiscounts", flag: "manualUnitPriceOverride" } });
  const body = { clientRequestId: "confirmed-request", items: [{ manualUnitPriceOverride: true }] };

  it("verifies separate discount and list PINs without generic admin authority", async () => {
    const { guard } = setup();
    const actor = user();
    const discount = token("applyDiscounts");
    await expect(guard.canActivate(contextFor(actor, {
      "x-admin-authorization": discount,
      "x-admin-authorizations": JSON.stringify([discount, token("selectManualPriceList")]),
    }, body))).resolves.toBe(true);
    expect(actor.authorizedPermissions).toEqual(expect.arrayContaining(["applyDiscounts", "selectManualPriceList"]));
    expect(actor.adminAuthorized).not.toBe(true);
  });

  it.each([
    token("applyDiscounts", { companyId: "other-company" }),
    token("applyDiscounts", { sub: "other-user" }),
    token("applyDiscounts", {}, -1),
    token("viewQuotes"),
    "forged.jwt.value",
  ])("rejects a bundled discount credential with wrong provenance or scope", async invalid => {
    const { guard } = setup();
    await expect(guard.canActivate(contextFor(user(), {
      "x-admin-authorizations": JSON.stringify([token("selectManualPriceList"), invalid]),
    }, body))).rejects.toBeInstanceOf(ForbiddenException);
  });

  it.each([
    "not-json", "{}", JSON.stringify([1]), JSON.stringify(Array(9).fill("same")),
    JSON.stringify(["x".repeat(4097)]), "x".repeat(32769),
  ])("fails closed for malformed or oversized bundles", async bundle => {
    const { guard } = setup();
    await expect(guard.canActivate(contextFor(user(), {
      "x-admin-authorization": token("applyDiscounts"), "x-admin-authorizations": bundle,
    }, body))).rejects.toBeInstanceOf(ForbiddenException);
  });

  it("uses separate PINs for the quote permission and its mandatory discount permission", async () => {
    const { guard } = guardWith({ roles: [Role.ADMIN], permissions: ["viewQuotes"],
      conditional: { permission: "applyDiscounts", flag: "manualUnitPriceOverride" } });
    const actor = user();
    await expect(guard.canActivate(contextFor(actor, {
      "x-admin-authorizations": JSON.stringify([token("applyDiscounts"), token("viewQuotes"), token("selectManualPriceList")]),
    }, body))).resolves.toBe(true);
    expect(actor.authorizedPermissions).toEqual(expect.arrayContaining(["applyDiscounts", "viewQuotes", "selectManualPriceList"]));
  });
  it("does not mark an OR permission that the JWT never granted", async () => {
    const { guard } = guardWith({ roles: [], permissions: ["viewSales", "viewQuotes"] });
    const actor = user();
    await expect(guard.canActivate(contextFor(actor, {
      "x-admin-authorizations": JSON.stringify([token("viewSales")]),
    }))).resolves.toBe(true);
    expect(actor.authorizedPermissions).toEqual(["viewSales"]);
  });

  it("lets only the same actor's confirmed identity reach service replay checks without granting write authority", async () => {
    const { guard, prisma } = setup();
    prisma.sale.findFirst.mockResolvedValue({ id: "sale-1" } as any);
    const actor = user();
    await expect(guard.canActivate(contextFor(actor, {}, body,
      { method: "POST", originalUrl: "/api/sales?x=1" }))).resolves.toBe(true);
    expect(prisma.sale.findFirst).toHaveBeenCalledWith({ where: {
      companyId: "company-1", clientRequestId: "confirmed-request", userId: "user-1",
    }, select: { id: true } });
    expect(actor.authorizedPermissions).toBeUndefined();
    expect(actor.adminAuthorized).not.toBe(true);
  });

  it("still rejects a new write when no owned original exists", async () => {
    const { guard, prisma } = setup();
    await expect(guard.canActivate(contextFor(user(), {}, body,
      { method: "POST", originalUrl: "/api/sales" }))).rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.sale.findFirst).toHaveBeenCalledTimes(1);
  });
  it.each([
    { companyId: "other-company", userId: "user-1", clientRequestId: "confirmed-request" },
    { companyId: "company-1", userId: "other-user", clientRequestId: "confirmed-request" },
    { companyId: "company-1", userId: "user-1", clientRequestId: "other-request" },
  ])("cannot reuse another tenant, actor or request as replay evidence %j", async original => {
    const { guard, prisma } = setup();
    prisma.sale.findFirst.mockImplementation(async ({ where }: any) =>
      Object.entries(where).every(([key, value]) => (original as any)[key] === value)
        ? { id: "sale-1" } : null);
    await expect(guard.canActivate(contextFor(user(), {}, body,
      { method: "POST", originalUrl: "/api/sales" }))).rejects.toBeInstanceOf(ForbiddenException);
  });

  it.each([
    { method: "PATCH", originalUrl: "/api/sales" },
    { method: "POST", originalUrl: "/api/cotizaciones" },
    { method: "POST", originalUrl: "/api/sales/return" },
  ])("never applies sale replay access to another operation %j", async metadata => {
    const { guard, prisma } = setup();
    prisma.sale.findFirst.mockResolvedValue({ id: "sale-1" } as any);
    await expect(guard.canActivate(contextFor(user(), {}, body, metadata))).rejects.toBeInstanceOf(ForbiddenException);
    expect(prisma.sale.findFirst).not.toHaveBeenCalled();
  });
});

describe("RolesGuard conditional item permission", () => {
  const conditional = { permission: "applyDiscounts", flag: "manualUnitPriceOverride" };
  const body = { items: [{ manualUnitPriceOverride: true }] };
  function scopedGuard() {
    return guardWith({ roles: [Role.CAJERO, Role.ASISTENTE], permissions: ["viewQuotes"], conditional }).guard;
  }
  const cashier = () => ({ id: "user-1", role: Role.CAJERO, companyId: "company-1", userPermissions: {} });
  it("requires the conditional grant even when role and ordinary permission allow the request", async () => {
    const user = { ...cashier(), userPermissions: { viewQuotes: true } };
    await expect(scopedGuard().canActivate(contextFor(user, {}, body))).rejects.toThrow(ForbiddenException);
  });
  it.each([{}, { items: [] }, { items: [{ otherFlag: true }] }, { items: [{ manualUnitPriceOverride: false }] }])("does not gate ordinary request %j", async value => {
    await expect(scopedGuard().canActivate(contextFor(cashier(), {}, value))).resolves.toBe(true);
  });
  it.each([Role.ADMIN, Role.CAJERO])("allows ADMIN or explicit discount grant for %s", async role => {
    const user = { ...cashier(), role, userPermissions: { applyDiscounts: true } };
    await expect(scopedGuard().canActivate(contextFor(user, {}, body))).resolves.toBe(true);
  });
  it.each([Role.ASISTENTE, Role.CAJERO])("rejects unrelated authority for %s", async role => {
    const user = { ...cashier(), role, adminAuthorized: true, userPermissions: { managePriceLists: true } };
    await expect(scopedGuard().canActivate(contextFor(user, {}, body))).rejects.toThrow(ForbiddenException);
  });
  it.each([
    ["applyDiscounts", "company-1", "user-1", true],
    ["selectManualPriceList", "company-1", "user-1", false],
    ["applyDiscounts", "company-2", "user-1", false],
    ["applyDiscounts", "company-1", "user-2", false],
  ])("checks PIN scope %s tenant %s principal %s", async (scope, companyId, sub, allowed) => {
    const token = jwt.sign({ tokenType: "admin-authorization", sub, companyId, permissions: [scope] }, "test-secret", { expiresIn: "1m" });
    const user = cashier() as ReturnType<typeof cashier> & { authorizedPermissions?: string[] };
    const result = scopedGuard().canActivate(contextFor(user, { "x-admin-authorization": token }, body));
    if (allowed) {
      await expect(result).resolves.toBe(true);
      expect(user.authorizedPermissions).toContain("applyDiscounts");
    } else await expect(result).rejects.toThrow(ForbiddenException);
  });
});

describe("RolesGuard dynamic permissions", () => {
  it("uses permissions already attached to the authenticated user without a duplicate lookup", async () => {
    const { guard, prisma } = guardWith({
      roles: [Role.ADMIN, Role.ASISTENTE],
      permissions: ["viewClients"],
      userPermissions: { viewClients: false },
    });

    await expect(
      guard.canActivate(
        contextFor({
          id: "user-1",
          role: Role.CAJERO,
          companyId: "company-1",
          userPermissions: { viewClients: true },
        }),
      ),
    ).resolves.toBe(true);
    expect(prisma.user.findFirst).not.toHaveBeenCalled();
  });

  it("allows a non-role user when the endpoint permission is granted", async () => {
    const { guard, prisma } = guardWith({
      roles: [Role.ADMIN, Role.ASISTENTE],
      permissions: ["viewClients"],
      userPermissions: { viewClients: true },
    });

    await expect(
      guard.canActivate(
        contextFor({ id: "user-1", role: Role.CAJERO, companyId: "company-1" }),
      ),
    ).resolves.toBe(true);
    expect(prisma.user.findFirst).toHaveBeenCalledWith(
      expect.objectContaining({
        select: { userPermissions: true },
      }),
    );
  });

  it("keeps denying a non-role user when the endpoint permission is missing", async () => {
    const { guard } = guardWith({
      roles: [Role.ADMIN, Role.ASISTENTE],
      permissions: ["viewClients"],
      userPermissions: { viewClients: false },
    });

    await expect(
      guard.canActivate(
        contextFor({ id: "user-1", role: Role.CAJERO, companyId: "company-1" }),
      ),
    ).rejects.toBeInstanceOf(ForbiddenException);
  });

  it("allows a scoped admin authorization token for the matching permission", async () => {
    const { guard } = guardWith({
      roles: [Role.ADMIN],
      permissions: ["addStock"],
      userPermissions: {},
    });
    const token = jwt.sign(
      {
        sub: "user-1",
        companyId: "company-1",
        tokenType: "admin-authorization",
        permissions: ["addStock"],
      },
      "test-secret",
      { expiresIn: "10m" },
    );

    await expect(
      guard.canActivate(
        contextFor(
          { id: "user-1", role: Role.CAJERO, companyId: "company-1" },
          { "x-admin-authorization": token },
        ),
      ),
    ).resolves.toBe(true);
  });

  it("rejects an admin authorization token with the wrong scope", async () => {
    const { guard } = guardWith({
      roles: [Role.ADMIN],
      permissions: ["createTransfers"],
      userPermissions: {},
    });
    const token = jwt.sign(
      {
        sub: "user-1",
        companyId: "company-1",
        tokenType: "admin-authorization",
        permissions: ["addStock"],
      },
      "test-secret",
      { expiresIn: "10m" },
    );

    await expect(
      guard.canActivate(
        contextFor(
          { id: "user-1", role: Role.CAJERO, companyId: "company-1" },
          { "x-admin-authorization": token },
        ),
      ),
    ).rejects.toBeInstanceOf(ForbiddenException);
  });

  it("rejects an admin authorization token from another tenant", async () => {
    const { guard } = guardWith({
      roles: [Role.ADMIN],
      permissions: ["addStock"],
      userPermissions: {},
    });
    const token = jwt.sign(
      {
        sub: "user-1",
        companyId: "company-2",
        tokenType: "admin-authorization",
        permissions: ["addStock"],
      },
      "test-secret",
      { expiresIn: "10m" },
    );

    await expect(
      guard.canActivate(
        contextFor(
          { id: "user-1", role: Role.CAJERO, companyId: "company-1" },
          { "x-admin-authorization": token },
        ),
      ),
    ).rejects.toBeInstanceOf(ForbiddenException);
  });
});
