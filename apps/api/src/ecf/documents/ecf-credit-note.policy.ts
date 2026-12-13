import type {
  EcfLine,
  EcfTaxCategory,
  EcfTotals,
} from "../fiscal-core/ecf-fiscal-document";
import { dec, money, sumMoney, type EcfDecimalInput } from "../fiscal-core/ecf-money";
import type { EcfSaleSnapshot, EcfSaleSnapshotLine } from "../pos/ecf-sale-adapter";
import { fiscalFailure, type EcfFiscalResult } from "../pos/ecf-sale-fiscal.policy";
import { allocateRefundMoney, RefundMoneyAllocationError } from "../../common/utils/refund-money-allocation";
import { EcfLineRepresentationError, representEcfLine } from "../fiscal-core/ecf-line-representation";

export type EcfRefundLineAmounts = { lineNumber: number; quantity: string;
  total: string; tax: string; base: string; exempt: string };

export type EcfRefundKind = "TOTAL" | "PARTIAL";

export type EcfCreditLineRequest = {
  /** 1-based, igual que en el comprobante original. */
  lineNumber: number;
  quantity: string | number;
};

/** Tasa del contrato por categoría; idéntica a la del mapeador de ventas. */
function rateFor(category: EcfTaxCategory) {
  if (category === "ITBIS_18") return 0.18;
  if (category === "ITBIS_16") return 0.16;
  return 0;
}

/**
 * Importe neto de una línea, con la MISMA aritmética que el validador fiscal
 * (`cantidad × unitPrice − descuento`, redondeado a 2 decimales). Reproducirla
 * aquí garantiza que el documento generado pase la validación sin duplicar la
 * regla: el validador sigue siendo la autoridad.
 */
function lineNet(line: {
  quantity: EcfDecimalInput;
  unitPrice: EcfDecimalInput;
  discountAmount?: EcfDecimalInput;
}) {
  return money(
    dec(line.quantity).mul(line.unitPrice).minus(line.discountAmount ?? 0),
  );
}

/** Totales calculados exactamente como los comprueba el validador. */
export function totalsForLines(lines: EcfLine[]): EcfTotals {
  const net = lines.map(lineNet);
  const subtotal = sumMoney(net);
  const taxableBase = sumMoney(
    lines.map((line, index) =>
      line.taxCategory === "EXEMPT" || line.taxCategory === "NON_BILLABLE"
        ? 0
        : net[index],
    ),
  );
  const exemptAmount = sumMoney(
    lines.map((line, index) => (line.taxCategory === "EXEMPT" ? net[index] : 0)),
  );
  const discountAmount = sumMoney(lines.map((line) => line.discountAmount ?? 0));
  const itbisAmount = sumMoney(
    lines.map((line, index) => line.taxAmount !== undefined ? money(line.taxAmount) : money(net[index].mul(line.taxRate))),
  );
  return {
    subtotal: subtotal.toFixed(2),
    taxableBase: taxableBase.toFixed(2),
    exemptAmount: exemptAmount.toFixed(2),
    discountAmount: discountAmount.toFixed(2),
    itbisAmount: itbisAmount.toFixed(2),
    total: subtotal.plus(itbisAmount).toFixed(2),
  };
}

/**
 * Construye las líneas de una nota de crédito a partir de las líneas
 * AUTORITATIVAS del comprobante original.
 *
 * La clasificación fiscal (bien/servicio, categoría de impuesto) NUNCA la elige
 * el cliente: se copia del original. El cliente solo decide QUÉ se acredita.
 */
export function buildCreditLines(input: {
  originalLines: EcfSaleSnapshotLine[];
  refundKind: EcfRefundKind;
  requested?: EcfCreditLineRequest[];
  /** Internal, tenant-scoped persisted refund evidence; never accepted from HTTP. */
  refundAmounts?: EcfRefundLineAmounts[];
}): EcfFiscalResult<{ lines: EcfLine[]; totals: EcfTotals }> {
  if (input.originalLines.length === 0) {
    return fiscalFailure(
      "ECF_CREDIT_ORIGINAL_HAS_NO_LINES",
      "El comprobante original no tiene líneas acreditables.",
    );
  }

  if (input.refundKind === "TOTAL" && !input.refundAmounts) {
    // Nota total: se acredita íntegramente lo facturado, línea por línea.
    const lines: EcfLine[] = input.originalLines.map((line, index) => ({
      lineNumber: index + 1,
      name: line.name,
      goodServiceIndicator: line.goodServiceIndicator,
      quantity: line.quantity,
      unitPrice: line.unitPrice,
      discountAmount: line.discountAmount ?? 0,
      taxCategory: line.taxCategory,
      taxRate: rateFor(line.taxCategory),
      ...(line.taxAmount !== undefined ? { taxAmount: line.taxAmount } : {}),
    }));
    return { ok: true, value: { lines, totals: totalsForLines(lines) } };
  }

  const requested = input.refundKind === "TOTAL" ? input.originalLines.map((line, index) =>
    ({ lineNumber: index + 1, quantity: line.quantity })) : input.requested ?? [];
  if (requested.length === 0) {
    return fiscalFailure(
      "ECF_CREDIT_LINES_REQUIRED",
      "Una nota parcial debe indicar qué líneas y cantidades se acreditan.",
    );
  }

  const seen = new Set<number>();
  const lines: EcfLine[] = [];
  for (const request of requested) {
    const original = input.originalLines[request.lineNumber - 1];
    if (!original) {
      return fiscalFailure(
        "ECF_CREDIT_LINE_NOT_FOUND",
        `La línea ${request.lineNumber} no existe en el comprobante original.`,
      );
    }
    if (seen.has(request.lineNumber)) {
      return fiscalFailure(
        "ECF_CREDIT_LINE_DUPLICATED",
        `La línea ${request.lineNumber} aparece más de una vez.`,
      );
    }
    seen.add(request.lineNumber);

    const originalQty = dec(original.quantity);
    const requestedQty = dec(request.quantity);
    if (requestedQty.lte(0) || requestedQty.gt(originalQty)) {
      return fiscalFailure(
        "ECF_CREDIT_QUANTITY_INVALID",
        `La cantidad de la línea ${request.lineNumber} debe ser mayor que 0 y no superar la facturada (${originalQty.toFixed()}).`,
      );
    }

  }

  let amounts = input.refundAmounts;
  if (!amounts) {
    try {
      const allocated = allocateRefundMoney({ originals: input.originalLines.map((line, index) => {
        const net = lineNet(line), tax = money(line.taxAmount ?? net.mul(rateFor(line.taxCategory)));
        return { id: String(index + 1), qty: line.quantity, subtotalSold: net.plus(tax), taxAmount: tax,
          taxRate: rateFor(line.taxCategory), taxExempt: line.taxCategory === "EXEMPT",
          subtotalCost: 0, grossAmount: money(dec(line.quantity).mul(line.unitPrice)), lineDiscountAmount: line.discountAmount ?? 0 };
      }), requested: requested.map(row => ({ saleItemId: String(row.lineNumber), qty: row.quantity })) });
      amounts = requested.map(row => {
        const amount = allocated.get(String(row.lineNumber))!;
        return { lineNumber: row.lineNumber, quantity: String(row.quantity), total: amount.total.toFixed(2),
          tax: amount.tax.toFixed(2), base: amount.base.toFixed(2), exempt: amount.exempt.toFixed(2) };
      });
    } catch (error) {
      if (!(error instanceof RefundMoneyAllocationError)) throw error;
      return fiscalFailure(error.message, "Los importes acreditables necesitan revisión antes de preparar la nota.");
    }
  }
  if (amounts.length !== requested.length || new Set(amounts.map(row => row.lineNumber)).size !== amounts.length) {
    return fiscalFailure("ECF_REFUND_TOTALS_MISMATCH", "La devolución no coincide con las partidas acreditables.");
  }
  for (const request of requested) {
    const original = input.originalLines[request.lineNumber - 1];
    const amount = amounts.find(row => row.lineNumber === request.lineNumber);
    if (!amount || !dec(amount.quantity).eq(request.quantity) ||
      [amount.total, amount.tax, amount.base, amount.exempt].some(value => !dec(value).isFinite() || dec(value).lt(0) || !dec(value).eq(money(value))) ||
      !dec(amount.base).plus(amount.exempt).plus(amount.tax).eq(amount.total) ||
      (original.taxCategory === "EXEMPT" ? !dec(amount.base).isZero() || !dec(amount.tax).isZero() : !dec(amount.exempt).isZero())) {
      return fiscalFailure("ECF_REFUND_TOTALS_MISMATCH", "Los importes fiscales no coinciden con la devolución registrada.");
    }
    const net = dec(amount.base).plus(amount.exempt);
    let represented: ReturnType<typeof representEcfLine>;
    try { represented = representEcfLine({ quantity: request.quantity, unitPrice: net.div(request.quantity), discountAmount: 0 }); }
    catch (error) {
      if (!(error instanceof EcfLineRepresentationError)) throw error;
      return fiscalFailure(error.code, "La cantidad no admite una representación fiscal exacta para esta devolución.");
    }
    if (!represented.netAmount.eq(net)) return fiscalFailure("ECF_REFUND_TOTALS_MISMATCH", "La base acreditable no coincide con la devolución.");
    lines.push({ lineNumber: request.lineNumber, name: original.name, goodServiceIndicator: original.goodServiceIndicator,
      quantity: represented.quantity.toString(), unitPrice: represented.unitPrice.toFixed(4), discountAmount: "0.00",
      taxCategory: original.taxCategory, taxRate: rateFor(original.taxCategory), taxAmount: amount.tax,
      ...(original.unitOfMeasure ? { unitOfMeasure: original.unitOfMeasure } : {}) });
  }

  const totals = totalsForLines(lines);
  if (dec(totals.total).lte(0)) {
    return fiscalFailure(
      "ECF_CREDIT_TOTAL_MUST_BE_POSITIVE",
      "El importe a acreditar debe ser mayor que cero.",
    );
  }
  return { ok: true, value: { lines, totals } };
}

/** Importe total del original, según sus líneas autoritativas. */
export function originalNetTotal(original: EcfSaleSnapshot): string {
  const asLines = original.lines.map((line, index) => ({
    lineNumber: index + 1,
    name: line.name,
    goodServiceIndicator: line.goodServiceIndicator,
    quantity: line.quantity,
    unitPrice: line.unitPrice,
    discountAmount: line.discountAmount ?? 0,
    taxCategory: line.taxCategory,
    taxRate: rateFor(line.taxCategory),
    ...(line.taxAmount !== undefined ? { taxAmount: line.taxAmount } : {}),
  }));
  return String(totalsForLines(asLines).total);
}
