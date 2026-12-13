import { Prisma } from "@prisma/client";
import { TaxCalculationService, type TaxCalculationInput } from "../../tax/tax-calculation.service";
import { EcfSaleFiscalAdapter } from "./ecf-sale-fiscal.adapter";
import { mapSaleSnapshotToEcfDocument } from "./ecf-sale-adapter";
import { mapEcfToAlanubeDom } from "../fiscal-core/alanube-dom.mapper";
import { validateEcfDocument } from "../fiscal-core/ecf-validator";
import { EcfLineRepresentationError, representEcfLine } from "../fiscal-core/ecf-line-representation";
import { mapEcfToDosaDraft } from "../provider/dosa/dosa-ecf.mapper";
import { toDosaOutboundRequest } from "../provider/dosa/dosa-request.serializer";
import { assessDosaDocumentBarrier } from "../provider/dosa/dosa-emission.barrier";
import type { EcfFiscalDocument } from "../fiscal-core/ecf-fiscal-document";
import { buildCreditLines } from "../documents/ecf-credit-note.policy";

const D = (v: Prisma.Decimal.Value) => new Prisma.Decimal(v);
const user = { id: "synthetic-user", role: "ADMIN", companyId: "synthetic-company" };
const meta = { encf: "E310000000001", sequenceDueDate: "2027-12-31", paymentType: 1 as const, incomeType: 1 as const };

async function documentFor(input: TaxCalculationInput, type: "E31" | "E32" = "E31") {
  const c = new TaxCalculationService().calculate(input);
  const sale = {
    id: "synthetic-sale", companyId: user.companyId, isDeleted: false, cancelledAt: null, refundedSaleId: null,
    initialRequestSnapshot: { version: 1 },
    fiscalVoucherType: type, issuerNameSnapshot: "Synthetic seller", issuerTaxIdSnapshot: "123456789",
    issuerAddressSnapshot: "Synthetic address", fiscalCustomerName: "Synthetic buyer", fiscalCustomerTaxId: "987654321",
    saleDate: new Date("2026-12-12T12:00:00Z"), paymentMethod: "cash", paymentCashAmount: c.total,
    paymentTransferAmount: D(0), creditPaidAmount: D(0), totalSold: c.total, taxableBase: c.taxableBase,
    exemptAmount: c.exemptAmount, taxAmount: c.taxAmount, discountAmount: c.discountAmount,
    items: c.lines.map((l, index) => ({ id: `synthetic-${index}`, productNameSnapshot: l.description,
      qty: l.quantity, grossAmount: l.grossAmount, lineDiscountAmount: D(input.lines[index].discountAmount ?? 0),
      taxableBase: l.taxableBase, exemptAmount: l.exemptAmount, taxAmount: l.taxAmount, taxRate: l.taxRate,
      taxIncluded: l.taxIncluded, taxExempt: l.taxExempt, itemTypeSnapshot: "PRODUCT", unitCodeSnapshot: "UNIT" })),
  };
  const read = jest.fn(async (query: unknown) => { expect(query).toMatchObject({ where: { companyId: user.companyId } }); return sale; });
  const adapter = new EcfSaleFiscalAdapter({ sale: { findFirst: read } } as never);
  const result = await adapter.build(user, { saleId: sale.id, documentType: type });
  return { result, sale, c };
}

function verifyWire(doc: EcfFiscalDocument) {
  const metadata = { ...meta, encf: `${doc.type}0000000001`, creditNoteIndicator: 0 as const, modificationCode: 3 as const };
  expect(validateEcfDocument(doc)).toMatchObject({ ok: true });
  const before = JSON.stringify(doc);
  const alanube = mapEcfToAlanubeDom(doc, metadata);
  expect(alanube.schemaValidation).toMatchObject({ ok: true });
  for (const line of alanube.payload.itemDetails) {
    expect(D(line.quantityItem).mul(line.unitPriceItem).minus(line.discountAmount ?? 0).toFixed(2)).toBe(D(line.itemAmount).toFixed(2));
  }
  const mapped = mapEcfToDosaDraft(doc, metadata);
  expect(mapped.ok).toBe(true);
  if (!mapped.ok) throw Error(mapped.blockedReason);
  expect(assessDosaDocumentBarrier(mapped.draft.body, { documentType: doc.type, companyRnc: doc.sender.taxId }))
    .toEqual({ allowed: true, blockingReasons: [] });
  const wire = toDosaOutboundRequest(mapped.draft.body);
  const adjustments = wire.descuentosORecargos?.descuentoORecargo ?? [];
  expect(adjustments.every(a => a.tipoAjuste === "D" && a.tipoValor === "$" && [1, 2, 3, 4].includes(a.indicadorFacturacionDescuentooRecargo))).toBe(true);
  for (const line of wire.detallesItems.items) {
    expect(D(line.cantidadItem).mul(line.precioUnitarioItem).toFixed(2)).toBe(line.montoItem);
    expect(D(line.precioUnitarioItem).decimalPlaces()).toBeLessThanOrEqual(4);
  }
  const itemNet = wire.detallesItems.items.reduce((sum, l) => sum.plus(l.montoItem), D(0))
    .minus(adjustments.reduce((sum, a) => sum.plus(a.montoDescuentooRecargo), D(0)));
  expect(itemNet.toFixed(2)).toBe(D(doc.totals.subtotal).toFixed(2));
  expect(D(wire.encabezado.totales.MontoTotal).minus(itemNet).toFixed(2)).toBe(wire.encabezado.totales.TotalITBIS);
  expect(D(alanube.payload.totals.itbis1Total ?? 0).plus(alanube.payload.totals.itbis2Total ?? 0)
    .plus(alanube.payload.totals.itbis3Total ?? 0).toFixed(2)).toBe(D(doc.totals.itbisAmount).toFixed(2));
  for (const [indicator, field] of [[1, "MontoGravadoI1"], [2, "MontoGravadoI2"], [3, "MontoGravadoI3"], [4, "MontoExento"]] as const) {
    const net = wire.detallesItems.items.filter(l => l.indicadorFacturacion === indicator).reduce((s, l) => s.plus(l.montoItem), D(0))
      .minus(adjustments.filter(a => a.indicadorFacturacionDescuentooRecargo === indicator).reduce((s, a) => s.plus(a.montoDescuentooRecargo), D(0)));
    expect(net.toFixed(2)).toBe(wire.encabezado.totales[field] ?? "0.00");
  }
  expect(JSON.stringify(doc)).toBe(before);
  return wire;
}

describe("persisted commercial amounts → final fiscal request", () => {
  it("keeps a fully discounted partial line at zero without blocking the paid credit", async () => {
    const { result } = await documentFor({ taxEnabled: true, defaultTaxRate: .18, defaultPriceMode: "TAX_INCLUDED",
      lines: [{ description: "Free item", quantity: 2, unitPrice: .29, discountAmount: .58 },
        { description: "Paid item", quantity: 1, unitPrice: 100 }] });
    expect(result.ok).toBe(true); if (!result.ok) throw Error(result.code);
    const credit = buildCreditLines({ originalLines: result.value.snapshot.lines, refundKind: "PARTIAL",
      requested: [{ lineNumber: 1, quantity: 1 }, { lineNumber: 2, quantity: 1 }] });
    expect(credit.ok).toBe(true); if (!credit.ok) throw Error(credit.code);
    expect(credit.value.totals.total).toBe("100.00");
    expect(credit.value.lines[0].discountAmount).toBe("0.00");
    verifyWire({ ...mapSaleSnapshotToEcfDocument(result.value.snapshot), type: "E34", ...credit.value,
      reference: { originalENcf: "E310000000001", originalIssueDate: "2026-12-12", modificationReason: "Synthetic partial refund" } });
  });
  it.each(["E31", "E32"] as const)("preserves mixed included-tax rounding in %s and its full credit", async type => {
    const { result, sale } = await documentFor({ taxEnabled: true, defaultTaxRate: .18,
      defaultPriceMode: "TAX_INCLUDED", lines: [
        { description: "Rate18 A", quantity: .5, unitPrice: 33.33, taxRate: .18 },
        { description: "Rate16 A", quantity: 100, unitPrice: 33.33, taxRate: .16 },
        { description: "Rate16 B", quantity: 7, unitPrice: 33.33, taxRate: .16 },
        { description: "Rate18 B", quantity: 2, unitPrice: .99, taxRate: .18 },
      ] }, type);
    expect(result.ok).toBe(true); if (!result.ok) return;
    const snapshot = result.value.snapshot;
    const document = mapSaleSnapshotToEcfDocument(snapshot);
    const wire = verifyWire(document);
    expect(wire.encabezado.totales.TotalITBIS1).toBe("2.84");
    expect(wire.encabezado.totales.TotalITBIS2).toBe("491.90");
    expect(wire.encabezado.totales.MontoTotal).toBe("3584.96");
    expect(sale.totalSold.toFixed(2)).toBe("3584.96");
    const credit = buildCreditLines({ originalLines: snapshot.lines, refundKind: "TOTAL" });
    expect(credit.ok).toBe(true); if (!credit.ok) return;
    const creditWire = verifyWire({ ...document, type: "E34", ...credit.value,
      reference: { originalENcf: `${type}0000000001`, originalIssueDate: document.issueDate, modificationReason: "Synthetic refund" } });
    expect(creditWire.encabezado.totales.MontoTotal).toBe("3584.96");
    const partial = buildCreditLines({ originalLines: snapshot.lines, refundKind: "PARTIAL",
      requested: snapshot.lines.map((line, index) => ({ lineNumber: index + 1, quantity: D(line.quantity).div(2).toNumber() })) });
    expect(partial.ok).toBe(true); if (!partial.ok) return;
    const partialWire = verifyWire({ ...document, type: "E34", ...partial.value,
      reference: { originalENcf: `${type}0000000001`, originalIssueDate: document.issueDate, modificationReason: "Synthetic partial refund" } });
    // The refund ledger rounds each original base/tax component separately,
    // rather than rounding half of the document total as one new amount.
    const expectedPartial = sale.items.reduce((sum, item) => sum.plus(item.taxableBase.div(2).toDecimalPlaces(2))
      .plus(item.exemptAmount.div(2).toDecimalPlaces(2)).plus(item.taxAmount.div(2).toDecimalPlaces(2)), D(0));
    expect(partialWire.encabezado.totales.MontoTotal).toBe(expectedPartial.toFixed(2));
    expect(expectedPartial.toFixed(2)).toBe("1792.49");
  });

  it("checks mixed rates, price modes, exemption and discounts together", async () => {
    for (const mode of ["TAX_INCLUDED", "TAX_ADDED"] as const) for (const qty of [1, 3, 7, 25, 100])
      for (const price of [.29, .99, 33.33]) for (const discount of [0, .01, 5]) {
        const { result } = await documentFor({ taxEnabled: true, defaultTaxRate: .18, defaultPriceMode: mode,
          globalDiscountAmount: discount, lines: [
            { description: "Rate18 A", quantity: .5, unitPrice: 33.33, taxRate: .18 },
            { description: "Rate16 A", quantity: qty, unitPrice: price, taxRate: .16, discountAmount: .01 },
            { description: "Rate16 B", quantity: 7, unitPrice: 33.33, taxRate: .16 },
            { description: "Rate18 B", quantity: 2, unitPrice: .99, taxRate: .18 },
            { description: "Exempt", quantity: 1, unitPrice: .29, taxTreatment: "EXEMPT" },
          ] });
        expect(result.ok).toBe(true); if (!result.ok) throw Error(result.code);
        verifyWire(mapSaleSnapshotToEcfDocument(result.value.snapshot));
      }
  });

  it.each([3, 100])("preserves tax-included amount when quantity=%s", async quantity => {
    const { result } = await documentFor({ taxEnabled: true, defaultTaxRate: .18, defaultPriceMode: "TAX_INCLUDED",
      lines: [{ description: "Synthetic item", quantity, unitPrice: 100 }] });
    expect(result.ok).toBe(true); if (!result.ok) return;
    verifyWire(mapSaleSnapshotToEcfDocument(result.value.snapshot));
  });

  it.each(["E31", "E32", "E34"] as const)("carries discounts once in the final %s request", async type => {
    const { result } = await documentFor({ taxEnabled: true, defaultTaxRate: .18, defaultPriceMode: "TAX_INCLUDED", globalDiscountAmount: 5,
      lines: [{ description: "Synthetic item", quantity: 1, unitPrice: 100 }] }, type === "E32" ? type : "E31");
    expect(result.ok).toBe(true); if (!result.ok) return;
    const doc = mapSaleSnapshotToEcfDocument(result.value.snapshot);
    if (type === "E34") { doc.type = type; doc.reference = { originalENcf: "E310000000009", originalIssueDate: "2026-12-01", modificationReason: "Synthetic return" }; }
    const wire = verifyWire(doc);
    expect(wire.descuentosORecargos?.descuentoORecargo[0].montoDescuentooRecargo).toBe("4.24");
    expect(wire.detallesItems.items[0].montoItem).toBe("84.75");
    expect(wire.encabezado.totales.MontoTotal).toBe("95.00");
  });

  it("keeps mixed-rate and exempt discounts associated with their rates", async () => {
    const { result } = await documentFor({ taxEnabled: true, defaultTaxRate: .18, defaultPriceMode: "TAX_ADDED", globalDiscountAmount: 12,
      lines: [{ description: "Rate18", quantity: 3, unitPrice: 100, discountAmount: 3 },
        { description: "Rate16", quantity: 2, unitPrice: 100, taxRate: .16, discountAmount: 2 },
        { description: "Exempt", quantity: 1, unitPrice: 100, taxTreatment: "EXEMPT" }] });
    expect(result.ok).toBe(true); if (!result.ok) return;
    const wire = verifyWire(mapSaleSnapshotToEcfDocument(result.value.snapshot));
    expect(wire.descuentosORecargos?.descuentoORecargo.map(d => d.indicadorFacturacionDescuentooRecargo)).toEqual([1, 2, 4]);
  });

  it("preserves the commercial gross discount and original fiscal price while expressing the discount net of ITBIS", async () => {
    const { result, sale } = await documentFor({ taxEnabled: true, defaultTaxRate: .18, defaultPriceMode: "TAX_INCLUDED",
      globalDiscountAmount: 1300, lines: [{ description: "Pending invoice", quantity: 1, unitPrice: 23300 }] });
    expect(result.ok).toBe(true); if (!result.ok) return;
    const wire = verifyWire(mapSaleSnapshotToEcfDocument(result.value.snapshot));
    expect(sale.discountAmount.toFixed(2)).toBe("1300.00");
    expect(wire.detallesItems.items[0].precioUnitarioItem).toBe("19745.76");
    expect(wire.descuentosORecargos?.descuentoORecargo[0].montoDescuentooRecargo).toBe("1101.69");
    expect(wire.encabezado.totales.MontoTotal).toBe("22000.00");
  });

  it.each([
    [1, 120, 20, 5, "95.00", "101.69", "21.18"],
    [1, 120, 20, 0, "100.00", "101.69", "16.94"],
    [2, 100, 60, 0, "140.00", "84.7450", "50.85"],
  ] as const)("preserves the original price with quantity%s, line discount%s and general discount%s", async (
    quantity, unitPrice, discountAmount, globalDiscountAmount, total, originalFiscalPrice, fiscalDiscount,
  ) => {
    const { result, sale } = await documentFor({ taxEnabled: true, defaultTaxRate: .18, defaultPriceMode: "TAX_INCLUDED",
      globalDiscountAmount, lines: [{ description: "Synthetic discounted item", quantity, unitPrice, discountAmount }] });
    expect(result.ok).toBe(true); if (!result.ok) return;
    const wire = verifyWire(mapSaleSnapshotToEcfDocument(result.value.snapshot));
    expect(sale.discountAmount.toFixed(2)).toBe(D(discountAmount).plus(globalDiscountAmount).toFixed(2));
    expect(sale.totalSold.toFixed(2)).toBe(total);
    expect(wire.detallesItems.items[0].precioUnitarioItem).toBe(originalFiscalPrice);
    expect(wire.descuentosORecargos?.descuentoORecargo[0].montoDescuentooRecargo).toBe(fiscalDiscount);
    expect(wire.encabezado.totales.MontoTotal).toBe(total);
  });

  it("refuses unsupported quantity without rounding or mutating the saved sale", async () => {
    const { result, sale } = await documentFor({ taxEnabled: true, defaultTaxRate: .18, defaultPriceMode: "TAX_INCLUDED",
      lines: [{ description: "Fraction", quantity: 1.234, unitPrice: 100 }] });
    expect(result).toMatchObject({ ok: false, code: "ECF_QUANTITY_PRECISION_UNSUPPORTED" });
    expect(sale.items[0].qty.toString()).toBe("1.234");
    expect(sale.totalSold.toFixed(2)).toBe("123.40");
  });

  it("does not invent a discount or change amount when four decimals cannot represent the line", () => {
    const line = { quantity: 1000, unitPrice: "0.84746", discountAmount: 0 };
    expect(() => representEcfLine(line)).toThrow(EcfLineRepresentationError);
    expect(line).toEqual({ quantity: 1000, unitPrice: "0.84746", discountAmount: 0 });
  });

  it("checks quantity, prices and discounts across 1500 final request combinations", async () => {
    let count = 0;
    for (const quantity of [.01, .25, .5, 1, 1.25, 2, 3, 5, 7, 10, 25, 50, 99, 100]) for (const unitPrice of [.03, .29, .99, 1, 33.33, 100, 22000, 23300])
      for (const globalDiscountAmount of [0, .01, 5]) for (const defaultPriceMode of ["TAX_ADDED", "TAX_INCLUDED"] as const)
        for (const taxRate of [0, .16, .18]) {
          const input = { taxEnabled: true, defaultTaxRate: taxRate, defaultPriceMode, globalDiscountAmount,
            lines: [{ description: "Matrix", quantity, unitPrice }] };
          if (new TaxCalculationService().calculate(input).total.lte(0)) continue;
          const { result } = await documentFor(input);
          expect(result.ok).toBe(true); if (!result.ok) throw Error(JSON.stringify({ input, result }));
          verifyWire(mapSaleSnapshotToEcfDocument(result.value.snapshot)); count++;
        }
    expect(count).toBeGreaterThan(1500);
  }, 30000);
});
