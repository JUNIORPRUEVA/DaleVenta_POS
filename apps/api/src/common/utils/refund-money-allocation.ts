import { Prisma } from "@prisma/client";

type Amount = Prisma.Decimal.Value;
export type RefundMoneySource = {
  id: string; qty: Amount; subtotalSold: Amount; taxAmount: Amount; taxRate: Amount;
  taxExempt: boolean; subtotalCost: Amount; grossAmount: Amount; lineDiscountAmount: Amount;
};
export type RefundMoneyPrevious = Pick<RefundMoneySource,
  "qty" | "subtotalSold" | "taxAmount" | "subtotalCost" | "grossAmount" | "lineDiscountAmount">;
export class RefundMoneyAllocationError extends Error {
  constructor() { super("RETURN_FINANCIAL_TOTALS_REVIEW"); this.name = "RefundMoneyAllocationError"; }
}
const d = (v: Amount) => new Prisma.Decimal(v);
const m = (v: Amount) => d(v).toDecimalPlaces(2, Prisma.Decimal.ROUND_HALF_UP);
const zero = () => d(0);
const key = (row: RefundMoneySource) => row.taxExempt ? "EXEMPT" : d(row.taxRate).toString();
const empty = (): RefundMoneyPrevious => ({ qty: 0, subtotalSold: 0, taxAmount: 0,
  subtotalCost: 0, grossAmount: 0, lineDiscountAmount: 0 });

/** Positive refund amounts. Caller holds the original sale lock and scopes its ledger. */
export function allocateRefundMoney(input: {
  originals: RefundMoneySource[];
  previous?: Map<string, RefundMoneyPrevious>;
  requested: Array<{ saleItemId: string; qty: Amount }>;
}) {
  const previous = input.previous ?? new Map<string, RefundMoneyPrevious>();
  const sources = new Map(input.originals.map(row => [row.id, row]));
  const result = new Map<string, { total: Prisma.Decimal; tax: Prisma.Decimal; base: Prisma.Decimal;
    exempt: Prisma.Decimal; cost: Prisma.Decimal; gross: Prisma.Decimal; discount: Prisma.Decimal }>();
  for (const request of input.requested) {
    const source = sources.get(request.saleItemId), prior = previous.get(request.saleItemId) ?? empty();
    if (!source || result.has(request.saleItemId) || d(source.qty).lte(0) || d(request.qty).lte(0) ||
        d(prior.qty).plus(request.qty).gt(source.qty)) throw new RefundMoneyAllocationError();
    const cumulative = d(prior.qty).plus(request.qty);
    const part = (field: "subtotalSold" | "subtotalCost" | "grossAmount" | "lineDiscountAmount" | "taxAmount") => {
      const amount = m(d(source[field]).mul(cumulative).div(source.qty)).minus(prior[field]);
      if (amount.lt(0)) throw new RefundMoneyAllocationError();
      return amount;
    };
    const total = part("subtotalSold");
    const desiredTax = m(d(source.taxAmount).mul(cumulative).div(source.qty)).minus(prior.taxAmount);
    result.set(source.id, { total, tax: Prisma.Decimal.min(total, Prisma.Decimal.max(0, desiredTax)), base: zero(), exempt: zero(),
      cost: part("subtotalCost"), gross: part("grossAmount"), discount: part("lineDiscountAmount") });
  }
  const groups = new Map<string, RefundMoneySource[]>();
  for (const source of input.originals) {
    const rows = groups.get(key(source)) ?? []; rows.push(source); groups.set(key(source), rows);
  }
  for (const [category, originals] of groups) {
    const rows = originals.filter(row => result.has(row.id)).sort((a, b) => a.id.localeCompare(b.id));
    if (!rows.length) continue;
    const originalTotal = originals.reduce((s, row) => s.plus(row.subtotalSold), zero());
    const originalTax = originals.reduce((s, row) => s.plus(row.taxAmount), zero());
    const priorTotal = originals.reduce((s, row) => s.plus(previous.get(row.id)?.subtotalSold ?? 0), zero());
    const priorTax = originals.reduce((s, row) => s.plus(previous.get(row.id)?.taxAmount ?? 0), zero());
    const total = rows.reduce((s, row) => s.plus(result.get(row.id)!.total), zero());
    const remainingTotal = originalTotal.minus(priorTotal).minus(total);
    const availableTax = originalTax.minus(priorTax);
    const rate = category === "EXEMPT" ? zero() : d(category);
    if (remainingTotal.lt(0) || availableTax.lt(0) || rate.lt(0) || rate.gt(1)) throw new RefundMoneyAllocationError();
    const coherent = (gross: Prisma.Decimal, tax: Prisma.Decimal) => tax.gte(0) && tax.lte(gross) &&
      (gross.isZero() ? tax.isZero() : tax.minus(m(gross.minus(tax).mul(rate))).abs().lte("0.01"));
    const ideal = originalTotal.isZero() ? zero() :
      m(originalTax.mul(priorTotal.plus(total)).div(originalTotal)).minus(priorTax);
    const canonical = total.minus(m(total.div(d(1).plus(rate))));
    const candidates = [ideal, canonical, ...[-2, -1, 1, 2].map(c => ideal.plus(d(c).div(100))),
      ...[-2, -1, 1, 2].map(c => canonical.plus(d(c).div(100)))];
    const tax = candidates.find(value => coherent(total, value) && coherent(remainingTotal, availableTax.minus(value)));
    if (!tax) throw new RefundMoneyAllocationError();
    let difference = tax.minus(rows.reduce((s, row) => s.plus(result.get(row.id)!.tax), zero()));
    for (const source of rows) {
      const amount = result.get(source.id)!;
      const capacity = difference.gt(0) ? amount.total.minus(amount.tax) : amount.tax;
      const change = Prisma.Decimal.min(difference.abs(), capacity).mul(difference.lt(0) ? -1 : 1);
      amount.tax = amount.tax.plus(change); difference = difference.minus(change);
    }
    if (!difference.isZero()) throw new RefundMoneyAllocationError();
    for (const source of rows) {
      const amount = result.get(source.id)!;
      if (source.taxExempt) amount.exempt = amount.total.minus(amount.tax);
      else amount.base = amount.total.minus(amount.tax);
    }
  }
  return result;
}
