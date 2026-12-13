import type { EcfFiscalDocument, EcfTaxCategory } from "./ecf-fiscal-document";
import { dec, money } from "./ecf-money";

/** Reconcile frozen tax per rate. Documents without evidence keep the legacy global cent limit. */
export function declaredEcfTaxes(document: EcfFiscalDocument) {
  const groups = ([['ITBIS_18', '0.18'], ['ITBIS_16', '0.16'], ['ITBIS_0', '0']] as const).map(([category, rate]) => {
    const base = document.lines.filter(line => line.taxCategory === category).reduce((sum, line) =>
      sum.plus(money(dec(line.quantity).mul(line.unitPrice).minus(line.discountAmount ?? 0))), dec(0));
    const exactTax = base.mul(rate);
    return { category, base, exactTax, tax: money(exactTax) };
  });
  const hasEvidence = document.lines.some(line => line.taxAmount !== undefined);
  if (hasEvidence) {
    if (document.lines.some(line => line.taxAmount === undefined)) throw new Error('ECF_SALE_TOTALS_MISMATCH');
    for (const line of document.lines) {
      const tax = dec(line.taxAmount!);
      if (!tax.isFinite() || tax.lt(0) || !tax.eq(money(tax)) ||
        (['ITBIS_0', 'EXEMPT', 'NON_BILLABLE'].includes(line.taxCategory) && !tax.isZero())) {
        throw new Error('ECF_SALE_TOTALS_MISMATCH');
      }
    }
    for (const group of groups) {
      const frozen = document.lines.filter(line => line.taxCategory === group.category)
        .reduce((sum, line) => sum.plus(line.taxAmount!), dec(0));
      if (frozen.minus(group.tax).abs().gt('0.01')) throw new Error('ECF_SALE_TOTALS_MISMATCH');
      group.tax = frozen;
    }
    const declared = dec(document.totals.itbisAmount);
    if (!declared.isFinite() || !declared.eq(groups.reduce((sum, group) => sum.plus(group.tax), dec(0)))) {
      throw new Error('ECF_SALE_TOTALS_MISMATCH');
    }
    return new Map<EcfTaxCategory, (typeof groups)[number]>(groups.map(group => [group.category, group]));
  }
  const difference = money(document.totals.itbisAmount).minus(groups.reduce((sum, group) => sum.plus(group.tax), dec(0)));
  if (difference.abs().gt('0.01')) throw new Error('ECF_SALE_TOTALS_MISMATCH');
  if (!difference.isZero()) {
    const candidates = groups.filter(group => group.category !== 'ITBIS_0' && group.base.gt(0) && group.tax.plus(difference).gte(0))
      .sort((a, b) => {
        const left = a.exactTax.minus(a.tax), right = b.exactTax.minus(b.tax);
        return difference.gt(0) ? right.comparedTo(left) : left.comparedTo(right);
      });
    if (!candidates.length) throw new Error('ECF_SALE_TOTALS_MISMATCH');
    candidates[0].tax = candidates[0].tax.plus(difference);
  }
  return new Map<EcfTaxCategory, (typeof groups)[number]>(groups.map(group => [group.category, group]));
}
