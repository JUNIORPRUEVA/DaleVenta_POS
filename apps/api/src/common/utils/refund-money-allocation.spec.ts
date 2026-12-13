import { Prisma } from "@prisma/client";
import { TaxCalculationService } from "../../tax/tax-calculation.service";
import { allocateRefundMoney, RefundMoneyAllocationError, type RefundMoneyPrevious, type RefundMoneySource } from "./refund-money-allocation";

const d = (v: Prisma.Decimal.Value) => new Prisma.Decimal(v);
const source = (over: Partial<RefundMoneySource> = {}): RefundMoneySource => ({ id: "synthetic", qty: 3,
  subtotalSold: "346.84", taxAmount: "47.84", taxRate: ".16", taxExempt: false,
  subtotalCost: "12.30", grossAmount: 300, lineDiscountAmount: 1, ...over });
function accumulate(previous: Map<string, RefundMoneyPrevious>, id: string, qty: Prisma.Decimal.Value,
  amount: ReturnType<typeof allocateRefundMoney> extends Map<string, infer T> ? T : never) {
  const old = previous.get(id);
  previous.set(id, { qty: d(old?.qty ?? 0).plus(qty), subtotalSold: d(old?.subtotalSold ?? 0).plus(amount.total),
    taxAmount: d(old?.taxAmount ?? 0).plus(amount.tax), subtotalCost: d(old?.subtotalCost ?? 0).plus(amount.cost),
    grossAmount: d(old?.grossAmount ?? 0).plus(amount.gross), lineDiscountAmount: d(old?.lineDiscountAmount ?? 0).plus(amount.discount) });
}

describe("cumulative refund money allocation", () => {
  it("closes 346.84 exactly after three returns, preserving tax, cost and discounts", () => {
    const original = source(), previous = new Map<string, RefundMoneyPrevious>();
    const totals: string[] = [], taxes: string[] = [];
    for (let n = 0; n < 3; n++) {
      const amount = allocateRefundMoney({ originals: [original], previous, requested: [{ saleItemId: original.id, qty: 1 }] }).get(original.id)!;
      totals.push(amount.total.toFixed(2)); taxes.push(amount.tax.toFixed(2));
      expect(amount.base.plus(amount.exempt).plus(amount.tax).eq(amount.total)).toBe(true);
      accumulate(previous, original.id, 1, amount);
    }
    expect(totals).toEqual(["115.61", "115.62", "115.61"]);
    expect(taxes).toEqual(["15.95", "15.94", "15.95"]);
    const sum = previous.get(original.id)!;
    expect(d(sum.subtotalSold).toFixed(2)).toBe("346.84");
    expect(d(sum.taxAmount).toFixed(2)).toBe("47.84");
    expect(d(sum.subtotalCost).toFixed(2)).toBe("12.30");
    expect(d(sum.lineDiscountAmount).toFixed(2)).toBe("1.00");
    expect(() => allocateRefundMoney({ originals: [original], previous, requested: [{ saleItemId: original.id, qty: 1 }] })).toThrow(RefundMoneyAllocationError);
  });

  it("keeps a fully discounted line at zero next to the paid return", () => {
    const free = source({ id: "free", qty: 2, subtotalSold: 0, taxAmount: 0, taxRate: ".18", grossAmount: ".58", lineDiscountAmount: ".58", subtotalCost: 0 });
    const paid = source({ id: "paid", qty: 1, subtotalSold: 100, taxAmount: "15.25", taxRate: ".18", grossAmount: 100, lineDiscountAmount: 0 });
    const parts = allocateRefundMoney({ originals: [free, paid], requested: [{ saleItemId: free.id, qty: 1 }, { saleItemId: paid.id, qty: 1 }] });
    expect(parts.get("free")!.base.toFixed(2)).toBe("0.00");
    expect(parts.get("paid")!.total.toFixed(2)).toBe("100.00");
  });

  it("rejects invalid remaining tax without mutating its source or ledger", () => {
    const original = source(), previous = new Map<string, RefundMoneyPrevious>([[original.id, {
      qty: 1, subtotalSold: "115.61", taxAmount: 99, subtotalCost: "4.10", grossAmount: 100, lineDiscountAmount: ".33" }]]);
    const before = JSON.stringify([...previous]);
    expect(() => allocateRefundMoney({ originals: [original], previous, requested: [{ saleItemId: original.id, qty: 1 }] })).toThrow(RefundMoneyAllocationError);
    expect(JSON.stringify([...previous])).toBe(before);
  });

  it("closes repeated fractional-value returns in both tax modes and rates", () => {
    let count = 0;
    for (const quantity of [3, 5, 7]) for (const unitPrice of [.01, .03, .29, .99, 1, 33.33, 100])
      for (const rate of [.16, .18]) for (const mode of ["TAX_INCLUDED", "TAX_ADDED"] as const) for (const discount of [0, .01, 1]) {
        const calc = new TaxCalculationService().calculate({ taxEnabled: true, defaultTaxRate: rate, defaultPriceMode: mode,
          globalDiscountAmount: discount, lines: [{ description: "Synthetic repeated return", quantity, unitPrice }] });
        const original = source({ qty: quantity, subtotalSold: calc.total, taxAmount: calc.taxAmount, taxRate: rate,
          grossAmount: calc.lines[0].grossAmount, lineDiscountAmount: 0 });
        const previous = new Map<string, RefundMoneyPrevious>();
        for (let n = 0; n < quantity; n++) {
          const amount = allocateRefundMoney({ originals: [original], previous, requested: [{ saleItemId: original.id, qty: 1 }] }).get(original.id)!;
          expect(amount.total.gte(0) && amount.base.gte(0) && amount.tax.gte(0)).toBe(true);
          expect(amount.base.plus(amount.tax).eq(amount.total)).toBe(true);
          accumulate(previous, original.id, 1, amount);
        }
        expect(d(previous.get(original.id)!.subtotalSold).eq(calc.total)).toBe(true);
        expect(d(previous.get(original.id)!.taxAmount).eq(calc.taxAmount)).toBe(true); count++;
      }
    expect(count).toBe(252);
  });

  it("closes mixed-rate batches in any line order without losing a cent", () => {
    for (const price of [.01, .29, .99, 33.33, 100]) for (const discount of [0, .01, 1]) {
      const calc = new TaxCalculationService().calculate({ taxEnabled: true, defaultTaxRate: .18,
        defaultPriceMode: "TAX_INCLUDED", globalDiscountAmount: discount, lines: [
          { description: "Rate18", quantity: 3, unitPrice: price },
          { description: "Rate16", quantity: 5, unitPrice: price, taxRate: .16, priceMode: "TAX_ADDED" },
          { description: "Exempt", quantity: 2, unitPrice: price, taxTreatment: "EXEMPT" },
        ] });
      const originals = calc.lines.map((line, i) => source({ id: String(i), qty: line.quantity,
        subtotalSold: line.lineTotal, taxAmount: line.taxAmount, taxRate: line.taxRate, taxExempt: line.taxExempt,
        grossAmount: line.grossAmount, lineDiscountAmount: 0 }));
      const previous = new Map<string, RefundMoneyPrevious>();
      for (let n = 0; n < 5; n++) {
        const requested = originals.filter(row => d(previous.get(row.id)?.qty ?? 0).lt(row.qty))
          .map(row => ({ saleItemId: row.id, qty: 1 })).reverse();
        const amounts = allocateRefundMoney({ originals, previous, requested });
        for (const request of requested) {
          const amount = amounts.get(request.saleItemId)!;
          expect(amount.base.plus(amount.exempt).plus(amount.tax).eq(amount.total)).toBe(true);
          accumulate(previous, request.saleItemId, 1, amount);
        }
      }
      const total = [...previous.values()].reduce((sum, row) => sum.plus(row.subtotalSold), d(0));
      const tax = [...previous.values()].reduce((sum, row) => sum.plus(row.taxAmount), d(0));
      expect(total.eq(calc.total)).toBe(true); expect(tax.eq(calc.taxAmount)).toBe(true);
      for (const row of originals) expect(d(previous.get(row.id)!.subtotalSold).eq(row.subtotalSold)).toBe(true);
    }
  });
});
