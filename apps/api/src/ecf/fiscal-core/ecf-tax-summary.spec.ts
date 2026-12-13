import type { EcfFiscalDocument } from "./ecf-fiscal-document";
import { validE31WithItbis } from "./ecf-fixtures";
import { declaredEcfTaxes } from "./ecf-tax-summary";
import { EcfDocumentValidationError, validateEcfDocument } from "./ecf-validator";
import { mapEcfToAlanubeDom } from "./alanube-dom.mapper";
import { mapEcfToDosaDraft } from "../provider/dosa/dosa-ecf.mapper";

function mixed(): EcfFiscalDocument {
  const line = validE31WithItbis.lines[0];
  return { ...validE31WithItbis, lines: [
    { ...line, taxAmount: "17.99" },
    { ...line, lineNumber: 2, taxCategory: "ITBIS_16", taxRate: ".16", taxAmount: "15.99" },
  ], totals: { subtotal: "200", taxableBase: "200", exemptAmount: "0", discountAmount: "0",
    itbisAmount: "33.98", total: "233.98" } };
}

describe("frozen per-rate tax reconciliation", () => {
  it("preserves each frozen rate with one cent tolerance, and the exact header sum", () => {
    const doc = mixed(), before = JSON.stringify(doc);
    expect(validateEcfDocument(doc)).toEqual({ ok: true, errors: [] });
    const tax = declaredEcfTaxes(doc);
    expect(tax.get("ITBIS_18")!.tax.toFixed(2)).toBe("17.99");
    expect(tax.get("ITBIS_16")!.tax.toFixed(2)).toBe("15.99");
    expect(JSON.stringify(doc)).toBe(before);
  });

  it.each([
    ["incomplete", (d: EcfFiscalDocument) => { delete d.lines[0].taxAmount; }],
    ["negative", (d: EcfFiscalDocument) => { d.lines[0].taxAmount = "-0.01"; }],
    ["fractional cent", (d: EcfFiscalDocument) => { d.lines[0].taxAmount = "17.991"; }],
    ["not finite", (d: EcfFiscalDocument) => { d.lines[0].taxAmount = "NaN"; }],
    ["wrong header by one cent", (d: EcfFiscalDocument) => { d.totals.itbisAmount = "33.99"; }],
    ["over a cent in one rate even if another compensates", (d: EcfFiscalDocument) => {
      d.lines[0].taxAmount = "17.98"; d.lines[1].taxAmount = "16.00";
    }],
    ["tax on exempt", (d: EcfFiscalDocument) => {
      d.lines[1].taxCategory = "EXEMPT"; d.lines[1].taxRate = "0";
    }],
  ] as const)("rejects %s evidence in validation and both mappings", (_name, corrupt) => {
    const doc = mixed(); corrupt(doc);
    expect(() => declaredEcfTaxes(doc)).toThrow("ECF_SALE_TOTALS_MISMATCH");
    expect(validateEcfDocument(doc).ok).toBe(false);
    expect(() => mapEcfToAlanubeDom(doc)).toThrow(EcfDocumentValidationError);
    expect(mapEcfToDosaDraft(doc, { encf: "E310000000001", paymentType: 1 })).toMatchObject({ ok: false });
  });

  it("keeps the global cent limit for legacy documents without frozen evidence", () => {
    const doc = mixed(); doc.lines.forEach(line => { delete line.taxAmount; });
    expect(validateEcfDocument(doc).ok).toBe(false);
    expect(() => declaredEcfTaxes(doc)).toThrow();
    expect(validateEcfDocument(validE31WithItbis)).toEqual({ ok: true, errors: [] });
  });
});
