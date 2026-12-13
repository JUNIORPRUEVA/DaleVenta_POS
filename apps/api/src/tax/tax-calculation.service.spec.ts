import { BadRequestException } from "@nestjs/common";
import { TaxCalculationService } from "./tax-calculation.service";

describe("TaxCalculationService", () => {
  it("uses exact included-tax remainders and original index when two fractions are equal", () => {
    const result = new TaxCalculationService().calculate({ taxEnabled: true, defaultTaxRate: .16,
      defaultPriceMode: "TAX_INCLUDED", lines: [209.85, 115.89].map(unitPrice => ({
        description: "Synthetic included tie", quantity: 1, unitPrice,
      })) });
    expect(result.lines.map(line => line.taxableBase.toFixed(2))).toEqual(["180.90", "99.91"]);
    expect(result.lines.map(line => line.taxAmount.toFixed(2))).toEqual(["28.95", "15.98"]);
    expect(result.total.toFixed(2)).toBe("325.74");
  });
  it("breaks mathematically equal global discount remainders by original index", () => {
    const result = new TaxCalculationService().calculate({ taxEnabled: true, defaultTaxRate: .18,
      defaultPriceMode: "TAX_ADDED", globalDiscountAmount: .06,
      lines: [.01, .04, .14, .50].map((unitPrice, index) => ({ description: `Tie ${index}`, quantity: 1, unitPrice,
        priceMode: index === 3 ? "NO_TAX" as const : "TAX_ADDED" as const })) });
    expect(result.lines.map(line => line.discountAmount.toFixed(2))).toEqual(["0.00", "0.01", "0.01", "0.04"]);
  });
  it("keeps the mixed discounted quotation PDF example consistent with aggregate added tax", () => {
    const result = new TaxCalculationService().calculate({
      taxEnabled: true, defaultTaxRate: .18, defaultPriceMode: "TAX_ADDED", globalDiscountAmount: 344,
      lines: [
        { quantity: 1, unitPrice: 2400, taxTreatment: "EXEMPT", priceMode: "NO_TAX" },
        { quantity: 1, unitPrice: 800, priceMode: "TAX_ADDED" },
        { quantity: 1, unitPrice: 1000, priceMode: "TAX_ADDED" },
      ],
    });
    expect(result.taxableBase.toFixed(2)).toBe("1652.57");
    expect(result.exemptAmount.toFixed(2)).toBe("2203.43");
    expect(result.taxAmount.toFixed(2)).toBe("297.46");
    expect(result.total.toFixed(2)).toBe("4153.46");
  });

  const service = new TaxCalculationService();
  const n = (value: { toFixed(scale?: number): string }) => value.toFixed(2);

  it.each([
    { price: 0.03, tax: "0.03", total: "0.21" },
    { price: 0.02, tax: "0.02", total: "0.14" },
  ])("rounds added ITBIS on the rate total and allocates cents ($price)", ({ price, tax, total }) => {
    const input = { taxEnabled: true, defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_ADDED" as const,
      lines: Array.from({ length: 6 }, (_, i) => ({ description: `Synthetic ${i}`, quantity: 1, unitPrice: price })),
    };
    const result = service.calculate(input);
    expect(n(result.taxAmount)).toBe(tax);
    expect(n(result.total)).toBe(total);
    expect(result.lines.map(line => n(line.taxAmount)))
      .toEqual(service.calculate(input).lines.map(line => n(line.taxAmount)));
    for (const line of result.lines) {
      expect(line.taxAmount.gte(0)).toBe(true);
      expect(n(line.taxableBase.plus(line.taxAmount))).toBe(n(line.lineTotal));
    }
  });

  it.each(["TAX_INCLUDED", "TAX_ADDED", "NO_TAX"] as const)(
    "preserves every discount cent across nine lines (%s)", (mode) => {
      const result = service.calculate({ taxEnabled: mode !== "NO_TAX",
        defaultTaxRate: 0.18, defaultPriceMode: mode, globalDiscountAmount: 2250,
        lines: [3500, 1500, 7500, 2500, 4900, 900, 250, 500, 2700]
          .map(unitPrice => ({ description: "Synthetic", quantity: 1, unitPrice })),
      });
      expect(n(result.discountAmount)).toBe("2250.00");
      expect(n(result.subtotal)).toBe("24250.00");
      expect(n(result.total)).toBe(mode === "TAX_ADDED" ? "25960.00" : "22000.00");
      for (const line of result.lines) {
        expect(n(line.taxableBase.plus(line.taxAmount).plus(line.exemptAmount)))
          .toBe(n(line.lineTotal));
        expect(line.discountAmount.gte(0)).toBe(true);
        expect(line.discountAmount.lte(line.grossAmount)).toBe(true);
      }
    },
  );

  it("allocates the last cent deterministically across mixed tax and exempt lines", () => {
    const input = { taxEnabled: true, defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_INCLUDED" as const, globalDiscountAmount: 0.02,
      lines: [
        { description: "18%", quantity: 0.5, unitPrice: 2, discountAmount: 0.01 },
        { description: "16%", quantity: 1, unitPrice: 1, taxRate: 0.16 },
        { description: "Exempt", quantity: 1, unitPrice: 1, taxTreatment: "EXEMPT" as const },
      ] };
    const result = service.calculate(input);
    expect(n(result.discountAmount)).toBe("0.03");
    expect(n(result.total)).toBe("2.97");
    expect(result.lines.map(line => n(line.discountAmount)))
      .toEqual(service.calculate(input).lines.map(line => n(line.discountAmount)));
    expect(n(service.calculate({ ...input, globalDiscountAmount: 10 }).total)).toBe("0.00");
  });

  it("case 1 - keeps totals unchanged when taxes are disabled", () => {
    const result = service.calculate({
      taxEnabled: false,
      lines: [{ description: "Producto", quantity: 1, unitPrice: 100 }],
    });

    expect(n(result.total)).toBe("100.00");
    expect(n(result.taxAmount)).toBe("0.00");
    expect(n(result.taxableBase)).toBe("0.00");
    expect(n(result.exemptAmount)).toBe("100.00");
  });

  it("case 2 - calculates added ITBIS", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_ADDED",
      lines: [{ description: "Producto", quantity: 1, unitPrice: 100 }],
    });

    expect(n(result.taxableBase)).toBe("100.00");
    expect(n(result.taxAmount)).toBe("18.00");
    expect(n(result.total)).toBe("118.00");
  });

  it("case 3 - extracts included ITBIS", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_INCLUDED",
      lines: [{ description: "Producto", quantity: 1, unitPrice: 118 }],
    });

    expect(n(result.taxableBase)).toBe("100.00");
    expect(n(result.taxAmount)).toBe("18.00");
    expect(n(result.total)).toBe("118.00");
  });

  it("case 4 - supports exempt products", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_INCLUDED",
      lines: [
        {
          description: "Exento",
          quantity: 1,
          unitPrice: 500,
          taxTreatment: "EXEMPT",
        },
      ],
    });

    expect(n(result.taxAmount)).toBe("0.00");
    expect(n(result.exemptAmount)).toBe("500.00");
    expect(n(result.total)).toBe("500.00");
  });

  it("case 5 - supports a mixed taxable and exempt invoice", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_INCLUDED",
      lines: [
        { description: "Gravado", quantity: 1, unitPrice: 1180 },
        {
          description: "Exento",
          quantity: 1,
          unitPrice: 500,
          taxTreatment: "EXEMPT",
        },
      ],
    });

    expect(n(result.taxableBase)).toBe("1000.00");
    expect(n(result.taxAmount)).toBe("180.00");
    expect(n(result.exemptAmount)).toBe("500.00");
    expect(n(result.total)).toBe("1680.00");
  });

  it("regression lock - included 18% keeps 1180 => base 1000 / tax 180 / total 1180", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_INCLUDED",
      lines: [{ description: "Included", quantity: 1, unitPrice: 1180 }],
    });

    expect(n(result.taxableBase)).toBe("1000.00");
    expect(n(result.taxAmount)).toBe("180.00");
    expect(n(result.total)).toBe("1180.00");
  });

  it("regression lock - added 18% keeps 1000 => base 1000 / tax 180 / total 1180", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_ADDED",
      lines: [{ description: "Added", quantity: 1, unitPrice: 1000 }],
    });

    expect(n(result.taxableBase)).toBe("1000.00");
    expect(n(result.taxAmount)).toBe("180.00");
    expect(n(result.total)).toBe("1180.00");
  });

  it("regression lock - exempt keeps 500 => tax 0 / total 500", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_INCLUDED",
      lines: [
        {
          description: "Exempt",
          quantity: 1,
          unitPrice: 500,
          taxTreatment: "EXEMPT",
        },
      ],
    });

    expect(n(result.taxableBase)).toBe("0.00");
    expect(n(result.taxAmount)).toBe("0.00");
    expect(n(result.exemptAmount)).toBe("500.00");
    expect(n(result.total)).toBe("500.00");
  });

  it("regression lock - mixed keeps 1180 included + 500 exempt => total 1680", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_INCLUDED",
      lines: [
        { description: "Included", quantity: 1, unitPrice: 1180 },
        {
          description: "Exempt",
          quantity: 1,
          unitPrice: 500,
          taxTreatment: "EXEMPT",
        },
      ],
    });

    expect(n(result.taxableBase)).toBe("1000.00");
    expect(n(result.taxAmount)).toBe("180.00");
    expect(n(result.exemptAmount)).toBe("500.00");
    expect(n(result.total)).toBe("1680.00");
  });

  it("multi-company fixture - A no tax, B included and C added stay isolated by settings input", () => {
    const companyA = service.calculate({
      taxEnabled: false,
      lines: [{ description: "A", quantity: 1, unitPrice: 1180 }],
    });
    const companyB = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_INCLUDED",
      lines: [{ description: "B", quantity: 1, unitPrice: 1180 }],
    });
    const companyC = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_ADDED",
      lines: [{ description: "C", quantity: 1, unitPrice: 1000 }],
    });

    expect(n(companyA.total)).toBe("1180.00");
    expect(n(companyA.taxAmount)).toBe("0.00");
    expect(n(companyA.exemptAmount)).toBe("1180.00");
    expect(n(companyB.taxableBase)).toBe("1000.00");
    expect(n(companyB.taxAmount)).toBe("180.00");
    expect(n(companyB.total)).toBe("1180.00");
    expect(n(companyC.taxableBase)).toBe("1000.00");
    expect(n(companyC.taxAmount)).toBe("180.00");
    expect(n(companyC.total)).toBe("1180.00");
  });

  it("case 6 - handles quantity greater than 1", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_ADDED",
      lines: [{ description: "Producto", quantity: 2, unitPrice: 100 }],
    });

    expect(n(result.taxableBase)).toBe("200.00");
    expect(n(result.taxAmount)).toBe("36.00");
    expect(n(result.total)).toBe("236.00");
  });

  it("case 7 - applies discounts before taxes", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_ADDED",
      lines: [
        {
          description: "Producto",
          quantity: 1,
          unitPrice: 100,
          discountAmount: 10,
        },
      ],
    });

    expect(n(result.taxableBase)).toBe("90.00");
    expect(n(result.taxAmount)).toBe("16.20");
    expect(n(result.total)).toBe("106.20");
  });

  it("case 8 - applies discounts with included ITBIS", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_INCLUDED",
      lines: [
        {
          description: "Producto",
          quantity: 1,
          unitPrice: 118,
          discountAmount: 18,
        },
      ],
    });

    expect(n(result.taxableBase)).toBe("84.75");
    expect(n(result.taxAmount)).toBe("15.25");
    expect(n(result.total)).toBe("100.00");
  });

  it("case 9 - applies discounts with added ITBIS", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_ADDED",
      lines: [
        {
          description: "Producto",
          quantity: 1,
          unitPrice: 118,
          discountAmount: 18,
        },
      ],
    });

    expect(n(result.taxableBase)).toBe("100.00");
    expect(n(result.taxAmount)).toBe("18.00");
    expect(n(result.total)).toBe("118.00");
  });

  it("prorates global discounts after line discounts and recalculates taxable tax", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_ADDED",
      globalDiscountAmount: 200,
      lines: [
        {
          description: "Exento",
          quantity: 1,
          unitPrice: 900,
          taxTreatment: "EXEMPT",
          priceMode: "NO_TAX",
        },
        {
          description: "Gravado",
          quantity: 1,
          unitPrice: 2500,
          taxTreatment: "TAXABLE",
          taxRate: 0.18,
          priceMode: "TAX_ADDED",
        },
      ],
    });

    expect(n(result.subtotal)).toBe("3400.00");
    expect(n(result.discountAmount)).toBe("200.00");
    expect(n(result.lines[0].discountAmount)).toBe("52.94");
    expect(n(result.lines[0].taxAmount)).toBe("0.00");
    expect(n(result.lines[1].discountAmount)).toBe("147.06");
    expect(n(result.taxableBase)).toBe("2352.94");
    expect(n(result.taxAmount)).toBe("423.53");
    expect(n(result.exemptAmount)).toBe("847.06");
    expect(n(result.total)).toBe("3623.53");
  });

  it("prorates percentage-derived global discount over net lines after line discounts", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_ADDED",
      globalDiscountAmount: 306,
      lines: [
        {
          description: "Exento",
          quantity: 1,
          unitPrice: 900,
          discountAmount: 90,
          taxTreatment: "EXEMPT",
          priceMode: "NO_TAX",
        },
        {
          description: "Gravado",
          quantity: 1,
          unitPrice: 2500,
          discountAmount: 250,
          taxTreatment: "TAXABLE",
          taxRate: 0.18,
          priceMode: "TAX_ADDED",
        },
      ],
    });

    expect(n(result.subtotal)).toBe("3400.00");
    expect(n(result.discountAmount)).toBe("646.00");
    expect(n(result.lines[0].discountAmount)).toBe("171.00");
    expect(n(result.lines[1].discountAmount)).toBe("475.00");
    expect(n(result.exemptAmount)).toBe("729.00");
    expect(n(result.taxableBase)).toBe("2025.00");
    expect(n(result.taxAmount)).toBe("364.50");
    expect(n(result.total)).toBe("3118.50");
  });

  it("case 10 - handles complex rounding for RD$99.99", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_INCLUDED",
      lines: [{ description: "Producto", quantity: 1, unitPrice: 99.99 }],
    });

    expect(n(result.taxableBase)).toBe("84.74");
    expect(n(result.taxAmount)).toBe("15.25");
    expect(n(result.total)).toBe("99.99");
  });

  it("case 11 - keeps cent totals consistent across several products", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_INCLUDED",
      lines: [
        { description: "A", quantity: 1, unitPrice: 99.99 },
        { description: "B", quantity: 1, unitPrice: 33.33 },
        { description: "C", quantity: 1, unitPrice: 12.34 },
      ],
    });

    expect(n(result.total)).toBe("145.66");
    expect(n(result.taxableBase.plus(result.taxAmount))).toBe("145.66");
    expect(
      n(result.lines.reduce((sum, line) => sum.plus(line.lineTotal), result.total.minus(result.total))),
    ).toBe("145.66");
  });

  it("case 12 - rejects B01 without fiscal customer data", () => {
    expect(() =>
      service.validateFiscalCustomer({
        voucherType: "B01",
        customerTaxId: "",
        customerBusinessName: "CANATECH SRL",
      }),
    ).toThrow(BadRequestException);
  });

  it("case 13 - rejects duplicated NCF for the same company", () => {
    const used = new Set(["company-a:B0100000014"]);

    expect(() =>
      service.assertNcfNotDuplicated(used, "company-a", "B0100000014"),
    ).toThrow(BadRequestException);
  });

  it("case 14 - allows same NCF in a different company scope", () => {
    const used = new Set(["company-a:B0100000014"]);

    expect(service.assertNcfNotDuplicated(used, "company-b", "B0100000014")).toBe(
      "company-b:B0100000014",
    );
  });

  it("case 16 - matches FULLTECH/CANATECH included ITBIS regression", () => {
    const result = service.calculate({
      taxEnabled: true,
      defaultTaxRate: 0.18,
      defaultPriceMode: "TAX_INCLUDED",
      lines: [
        { description: "FOTOCELDA PARA MOTOR", quantity: 1, unitPrice: 1200 },
        { description: "MOTOR WIFI 800KG", quantity: 1, unitPrice: 13000 },
        { description: "SERVICIO EXTRA", quantity: 1, unitPrice: 4000 },
        { description: "SERVICIO REEMPLAZO", quantity: 1, unitPrice: 6000 },
        { description: "LAMPARA PARA MOTOR", quantity: 1, unitPrice: 1500 },
      ],
    });

    expect(n(result.taxableBase)).toBe("21779.66");
    expect(n(result.taxAmount)).toBe("3920.34");
    expect(n(result.total)).toBe("25700.00");
    expect(n(result.taxableBase.plus(result.taxAmount))).toBe("25700.00");
    expect(result.lines.some((line) => !line.roundingAdjustment.eq(0))).toBe(true);
  });
});
