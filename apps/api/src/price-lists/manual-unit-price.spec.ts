import { BadRequestException, ForbiddenException } from "@nestjs/common";
import { Prisma, Role } from "@prisma/client";
import { LicenseEntitlementsService } from "../license/plans/license-entitlements.service";
import { PriceListsService } from "./price-lists.service";
import { PricingEngineService } from "./pricing-engine.service";
import { CreateSaleItemDto } from "../sales/dto/create-sale.dto";
import { CreateCotizacionItemDto } from "../cotizaciones/dto/create-cotizacion.dto";
import { plainToInstance } from "class-transformer";
import { validate } from "class-validator";

describe("explicit manual unit price with wholesale pricing", () => {
  beforeEach(() => jest.spyOn(LicenseEntitlementsService.prototype, "assertFeatureAllowed").mockResolvedValue(undefined));
  afterEach(() => jest.restoreAllMocks());
  function fixture() {
    const prisma = {
      company: { findUnique: jest.fn().mockResolvedValue({ wholesalePriceListsEnabled: true }) },
      client: { findFirst: jest.fn().mockResolvedValue({ defaultPriceListId: "list-1" }) },
      priceList: { findFirst: jest.fn().mockResolvedValue({ id: "list-1", name: "Mayorista" }) },
      product: { findMany: jest.fn().mockResolvedValue([{ id: "product-1", precio: new Prisma.Decimal(100) }]) },
      priceListProductRule: { findMany: jest.fn().mockResolvedValue([{
        id: "rule-1", productId: "product-1", mode: "FIXED_PRICE", fixedPrice: new Prisma.Decimal(80),
        minQuantity: new Prisma.Decimal(1), createdAt: new Date(0), tiers: [],
      }]) },
    };
    return { prisma, service: new PriceListsService(prisma as any, new PricingEngineService()) };
  }
  function input(role: Role = Role.ADMIN, flag?: boolean, price = 70) {
    return { companyId: "company-1", customerId: "customer-1", user: {
      id: "user-1", companyId: "company-1", role,
    } as any, lines: [{ index: 0, productId: "product-1", quantity: 2, unitPrice: price, manualUnitPriceOverride: flag }] };
  }
  it.each([undefined, false])("keeps strict list equality for flag %s", async flag => {
    await expect(fixture().service.resolveDocumentPricing(input(Role.ADMIN, flag))).rejects.toThrow(BadRequestException);
    const result = await fixture().service.resolveDocumentPricing(input(Role.ADMIN, flag, 80));
    expect(result.lines.get(0)?.unitPrice.toString()).toBe("80");
    expect(result.lines.get(0)?.snapshot).not.toHaveProperty("manualUnitPriceOverride");
  });
  it.each(["admin", "grant", "verified-scope"])("preserves manual 70 vs list 80 for %s", async mode => {
    const request = input(mode === "admin" ? Role.ADMIN : Role.CAJERO, true);
    if (mode === "grant") request.user.userPermissions = { applyDiscounts: true };
    if (mode === "verified-scope") request.user.authorizedPermissions = ["applyDiscounts"];
    const { service, prisma } = fixture();
    const result = await service.resolveDocumentPricing(request);
    expect(result.lines.get(0)?.unitPrice.toString()).toBe("70");
    expect(result.lines.get(0)?.originalUnitPrice.toString()).toBe("100");
    expect(result.lines.get(0)?.snapshot).toMatchObject({ manualUnitPriceOverride: true, resolvedListUnitPrice: "80" });
    expect(prisma.product.findMany).toHaveBeenCalledWith(expect.objectContaining({ where: { companyId: "company-1", id: { in: ["product-1"] } } }));
  });
  it("normalizes raised price original reference", async () => {
    const result = await fixture().service.resolveDocumentPricing(input(Role.ADMIN, true, 120));
    expect(result.lines.get(0)?.originalUnitPrice.toString()).toBe("120");
  });
  it("requires a distinct list-selection scope alongside the discount scope", async () => {
    const request = { ...input(Role.CAJERO, true), requestedPriceListId: "list-2", requestedPriceListManualOverride: true };
    request.user.authorizedPermissions = ["applyDiscounts"];
    request.user.adminAuthorized = true;
    await expect(fixture().service.resolveDocumentPricing(request)).rejects.toThrow(ForbiddenException);
    request.user.authorizedPermissions = ["applyDiscounts", "selectManualPriceList"];
    const { service, prisma } = fixture();
    const result = await service.resolveDocumentPricing(request);
    expect(result.lines.get(0)?.unitPrice.toString()).toBe("70");
    expect(prisma.priceList.findFirst).toHaveBeenCalledWith(expect.objectContaining({
      where: { id: "list-2", companyId: "company-1", active: true },
    }));
  });
  it.each([
    {}, { adminAuthorized: true }, { userPermissions: { selectManualPriceList: true, managePriceLists: true } },
    { authorizedPermissions: ["selectManualPriceList"] }, { userPermissions: { applyDiscounts: false } },
  ])("rejects unrelated authority %j", async authority => {
    const request = input(Role.ASISTENTE, true);
    Object.assign(request.user, authority);
    await expect(fixture().service.resolveDocumentPricing(request)).rejects.toThrow(ForbiddenException);
  });
  it("rejects another tenant's client", async () => {
    const { service, prisma } = fixture();
    prisma.client.findFirst.mockResolvedValue(null);
    await expect(service.resolveDocumentPricing(input(Role.ADMIN, true))).rejects.toThrow(BadRequestException);
    expect(prisma.client.findFirst).toHaveBeenCalledWith(expect.objectContaining({ where: { id: "customer-1", companyId: "company-1", isDeleted: false } }));
  });
  it.each([CreateSaleItemDto, CreateCotizacionItemDto])("does not coerce boolean strings in DTO %p", async dto => {
    for (const flag of ["true", "false", 1, {}, []]) {
      const value = plainToInstance(dto as any, { manualUnitPriceOverride: flag });
      expect((await validate(value as object)).some(error => error.property === "manualUnitPriceOverride")).toBe(true);
    }
  });
});
