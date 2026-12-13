import { Injectable } from "@nestjs/common";
import { type Prisma, type ProductItemType } from "@prisma/client";
import { requireTenant, type TenantUser } from "../../auth/tenant-context";
import { dec, money } from "../fiscal-core/ecf-money";
import { EcfLineRepresentationError, representEcfLine } from "../fiscal-core/ecf-line-representation";
import { fingerprint } from "../documents/ecf-document-idempotency.service";
import { effectiveLineClassification } from "../documents/ecf-line-classification.policy";
import type { EcfSaleSnapshot, EcfSaleSnapshotLine } from "./ecf-sale-adapter";
import { salePaymentForms } from "./ecf-sale-payment-forms";
import {
  assertBuyerForDocumentType,
  assertIssuerComplete,
  assertSaleEligible,
  fiscalFailure,
  goodServiceFor,
  reconcileSaleTotals,
  taxCategoryFor,
  toCents,
  type EcfFiscalResult,
} from "./ecf-sale-fiscal.policy";

export type EcfSaleFiscalSnapshot = {
  saleId: string;
  companyId: string;
  documentType: "E31" | "E32";
  sequenceDueDate?: string;
  snapshot: EcfSaleSnapshot;
  /** Evidencia de la validación, para auditar qué se leyó y cuándo. */
  evidence: {
    saleId: string;
    companyId: string;
    itemCount: number;
    currency: string;
    resolvedAt: string;
    snapshotFingerprint: string;
    totals: EcfSaleSnapshot["totals"];
  };
};

const SUPPORTED_TYPES = ["E31", "E32"] as const;

/**
 * Adaptador autoritativo venta → snapshot fiscal electrónico.
 *
 * Lee la venta desde PostgreSQL (fuente única de verdad) y la traduce usando
 * EXCLUSIVAMENTE datos persistidos:
 *
 * - dosificación de impuestos: `SaleItem.taxRate` / `taxExempt`;
 * - bien o servicio: `Product.itemType` (única fuente declarada);
 * - totales: los de la venta, verificados contra la suma de partidas;
 * - emisor y receptor: las instantáneas guardadas en la venta.
 *
 * Nunca modifica la venta, nunca recalcula impuestos y nunca inventa una
 * clasificación: si falta un dato obligatorio devuelve un error estructurado y
 * la preparación queda bloqueada.
 */
@Injectable()
export class EcfSaleFiscalAdapter {
  constructor(private readonly prisma: Prisma.TransactionClient) {}

  async build(
    user: TenantUser,
    input: {
      saleId: string;
      documentType: "E31" | "E32";
      currency?: "DOP" | "USD" | "EUR";
    },
  ): Promise<EcfFiscalResult<EcfSaleFiscalSnapshot>> {
    const companyId = requireTenant(user);
    if (!SUPPORTED_TYPES.includes(input.documentType)) {
      return fiscalFailure(
        "ECF_DOCUMENT_TYPE_UNSUPPORTED",
        "Solo E31 y E32 se preparan desde una venta; E34 se prepara como nota de crédito.",
      );
    }

    // El filtro por companyId es lo que impide leer una venta de otra empresa:
    // un identificador ajeno se comporta igual que uno inexistente.
    const sale = await this.prisma.sale.findFirst({
      where: { id: input.saleId, companyId },
      include: {
        items: {
          orderBy: { createdAt: "asc" },
        },
        customer: {
          select: {
            taxId: true,
            businessName: true,
            nombre: true,
            direccion: true,
            telefono: true,
            email: true,
          },
        },
      },
    });
    if (!sale) {
      return fiscalFailure(
        "ECF_SALE_NOT_FOUND",
        "La venta no existe para esta empresa.",
      );
    }
    if (sale.fiscalVoucherType === "NORMAL") {
      return fiscalFailure("ECF_NORMAL_SALE_NOT_ELECTRONIC", "Esta venta se registró como Normal, sin comprobante electrónico; no se prepara ni se envía a la DGII.");
    }
    if (["E31", "E32"].includes(sale.fiscalVoucherType ?? "") && sale.fiscalVoucherType !== input.documentType) {
      return fiscalFailure("ECF_SALE_FISCAL_INTENT_MISMATCH", "El tipo de comprobante no coincide con la elección guardada en la venta.");
    }

    const eligible = assertSaleEligible({
      isDeleted: sale.isDeleted,
      cancelledAt: sale.cancelledAt,
      refundedSaleId: sale.refundedSaleId,
      itemCount: sale.items.length,
    });
    if (!eligible.ok) return eligible;

    const issuer = assertIssuerComplete({
      legalName: sale.issuerNameSnapshot,
      taxId: sale.issuerTaxIdSnapshot,
      address: sale.issuerAddressSnapshot,
    });
    if (!issuer.ok) return issuer;

    const buyer = {
      taxId: sale.fiscalCustomerTaxId ?? sale.customer?.taxId ?? null,
      legalName:
        sale.fiscalCustomerName ??
        sale.customer?.businessName ??
        sale.customer?.nombre ??
        null,
      address: sale.customerAddressSnapshot ?? sale.customer?.direccion ?? null,
      phone: sale.customerPhoneSnapshot ?? sale.customer?.telefono ?? null,
      email: sale.customer?.email ?? null,
    };
    const buyerCheck = assertBuyerForDocumentType(input.documentType, buyer);
    if (!buyerCheck.ok) return buyerCheck;

    // New sales keep commercial discounts separate from the general discount.
    // Recover the fiscal allocation from the frozen gross/net amounts, without
    // recalculating tax or changing historical rows. Legacy allocations whose
    // sum already matches the header retain their original representation.
    const storedDiscount = sale.items.reduce((sum, item) =>
      sum + toCents(item.lineDiscountAmount.toString()), 0);
    const totalDiscount = toCents(sale.discountAmount.toString());
    const fiscalDiscounts = sale.items.map((item) => {
      const original = toCents(item.lineDiscountAmount.toString());
      if (storedDiscount === totalDiscount) return original;
      const net = toCents(item.taxableBase.toString()) + toCents(item.exemptAmount.toString())
        + (item.taxIncluded ? toCents(item.taxAmount.toString()) : 0);
      const allocated = toCents(item.grossAmount.toString()) - net;
      return allocated;
    });
    if (fiscalDiscounts.some((discount, index) =>
      discount < toCents(sale.items[index].lineDiscountAmount.toString()),
    )) {
      return fiscalFailure("ECF_SALE_TOTALS_MISMATCH",
        "El descuento de una partida no coincide con sus importes guardados.");
    }
    const reconciliation = reconcileSaleTotals({
      lines: sale.items.map((item, index) => ({
        grossAmount: item.grossAmount.toString(),
        lineDiscountAmount: money(dec(fiscalDiscounts[index]).div(100)).toString(),
        taxableBase: item.taxableBase.toString(),
        exemptAmount: item.exemptAmount.toString(),
        taxAmount: item.taxAmount.toString(),
      })),
      totals: {
        taxableBase: sale.taxableBase.toString(),
        exemptAmount: sale.exemptAmount.toString(),
        discountAmount: sale.discountAmount.toString(),
        taxAmount: sale.taxAmount.toString(),
        total: sale.totalSold.toString(),
      },
    });
    if (!reconciliation.ok) return reconciliation;

    // A new checkout freezes commercial (possibly tax-inclusive) discounts.
    // Validate that evidence above, then express only the fiscal discount net
    // of ITBIS. Do not inflate the original fiscal price by treating a gross
    // discount as a net discount. Legacy NULL snapshots retain their mapping.
    const initial = sale.initialRequestSnapshot;
    if (initial && typeof initial === "object" && !Array.isArray(initial) && initial.version === 1) {
      sale.items.forEach((item, index) => {
        if (fiscalDiscounts[index] === 0 || !item.taxIncluded || item.taxExempt) return;
        const originalBase = money(dec(item.grossAmount).div(dec(1).plus(item.taxRate)));
        const netBase = dec(item.taxableBase).plus(item.exemptAmount);
        fiscalDiscounts[index] = Math.max(0, toCents(originalBase.minus(netBase).toString()));
      });
      reconciliation.value.totals.discountAmount = money(dec(fiscalDiscounts.reduce((sum, value) => sum + value, 0)).div(100)).toFixed(2);
    }

    const lines: EcfSaleSnapshotLine[] = [];
    // Clasificaciones supervisadas de las partidas que no tienen producto, en
    // UNA sola consulta y sin tocar la venta. Solo aplican cuando la venta no
    // congeló una clasificación propia.
    const supervised = await this.supervisedClassifications(
      companyId,
      sale.items
        .filter((item) => item.itemTypeSnapshot === null)
        .map((item) => item.id),
    );
    for (const [itemIndex, item] of sale.items.entries()) {
      // La clasificación CONGELADA en la venta manda siempre. Si falta, se usa
      // la supervisada (una decisión humana, fechada y auditada). Leer el
      // producto actual NO es evidencia histórica de cómo se emitió la venta.
      const effective = effectiveLineClassification({
        frozenSnapshot: item.itemTypeSnapshot,
        supervised: supervised.get(item.id) ?? null,
      });
      if (effective === null) {
        return fiscalFailure(
          "ECF_LINE_CLASSIFICATION_UNCONFIRMED",
          "Una partida no tiene clasificación fiscal (bien o servicio) y no se adivina. Un usuario autorizado debe confirmarla antes de preparar el comprobante.",
        );
      }
      const classification = goodServiceFor(effective);
      if (!classification.ok) return classification;
      const category = taxCategoryFor({
        taxExempt: item.taxExempt,
        taxRate: item.taxRate.toString(),
      });
      if (!category.ok) return category;

      // El contrato fiscal exige precio unitario SIN impuesto y descuento
      // aparte: `cantidad * unitPrice - descuento` debe reproducir la base neta
      // persistida de la partida. Se DERIVA de lo guardado (base + descuento);
      // el impuesto no se recalcula aquí. Si la división no reproduce el
      // importe exactamente al céntimo, se bloquea en vez de emitir un
      // comprobante incoherente.
      const netCents =
        toCents(item.taxableBase.toString()) + toCents(item.exemptAmount.toString());
      const quantity = dec(item.qty);
      if (quantity.isZero() || quantity.isNegative()) {
        return fiscalFailure(
          "ECF_LINE_QUANTITY_INVALID",
          "Una partida tiene cantidad cero o negativa.",
        );
      }
      const fiscalDiscount = money(dec(fiscalDiscounts[itemIndex]).div(100));
      const unitPrice = dec(netCents + fiscalDiscounts[itemIndex])
        .div(100)
        .div(quantity);
      const reproduced = money(
        quantity.mul(unitPrice).minus(fiscalDiscount),
      );
      const expectedNet = money(dec(netCents).div(100));
      if (!reproduced.eq(expectedNet)) {
        return fiscalFailure(
          "ECF_LINE_AMOUNT_NOT_REPRESENTABLE",
          "Una partida no admite un precio unitario y un descuento coherentes con su base persistida.",
        );
      }
      try { representEcfLine({ quantity, unitPrice, discountAmount: fiscalDiscount }); }
      catch (error) {
        if (error instanceof EcfLineRepresentationError) return fiscalFailure(error.code,
          error.code === "ECF_QUANTITY_PRECISION_UNSUPPORTED"
            ? "La cantidad fiscal admite hasta dos decimales. Revisa la partida antes de cobrar."
            : "Esta partida no admite un precio fiscal de cuatro decimales sin cambiar su importe. Divide la partida en cantidades menores antes de cobrar.");
        throw error;
      }

      lines.push({
        sourceSaleItemId: item.id,
        name: item.productNameSnapshot,
        quantity: item.qty.toString(),
        unitPrice: unitPrice.toFixed(10),
        discountAmount: fiscalDiscount.toString(),
        ...(initial && typeof initial === "object" && !Array.isArray(initial) && initial.version === 1
          ? { taxAmount: money(item.taxAmount).toFixed(2) } : {}),
        taxCategory: category.value,
        goodServiceIndicator: classification.value,
        // Unidad HISTÓRICA de la partida: la que estaba vigente al vender. Si el
        // producto cambió de unidad después, la venta sigue declarando la suya.
        unitOfMeasure: item.unitCodeSnapshot,
      });
    }

    const issueDate = sale.saleDate.toISOString().slice(0, 10);
    // Sistema de una sola moneda. `Sale` no persiste moneda y el resto del
    // esquema fija DOP (p. ej. `PurchaseInvoice.currency @default("DOP")`).
    const currency = input.currency ?? "DOP";
    const collections = Number(sale.creditPaidAmount ?? 0) > 0
      ? await this.prisma.saleCreditPayment.aggregate({
          where: { companyId, saleId: sale.id },
          _sum: { cashAmount: true, transferAmount: true },
        })
      : null;
    let paymentForms: EcfSaleSnapshot["paymentForms"];
    try {
      paymentForms = salePaymentForms({
        method: sale.paymentMethod, total: sale.totalSold.toString(),
        cash: String(sale.paymentCashAmount ?? 0), transfer: String(sale.paymentTransferAmount ?? 0),
        collectedCash: String(collections?._sum.cashAmount ?? 0),
        collectedTransfer: String(collections?._sum.transferAmount ?? 0),
      });
    } catch (error) {
      return fiscalFailure(error instanceof Error ? error.message : "ECF_PAYMENT_EVIDENCE_INVALID",
        "No se puede reconstruir la forma de pago original de la venta.");
    }
    const snapshot: EcfSaleSnapshot = {
      type: input.documentType,
      issueDate,
      currency,
      seller: {
        legalName: sale.issuerNameSnapshot ?? "",
        taxId: sale.issuerTaxIdSnapshot ?? "",
        address: sale.issuerAddressSnapshot ?? undefined,
        phone: sale.issuerPhoneSnapshot ?? undefined,
        email: sale.issuerEmailSnapshot ?? undefined,
      },
      buyer: {
        legalName: buyer.legalName ?? undefined,
        taxId: buyer.taxId ?? undefined,
        address: buyer.address ?? undefined,
        phone: buyer.phone ?? undefined,
        email: buyer.email ?? undefined,
      },
      lines,
      totals: reconciliation.value.totals,
      paymentForms,
    };

    return {
      ok: true,
      value: {
        saleId: sale.id,
        sequenceDueDate: sale.ncfExpirationDate?.toISOString().slice(0, 10),
        companyId,
        documentType: input.documentType,
        snapshot,
        evidence: {
          saleId: sale.id,
          companyId,
          itemCount: lines.length,
          currency,
          resolvedAt: new Date().toISOString(),
          snapshotFingerprint: fingerprint(snapshot),
          totals: snapshot.totals,
        },
      },
    };
  }

  /**
   * Última clasificación supervisada de cada partida, si existe.
   *
   * La tabla es APPEND-ONLY —corregir es añadir otro registro—, así que se
   * recorre en orden ascendente y el último valor leído es el vigente. Se
   * desempata por `id` para que el resultado sea determinista aunque dos
   * registros compartan marca de tiempo.
   */
  private async supervisedClassifications(
    companyId: string,
    saleItemIds: string[],
  ): Promise<Map<string, ProductItemType>> {
    if (saleItemIds.length === 0) return new Map();
    const rows = await this.prisma.ecfLineClassification.findMany({
      where: { companyId, saleItemId: { in: saleItemIds } },
      orderBy: [{ decidedAt: "asc" }, { id: "asc" }],
      select: { saleItemId: true, classification: true },
    });
    const latest = new Map<string, ProductItemType>();
    for (const row of rows) latest.set(row.saleItemId, row.classification);
    return latest;
  }
}
