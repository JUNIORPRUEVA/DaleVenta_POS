import { LicenseEntitlementsService } from "../license/plans/license-entitlements.service";
import {
  BadRequestException,
  ConflictException,
  ForbiddenException,
  Injectable,
  Logger,
  NotFoundException,
  Optional,
} from "@nestjs/common";
import { ConfigService } from "@nestjs/config";
import {
  InventoryMovementType,
  Prisma,
  ProductItemType,
  ProductSource,
  Role,
} from "@prisma/client";
import crypto from "node:crypto";
import * as fs from "node:fs";
import { mkdir, writeFile } from "node:fs/promises";
import * as path from "node:path";
import { PrismaService } from "../prisma/prisma.service";
import { assertSaleRegistrationOpen, lockSaleRegistration } from "../recovery/sale-request-registration";
import { CatalogRealtimeRelayService } from "../products/catalog-realtime-relay.service";
import { TaxService } from "../tax/tax.service";
import { ecfRefundRequestId } from "../ecf/documents/ecf-refund-identity";
import { EcfPreparationService } from "../ecf/documents/ecf-preparation.service";
import { EcfDocumentValidationError } from "../ecf/fiscal-core/ecf-validator";
import { allocateRefundMoney, RefundMoneyAllocationError, type RefundMoneyPrevious } from "../common/utils/refund-money-allocation";
import { EcfDocumentQueryService } from "../ecf/documents/ecf-document-query.service";
import { EcfSequenceService } from "../ecf/documents/ecf-sequence.service";
import {
  DEFAULT_UNIT_OF_MEASURE,
  unitSnapshotFields,
  validateQuantityForUnit,
  type UnitOfMeasureSnapshot,
} from "../products/unit-of-measure.util";
import {
  isAdminLike,
  requireTenant,
  type TenantUser,
} from "../auth/tenant-context";
import {
  AddCreditPaymentDto,
  CreateSaleDto,
  CreateSaleItemDto,
  CreateSaleReturnDto,
} from "./dto/create-sale.dto";
import { CreateSalePdfShareLinkDto } from "./dto/create-sale-pdf-share-link.dto";
import { posTicketAlreadySettled, posTicketCheckoutIdentity } from "./pos-ticket-checkout";
import { OpenSalesTicketsService } from "./open-sales-tickets.service";
import { deriveCashTenderChange } from "./cash-change.util";
import { resolveQuotationLineClassifications } from "./manual-item-classification.util";
import { MONEY_EPSILON } from "../common/utils/sale-credit-payment.util";
import { deriveSalePaymentBreakdown, sumCreditPaymentAmounts } from "../common/utils/sale-credit-payment.util";
import { parseServerInstant } from "../common/utils/business-time.util";
import {
  classifyFinancialContract,
  financialLegacyCompatEnabled,
  legacyCompatRejected,
  legacyFinancialLogPayload,
  partialFinancialContractRejected,
  type FinancialClientMetadata,
} from "../common/financial-legacy-compat";
import { InventoryMutationService } from "../inventory/inventory-mutation.service";
import {
  TerminalResolutionService,
  type OperationalTerminalContext,
} from "../terminals/terminal-resolution.service";
import { UsageTelemetryService } from "../usage-telemetry/usage-telemetry.service";
import { PriceListsService } from "../price-lists/price-lists.service";
import {
  evaluateShiftOperationWindow,
  shiftWindowRejected,
} from "../cash/cash-operation-window";
import {
  normalizePagePagination,
  type PagePagination,
  type PageResult,
} from "../common/pagination/page-pagination";

type NormalizedSaleItem = {
  productId: string | null;
  productSource: ProductSource | null;
  sourceProductId: string | null;
  productNameSnapshot: string;
  productImageSnapshot: string | null;
  qty: Prisma.Decimal;
  unitCodeSnapshot: string;
  unitNameSnapshot: string;
  unitSymbolSnapshot: string;
  unitPrecisionSnapshot: number;
  priceSoldUnit: Prisma.Decimal;
  manualUnitPriceOverride?: boolean;
  originalUnitPriceSnapshot?: Prisma.Decimal;
  appliedPriceListId?: string | null;
  appliedPriceListNameSnapshot?: string | null;
  appliedPricingRuleId?: string | null;
  appliedPricingRuleMode?: "FIXED_PRICE" | "PERCENT_DISCOUNT" | null;
  appliedPricingSnapshot?: Prisma.InputJsonValue;
  costUnitSnapshot: Prisma.Decimal;
  subtotalSold: Prisma.Decimal;
  subtotalCost: Prisma.Decimal;
  profit: Prisma.Decimal;
  taxTreatment: "INHERIT" | "TAXABLE" | "EXEMPT";
  taxRate: Prisma.Decimal | null;
  taxPriceMode: "NO_TAX" | "TAX_ADDED" | "TAX_INCLUDED" | null;
  grossAmount?: Prisma.Decimal;
  lineDiscountAmount?: Prisma.Decimal;
  taxableBase?: Prisma.Decimal;
  taxAmount?: Prisma.Decimal;
  exemptAmount?: Prisma.Decimal;
  taxIncluded?: boolean;
  taxExempt?: boolean;
  lineTotal?: Prisma.Decimal;
  inventoryTrackedSnapshot?: boolean;
  /** Clasificación fiscal congelada en la venta (fuente: producto en BD). */
  itemTypeSnapshot?: ProductItemType | null;
};

type InitialSaleRequestSnapshot = {
  version: 1;
  sourceQuotationId: string | null;
  totalSold: string;
  generalDiscountBase: string;
  generalDiscountAmount: string;
  submittedGeneralDiscountAmount: string | null;
  originalPriceSignatures: string[];
  payment: Record<"paymentCashAmount" | "paymentTransferAmount" | "creditAmount", string> &
    Record<"cashReceived" | "changeAmount", string | null>;
};

type ResolvedSaleWarehouse = {
  id: string;
  name: string;
  code: string;
};

type ReturnStatus = "ACTIVE" | "PARTIALLY_RETURNED" | "RETURNED" | "CANCELLED";

const SALE_TRANSACTION_OPTIONS = { maxWait: 10000, timeout: 20000 } as const;
const SALE_RETURN_TRANSACTION_OPTIONS = {
  maxWait: 10000,
  timeout: 30000,
} as const;

@Injectable()
export class SalesService {
  private readonly logger = new Logger(SalesService.name);

  constructor(
    private readonly prisma: PrismaService,
    private readonly config: ConfigService,
    private readonly realtime: CatalogRealtimeRelayService,
    private readonly taxes: TaxService,
    @Optional()
    private readonly inventoryMutations?: InventoryMutationService,
    @Optional()
    private readonly terminalResolution?: TerminalResolutionService,
    @Optional()
    private readonly telemetry?: UsageTelemetryService,
    @Optional()
    private readonly priceLists?: PriceListsService,
  ) {}

  /**
   * Trazador de tiempos de `create()`, activado SOLO con
   * `SALES_PERF_LOG=true`. Permite medir por fase (lookups, producto, fiscal,
   * caja, transacción) sin instalar un APM. Se apaga solo: en producción
   * normal retorna `null` y no hay coste ni logs.
   */
  private salePerfTracer(itemCount: number): {
    mark: (label: string) => void;
    countInventoryMutations: (count: number) => void;
    finish: () => void;
  } | null {
    if ((process.env.SALES_PERF_LOG ?? "").trim().toLowerCase() !== "true") {
      return null;
    }
    const logger = new Logger("SalePerf");
    const startedAt = Date.now();
    let previous = startedAt;
    let inventoryMutations = 0;
    logger.log(`create.start items=${itemCount}`);
    return {
      mark: (label: string) => {
        const now = Date.now();
        logger.log(
          `create.${label} +${now - previous}ms total=${now - startedAt}ms`,
        );
        previous = now;
      },
      countInventoryMutations: (count: number) => {
        inventoryMutations += count;
      },
      finish: () => {
        const now = Date.now();
        logger.log(
          `create.done total=${now - startedAt}ms items=${itemCount} ` +
            `inventoryMutations=${inventoryMutations}`,
        );
      },
    };
  }

  private saleInclude() {
    return {
      customer: {
        select: {
          id: true,
          nombre: true,
          telefono: true,
          taxId: true,
          businessName: true,
          taxIdType: true,
        },
      },
      user: {
        select: {
          id: true,
          nombreCompleto: true,
          email: true,
        },
      },
      items: {
        include: {
          product: {
            select: {
              categoria: true,
              taxTreatment: true,
              taxRate: true,
              taxPriceMode: true,
              unitOfMeasure: {
                select: {
                  code: true,
                  name: true,
                  symbol: true,
                  allowDecimals: true,
                  precision: true,
                },
              },
            },
          },
        },
      },
      creditPayments: {
        orderBy: { paidAt: "desc" },
      },
      refunds: {
        where: { kind: "refund", isDeleted: false },
        include: {
          items: {
            select: {
              refundedSaleItemId: true,
              qty: true,
              subtotalSold: true,
            },
          },
        },
      },
    } satisfies Prisma.SaleInclude;
  }

  private decimalSignature(value: unknown, scale: number) {
    return new Prisma.Decimal(value as Prisma.Decimal.Value)
      .toDecimalPlaces(scale)
      .toFixed();
  }

  private saleItemReplaySignature(item: {
    productId?: string | null;
    productSource?: ProductSource | string | null;
    sourceProductId?: string | null;
    productName?: string | null;
    productNameSnapshot?: string | null;
    manualItemType?: string | null;
    itemTypeSnapshot?: string | null;
    qty: unknown;
    priceSoldUnit: unknown;
    originalUnitPriceSnapshot?: unknown;
  }, includeManualClassification = false, includeOriginalPrice = false) {
    const productId = item.productId?.trim() || null;
    const sourceProductId = item.sourceProductId?.trim() || null;
    const productName =
      (item.productName ?? item.productNameSnapshot ?? "").trim() || null;
    const productKey = productId
      ? { productId }
      : sourceProductId || item.productSource
        ? {
            productSource: item.productSource ?? null,
            sourceProductId,
          }
        : { productName };
    return JSON.stringify({
      productKey,
      qty: this.decimalSignature(item.qty, 6),
      priceSoldUnit: this.decimalSignature(item.priceSoldUnit, 2),
      ...(includeOriginalPrice ? { originalUnitPrice: this.decimalSignature(Prisma.Decimal.max(
        new Prisma.Decimal((item.originalUnitPriceSnapshot ?? item.priceSoldUnit) as Prisma.Decimal.Value),
        new Prisma.Decimal(item.priceSoldUnit as Prisma.Decimal.Value)), 2) } : {}),
      ...(includeManualClassification ? { manualItemType: productId || sourceProductId
        ? null : item.manualItemType ?? item.itemTypeSnapshot ?? null } : {}),
    });
  }

  private readInitialRequestSnapshot(raw: unknown, saleId: string): InitialSaleRequestSnapshot | undefined {
    if (raw == null) return undefined;
    try {
      if (typeof raw !== "object" || Array.isArray(raw)) throw new Error("Invalid snapshot");
      const value = raw as Partial<InitialSaleRequestSnapshot>;
      if (value.version !== 1 || !value.payment ||
          !(value.sourceQuotationId === null || typeof value.sourceQuotationId === "string") ||
          !(value.submittedGeneralDiscountAmount === null || typeof value.submittedGeneralDiscountAmount === "string") ||
          !Array.isArray(value.originalPriceSignatures) || !value.originalPriceSignatures.every(item => typeof item === "string")) {
        throw new Error("Unsupported snapshot");
      }
      for (const key of ["totalSold", "generalDiscountBase", "generalDiscountAmount"] as const) {
        if (typeof value[key] !== "string" || !new Prisma.Decimal(value[key]!).isFinite()) throw new Error("Invalid amount");
      }
      for (const key of ["paymentCashAmount", "paymentTransferAmount", "creditAmount", "cashReceived", "changeAmount"] as const) {
        const amount = value.payment[key];
        if (amount === null && (key === "cashReceived" || key === "changeAmount")) continue;
        if (typeof amount !== "string" || !new Prisma.Decimal(amount).isFinite()) throw new Error("Invalid payment");
      }
      return value as InitialSaleRequestSnapshot;
    } catch {
      throw new ConflictException({ code: "SALE_REPLAY_EVIDENCE_UNAVAILABLE", saleId,
        message: "La venta existe, pero no se pudo verificar su solicitud inicial. Consulta esa venta antes de repetir el cobro." });
    }
  }

  private assertIdempotentSaleReplayMatches(
    existing: {
      id: string;
      customerId?: string | null;
      cashSessionId?: string | null;
      paymentMethod?: string | null;
      totalSold?: unknown;
      discountAmount?: unknown;
      sourceQuotationId?: string | null;
      initialRequestSnapshot?: unknown;
      creditPayments?: Array<{ cashAmount: Prisma.Decimal; transferAmount: Prisma.Decimal; amount: Prisma.Decimal }>;
      paymentCashAmount?: unknown;
      paymentTransferAmount?: unknown;
      cashReceived?: unknown;
      changeAmount?: unknown;
      creditAmount?: unknown;
      fiscalVoucherType?: string | null;
      fiscalCustomerTaxId?: string | null;
      fiscalCustomerName?: string | null;
      posTicketId?: string | null;
      items?: Array<{
        productId?: string | null;
        productSource?: ProductSource | string | null;
        sourceProductId?: string | null;
        productNameSnapshot?: string | null;
        itemTypeSnapshot?: string | null;
        qty: unknown;
        priceSoldUnit: unknown;
        originalUnitPriceSnapshot?: unknown;
      }>;
    },
    dto: CreateSaleDto,
  ) {
    const mismatches: string[] = [];
    const initial = this.readInitialRequestSnapshot(existing.initialRequestSnapshot, existing.id);
    const originalSource = initial ? initial.sourceQuotationId : existing.sourceQuotationId;
    if ((initial || originalSource != null) &&
        (originalSource ?? null) !== (dto.sourceQuotationId?.trim() || null)) {
      mismatches.push("sourceQuotationId");
    }
    if (existing.totalSold !== undefined) {
      try {
        const total = new Prisma.Decimal((initial?.totalSold ?? existing.totalSold) as Prisma.Decimal.Value);
        const requestedPayment = this.normalizeSalePayment(dto, total);
        const ledger = sumCreditPaymentAmounts(existing.creditPayments ?? []);
        const breakdown = deriveSalePaymentBreakdown({
          cumulativeCash: existing.paymentCashAmount as Prisma.Decimal | undefined,
          cumulativeTransfer: existing.paymentTransferAmount as Prisma.Decimal | undefined,
          creditPaymentsCash: ledger.cash, creditPaymentsTransfer: ledger.transfer,
        });
        for (const field of ["paymentCashAmount", "paymentTransferAmount", "cashReceived", "changeAmount", "creditAmount"] as const) {
          const corePayment = field === "paymentCashAmount" || field === "paymentTransferAmount" || field === "creditAmount";
          if (dto[field] === undefined && !(initial && corePayment)) continue;
          let expected: unknown = initial ? initial.payment[field] : existing[field];
          if (!initial && existing.paymentMethod === "credit" && corePayment && existing.creditPayments !== undefined) {
            if (breakdown.invariantViolation) throw new Error("Invalid credit payment ledger");
            expected = field === "paymentCashAmount" ? breakdown.initialCash : field === "paymentTransferAmount"
              ? breakdown.initialTransfer : total.minus(breakdown.initialCash).minus(breakdown.initialTransfer);
          }
          if (expected == null && !initial) continue;
          const actual = requestedPayment[field];
          if (expected == null || actual == null) {
            if (expected != null || actual != null) mismatches.push(field);
          } else if (this.decimalSignature(expected, 2) !== this.decimalSignature(actual, 2)) {
            mismatches.push(field);
          }
        }
      } catch {
        mismatches.push("payment");
      }
    }
    if (existing.discountAmount !== undefined && existing.discountAmount !== null) {
      const commercialDiscount = (existing.items ?? []).reduce((sum, item) => {
        const qty = new Prisma.Decimal(item.qty as Prisma.Decimal.Value);
        const finalPrice = new Prisma.Decimal(item.priceSoldUnit as Prisma.Decimal.Value);
        const original = new Prisma.Decimal((item.originalUnitPriceSnapshot ?? finalPrice) as Prisma.Decimal.Value);
        return sum.plus(Prisma.Decimal.max(0,
          qty.mul(original).toDecimalPlaces(2).minus(qty.mul(finalPrice).toDecimalPlaces(2))));
      }, new Prisma.Decimal(0));
      const generalDiscount = initial ? new Prisma.Decimal(initial.generalDiscountAmount) : Prisma.Decimal.max(0,
        new Prisma.Decimal(existing.discountAmount as Prisma.Decimal.Value).minus(commercialDiscount));
      const base = initial ? new Prisma.Decimal(initial.generalDiscountBase) : (existing.items ?? []).reduce(
        (sum, item) => sum.plus(new Prisma.Decimal(item.qty as Prisma.Decimal.Value)
          .mul(item.priceSoldUnit as Prisma.Decimal.Value).toDecimalPlaces(2)), new Prisma.Decimal(0));
      const requested = new Prisma.Decimal(dto.globalDiscountAmount ?? 0).toDecimalPlaces(2);
      const effective = Prisma.Decimal.min(base, Prisma.Decimal.max(0, requested));
      const identicalSubmitted = initial?.submittedGeneralDiscountAmount != null &&
        dto.globalDiscountAmount !== undefined && requested.eq(initial.submittedGeneralDiscountAmount);
      // A legacy conversion can lose its source FK when the quote is deleted.
      // Its original request omitted this value because the quote supplied it.
      const requestedQuotation = dto.sourceQuotationId?.trim();
      if ((dto.globalDiscountAmount !== undefined || !(originalSource || requestedQuotation)) && !identicalSubmitted &&
          !generalDiscount.eq(effective)) {
        mismatches.push("globalDiscountAmount");
      }
    }
    if (dto.posTicketId?.trim() && existing.posTicketId &&
        dto.posTicketId.trim() !== existing.posTicketId) {
      mismatches.push("posTicketId");
    }
    const requestedCustomerId = dto.customerId?.trim() || null;
    const requestedCashSessionId = dto.originCashSessionId?.trim() || null;
    const requestedPaymentMethod = dto.paymentMethod?.trim() || "cash";
    const requestedVoucherType = dto.fiscalVoucherType?.trim() || null;
    const requestedTaxId = dto.fiscalCustomerTaxId?.replace(/\D/g, "") || null;
    const requestedFiscalName = dto.fiscalCustomerName?.trim() || null;
    // A selected customer's snapshot overrides the optional free-form fiscal
    // fields at creation. Replays must keep that same source of truth too.
    if (!existing.customerId && requestedTaxId && requestedTaxId !== existing.fiscalCustomerTaxId?.replace(/\D/g, "")) {
      mismatches.push("fiscalCustomerTaxId");
    }
    if (!existing.customerId && requestedFiscalName && requestedFiscalName !== existing.fiscalCustomerName?.trim()) {
      mismatches.push("fiscalCustomerName");
    }

    if (requestedCustomerId && existing.customerId !== requestedCustomerId) {
      mismatches.push("customerId");
    }
    if (
      requestedCashSessionId &&
      existing.cashSessionId !== requestedCashSessionId
    ) {
      mismatches.push("originCashSessionId");
    }
    if (
      existing.paymentMethod &&
      existing.paymentMethod !== requestedPaymentMethod
    ) {
      mismatches.push("paymentMethod");
    }
    if (
      requestedVoucherType &&
      existing.fiscalVoucherType !== requestedVoucherType
    ) {
      mismatches.push("fiscalVoucherType");
    }
    if (
      dto.expectedTotalSold !== undefined &&
      dto.expectedTotalSold !== null &&
      existing.totalSold !== undefined &&
      this.decimalSignature(existing.totalSold, 2) !==
        this.decimalSignature(dto.expectedTotalSold, 2)
    ) {
      mismatches.push("expectedTotalSold");
    }

    const existingItems = existing.items ?? [];
    if (dto.items.some(item => item.originalUnitPriceSnapshot !== undefined)) {
      const references = initial?.originalPriceSignatures ?? existingItems.map(item =>
        this.saleItemReplaySignature(item, false, true));
      const requested = dto.items.map(item => this.saleItemReplaySignature(item, false, true)).sort();
      if (JSON.stringify([...references].sort()) !== JSON.stringify(requested)) mismatches.push("originalUnitPriceSnapshot");
    }
    if (existingItems.length !== dto.items.length) {
      mismatches.push("items.length");
    } else {
      const includeManualClassification = dto.items.some(item =>
        !item.productId && !item.sourceProductId && Boolean(item.manualItemType));
      const existingSignatures = existingItems
        .map((item) => this.saleItemReplaySignature(item, includeManualClassification))
        .sort();
      const requestedSignatures = dto.items
        .map((item) => this.saleItemReplaySignature(item, includeManualClassification))
        .sort();
      for (let index = 0; index < requestedSignatures.length; index += 1) {
        if (requestedSignatures[index] !== existingSignatures[index]) {
          mismatches.push("items");
          break;
        }
      }
    }

    if (mismatches.length > 0) {
      throw new ConflictException({
        code: "IDEMPOTENCY_PAYLOAD_MISMATCH",
        message:
          "Ya existe una venta con el mismo identificador, pero el contenido del reintento no coincide.",
        saleId: existing.id,
        fields: mismatches,
      });
    }
  }

  private compatibleSaleListSelect() {
    return {
      id: true,
      userId: true,
      customerId: true,
      saleDate: true,
      note: true,
      totalSold: true,
      totalCost: true,
      totalProfit: true,
      commissionAmount: true,
      paymentMethod: true,
      paymentCashAmount: true,
      paymentTransferAmount: true,
      creditAmount: true,
      creditPaidAmount: true,
      creditBalance: true,
      creditStatus: true,
      kind: true,
      status: true,
      isDeleted: true,
      deletedAt: true,
    } satisfies Prisma.SaleSelect;
  }

  private withReturnSummary<T extends Record<string, any>>(sale: T): T {
    const items = Array.isArray(sale.items) ? sale.items : [];
    const refunds = Array.isArray(sale.refunds) ? sale.refunds : [];
    const refundedByItem = new Map<string, Prisma.Decimal>();
    let returnedAmount = new Prisma.Decimal(0);

    for (const refund of refunds) {
      returnedAmount = returnedAmount.plus(
        new Prisma.Decimal(refund.totalSold ?? 0).abs(),
      );
      for (const item of Array.isArray(refund.items) ? refund.items : []) {
        const originalItemId = item.refundedSaleItemId;
        if (!originalItemId) continue;
        refundedByItem.set(
          originalItemId,
          (refundedByItem.get(originalItemId) ?? new Prisma.Decimal(0)).plus(
            item.qty ?? 0,
          ),
        );
      }
    }

    const totalSold = new Prisma.Decimal(sale.totalSold ?? 0).abs();
    const hasItemQuantities = items.length > 0;
    let anyReturned = returnedAmount.gt(0);
    let allReturned = totalSold.gt(0) && returnedAmount.gte(totalSold);

    if (hasItemQuantities) {
      anyReturned = false;
      allReturned = true;
      for (const item of items) {
        const qty = new Prisma.Decimal(item.qty ?? 0);
        const returnedQty =
          refundedByItem.get(item.id) ?? new Prisma.Decimal(0);
        if (returnedQty.gt(0)) anyReturned = true;
        if (qty.lte(0) || returnedQty.lt(qty)) allReturned = false;
      }
    }

    const returnableAmount = Prisma.Decimal.max(
      totalSold.minus(returnedAmount),
      new Prisma.Decimal(0),
    );
    const returnStatus: ReturnStatus =
      sale.isDeleted || sale.cancelledAt || sale.status === "CANCELLED"
        ? "CANCELLED"
        : allReturned
          ? "RETURNED"
          : anyReturned
            ? "PARTIALLY_RETURNED"
            : "ACTIVE";

    return {
      ...sale,
      returnedAmount: returnedAmount.toDecimalPlaces(2),
      returnableAmount: returnableAmount.toDecimalPlaces(2),
      returnStatus,
      contributesToInvoiceCount: this.invoiceContributesToEffectiveCount({
        ...sale,
        returnStatus,
      }),
      canReturn:
        sale.kind === "invoice" &&
        returnStatus !== "CANCELLED" &&
        returnableAmount.gt(0),
    };
  }

  private withReturnSummaries<T extends Record<string, any>>(sales: T[]): T[] {
    return sales.map((sale) => this.withReturnSummary(sale));
  }

  private invoiceContributesToEffectiveCount(
    sale: Record<string, any>,
  ): boolean {
    if (sale.kind !== "invoice") return false;
    if (sale.isDeleted || sale.cancelledAt || sale.status === "CANCELLED") {
      return false;
    }
    const returnStatus = `${sale.returnStatus ?? "ACTIVE"}`.toUpperCase();
    return returnStatus !== "RETURNED" && returnStatus !== "CANCELLED";
  }

  private async countEffectiveInvoices(
    where: Prisma.SaleWhereInput,
  ): Promise<number> {
    if (typeof this.prisma.sale.count === "function") {
      return this.prisma.sale.count({ where });
    }
    const rows = await this.prisma.sale.findMany({
      where,
      select: this.effectiveInvoiceCountSelect(),
      take: 1001,
    });
    return this.withReturnSummaries(rows as Array<Record<string, any>>).filter(
      (sale) => sale.contributesToInvoiceCount,
    ).length;
  }

  private effectiveInvoiceCountSelect() {
    return {
      id: true,
      totalSold: true,
      kind: true,
      status: true,
      isDeleted: true,
      cancelledAt: true,
      items: {
        select: {
          id: true,
          qty: true,
        },
      },
      refunds: {
        where: { kind: "refund", isDeleted: false },
        select: {
          totalSold: true,
          items: {
            select: {
              refundedSaleItemId: true,
              qty: true,
              subtotalSold: true,
            },
          },
        },
      },
    } satisfies Prisma.SaleSelect;
  }

  private allocateRefundPayment(
    sale: {
      paymentMethod: string;
      totalSold: Prisma.Decimal;
      paymentCashAmount: Prisma.Decimal;
      paymentTransferAmount: Prisma.Decimal;
      creditAmount: Prisma.Decimal;
      creditPaidAmount: Prisma.Decimal;
      creditBalance: Prisma.Decimal;
      /**
       * Ledger de abonos (`sale_credit_payments`). NUNCA se suma aquí: el
       * acumulado ya está incluido en `paymentCashAmount` /
       * `paymentTransferAmount` (ver `sale-credit-payment.util.ts`). Solo se
       * mantiene para trazabilidad del contrato de lectura.
       */
      creditPayments?: Array<{
        cashAmount: Prisma.Decimal;
        transferAmount: Prisma.Decimal;
      }>;
    },
    refundTotalSold: Prisma.Decimal,
  ) {
    const refundAmount = refundTotalSold.abs().toDecimalPlaces(2);
    const originalTotal = new Prisma.Decimal(sale.totalSold).abs();
    const ratio = originalTotal.gt(0)
      ? refundAmount.div(originalTotal)
      : new Prisma.Decimal(0);
    const proportional = (value: Prisma.Decimal.Value) =>
      new Prisma.Decimal(value).mul(ratio).toDecimalPlaces(2);

    if (sale.paymentMethod === "credit") {
      // `Sale.paymentCashAmount` / `paymentTransferAmount` son ACUMULADOS:
      // pago inicial + todos los abonos posteriores. El ledger `SaleCreditPayment`
      // NO se vuelve a sumar: hacerlo duplicaba `paidTotal`, sesgaba `paidRatio`
      // y subregistraba el reembolso en el canal original (BUG de devoluciones
      // de crédito). El ledger se consume para timeline/atribución por fecha y
      // sesión, nunca para reconstruir un total ya acumulado en la venta.
      const paidCash = new Prisma.Decimal(sale.paymentCashAmount ?? 0);
      const paidTransfer = new Prisma.Decimal(sale.paymentTransferAmount ?? 0);
      const paidTotal = paidCash.plus(paidTransfer);
      const nextCreditAmount = Prisma.Decimal.max(
        new Prisma.Decimal(sale.creditAmount ?? 0).minus(refundAmount),
        new Prisma.Decimal(0),
      ).toDecimalPlaces(2);
      const reimbursablePaid = Prisma.Decimal.max(
        refundAmount.minus(sale.creditBalance),
        new Prisma.Decimal(0),
      ).toDecimalPlaces(2);
      // creditAmount is the INITIAL financed portion (total minus initial),
      // not total invoice value. A return first reduces the actual receivable;
      // only its excess over that balance is refunded from confirmed money.
      if (reimbursablePaid.gt(sale.creditPaidAmount) ||
          (reimbursablePaid.gt(0) && paidTotal.lte(0))) {
        throw new BadRequestException('Los pagos originales no permiten determinar el reembolso. Revisa el crédito antes de devolver.');
      }
      const paidRatio = paidTotal.gt(0)
        ? reimbursablePaid.div(paidTotal)
        : new Prisma.Decimal(0);
      const cash = paidCash.mul(paidRatio).toDecimalPlaces(2).neg();
      // Keep the exact refunded cents when both payment channels are present.
      const transfer = reimbursablePaid.plus(cash).neg();
      const nextCreditPaid = Prisma.Decimal.max(
        new Prisma.Decimal(sale.creditPaidAmount ?? 0).minus(reimbursablePaid),
        new Prisma.Decimal(0),
      ).toDecimalPlaces(2);
      const nextCreditBalance = Prisma.Decimal.max(
        new Prisma.Decimal(sale.creditBalance).minus(refundAmount),
        new Prisma.Decimal(0),
      ).toDecimalPlaces(2);

      return {
        paymentCashAmount: cash,
        paymentTransferAmount: transfer,
        creditAmount: nextCreditAmount.neg(),
        creditPaidAmount: reimbursablePaid.neg(),
        creditBalance: new Prisma.Decimal(0),
        originalCreditUpdate: {
          creditAmount: nextCreditAmount,
          creditPaidAmount: nextCreditPaid,
          creditBalance: nextCreditBalance,
          creditStatus: nextCreditPaid.plus(nextCreditBalance).lte(0)
            ? "none"
            : nextCreditBalance.gt(0)
              ? "open"
              : "paid",
          status:
            nextCreditBalance.lte(0)
              ? "PAID"
              : "CREDIT",
        },
      };
    }

    return {
      paymentCashAmount: proportional(sale.paymentCashAmount).neg(),
      paymentTransferAmount: proportional(sale.paymentTransferAmount).neg(),
      creditAmount: new Prisma.Decimal(0),
      creditPaidAmount: new Prisma.Decimal(0),
      creditBalance: new Prisma.Decimal(0),
      originalCreditUpdate: null,
    };
  }

  private async findManySalesWithFallback(
    where: Prisma.SaleWhereInput,
    include: Prisma.SaleInclude,
    pagination?: PagePagination,
  ) {
    const take = pagination?.take;
    const skip = pagination?.skip;
    const orderBy: Prisma.SaleOrderByWithRelationInput[] = [
      { saleDate: "desc" },
      { id: "desc" },
    ];
    try {
      const rows = await this.prisma.sale.findMany({
        where,
        orderBy,
        skip,
        take,
        include,
      });
      return this.withElectronicIdentities(where.companyId as string, rows);
    } catch (error) {
      if (!this.isSchemaMismatch(error)) throw error;
      return this.prisma.sale.findMany({
        where,
        orderBy,
        skip,
        take,
        select: this.compatibleSaleListSelect(),
      });
    }
  }

  /** Legacy NULL intents use linked documents, never ITBIS, as fiscal identity. */
  private async withElectronicIdentities<T extends Record<string, any>>(companyId: string, rows: T[]) {
    const ids = rows.filter(row => row.kind === "invoice" && !row.fiscalVoucherType).map(row => row.id as string);
    const linked = new Set<string>();
    for (let start = 0; start < ids.length; start += 200) {
      const documents = await this.prisma.ecfElectronicDocument.findMany({
        where: { companyId, sourceType: "SALE", sourceId: { in: ids.slice(start, start + 200) }, documentType: { in: ["E31", "E32"] } },
        select: { sourceId: true },
      });
      documents.forEach(document => { if (document.sourceId) linked.add(document.sourceId); });
    }
    return rows.map(row => ({ ...row, hasElectronicFiscalDocument:
      row.fiscalVoucherType !== "NORMAL" && (["E31", "E32"].includes(row.fiscalVoucherType) || linked.has(row.id)) }));
  }

  private async salesListPage(
    rows: Array<Record<string, any>>,
    pagination: PagePagination,
  ): Promise<PageResult<Record<string, any>>> {
    const pageRows = rows.slice(0, pagination.limit);
    const items = await this.withReturnSummaries(pageRows);
    const hasMore = rows.length > pagination.limit;
    return {
      items,
      page: pagination.page,
      limit: pagination.limit,
      // En modo legacy el conjunto recibido es completo; en modo paginado el
      // total real exigiria un count() extra, asi que queda null en vez de
      // inventar un numero.
      total: pagination.explicit ? null : rows.length,
      hasMore,
      nextPage: hasMore ? pagination.page + 1 : null,
    };
  }

  private isSchemaMismatch(error: unknown) {
    if (error instanceof Prisma.PrismaClientKnownRequestError) {
      return error.code === "P2021" || error.code === "P2022";
    }

    if (typeof error === "object" && error !== null) {
      const value = error as { code?: unknown; message?: unknown };
      const code = typeof value.code === "string" ? value.code : "";
      const message = typeof value.message === "string" ? value.message : "";
      return (
        code === "P2021" ||
        code === "P2022" ||
        message.includes("does not exist in the current database") ||
        message.toLowerCase().includes("column")
      );
    }

    return false;
  }

  private inventoryMutationService() {
    return this.inventoryMutations ?? new InventoryMutationService(this.prisma);
  }

  private terminalResolutionService() {
    return (
      this.terminalResolution ?? new TerminalResolutionService(this.prisma)
    );
  }

  private async resolveLegacyCancellationWarehouse(
    tx: Prisma.TransactionClient,
    companyId: string,
  ): Promise<ResolvedSaleWarehouse> {
    const zeroConfigState = await tx.inventoryZeroConfigState.findUnique({
      where: { companyId },
      select: { status: true, warehouseId: true },
    });
    if (zeroConfigState?.status !== "completed") {
      throw new BadRequestException(
        "La venta historica no tiene almacen y la compania no tiene backfill W3 completado.",
      );
    }

    const warehouse = zeroConfigState.warehouseId
      ? await tx.warehouse.findFirst({
          where: { id: zeroConfigState.warehouseId, companyId, isActive: true },
          select: { id: true, name: true, code: true },
        })
      : (
          await this.terminalResolutionService().resolveForSale(tx, {
            companyId,
          })
        ).warehouse;
    if (!warehouse) {
      throw new BadRequestException(
        "No se encontro el almacen legacy W3 para restaurar la venta.",
      );
    }
    return warehouse;
  }

  private async returnQuantityMaps(
    tx: Prisma.TransactionClient,
    companyId: string,
    saleId: string,
    originalSaleItemIds: string[],
  ) {
    const zero = () => new Prisma.Decimal(0);
    const financialReturned = new Map<string, Prisma.Decimal>();
    const financialAmounts = new Map<string, RefundMoneyPrevious>();
    const inventoryReturned = new Map<string, Prisma.Decimal>();
    if (originalSaleItemIds.length === 0) {
      return { financialReturned, inventoryReturned, financialAmounts };
    }

    const financialRows = await tx.saleItem.groupBy({
      by: ["refundedSaleItemId"],
      where: {
        refundedSaleItemId: { in: originalSaleItemIds },
        sale: {
          companyId,
          refundedSaleId: saleId,
          kind: "refund",
          isDeleted: false,
        },
      },
      _sum: { qty: true, subtotalSold: true, taxAmount: true, subtotalCost: true, grossAmount: true, lineDiscountAmount: true },
    });
    for (const row of financialRows) {
      if (!row.refundedSaleItemId) continue;
      financialReturned.set(
        row.refundedSaleItemId,
        new Prisma.Decimal(row._sum.qty ?? 0),
      );
      financialAmounts.set(row.refundedSaleItemId, {
        qty: new Prisma.Decimal(row._sum.qty ?? 0),
        subtotalSold: new Prisma.Decimal(row._sum.subtotalSold ?? 0).abs(),
        taxAmount: new Prisma.Decimal(row._sum.taxAmount ?? 0).abs(),
        subtotalCost: new Prisma.Decimal(row._sum.subtotalCost ?? 0).abs(),
        grossAmount: new Prisma.Decimal(row._sum.grossAmount ?? 0).abs(),
        lineDiscountAmount: new Prisma.Decimal(row._sum.lineDiscountAmount ?? 0).abs(),
      });
    }

    const refundItems = await tx.saleItem.findMany({
      where: {
        refundedSaleItemId: { in: originalSaleItemIds },
        sale: {
          companyId,
          refundedSaleId: saleId,
          kind: "refund",
          isDeleted: false,
        },
      },
      select: { id: true, refundedSaleItemId: true },
    });
    const refundItemToOriginal = new Map(
      refundItems
        .filter((item) => item.refundedSaleItemId)
        .map((item) => [item.id, item.refundedSaleItemId!]),
    );

    if (refundItemToOriginal.size > 0) {
      const movementRows = await tx.inventoryMovement.groupBy({
        by: ["sourceItemId"],
        where: {
          companyId,
          type: InventoryMovementType.RETURN,
          sourceItemId: { in: [...refundItemToOriginal.keys()] },
        },
        _sum: { quantityDelta: true },
      });
      for (const row of movementRows) {
        if (!row.sourceItemId) continue;
        const originalItemId = refundItemToOriginal.get(row.sourceItemId);
        if (!originalItemId) continue;
        inventoryReturned.set(
          originalItemId,
          (inventoryReturned.get(originalItemId) ?? zero()).plus(
            row._sum.quantityDelta ?? 0,
          ),
        );
      }
    }

    const legacyMovementRows = await tx.inventoryMovement.groupBy({
      by: ["sourceItemId"],
      where: {
        companyId,
        type: InventoryMovementType.RETURN,
        sourceType: "SALE_RETURN",
        sourceId: saleId,
        sourceItemId: { in: originalSaleItemIds },
      },
      _sum: { quantityDelta: true },
    });
    for (const row of legacyMovementRows) {
      if (!row.sourceItemId) continue;
      inventoryReturned.set(
        row.sourceItemId,
        (inventoryReturned.get(row.sourceItemId) ?? zero()).plus(
          row._sum.quantityDelta ?? 0,
        ),
      );
    }

    return { financialReturned, inventoryReturned, financialAmounts };
  }

  private async lockReturnableSale(
    tx: Prisma.TransactionClient,
    companyId: string,
    saleId: string,
  ) {
    const executeRawUnsafe = (
      tx as unknown as {
        $executeRawUnsafe?: (
          query: string,
          ...values: unknown[]
        ) => Promise<unknown>;
      }
    ).$executeRawUnsafe;
    if (!executeRawUnsafe) return;
    await executeRawUnsafe.call(
      tx,
      "SELECT pg_advisory_xact_lock(hashtext($1))",
      `${companyId}:${saleId}`,
    );
  }

  private resolveUploadDir() {
    const fromEnv = (this.config.get<string>("UPLOAD_DIR") ?? "").trim();
    const volumeDir = "/uploads";
    const volumeExists = fs.existsSync(volumeDir);

    if (fromEnv) {
      if ((fromEnv === "./uploads" || fromEnv === "uploads") && volumeExists) {
        return volumeDir;
      }
      return fromEnv;
    }

    return volumeExists ? volumeDir : path.join(process.cwd(), "uploads");
  }

  private publicBaseUrl(requestBaseUrl?: string) {
    const raw =
      (this.config.get<string>("PUBLIC_BASE_URL") ?? "").trim() ||
      (this.config.get<string>("API_BASE_URL") ?? "").trim() ||
      (process.env.PUBLIC_BASE_URL ?? "").trim() ||
      (process.env.API_BASE_URL ?? "").trim() ||
      (requestBaseUrl ?? "").trim();

    return raw.replace(/\/+$/, "");
  }

  private sanitizePdfFileName(value: string, fallback: string) {
    const source = (value || fallback).trim() || fallback;
    const base = path
      .basename(source)
      .replace(/[^a-zA-Z0-9._-]+/g, "_")
      .replace(/^_+|_+$/g, "");
    const withExt = base.toLowerCase().endsWith(".pdf") ? base : `${base}.pdf`;
    return withExt || fallback;
  }

  private parsePdfBase64(value: string) {
    const trimmed = (value ?? "").trim();
    if (!trimmed) {
      throw new BadRequestException("Debes enviar el PDF de la factura.");
    }

    const base64 = trimmed.startsWith("data:")
      ? trimmed.slice(trimmed.indexOf(",") + 1)
      : trimmed;

    const bytes = Buffer.from(base64, "base64");
    if (!bytes.length) {
      throw new BadRequestException("El PDF de la factura llegó vacío.");
    }

    const maxPdfBytes = 8 * 1024 * 1024;
    if (bytes.length > maxPdfBytes) {
      throw new BadRequestException(
        "El PDF de la factura supera el límite de 8 MB.",
      );
    }

    return bytes;
  }

  async resolvePublicInvoicePdfDownload(saleId: string, fileName: string) {
    const safeSaleId = (saleId ?? "").trim();
    const safeFileName = this.sanitizePdfFileName(
      fileName ?? "",
      "factura.pdf",
    );
    if (!safeSaleId || safeSaleId.includes("/") || safeSaleId.includes("\\")) {
      throw new NotFoundException("PDF de factura no encontrado.");
    }

    const absolutePath = path.join(
      this.resolveUploadDir(),
      "facturas",
      safeSaleId,
      safeFileName,
    );

    if (!fs.existsSync(absolutePath)) {
      throw new NotFoundException("PDF de factura no encontrado.");
    }

    return {
      absolutePath,
      fileName: safeFileName,
    };
  }

  async listMine(
    user: TenantUser,
    from?: string,
    to?: string,
    customerId?: string,
    includeDeleted = false,
    limit?: number,
    page?: number,
  ) {
    const companyId = requireTenant(user);
    const pagination = normalizePagePagination({ limit, page });
    const expectsPageEnvelope = limit !== undefined || page !== undefined;
    const normalizedCustomerId = customerId?.trim();
    const where: Prisma.SaleWhereInput = {
      companyId,
      ...(includeDeleted ? {} : { isDeleted: false }),
      ...(normalizedCustomerId ? { customerId: normalizedCustomerId } : {}),
      ...this.buildDateRange(from, to),
    };

    const include = this.saleInclude();
    const rows = await this.findManySalesWithFallback(
      where,
      {
        customer: include.customer,
        user: include.user,
        items: include.items,
        refunds: include.refunds,
      },
      pagination,
    );
    const result = await this.salesListPage(
      rows as Array<Record<string, any>>,
      pagination,
    );
    return expectsPageEnvelope ? result : result.items;
  }

  async listInvoices(
    user: TenantUser,
    from?: string,
    to?: string,
    customerId?: string,
    includeDeleted = false,
    limit?: number,
    page?: number,
  ) {
    const companyId = requireTenant(user);
    const pagination = normalizePagePagination({ limit, page });
    const expectsPageEnvelope = limit !== undefined || page !== undefined;
    const normalizedCustomerId = customerId?.trim();
    const where: Prisma.SaleWhereInput = {
      companyId,
      kind: "invoice",
      ...(includeDeleted ? {} : { isDeleted: false }),
      ...(normalizedCustomerId ? { customerId: normalizedCustomerId } : {}),
      ...this.buildDateRange(from, to),
    };

    const rows = await this.findManySalesWithFallback(
      where,
      this.saleInclude(),
      pagination,
    );
    const result = await this.salesListPage(
      rows as Array<Record<string, any>>,
      pagination,
    );
    return expectsPageEnvelope ? result : result.items;
  }

  async listByUser(
    user: TenantUser,
    userId: string,
    from?: string,
    to?: string,
    customerId?: string,
    includeDeleted = false,
  ) {
    const companyId = requireTenant(user);
    const normalizedUserId = userId?.trim();
    const normalizedCustomerId = customerId?.trim();
    const where: Prisma.SaleWhereInput = {
      companyId,
      ...(normalizedUserId ? { userId: normalizedUserId } : {}),
      ...(includeDeleted ? {} : { isDeleted: false }),
      ...(normalizedCustomerId ? { customerId: normalizedCustomerId } : {}),
      ...this.buildDateRange(from, to),
    };

    const rows = await this.prisma.sale.findMany({
      where,
      orderBy: [{ saleDate: "desc" }, { id: "desc" }],
      include: this.saleInclude(),
      take: 200,
    });
    return this.withReturnSummaries(await this.withElectronicIdentities(companyId, rows as Array<Record<string, any>>));
  }

  async summaryMine(
    user: TenantUser,
    from?: string,
    to?: string,
    customerId?: string,
  ) {
    const companyId = requireTenant(user);
    const normalizedCustomerId = customerId?.trim();
    const dateRange = this.buildDateRange(from, to);
    const baseWhere: Prisma.SaleWhereInput = {
      companyId,
      ...(normalizedCustomerId ? { customerId: normalizedCustomerId } : {}),
    };

    try {
      return await this.summarizeSalesTotals(baseWhere, dateRange);
    } catch (error) {
      if (!this.isSchemaMismatch(error)) throw error;
    }

    return {
      totalSales: 0,
      totalSold: 0,
      totalCost: 0,
      totalProfit: 0,
      totalCommission: 0,
      commissionRate: 0.1,
    };
  }

  async summaryByUser(
    user: TenantUser,
    from?: string,
    to?: string,
    userId?: string,
  ) {
    const companyId = requireTenant(user);
    const dateRange = this.buildDateRange(from, to);
    const baseWhere: Prisma.SaleWhereInput = {
      companyId,
      ...(userId ? { userId } : {}),
    };
    let items: Array<{
      userId: string;
      userName: string;
      userEmail: string;
      totalSales: number;
      totalSold: number;
      totalProfit: number;
      totalCommission: number;
    }> = [];

    try {
      items = await this.summarizeSalesByUser(baseWhere, dateRange);
    } catch (error) {
      if (!this.isSchemaMismatch(error)) throw error;
      items = [];
    }

    const totals = items.reduce(
      (acc, row) => {
        acc.totalSales += row.totalSales;
        acc.totalSold += row.totalSold;
        acc.totalProfit += row.totalProfit;
        acc.totalCommission += row.totalCommission;
        return acc;
      },
      { totalSales: 0, totalSold: 0, totalProfit: 0, totalCommission: 0 },
    );

    return { items, totals, commissionRate: 0.1 };
  }

  private activeInvoiceWhere(
    baseWhere: Prisma.SaleWhereInput,
    dateRange: { saleDate?: Prisma.DateTimeFilter },
  ): Prisma.SaleWhereInput {
    return {
      ...baseWhere,
      kind: "invoice",
      isDeleted: false,
      ...dateRange,
    };
  }

  private refundWhere(
    baseWhere: Prisma.SaleWhereInput,
    dateRange: { saleDate?: Prisma.DateTimeFilter },
  ): Prisma.SaleWhereInput {
    return {
      ...baseWhere,
      kind: "refund",
      isDeleted: false,
      ...dateRange,
    };
  }

  private static readonly ZERO_REFUND_OFFSETS = {
    totalSold: 0,
    totalCost: 0,
    totalProfit: 0,
    commissionAmount: 0,
  };

  private historicalCancellationWhere(
    baseWhere: Prisma.SaleWhereInput,
    dateRange: { saleDate?: Prisma.DateTimeFilter },
  ): Prisma.SaleWhereInput | null {
    const range = dateRange.saleDate;
    if (!range?.gte || !range?.lt) return null;
    return {
      ...baseWhere,
      kind: "invoice",
      isDeleted: true,
      deletedAt: { gte: range.gte, lt: range.lt },
      // Same temporal policy as ReportsService.salesOverview: only reverse
      // sales from a previous period in the cancellation period.
      saleDate: { lt: range.gte },
    };
  }

  /**
   * Refunds (dated inside the period) that belong to sales cancelled inside the
   * same period. A cancelled sale is reversed by its own row/sum; counting its
   * refunds on top would reverse the returned portion twice. Grouped by seller
   * so the per-user breakdown stays consistent with the global totals.
   */
  private async cancelledRefundOffsets(
    baseWhere: Prisma.SaleWhereInput,
    dateRange: { saleDate?: Prisma.DateTimeFilter },
  ) {
    const range = dateRange.saleDate;
    if (!range?.gte || !range?.lt) return [];
    if (typeof (this.prisma as any).$queryRaw !== "function") {
      return this.cancelledRefundOffsetsLegacyForTests(baseWhere, dateRange);
    }

    const companyId = baseWhere.companyId as string;
    const userId =
      typeof baseWhere.userId === "string" ? baseWhere.userId : null;
    const customerId =
      typeof baseWhere.customerId === "string" ? baseWhere.customerId : null;
    const userFilter = userId
      ? Prisma.sql`AND refund."userId" = ${userId}::uuid AND cancelled."userId" = ${userId}::uuid`
      : Prisma.empty;
    const customerFilter = customerId
      ? Prisma.sql`AND refund."customerId" = ${customerId}::uuid AND cancelled."customerId" = ${customerId}::uuid`
      : Prisma.empty;

    const rows = await this.prisma.$queryRaw<
      Array<{
        userId: string;
        totalSold: string;
        totalCost: string;
        totalProfit: string;
        commissionAmount: string;
      }>
    >`
      SELECT
        cancelled."userId"::text AS "userId",
        COALESCE(SUM(refund."totalSold"), 0)::text AS "totalSold",
        COALESCE(SUM(refund."totalCost"), 0)::text AS "totalCost",
        COALESCE(SUM(refund."totalProfit"), 0)::text AS "totalProfit",
        COALESCE(SUM(refund."commissionAmount"), 0)::text AS "commissionAmount"
      FROM "Sale" refund
      INNER JOIN "Sale" cancelled
        ON cancelled.id = refund."refunded_sale_id"
       AND cancelled.company_id = refund.company_id
      WHERE refund.company_id = ${companyId}::uuid
        AND refund.kind = 'refund'
        AND refund."isDeleted" = false
        AND refund."saleDate" >= ${range.gte}
        AND refund."saleDate" < ${range.lt}
        AND cancelled.kind = 'invoice'
        AND cancelled."isDeleted" = true
        AND cancelled."deletedAt" >= ${range.gte}
        AND cancelled."deletedAt" < ${range.lt}
        ${userFilter}
        ${customerFilter}
      GROUP BY cancelled."userId"
    `;

    return rows.map((row) => ({
      // Attributed to the seller who owned the cancelled sale, because that
      // is whose cancellation reversal was overstated.
      userId: row.userId,
      totalSold: this.toNumber(row.totalSold),
      totalCost: this.toNumber(row.totalCost),
      totalProfit: this.toNumber(row.totalProfit),
      commissionAmount: this.toNumber(row.commissionAmount),
    }));
  }

  private async cancelledRefundOffsetsLegacyForTests(
    baseWhere: Prisma.SaleWhereInput,
    dateRange: { saleDate?: Prisma.DateTimeFilter },
  ) {
    const range = dateRange.saleDate;
    if (!range?.gte || !range?.lt) return [];
    const readSales = (this.prisma.sale as any).findMany as
      | ((args: unknown) => Promise<Array<{ id: string; userId: string }>>)
      | undefined;
    if (typeof readSales !== "function") return [];

    const cancelledSales = await readSales({
      where: {
        ...baseWhere,
        kind: "invoice",
        isDeleted: true,
        deletedAt: { gte: range.gte, lt: range.lt },
      },
      select: { id: true, userId: true },
    });
    if (cancelledSales.length === 0) return [];

    const rows = await this.prisma.sale.groupBy({
      by: ["refundedSaleId"],
      where: {
        ...baseWhere,
        kind: "refund",
        isDeleted: false,
        refundedSaleId: { in: cancelledSales.map((sale) => sale.id) },
        ...dateRange,
      },
      _sum: {
        totalSold: true,
        totalCost: true,
        totalProfit: true,
        commissionAmount: true,
      },
    });
    const ownerBySaleId = new Map(
      cancelledSales.map((sale) => [sale.id, sale.userId]),
    );
    return rows
      .filter((row) => row.refundedSaleId)
      .map((row) => ({
        userId: ownerBySaleId.get(row.refundedSaleId as string) ?? "",
        totalSold: this.toNumber(row._sum.totalSold),
        totalCost: this.toNumber(row._sum.totalCost),
        totalProfit: this.toNumber(row._sum.totalProfit),
        commissionAmount: this.toNumber(row._sum.commissionAmount),
      }));
  }

  private sumRefundOffsets(
    rows: Array<{
      totalSold: number;
      totalCost: number;
      totalProfit: number;
      commissionAmount: number;
    }>,
  ) {
    return rows.reduce(
      (acc, row) => ({
        totalSold: acc.totalSold + row.totalSold,
        totalCost: acc.totalCost + row.totalCost,
        totalProfit: acc.totalProfit + row.totalProfit,
        commissionAmount: acc.commissionAmount + row.commissionAmount,
      }),
      { ...SalesService.ZERO_REFUND_OFFSETS },
    );
  }

  private async summarizeSalesTotals(
    baseWhere: Prisma.SaleWhereInput,
    dateRange: { saleDate?: Prisma.DateTimeFilter },
  ) {
    const activeWhere = this.activeInvoiceWhere(baseWhere, dateRange);
    const refundWhere = this.refundWhere(baseWhere, dateRange);
    const cancellationWhere = this.historicalCancellationWhere(
      baseWhere,
      dateRange,
    );
    const empty = {
      _sum: {
        totalSold: null,
        totalCost: null,
        totalProfit: null,
        commissionAmount: null,
      },
    };

    const [active, refund, cancelled, totalSales, refundOffsets] =
      await Promise.all([
        this.prisma.sale.aggregate({
          where: activeWhere,
          _sum: {
            totalSold: true,
            totalCost: true,
            totalProfit: true,
            commissionAmount: true,
          },
        }),
        this.prisma.sale.aggregate({
          where: refundWhere,
          _sum: {
            totalSold: true,
            totalCost: true,
            totalProfit: true,
            commissionAmount: true,
          },
        }),
        cancellationWhere
          ? this.prisma.sale.aggregate({
              where: cancellationWhere,
              _sum: {
                totalSold: true,
                totalCost: true,
                totalProfit: true,
                commissionAmount: true,
              },
            })
          : Promise.resolve(empty),
        this.countEffectiveInvoices(activeWhere),
        cancellationWhere
          ? this.cancelledRefundOffsets(baseWhere, dateRange)
          : Promise.resolve([]),
      ]);

    // A cancelled sale is reversed by its own sum. Refunds already counted in
    // this period were consumed by that reversal, so only the remaining part of
    // the sale must be reversed here (never the full total twice).
    const offsets = this.sumRefundOffsets(refundOffsets);

    return {
      totalSales,
      totalSold:
        this.toNumber(active._sum.totalSold) +
        this.toNumber(refund._sum.totalSold) -
        (this.toNumber(cancelled._sum.totalSold) + offsets.totalSold),
      totalCost:
        this.toNumber(active._sum.totalCost) +
        this.toNumber(refund._sum.totalCost) -
        (this.toNumber(cancelled._sum.totalCost) + offsets.totalCost),
      totalProfit:
        this.toNumber(active._sum.totalProfit) +
        this.toNumber(refund._sum.totalProfit) -
        (this.toNumber(cancelled._sum.totalProfit) + offsets.totalProfit),
      totalCommission:
        this.toNumber(active._sum.commissionAmount) +
        this.toNumber(refund._sum.commissionAmount) -
        (this.toNumber(cancelled._sum.commissionAmount) +
          offsets.commissionAmount),
      commissionRate: 0.1,
    };
  }

  private async summarizeSalesByUser(
    baseWhere: Prisma.SaleWhereInput,
    dateRange: { saleDate?: Prisma.DateTimeFilter },
  ) {
    type SalesSummaryRow = {
      userId: string;
      totalSold: Prisma.Decimal;
      totalProfit: Prisma.Decimal;
      commissionAmount: Prisma.Decimal;
    };
    const cancellationWhere = this.historicalCancellationWhere(
      baseWhere,
      dateRange,
    );
    const [active, refund, cancelled, refundOffsets] = await Promise.all([
      this.prisma.sale.groupBy({
        by: ["userId"],
        where: this.activeInvoiceWhere(baseWhere, dateRange),
        _count: { _all: true },
        _sum: {
          totalSold: true,
          totalProfit: true,
          commissionAmount: true,
        },
      }),
      this.prisma.sale.groupBy({
        by: ["userId"],
        where: this.refundWhere(baseWhere, dateRange),
        _sum: {
          totalSold: true,
          totalProfit: true,
          commissionAmount: true,
        },
      }),
      cancellationWhere
        ? this.prisma.sale.groupBy({
            by: ["userId"],
            where: cancellationWhere,
            _sum: {
              totalSold: true,
              totalProfit: true,
              commissionAmount: true,
            },
          })
        : Promise.resolve([]),
      cancellationWhere
        ? this.cancelledRefundOffsets(baseWhere, dateRange)
        : Promise.resolve([]),
    ]);
    const rows = new Map<
      string,
      {
        userId: string;
        totalSales: number;
        totalSold: number;
        totalProfit: number;
        totalCommission: number;
      }
    >();
    const apply = (row: SalesSummaryRow, sign: 1 | -1, countSales: number) => {
      const current = rows.get(row.userId) ?? {
        userId: row.userId,
        totalSales: 0,
        totalSold: 0,
        totalProfit: 0,
        totalCommission: 0,
      };
      current.totalSales += countSales;
      current.totalSold += sign * this.toNumber(row.totalSold);
      current.totalProfit += sign * this.toNumber(row.totalProfit);
      current.totalCommission += sign * this.toNumber(row.commissionAmount);
      rows.set(row.userId, current);
    };
    active.forEach((row) => {
      apply(
        {
          userId: row.userId,
          totalSold: row._sum.totalSold ?? new Prisma.Decimal(0),
          totalProfit: row._sum.totalProfit ?? new Prisma.Decimal(0),
          commissionAmount: row._sum.commissionAmount ?? new Prisma.Decimal(0),
        },
        1,
        row._count._all,
      );
    });
    refund.forEach((row) =>
      apply(
        {
          userId: row.userId,
          totalSold: row._sum.totalSold ?? new Prisma.Decimal(0),
          totalProfit: row._sum.totalProfit ?? new Prisma.Decimal(0),
          commissionAmount: row._sum.commissionAmount ?? new Prisma.Decimal(0),
        },
        1,
        0,
      ),
    );
    cancelled.forEach((row) =>
      apply(
        {
          userId: row.userId,
          totalSold: row._sum.totalSold ?? new Prisma.Decimal(0),
          totalProfit: row._sum.totalProfit ?? new Prisma.Decimal(0),
          commissionAmount: row._sum.commissionAmount ?? new Prisma.Decimal(0),
        },
        -1,
        0,
      ),
    );
    // Refunds of a cancelled sale were already consumed by that sale's
    // reversal, so they must not be subtracted a second time.
    refundOffsets.forEach((offset) => {
      const current = rows.get(offset.userId);
      if (!current) return;
      current.totalSold -= offset.totalSold;
      current.totalProfit -= offset.totalProfit;
      current.totalCommission -= offset.commissionAmount;
    });

    const userIds = [...rows.keys()];
    const users = userIds.length
      ? await this.prisma.user.findMany({
          where: {
            id: { in: userIds },
            companyId: baseWhere.companyId as string,
          },
          select: { id: true, email: true, nombreCompleto: true },
        })
      : [];
    const userMap = new Map(users.map((user) => [user.id, user]));

    return [...rows.values()].map((row) => {
      const user = userMap.get(row.userId);
      return {
        userId: row.userId,
        userName: user?.nombreCompleto ?? "Usuario",
        userEmail: user?.email ?? "",
        totalSales: row.totalSales,
        totalSold: row.totalSold,
        totalProfit: row.totalProfit,
        totalCommission: row.totalCommission,
      };
    });
  }

  async create(
    user: TenantUser,
    dto: CreateSaleDto,
    requestMetadata?: FinancialClientMetadata,
  ) {
    const companyId = requireTenant(user);
    if (!dto.items.length) {
      throw new BadRequestException("La venta requiere al menos 1 item");
    }
    const perf = this.salePerfTracer(dto.items.length);

    // Confirmed identities are independent from mutable/deleted source records.
    const clientRequestId = dto.clientRequestId?.trim() || null;
    if (clientRequestId) {
      const existing = await this.prisma.sale.findFirst({
        where: { companyId, clientRequestId }, include: this.saleInclude(),
      });
      if (existing) {
        this.assertIdempotentSaleReplayMatches(existing, dto);
        return existing;
      }
    }

    const sourceQuotationId = dto.sourceQuotationId?.trim() || null;
    const sourceQuotation = sourceQuotationId
      ? await this.prisma.cotizacion.findFirst({
          where: { id: sourceQuotationId, companyId },
          include: { items: { orderBy: { createdAt: "asc" } } },
        })
      : null;
    if (sourceQuotationId && !sourceQuotation) {
      throw new BadRequestException("Cotización inválida para esta empresa.");
    }

    if (sourceQuotationId) {
      const existingFromQuotation = await this.prisma.sale.findFirst({
        where: {
          companyId,
          sourceQuotationId,
          kind: "invoice",
          isDeleted: false,
        },
        include: this.saleInclude(),
      });
      if (existingFromQuotation) {
        if (dto.clientRequestId?.trim() && existingFromQuotation.clientRequestId === dto.clientRequestId.trim()) {
          this.assertIdempotentSaleReplayMatches(existingFromQuotation, dto);
          return existingFromQuotation;
        }
        throw this.quotationAlreadyInvoiced(existingFromQuotation.id);
      }
    }

    perf?.mark("document_lookups");
    const customerId =
      dto.customerId?.trim() || sourceQuotation?.customerId || null;
    const saleOccurredAt = this.resolveSaleOccurredAt(dto.saleOccurredAt);

    const posTicketId = posTicketCheckoutIdentity(dto, requestMetadata);
    if (posTicketId && await this.prisma.sale.findFirst({
      where: { companyId, posTicketId }, select: { id: true },
    })) {
      throw posTicketAlreadySettled();
    }

    let customerFiscalSnapshot: {
      nombre: string;
      telefono: string;
      taxId: string | null;
      businessName: string | null;
      direccion: string | null;
    } | null = null;
    if (customerId) {
      try {
        const customer = await this.prisma.client.findFirst({
          where: { id: customerId, companyId, isDeleted: false },
          select: {
            nombre: true,
            telefono: true,
            taxId: true,
            businessName: true,
            direccion: true,
          },
        });
        if (!customer) {
          throw new BadRequestException("Cliente inválido");
        }
        customerFiscalSnapshot = customer;
      } catch (error) {
        if (!this.isSchemaMismatch(error)) throw error;
      }
    }

    perf?.mark("core_lookups");
    const [companySnapshot, appConfigSnapshot] = await Promise.all([
      this.prisma.company.findFirst({
        where: { id: companyId },
        select: {
          name: true,
          inventoryEnabled: true,
          wholesalePriceListsEnabled: true,
        },
      }),
      this.prisma.appConfig.findFirst({
        where: { companyId },
        select: {
          companyName: true,
          rnc: true,
          address: true,
          phone: true,
        },
      }),
    ]);
    const issuerNameSnapshot =
      appConfigSnapshot?.companyName?.trim() ||
      companySnapshot?.name?.trim() ||
      null;
    const issuerTaxIdSnapshot = appConfigSnapshot?.rnc?.trim() || null;
    const issuerAddressSnapshot = appConfigSnapshot?.address?.trim() || null;
    const issuerPhoneSnapshot = appConfigSnapshot?.phone?.trim() || null;
    const issuerEmailSnapshot = null;

    const productIds = Array.from(
      new Set(
        (sourceQuotation
          ? sourceQuotation.items.map((item) => item.productId)
          : dto.items.map((item) => item.productId)
        ).filter((id): id is string => Boolean(id)),
      ),
    );

    let products: Array<{
      id: string;
      nombre: string;
      imagen: string | null;
      costo: Prisma.Decimal;
      stock: Prisma.Decimal;
      taxTreatment: "INHERIT" | "TAXABLE" | "EXEMPT";
      taxRate: Prisma.Decimal | null;
      taxPriceMode: "NO_TAX" | "TAX_ADDED" | "TAX_INCLUDED" | null;
      itemType?: ProductItemType;
      trackInventory?: boolean;
      unitOfMeasure: UnitOfMeasureSnapshot | null;
    }> = [];
    if (productIds.length) {
      try {
        products = await this.prisma.product.findMany({
          where: { id: { in: productIds }, companyId, archivedAt: null },
          select: {
            id: true,
            nombre: true,
            imagen: true,
            costo: true,
            stock: true,
            taxTreatment: true,
            taxRate: true,
            taxPriceMode: true,
            itemType: true,
            trackInventory: true,
            unitOfMeasure: {
              select: {
                code: true,
                name: true,
                symbol: true,
                allowDecimals: true,
                precision: true,
              },
            },
          },
        });
      } catch (error) {
        if (!this.isSchemaMismatch(error)) throw error;
        products = [];
      }
    }

    const productMap = new Map(
      products.map((product) => [product.id, product]),
    );

    // Declaraciones del vendedor alineadas con las partidas manuales de la
    // cotización por contenido, no por posición: el orden guardado no está
    // garantizado cuando varias filas comparten `createdAt`.
    const quotationManualTypes = sourceQuotation
      ? resolveQuotationLineClassifications(
          dto.items,
          sourceQuotation.items.map((item) => ({
            productId: item.productId,
            productNameSnapshot: item.productNameSnapshot,
            qty: item.qty,
            unitPrice: item.unitPrice,
          })),
        )
      : [];

    let normalizedItems: NormalizedSaleItem[] = sourceQuotation
      ? sourceQuotation.items.map((item, index) => {
          const qty = new Prisma.Decimal(item.qty);
          const priceSoldUnit = new Prisma.Decimal(item.unitPrice);
          const costUnitSnapshot = new Prisma.Decimal(
            item.costUnitSnapshot ?? 0,
          );
          const subtotalCost = item.subtotalCost ?? qty.mul(costUnitSnapshot);
          const lineTotal = new Prisma.Decimal(item.lineTotal);
          return {
            productId: item.productId,
            productSource: item.productSource,
            sourceProductId: item.sourceProductId,
            productNameSnapshot: item.productNameSnapshot,
            productImageSnapshot: item.productImageSnapshot,
            qty,
            unitCodeSnapshot: item.unitCodeSnapshot,
            unitNameSnapshot: item.unitNameSnapshot,
            unitSymbolSnapshot: item.unitSymbolSnapshot,
            unitPrecisionSnapshot: item.unitPrecisionSnapshot,
            priceSoldUnit,
            originalUnitPriceSnapshot: item.originalUnitPriceSnapshot ?? undefined,
            appliedPriceListId: item.appliedPriceListId ?? null,
            appliedPriceListNameSnapshot:
              item.appliedPriceListNameSnapshot ?? null,
            appliedPricingRuleId: item.appliedPricingRuleId ?? null,
            appliedPricingRuleMode: item.appliedPricingRuleMode ?? null,
            appliedPricingSnapshot: item.appliedPricingSnapshot ?? undefined,
            costUnitSnapshot,
            subtotalSold: lineTotal,
            subtotalCost,
            profit: lineTotal.minus(subtotalCost),
            taxTreatment: item.taxTreatment,
            taxRate: item.taxRate,
            taxPriceMode: item.taxPriceMode,
            grossAmount: item.grossAmount,
            lineDiscountAmount: item.lineDiscountAmount,
            taxableBase: item.taxableBase,
            taxAmount: item.taxAmount,
            exemptAmount: item.exemptAmount,
            taxIncluded: item.taxIncluded,
            taxExempt: item.taxExempt,
            lineTotal,
            // Congelado desde el producto en BD si aún existe; si no, se usa la
            // declaración del vendedor para esa partida manual. Nunca se adivina.
            itemTypeSnapshot:
              productMap.get(item.productId ?? "")?.itemType ??
              quotationManualTypes[index] ??
              null,
            inventoryTrackedSnapshot: this.resolveInventoryTrackedSnapshot(
              {
                productId: item.productId ?? undefined,
                productSource: item.productSource ?? undefined,
                inventoryTrackedSnapshot: undefined,
              },
              productMap.get(item.productId ?? ""),
              companySnapshot?.inventoryEnabled !== false,
            ),
          };
        })
      : dto.items.map((item, index) =>
          this.normalizeItem(
            item,
            index,
            productMap,
            companySnapshot?.inventoryEnabled !== false,
          ),
        );

    this.assertNoUnsupportedExternalStockMutation(normalizedItems);
    const wholesalePricing = sourceQuotation
      ? {
          priceListId: sourceQuotation.priceListId ?? null,
          priceListName: sourceQuotation.priceListNameSnapshot ?? null,
          manualOverride: sourceQuotation.priceListManualOverride === true,
          lines: new Map<number, never>(),
        }
      : await this.resolveWholesalePricingForSale(
          companyId,
          user,
          customerId,
          dto,
          normalizedItems,
        );
    if (!sourceQuotation && wholesalePricing.lines.size > 0) {
      normalizedItems = normalizedItems.map((item, index) => {
        const resolved = wholesalePricing.lines.get(index);
        if (!resolved) return item;
        return {
          ...item,
          priceSoldUnit: resolved.unitPrice,
          originalUnitPriceSnapshot: resolved.originalUnitPrice,
          appliedPriceListId: resolved.priceListId,
          appliedPriceListNameSnapshot: resolved.priceListName,
          appliedPricingRuleId: resolved.ruleId,
          appliedPricingRuleMode: resolved.ruleMode,
          appliedPricingSnapshot: resolved.snapshot,
          subtotalSold: item.qty.mul(resolved.unitPrice),
          profit: item.qty.mul(resolved.unitPrice).minus(item.subtotalCost),
        };
      });
    }
    perf?.mark("products");

    const fiscalSettings = await this.taxes.getCompanyFiscalSettings(companyId);
    const defaultPriceMode = this.taxes.resolvePriceMode(fiscalSettings);
    const taxCalculation = sourceQuotation
      ? (() => {
          const totalRealLineDiscount = normalizedItems.reduce(
            (sum, item) =>
              sum.plus(new Prisma.Decimal(item.lineDiscountAmount ?? 0)),
            new Prisma.Decimal(0),
          );
          const generalDiscount = new Prisma.Decimal(
            sourceQuotation.globalDiscountAmount ?? 0,
          );
          return {
            total: new Prisma.Decimal(sourceQuotation.total),
            taxableBase: new Prisma.Decimal(sourceQuotation.taxableBase),
            taxAmount: new Prisma.Decimal(sourceQuotation.taxAmount),
            exemptAmount: new Prisma.Decimal(sourceQuotation.exemptAmount),
            discountAmount: totalRealLineDiscount.plus(generalDiscount),
            lines: normalizedItems.map((item, index) => ({
              index,
              grossAmount: new Prisma.Decimal(item.grossAmount ?? 0),
              discountAmount: new Prisma.Decimal(item.lineDiscountAmount ?? 0),
              taxableBase: new Prisma.Decimal(item.taxableBase ?? 0),
              taxRate: new Prisma.Decimal(item.taxRate ?? 0),
              taxAmount: new Prisma.Decimal(item.taxAmount ?? 0),
              exemptAmount: new Prisma.Decimal(item.exemptAmount ?? 0),
              taxIncluded: item.taxIncluded ?? false,
              taxExempt: item.taxExempt ?? false,
              lineTotal: new Prisma.Decimal(
                item.lineTotal ?? item.subtotalSold,
              ),
            })),
          };
        })()
      : this.taxes.calculatorService.calculate({
          taxEnabled: fiscalSettings.taxEnabled,
          defaultTaxRate: fiscalSettings.defaultTaxRate,
          defaultPriceMode,
          globalDiscountAmount: dto.globalDiscountAmount ?? 0,
          lines: normalizedItems.map((item) => ({
            description: item.productNameSnapshot,
            quantity: item.qty,
            unitPrice: item.priceSoldUnit,
            taxTreatment: item.taxTreatment,
            taxRate: item.taxRate ?? fiscalSettings.defaultTaxRate,
            priceMode: item.taxPriceMode ?? defaultPriceMode,
          })),
        });

    perf?.mark("fiscal");
    if (sourceQuotation) {
      const sum = (field: "lineTotal" | "taxableBase" | "taxAmount" | "exemptAmount" | "subtotalCost") =>
        sourceQuotation.items.reduce((value, item) => value.plus(item[field] ?? 0), new Prisma.Decimal(0));
      const same = (a: Prisma.Decimal, b: Prisma.Decimal) => a.minus(b).abs().lte("0.009");
      const coherent = same(sum("lineTotal"), sourceQuotation.total) &&
        same(sum("taxableBase"), sourceQuotation.taxableBase) &&
        same(sum("taxAmount"), sourceQuotation.taxAmount) &&
        same(sum("exemptAmount"), sourceQuotation.exemptAmount) &&
        sourceQuotation.items.every(item => same(new Prisma.Decimal(item.lineTotal),
          item.taxableBase.plus(item.taxAmount).plus(item.exemptAmount))) &&
        (sourceQuotation.totalCost == null || same(sum("subtotalCost"), sourceQuotation.totalCost));
      if (!coherent) throw new ConflictException({
        code: "SOURCE_QUOTATION_TOTALS_MISMATCH",
        message: "Los importes guardados de la cotización no coinciden con sus partidas. Ábrela, revisa y guarda sus importes antes de cobrar; no se registró la venta.",
      });
    }
    // Descuento COMERCIAL real por línea (ventas directas). Se separa del
    // prorrateo fiscal del descuento general (que calculate() guardaba en
    // lineDiscountAmount): el PDF solo muestra el descuento comercial.
    const directCommercialLineValues = sourceQuotation
      ? []
      : normalizedItems.map((item) => {
          const originalPrice =
            item.originalUnitPriceSnapshot ?? item.priceSoldUnit;
          const realGross = item.qty.mul(originalPrice).toDecimalPlaces(2);
          const realLineDiscount = Prisma.Decimal.max(
            new Prisma.Decimal(0),
            realGross.minus(item.qty.mul(item.priceSoldUnit).toDecimalPlaces(2)),
          );
          return { realGross, realLineDiscount };
        });
    const totalDirectCommercialLineDiscount = directCommercialLineValues.reduce(
      (sum, value) => sum.plus(value.realLineDiscount),
      new Prisma.Decimal(0),
    );

    let totalSold = sourceQuotation
      ? new Prisma.Decimal(sourceQuotation.total)
      : taxCalculation.total;
    let totalCost = new Prisma.Decimal(0);
    let totalProfit = new Prisma.Decimal(0);

    for (const item of normalizedItems) {
      totalCost = totalCost.plus(item.subtotalCost);
    }
    totalProfit = totalSold.minus(totalCost);

    const expectedTotalSold =
      dto.expectedTotalSold === undefined || dto.expectedTotalSold === null
        ? null
        : new Prisma.Decimal(dto.expectedTotalSold).toDecimalPlaces(2);

    if (
      expectedTotalSold !== null &&
      !sourceQuotation &&
      totalSold.minus(expectedTotalSold).abs().greaterThan(0.009)
    ) {
      throw new BadRequestException({
        code: "SALE_TOTAL_MISMATCH",
        message: "El total esperado no coincide con los productos, descuentos e impuestos. Revisa el ticket antes de cobrar.",
      });
    }
    if (
      sourceQuotation &&
      expectedTotalSold &&
      totalSold.minus(expectedTotalSold).abs().greaterThan(0.009)
    ) {
      throw new BadRequestException(
        "El total esperado no coincide con la cotización fiscal guardada.",
      );
    }

    totalSold = totalSold.toDecimalPlaces(2);
    totalCost = totalCost.toDecimalPlaces(2);
    const netTaxRevenue = taxCalculation.taxableBase.plus(
      taxCalculation.exemptAmount,
    );
    totalProfit = (
      sourceQuotation || fiscalSettings.taxEnabled
        ? netTaxRevenue.minus(totalCost)
        : totalProfit
    ).toDecimalPlaces(2);
    const commercialProfit = totalProfit;
    const netTaxProfit = totalProfit;
    const commercialMargin = totalSold.gt(0)
      ? commercialProfit.div(totalSold).toDecimalPlaces(4)
      : new Prisma.Decimal(0);
    const netTaxMargin = netTaxRevenue.gt(0)
      ? netTaxProfit.div(netTaxRevenue).toDecimalPlaces(4)
      : new Prisma.Decimal(0);

    const commissionRate = new Prisma.Decimal(0.1);
    const commissionAmount = totalProfit.greaterThan(0)
      ? totalProfit.mul(commissionRate)
      : new Prisma.Decimal(0);
    const originSession = await this.resolveOriginCashSessionForSale(
      user,
      companyId,
      dto.originCashSessionId,
      requestMetadata,
      {
        originTerminalId: dto.originTerminalId,
        clientRequestId,
      },
      saleOccurredAt,
    );
    perf?.mark("cash_gate");

    // El motor NCF tradicional se retiró: una venta nueva no consume talón. Si
    // un cliente antiguo todavía pide B01/B02 se rechaza con un motivo claro en
    // lugar de crear la venta sin el comprobante que esperaba.
    const electronicType = (dto.fiscalVoucherType ?? "").trim().toUpperCase();
    if ((electronicType === "E31" || electronicType === "E32") &&
        normalizedItems.some((item) => !item.qty.eq(item.qty.toDecimalPlaces(2)))) {
      throw new BadRequestException({
        code: "ECF_QUANTITY_PRECISION_UNSUPPORTED",
        message: "El comprobante electrónico admite cantidades con hasta dos decimales. Revisa las cantidades antes de cobrar; no se redondearán automáticamente.",
      });
    }
    if (electronicType && !["E31", "E32", "NORMAL"].includes(electronicType)) {
      throw new BadRequestException(
        "ECF_LEGACY_NCF_RETIRED: el comprobante NCF tradicional ya no se emite. " +
          "La venta se registra sin comprobante y su e-CF (E31/E32) se prepara con numeración autorizada.",
      );
    }
    if (electronicType === "NORMAL") {
      const config = await this.prisma.ecfCompanyConfiguration.findUnique({ where: { companyId },
        select: { enabled: true, allowSalesWithoutEcf: true } });
      if (config?.enabled && !config.allowSalesWithoutEcf) {
        throw new ConflictException({ code: "ECF_NORMAL_SALES_DISABLED", message: "La empresa debe habilitar Vender sin comprobante para realizar una venta normal." });
      }
    } else if (electronicType) {
      const fiscal = await new EcfDocumentQueryService(this.prisma).capabilities(user);
      if (fiscal.posBlockingCode === "ECF_PREPARATION_PERMISSION_REQUIRED") {
        throw new ForbiddenException("No tienes permiso para preparar comprobantes electrónicos.");
      }
      if (fiscal.posBlockingCode === 'PLAN_FEATURE_NOT_INCLUDED' || fiscal.posBlockingCode === 'PLAN_LIMIT_ECF_MONTHLY') {
        throw new ForbiddenException({ code: fiscal.posBlockingCode,
          message: fiscal.posBlockingCode === 'PLAN_LIMIT_ECF_MONTHLY'
            ? 'Alcanzaste el cupo mensual de comprobantes electrónicos de tu plan.'
            : 'Tu plan no incluye facturación electrónica. Revisa tus opciones en Planes.' });
      }
      if (!fiscal.posReady || !fiscal.posAvailableTypes.includes(electronicType as "E31" | "E32")) {
        throw new ConflictException({ code: "ECF_SALE_NOT_READY", message: "El comprobante electrónico no está disponible. Revisa la habilitación y la numeración antes de cobrar." });
      }
    }
    const customerSnapshotTaxId = customerFiscalSnapshot?.taxId?.trim() || null;
    const customerSnapshotName =
      customerFiscalSnapshot?.nombre?.trim() ||
      customerFiscalSnapshot?.businessName?.trim() ||
      null;

    const fiscalCustomerTaxId =
      customerSnapshotTaxId || dto.fiscalCustomerTaxId?.trim() || null;
    const fiscalCustomerName =
      customerSnapshotName || dto.fiscalCustomerName?.trim() || null;

    if (electronicType === "E31" && ((fiscalCustomerTaxId ?? "").replace(/\D/g, "").length < 9 || !fiscalCustomerName)) {
      throw new BadRequestException("La factura E31 requiere un cliente identificado con RNC/Cédula y nombre.");
    }

    if ((electronicType === "E31" || electronicType === "E32") &&
        normalizedItems.some((item) => !item.itemTypeSnapshot)) {
      throw new BadRequestException({
        code: "ECF_LINE_CLASSIFICATION_UNCONFIRMED",
        message: "Selecciona Producto o Servicio en cada partida manual antes de cobrar con comprobante electrónico.",
      });
    }

    const payment = this.normalizeSalePayment(dto, totalSold);
    const {
      paymentMethod,
      paymentCashAmount,
      paymentTransferAmount,
      cashReceived,
      changeAmount,
      paidAmount,
      creditAmount,
      creditBalance,
    } = payment;

    const initialRequestSnapshot: InitialSaleRequestSnapshot = {
      version: 1, sourceQuotationId, totalSold: totalSold.toFixed(2),
      generalDiscountBase: normalizedItems.reduce((sum, item) =>
        sum.plus(item.qty.mul(item.priceSoldUnit).toDecimalPlaces(2)), new Prisma.Decimal(0)).toFixed(2),
      generalDiscountAmount: new Prisma.Decimal(sourceQuotation?.globalDiscountAmount ?? taxCalculation.discountAmount).toFixed(2),
      submittedGeneralDiscountAmount: dto.globalDiscountAmount === undefined ? null : new Prisma.Decimal(dto.globalDiscountAmount).toFixed(2),
      originalPriceSignatures: dto.items.map(item => this.saleItemReplaySignature(item, false, true)),
      payment: {
        paymentCashAmount: paymentCashAmount.toFixed(2), paymentTransferAmount: paymentTransferAmount.toFixed(2),
        creditAmount: creditAmount.toFixed(2), cashReceived: cashReceived?.toFixed(2) ?? null,
        changeAmount: changeAmount?.toFixed(2) ?? null,
      },
    };

    perf?.mark("pre_transaction");
    try {
      const sale = await this.prisma.$transaction(async (tx) => {
        if (clientRequestId) {
          await lockSaleRegistration(tx, companyId, clientRequestId);
          await assertSaleRegistrationOpen(tx, companyId, user.id, clientRequestId);
        }
        if (sourceQuotationId) {
          await tx.$queryRaw`SELECT id FROM "Cotizacion" WHERE company_id = ${companyId}::uuid AND id = ${sourceQuotationId}::uuid FOR UPDATE`;
          const previous = await tx.sale.findFirst({
            where: { companyId, sourceQuotationId, kind: "invoice", isDeleted: false },
            include: this.saleInclude(),
          });
          if (previous) {
            if (clientRequestId && previous.clientRequestId === clientRequestId) {
              this.assertIdempotentSaleReplayMatches(previous, dto);
              return previous;
            }
            throw this.quotationAlreadyInvoiced(previous.id);
          }
          const current = await tx.cotizacion.findFirst({ where: { id: sourceQuotationId, companyId }, select: { updatedAt: true } });
          if (!current || (sourceQuotation?.updatedAt && current.updatedAt.getTime() !== sourceQuotation.updatedAt.getTime())) {
            throw new ConflictException({ code: "SOURCE_QUOTATION_CHANGED", message: "La cotización cambió. Vuelve a abrirla y revisa los importes antes de cobrar." });
          }
        }
        if (fiscalSettings.taxEnabled) {
          await new LicenseEntitlementsService(this.prisma).assertFeatureAllowed(companyId, 'taxes', tx);
        }
        const electronic = electronicType === "E31" || electronicType === "E32";
        let sequenceExpiry: Date | null = null;
        if (electronic) {
          // Keep activation/configuration stable through local fiscal preparation.
          await tx.$queryRaw`SELECT company_id FROM ecf_company_configurations WHERE company_id = ${companyId}::uuid FOR SHARE`;
          const fiscal = await new EcfDocumentQueryService(this.prisma).capabilities(user, tx);
          if (!fiscal.posReady || !fiscal.posAvailableTypes.includes(electronicType)) {
            throw new ConflictException({ code: "ECF_SALE_NOT_READY",
              message: "El comprobante electrónico no está disponible. Revisa la habilitación y la numeración antes de cobrar." });
          }
          if (electronicType === "E31") {
            sequenceExpiry = await new EcfSequenceService(this.prisma).e31Expiry(user, tx);
            if (dto.sequenceDueDate && dto.sequenceDueDate.slice(0, 10) !== sequenceExpiry.toISOString().slice(0, 10)) {
              throw new ConflictException({ code: "ECF_SEQUENCE_EXPIRY_MISMATCH",
                message: "El vencimiento E31 debe coincidir con la autorización registrada de esta empresa." });
            }
          }
        }
        const shouldResolveOperationalContext =
          normalizedItems.some(
            (item) => item.inventoryTrackedSnapshot === true,
          ) ||
          Boolean(dto.terminalId?.trim()) ||
          Boolean(dto.deviceFingerprint?.trim());
        const operationalContext: OperationalTerminalContext | null =
          shouldResolveOperationalContext
            ? await this.terminalResolutionService().resolveForSale(tx, {
                companyId,
                terminalId: dto.originTerminalId ?? dto.terminalId,
                deviceFingerprint: dto.deviceFingerprint,
                requestedWarehouseId: dto.warehouseId,
              })
            : null;

        const sale = await tx.sale.create({
          data: {
            userId: user.id,
            companyId,
            clientRequestId,
            initialRequestSnapshot: initialRequestSnapshot as unknown as Prisma.InputJsonValue,
            ...(posTicketId ? { posTicketId } : {}),
            sourceQuotationId,
            customerId,
            cashSessionId: originSession.id,
            terminalId: operationalContext?.terminal.id ?? null,
            terminalNameSnapshot: operationalContext?.terminal.name ?? null,
            terminalCodeSnapshot: operationalContext?.terminal.code ?? null,
            saleDate: saleOccurredAt,
            note: dto.note,
            paymentMethod,
            paymentCashAmount,
            paymentTransferAmount,
            cashReceived,
            changeAmount,
            creditAmount,
            creditPaidAmount: paidAmount,
            creditBalance,
            kind: "invoice",
            status:
              paymentMethod === "credit" && creditBalance.greaterThan(0)
                ? "CREDIT"
                : "PAID",
            creditStatus:
              paymentMethod === "credit"
                ? creditBalance.greaterThan(0)
                  ? "open"
                  : "paid"
                : "none",
            totalSold,
            fiscalTaxEnabled: sourceQuotation
              ? sourceQuotation.fiscalTaxEnabled
              : fiscalSettings.taxEnabled,
            fiscalPriceMode: sourceQuotation
              ? sourceQuotation.fiscalPriceMode
              : defaultPriceMode,
            taxableBase: taxCalculation.taxableBase,
            taxAmount: taxCalculation.taxAmount,
            exemptAmount: taxCalculation.exemptAmount,
            discountAmount: sourceQuotation
              ? taxCalculation.discountAmount
              : totalDirectCommercialLineDiscount.plus(
                  new Prisma.Decimal(taxCalculation.discountAmount),
                ),
            fiscalVoucherType: electronicType || null,
            ncf: null,
            ncfExpirationDate: sequenceExpiry,
            issuerNameSnapshot,
            issuerTaxIdSnapshot,
            issuerAddressSnapshot,
            issuerPhoneSnapshot,
            issuerEmailSnapshot,
            fiscalCustomerTaxId,
            fiscalCustomerName,
            customerAddressSnapshot:
              customerFiscalSnapshot?.direccion?.trim() || null,
            customerPhoneSnapshot:
              customerFiscalSnapshot?.telefono?.trim() || null,
            priceListId: wholesalePricing.priceListId,
            priceListNameSnapshot:
              wholesalePricing.priceListName,
            priceListManualOverride: wholesalePricing.manualOverride,
            totalCost,
            totalProfit,
            commercialProfit,
            netTaxProfit,
            commercialMargin,
            netTaxMargin,
            commissionRate,
            commissionAmount,
          },
        });

        // Las líneas se construyen primero y se insertan en UNA sola sentencia
        // (`createMany`) en lugar de N `saleItem.create` secuenciales. Los ids
        // se generan aquí porque el movimiento de inventario los necesita como
        // `sourceItemId` y `createMany` no devuelve las filas creadas.
        const saleItemRows = normalizedItems.map((item, index) => {
          const warehouseSnapshot = item.inventoryTrackedSnapshot
            ? operationalContext?.warehouse
            : null;
          const taxLine = taxCalculation.lines[index];
          const lineTotal = taxLine?.lineTotal ?? item.subtotalSold;
          const itemNetTaxProfit = (
            sourceQuotation || fiscalSettings.taxEnabled
              ? (taxLine?.taxableBase ?? new Prisma.Decimal(0)).plus(
                  taxLine?.exemptAmount ?? new Prisma.Decimal(0),
                )
              : lineTotal
          ).minus(item.subtotalCost);
          const itemCommercialProfit = itemNetTaxProfit;
          return {
            id: crypto.randomUUID(),
            saleId: sale.id,
            grossAmount: sourceQuotation
              ? (taxLine?.grossAmount ?? item.subtotalSold)
              : directCommercialLineValues[index].realGross,
            lineDiscountAmount: sourceQuotation
              ? (taxLine?.discountAmount ?? new Prisma.Decimal(0))
              : directCommercialLineValues[index].realLineDiscount,
            taxableBase: taxLine?.taxableBase ?? new Prisma.Decimal(0),
            taxRate: taxLine?.taxRate ?? new Prisma.Decimal(0),
            taxAmount: taxLine?.taxAmount ?? new Prisma.Decimal(0),
            exemptAmount: taxLine?.exemptAmount ?? item.subtotalSold,
            taxIncluded: taxLine?.taxIncluded ?? false,
            taxExempt: taxLine?.taxExempt ?? true,
            subtotalSold: lineTotal,
            profit: itemCommercialProfit,
            commercialProfit: itemCommercialProfit,
            netTaxProfit: itemNetTaxProfit,
            productId: item.productId,
            productSource: item.productSource,
            sourceProductId: item.sourceProductId,
            warehouseId: warehouseSnapshot?.id ?? null,
            warehouseNameSnapshot: warehouseSnapshot?.name ?? null,
            warehouseCodeSnapshot: warehouseSnapshot?.code ?? null,
            productNameSnapshot: item.productNameSnapshot,
            productImageSnapshot: item.productImageSnapshot,
            qty: item.qty,
            inventoryTrackedSnapshot: item.inventoryTrackedSnapshot === true,
            unitCodeSnapshot: item.unitCodeSnapshot,
            unitNameSnapshot: item.unitNameSnapshot,
            unitSymbolSnapshot: item.unitSymbolSnapshot,
            unitPrecisionSnapshot: item.unitPrecisionSnapshot,
            originalUnitPriceSnapshot: item.originalUnitPriceSnapshot,
            appliedPriceListId: item.appliedPriceListId,
            appliedPriceListNameSnapshot: item.appliedPriceListNameSnapshot,
            appliedPricingRuleId: item.appliedPricingRuleId,
            appliedPricingRuleMode: item.appliedPricingRuleMode,
            appliedPricingSnapshot: item.appliedPricingSnapshot,
            priceSoldUnit: item.priceSoldUnit,
            costUnitSnapshot: item.costUnitSnapshot,
            subtotalCost: item.subtotalCost,
            itemTypeSnapshot: item.itemTypeSnapshot ?? null,
          };
        });

        if (saleItemRows.length > 0) {
          await tx.saleItem.createMany({ data: saleItemRows });
        }

        // El stock se descarga en lote: productos y almacén se resuelven una
        // sola vez para toda la venta (antes: 2 consultas por línea).
        if (operationalContext) {
          const stockItems = saleItemRows.flatMap((row, index) => {
            const item = normalizedItems[index];
            if (!item.productId || item.inventoryTrackedSnapshot !== true) {
              return [];
            }
            return [
              {
                productId: item.productId,
                quantity: item.qty,
                sourceItemId: row.id,
              },
            ];
          });
          if (stockItems.length > 0) {
            perf?.countInventoryMutations(stockItems.length);
            await this.inventoryMutationService().decreaseStockForSaleInTransaction(
              tx,
              {
                companyId,
                warehouseId: operationalContext.warehouse.id,
                saleId: sale.id,
                createdByUserId: user.id,
                items: stockItems,
              },
            );
          }
        }

        const createdSale = await tx.sale.findUniqueOrThrow({
          where: { id: sale.id },
          include: this.saleInclude(),
        });

        if (electronic) {
          const preparation = new EcfPreparationService(this.prisma);
          const input = { saleId: sale.id, paymentType: (paymentMethod === "credit" ? 2 : 1) as 1 | 2,
            incomeType: 1 as const, sequenceDueDate: sequenceExpiry?.toISOString().slice(0, 10) };
          const preparationResult = electronicType === "E31"
            ? preparation.prepareFromSale(user, { ...input, documentType: "E31" }, tx)
            : preparation.prepareConsumoFromSale(user, { ...input, documentType: "E32" }, tx);
          const prepared = await preparationResult.catch((error: unknown) => {
            // Only local preparation inside this sale transaction is covered.
            // Dispatch errors after a committed sale must remain uncertain.
            if (error instanceof EcfDocumentValidationError) {
              throw new BadRequestException({ code: "ECF_EMISSION_CONTRACT_BLOCKED",
                message: "No se registró la venta. Revisa los importes y datos fiscales antes de volver a cobrar." });
            }
            if (error instanceof ConflictException && error.message === "ECF_EMISSION_CONTRACT_BLOCKED") {
              throw new ConflictException({ code: "ECF_EMISSION_CONTRACT_BLOCKED",
                message: "No se registró la venta. Revisa los datos fiscales de la factura antes de volver a cobrar." });
            }
            throw error;
          });
          if (!prepared.ok) {
            // Local precision failures roll back the transaction. HTTP400 also
            // lets existing clients release them without knowing a new code.
            if (["ECF_LINE_AMOUNT_NOT_REPRESENTABLE", "ECF_QUANTITY_PRECISION_UNSUPPORTED"].includes(prepared.code)) {
              throw new BadRequestException({ code: prepared.code, message: prepared.safeMessage });
            }
            throw new ConflictException({ code: prepared.code, message: prepared.safeMessage });
          }
        }

        if (customerId) {
          await tx.client.update({
            where: { id: customerId },
            data: { lastActivityAt: createdSale.saleDate },
          });
        }

        await this.telemetry?.enqueueBusinessEvent(tx, {
          companyId,
          actorUserId: user.id,
          eventType: "SALE_COMPLETED",
          entityType: "sale",
          entityId: createdSale.id,
          feature: "SALES",
        });
        if (sourceQuotationId) {
          await this.telemetry?.enqueueBusinessEvent(tx, {
            companyId,
            actorUserId: user.id,
            eventType: "QUOTATION_CONVERTED_TO_SALE",
            entityType: "quotation",
            entityId: sourceQuotationId,
            feature: "QUOTATIONS",
            metadata: { sale_id: createdSale.id },
          });
        }

        if (posTicketId) {
          await new OpenSalesTicketsService(this.prisma)
            .closeSettledTicketInTransaction(tx, user, posTicketId);
        }
        return createdSale;
      }, { ...SALE_TRANSACTION_OPTIONS, isolationLevel: Prisma.TransactionIsolationLevel.ReadCommitted });
      perf?.mark("transaction");
      this.emitSaleEvent(companyId, "sale.created", sale.id, {
        userId: user.id,
        cashSessionId: sale.cashSessionId,
        saleDate: sale.saleDate,
      });
      perf?.finish();
      return sale;
    } catch (error) {
      this.logOfflineSyncConflictIfSafe(error, {
        companyId,
        clientRequestId,
        terminalId: dto.terminalId,
        warehouseId: dto.warehouseId,
      });
      if (
        error instanceof Prisma.PrismaClientKnownRequestError &&
        error.code === "P2002" &&
        clientRequestId
      ) {
        const existing = await this.prisma.sale.findFirst({
          where: { companyId, clientRequestId },
          include: this.saleInclude(),
        });
        if (existing) {
          this.assertIdempotentSaleReplayMatches(existing, dto);
          return existing;
        }
        if (posTicketId && await this.prisma.sale.findFirst({
          where: { companyId, posTicketId }, select: { id: true },
        })) {
          throw posTicketAlreadySettled();
        }
        throw new BadRequestException(
          "No se pudo registrar la venta porque ya existe una solicitud fiscal con el mismo identificador.",
        );
      }
      if (!this.isSchemaMismatch(error)) throw error;
      throw new BadRequestException(
        "El módulo de ventas no está sincronizado con la base de datos.",
      );
    }
  }
  async calculate(user: TenantUser, dto: CreateSaleDto) {
    const companyId = requireTenant(user);
    if (!dto.items.length) {
      throw new BadRequestException("La venta requiere al menos 1 item");
    }

    const productIds = Array.from(
      new Set(
        dto.items
          .map((item) => item.productId)
          .filter((id): id is string => Boolean(id)),
      ),
    );
    const products = productIds.length
      ? await this.prisma.product.findMany({
          where: { id: { in: productIds }, companyId, archivedAt: null },
          select: {
            id: true,
            nombre: true,
            imagen: true,
            costo: true,
            stock: true,
            taxTreatment: true,
            taxRate: true,
            taxPriceMode: true,
            unitOfMeasure: {
              select: {
                code: true,
                name: true,
                symbol: true,
                allowDecimals: true,
                precision: true,
              },
            },
          },
        })
      : [];
    const productMap = new Map(
      products.map((product) => [product.id, product]),
    );
    const normalizedItems = dto.items.map((item, index) =>
      this.normalizeItem(item, index, productMap),
    );
    const fiscalSettings = await this.taxes.getCompanyFiscalSettings(companyId);
    const defaultPriceMode = this.taxes.resolvePriceMode(fiscalSettings);
    const calculation = this.taxes.calculatorService.calculate({
      taxEnabled: fiscalSettings.taxEnabled,
      defaultTaxRate: fiscalSettings.defaultTaxRate,
      defaultPriceMode,
      globalDiscountAmount: dto.globalDiscountAmount ?? 0,
      lines: normalizedItems.map((item) => ({
        description: item.productNameSnapshot,
        quantity: item.qty,
        unitPrice: item.priceSoldUnit,
        taxTreatment: item.taxTreatment,
        taxRate: item.taxRate ?? fiscalSettings.defaultTaxRate,
        priceMode: item.taxPriceMode ?? defaultPriceMode,
      })),
    });
    return {
      taxEnabled: fiscalSettings.taxEnabled,
      priceMode: defaultPriceMode,
      subtotal: this.toNumber(calculation.subtotal),
      taxableBase: this.toNumber(calculation.taxableBase),
      exemptAmount: this.toNumber(calculation.exemptAmount),
      taxAmount: this.toNumber(calculation.taxAmount),
      discountTotal: this.toNumber(calculation.discountAmount),
      grandTotal: this.toNumber(calculation.total),
      lines: calculation.lines.map((line) => ({
        index: line.index,
        description: line.description,
        quantity: this.toNumber(line.quantity),
        unitPrice: this.toNumber(line.unitPrice),
        grossAmount: this.toNumber(line.grossAmount),
        discount: this.toNumber(line.discountAmount),
        taxableBase: this.toNumber(line.taxableBase),
        taxRate: this.toNumber(line.taxRate),
        tax: this.toNumber(line.taxAmount),
        exemptAmount: this.toNumber(line.exemptAmount),
        total: this.toNumber(line.lineTotal),
        taxIncluded: line.taxIncluded,
        taxExempt: line.taxExempt,
      })),
    };
  }

  async createInvoicePdfShareLink(
    user: TenantUser,
    dto: CreateSalePdfShareLinkDto,
    requestBaseUrl?: string,
  ) {
    const companyId = requireTenant(user);
    const saleId = dto.saleId.trim();
    const sale = await this.prisma.sale.findFirst({
      where: { id: saleId, companyId },
      select: {
        id: true,
        userId: true,
        isDeleted: true,
      },
    });

    if (!sale || sale.isDeleted) {
      throw new NotFoundException("Venta no encontrada.");
    }

    const canShare =
      sale.userId === user.id ||
      user.role === Role.ADMIN ||
      user.role === Role.ASISTENTE;
    if (!canShare) {
      throw new ForbiddenException(
        "No tienes permiso para compartir esta factura.",
      );
    }

    const bytes = this.parsePdfBase64(dto.pdfBase64);
    const fileName = this.sanitizePdfFileName(
      dto.fileName ?? "",
      `factura_${saleId.slice(0, 8)}.pdf`,
    );
    const uploadDir = this.resolveUploadDir();
    const saleDir = path.join(uploadDir, "facturas", saleId);
    await mkdir(saleDir, { recursive: true });
    await writeFile(path.join(saleDir, fileName), bytes);

    const relativeUrl = `/sales/public/invoice-pdf/${encodeURIComponent(saleId)}/${encodeURIComponent(fileName)}`;
    const baseUrl = this.publicBaseUrl(requestBaseUrl);
    if (!baseUrl) {
      throw new BadRequestException(
        "No se pudo construir el enlace público del PDF. Configura PUBLIC_BASE_URL o API_BASE_URL.",
      );
    }

    return {
      ok: true,
      saleId,
      fileName,
      pdfUrl: `${baseUrl}${relativeUrl}`,
      expiresIn: null,
      createdAt: new Date().toISOString(),
    };
  }

  private async resolveOriginCashSessionForSale(
    user: TenantUser,
    companyId: string,
    originCashSessionId?: string,
    requestMetadata?: FinancialClientMetadata,
    context: {
      originTerminalId?: string | null;
      clientRequestId?: string | null;
    } = {},
    occurredAt: Date = new Date(),
  ) {
    const path = classifyFinancialContract(
      {
        originCashSessionId,
        originTerminalId: context.originTerminalId,
      },
      ["originCashSessionId"],
      ["originTerminalId"],
    );
    if (path === "INVALID_PARTIAL_REQUEST") {
      throw partialFinancialContractRejected("sales.create");
    }
    if (path === "LEGACY_COMPAT_PATH") {
      if (!financialLegacyCompatEnabled()) {
        this.logger.warn(
          `OFFLINE_SALE_LEGACY_MISSING_SESSION company=${companyId} userId=${user.id}`,
        );
        throw legacyCompatRejected();
      }
      const legacySession = await this.resolveLegacyCurrentOpenSession(
        user,
        companyId,
        "sales.create",
        occurredAt,
      );
      this.logLegacyFinancialRequest({
        operation: "sales.create",
        companyId,
        userId: user.id,
        clientRequestId: context.clientRequestId,
        resolvedCashSessionId: legacySession.id,
        ...requestMetadata,
      });
      return legacySession;
    }

    const requested = originCashSessionId?.trim() ?? "";
    const session = await this.prisma.cashSession.findFirst({
      where: { id: requested, companyId, openedByUserId: user.id },
    });
    if (!session) {
      this.logger.warn(
        `OFFLINE_SALE_ORIGIN_SESSION_NOT_FOUND company=${companyId} userId=${user.id} originSessionId=${requested}`,
      );
      throw new ConflictException({
        code: "ORIGIN_SESSION_NOT_FOUND",
        errorCode: "ORIGIN_SESSION_NOT_FOUND",
        message:
          "Esta operación pertenece a un turno que necesita revisión antes de sincronizarse.",
      });
    }
    if (session.status !== "OPEN" || session.closedAt != null) {
      this.logger.warn(
        `OFFLINE_SALE_ORIGIN_SESSION_CLOSED company=${companyId} userId=${user.id} originSessionId=${requested} status=${session.status}`,
      );
      throw new ConflictException({
        code: "ORIGIN_SESSION_CLOSED",
        errorCode: "ORIGIN_SESSION_CLOSED",
        message:
          "Esta operación pertenece a un turno que ya fue cerrado y necesita revisión.",
      });
    }
    // Ventana operativa: la venta debe haber ocurrido dentro de la vida del
    // turno y de su día comercial (o del siguiente, si el turno cruzó
    // medianoche). Impide que ventas de días posteriores se imputen al turno y
    // al cierre diario de un día anterior.
    const window = evaluateShiftOperationWindow({ occurredAt, session });
    if (!window.allowed) {
      this.logger.warn(
        `OFFLINE_SALE_ORIGIN_SESSION_OUT_OF_WINDOW company=${companyId} userId=${user.id} originSessionId=${requested} code=${window.code} sessionBusinessDate=${session.businessDate ?? "null"} occurredAt=${occurredAt.toISOString()}`,
      );
      throw new ConflictException(
        shiftWindowRejected(window.code, window.reason, session.id),
      );
    }
    return session;
  }

  async remove(requestUser: TenantUser, saleId: string) {
    const companyId = requireTenant(requestUser);
    let sale: {
      id: string;
      isDeleted: boolean;
      userId: string;
      kind: string;
      inventoryRestoredAt: Date | null;
    } | null = null;
    try {
      sale = await this.prisma.sale.findFirst({
        where: { id: saleId, companyId },
        select: {
          id: true,
          isDeleted: true,
          userId: true,
          kind: true,
          inventoryRestoredAt: true,
        },
      });
    } catch (error) {
      if (!this.isSchemaMismatch(error)) throw error;
      throw new NotFoundException("Venta no encontrada");
    }
    if (!sale || sale.isDeleted) {
      throw new NotFoundException("Venta no encontrada");
    }

    const isAdmin = isAdminLike(requestUser);
    if (!isAdmin && sale.userId !== requestUser.id) {
      throw new ForbiddenException("No puedes eliminar esta venta");
    }

    if (sale.kind === "invoice") {
      return this.cancelSaleInventory(requestUser, saleId, {
        reason: "DELETE_ROUTE_SAFE_CANCELLATION",
        markDeleted: true,
      });
    }

    try {
      await this.prisma.sale.update({
        where: { id: saleId },
        data: {
          isDeleted: true,
          deletedAt: new Date(),
          deletedById: requestUser.id,
        },
      });
      this.emitSaleEvent(companyId, "sale.deleted", saleId, {
        userId: requestUser.id,
      });
    } catch (error) {
      if (!this.isSchemaMismatch(error)) throw error;
      throw new NotFoundException("Venta no encontrada");
    }

    return { ok: true };
  }

  private async cancelSaleInventory(
    requestUser: TenantUser,
    saleId: string,
    options: { reason?: string; markDeleted?: boolean } = {},
  ) {
    const companyId = requireTenant(requestUser);
    const now = new Date();

    const result = await this.prisma.$transaction(async (tx) => {
      const sale = await tx.sale.findFirst({
        where: { id: saleId, companyId },
        include: { items: true },
      });
      if (!sale || sale.isDeleted || sale.kind !== "invoice") {
        throw new NotFoundException("Venta no encontrada");
      }

      // An internal cancellation cannot invalidate an electronic fiscal document.
      const fiscalDocument = await tx.ecfElectronicDocument.findFirst({
        where: { companyId, sourceType: "SALE", sourceId: saleId, documentType: { in: ["E31", "E32"] } },
        select: { id: true },
      });
      if (fiscalDocument || ["E31", "E32"].includes(sale.fiscalVoucherType ?? "")) {
        throw new ConflictException({ code: "ECF_CANCELLATION_REQUIRES_CREDIT_NOTE",
          message: "Esta factura electrónica se gestiona mediante una devolución y su nota de crédito E34 desde Historial de ventas." });
      }

      const { financialReturned, inventoryReturned } =
        await this.returnQuantityMaps(
          tx,
          companyId,
          saleId,
          sale.items.map((item) => item.id),
        );
      const allFinanciallyReturned =
        sale.items.length > 0 &&
        sale.items.every((item) =>
          (financialReturned.get(item.id) ?? new Prisma.Decimal(0)).gte(
            item.qty,
          ),
        );
      if (allFinanciallyReturned) {
        throw new BadRequestException({
          code: "SALE_ALREADY_FULLY_RETURNED",
          message:
            "Esta venta ya fue devuelta completamente y no necesita cancelarse.",
        });
      }

      const claim = await tx.sale.updateMany({
        where: { id: saleId, companyId, inventoryRestoredAt: null },
        data: {
          cancelledAt: now,
          cancelledById: requestUser.id,
          cancellationReason: options.reason ?? null,
          inventoryRestoredAt: now,
          ...(options.markDeleted
            ? {
                isDeleted: true,
                deletedAt: now,
                deletedById: requestUser.id,
              }
            : {}),
        },
      });
      if (claim.count !== 1) {
        return { ok: true, alreadyCancelled: true };
      }

      let legacyWarehouse: ResolvedSaleWarehouse | null = null;
      for (const item of sale.items) {
        if (!item.productId || item.inventoryTrackedSnapshot !== true) continue;
        if (item.productSource && item.productSource !== ProductSource.LOCAL) {
          continue;
        }

        let warehouseId = item.warehouseId;
        let reason = options.reason ?? "SALE_CANCELLATION";
        if (!warehouseId) {
          legacyWarehouse ??= await this.resolveLegacyCancellationWarehouse(
            tx,
            companyId,
          );
          warehouseId = legacyWarehouse.id;
          reason = "LEGACY_MAIN_WAREHOUSE_FALLBACK";
        }

        const alreadyInventoryReturned =
          inventoryReturned.get(item.id) ?? new Prisma.Decimal(0);
        const remainingInventoryQty = Prisma.Decimal.max(
          item.qty.minus(alreadyInventoryReturned),
          new Prisma.Decimal(0),
        );
        if (remainingInventoryQty.lte(0)) continue;

        await this.inventoryMutationService().increaseStockInTransaction(tx, {
          companyId,
          productId: item.productId,
          warehouseId,
          quantity: remainingInventoryQty,
          type: InventoryMovementType.SALE_CANCELLATION,
          sourceType: "SALE",
          sourceId: sale.id,
          sourceItemId: item.id,
          reason,
          createdByUserId: requestUser.id,
        });
      }

      await this.telemetry?.enqueueBusinessEvent(tx, {
        companyId,
        actorUserId: requestUser.id,
        eventType: "SALE_CANCELLED",
        entityType: "sale",
        entityId: sale.id,
        feature: "SALES",
      });

      return { ok: true, alreadyCancelled: false };
    }, SALE_TRANSACTION_OPTIONS);

    this.emitSaleEvent(companyId, "sale.deleted", saleId, {
      userId: requestUser.id,
      safeCancellation: true,
      alreadyCancelled: result.alreadyCancelled,
    });
    return { ok: true };
  }

  /** A financial refund is final even if E34 preparation remains pending.
   * The separate fiscal recovery reuses the refund identity and never repeats
   * cash, inventory or accounting mutations. */
  private withRefundFiscalOutcome<T extends Record<string, any>>(sale: T, result: Awaited<ReturnType<SalesService["prepareRefundCreditNote"]>>) {
    if (!result) return sale;
    return "pending" in result ? { ...sale, ecfCreditPending: { code: result.code, message: result.message } } : { ...sale, ecfCreditNote: result };
  }

  async retryRefundFiscal(user: TenantUser, saleId: string, refundId: string) {
    const companyId = requireTenant(user);
    if (!isAdminLike(user) && !user.authorizedPermissions?.includes("refundSales")) throw new ForbiddenException("No tienes permiso para gestionar devoluciones.");
    const refund = await this.prisma.sale.findFirst({ where: { id: refundId, companyId, refundedSaleId: saleId, kind: "refund", isDeleted: false } });
    if (!refund) throw new NotFoundException("Devolución no encontrada");
    return this.withRefundFiscalOutcome(refund, await this.prepareRefundCreditNote(user, companyId, saleId, refundId));
  }

  private async prepareRefundCreditNote(user: TenantUser, companyId: string, originalSaleId: string, refundSaleId: string, reason?: string) {
    const pending = (code: string, message = "La devolución quedó registrada; su nota E34 requiere seguimiento fiscal.") => ({ pending: true as const, code, message });
    try {
      const refund = await this.prisma.sale.findFirst({ where: { id: refundSaleId, companyId,
        refundedSaleId: originalSaleId, kind: "refund", isDeleted: false },
        select: { totalSold: true, taxableBase: true, exemptAmount: true, taxAmount: true } });
      // A quantity-only return has no fiscal amount to credit. The E34 contract
      // requires a positive amount; keep the inventory/return record without a
      // false pending fiscal obligation.
      if (refund && [refund.totalSold, refund.taxableBase, refund.exemptAmount, refund.taxAmount].every(value => value?.isZero())) return null;
      const original = await this.prisma.ecfElectronicDocument.findFirst({ where: { companyId, sourceType: "SALE", sourceId: originalSaleId,
        documentType: { in: ["E31", "E32"] } }, orderBy: { createdAt: "desc" }, select: { id: true, status: true, fiscalDocument: true, externalDocumentNumber: true } });
      if (!original) {
        const source = await this.prisma.sale.findFirst({ where: { companyId, id: originalSaleId }, select: { fiscalVoucherType: true } });
        return ["E31", "E32"].includes(source?.fiscalVoucherType ?? "") ? pending("ECF_ORIGINAL_NOT_PREPARED") : null;
      }
      if (await this.prisma.ecfElectronicDocument.count({ where: { companyId, sourceType: "SALE", sourceId: originalSaleId,
        documentType: { in: ["E31", "E32"] } } }) !== 1) return pending("ECF_CREDIT_MULTIPLE_ORIGINALS_REVIEW");
      if (original.status !== "DGII_ACCEPTED") return pending("ECF_CREDIT_ORIGINAL_NOT_ACCEPTED", "La devolución quedó registrada; el comprobante original aún requiere confirmación fiscal.");
      const existingNote = await this.prisma.ecfElectronicDocument.findFirst({ where: { companyId, originalDocumentId: original.id,
        documentType: "E34", idempotencyKey: { endsWith: ":REQUEST:" + ecfRefundRequestId(refundSaleId) } },
        select: { id: true, externalDocumentNumber: true, payloadSummary: true, status: true, creditReservation: { select: { state: true, amount: true } } } });
      if (existingNote) return { documentId: existingNote.id, encf: existingNote.externalDocumentNumber ??
        ((existingNote.payloadSummary as { emission?: { encf?: string } } | null)?.emission?.encf ?? null), status: existingNote.status,
        originalDocumentId: original.id, originalEncf: original.externalDocumentNumber,
        reservationState: existingNote.creditReservation?.state ?? "UNKNOWN_RESULT", reservedAmount: String(existingNote.creditReservation?.amount ?? 0) };
      const originalItems = await this.prisma.saleItem.findMany({ where: { saleId: originalSaleId, sale: { companyId } },
        orderBy: { createdAt: "asc" }, select: { id: true, qty: true } });
      const thisRefundItems = await this.prisma.saleItem.findMany({ where: { saleId: refundSaleId, sale: { companyId, refundedSaleId: originalSaleId, kind: "refund" } },
        select: { refundedSaleItemId: true, qty: true } });
      if (!originalItems.length || !thisRefundItems.length) return pending("ECF_CREDIT_LINES_REQUIRED");
      const byItem = new Map<string, Prisma.Decimal>();
      for (const item of thisRefundItems) {
        if (!item.refundedSaleItemId) return pending("ECF_CREDIT_LINE_UNMAPPED");
        byItem.set(item.refundedSaleItemId, (byItem.get(item.refundedSaleItemId) ?? new Prisma.Decimal(0)).plus(item.qty.abs()));
      }
      // TOTAL describes this refund, never the cumulative financial returns.
      const total = originalItems.every(item => (byItem.get(item.id) ?? new Prisma.Decimal(0)).eq(item.qty.abs()));
      const lines = originalItems.flatMap((item, index) => {
        const quantity = byItem.get(item.id);
        return quantity ? [{ lineNumber: index + 1, quantity: quantity.toString() }] : [];
      });
      if (lines.length !== byItem.size) return pending("ECF_CREDIT_LINE_UNMAPPED");
      const fiscal = original.fiscalDocument as { issueDate?: string } | null;
      if (fiscal?.issueDate && Math.floor((Date.now() - Date.parse(fiscal.issueDate)) / 86400000) > 30) {
        return pending("ECF_CREDIT_TAX_REVIEW_REQUIRED", "La devolución requiere revisión del plazo fiscal y del ITBIS antes de preparar la E34.");
      }
      const result = await new EcfPreparationService(this.prisma).prepareCreditNote(user, {
        originalDocumentId: original.id, clientRequestId: ecfRefundRequestId(refundSaleId),
        refundKind: total ? "TOTAL" : "PARTIAL", ...(total ? {} : { lines }), modificationCode: total ? 1 : 3,
        modificationReason: "Devolución de venta", paymentType: 1, creditNoteIndicator: 0,
      }, refundSaleId);
      if (!result.ok) {
        this.logger.warn("ECF_E34_CREDIT_NOT_PREPARED company=" + companyId + " refund=" + refundSaleId + " code=" + result.code);
        return pending(result.code, result.safeMessage);
      }
      return result.value;
    } catch (error) {
      this.logger.error("ECF_E34_CREDIT_PREPARATION_FAILED company=" + companyId + " refund=" + refundSaleId, error instanceof Error ? error.stack : undefined);
      return pending("ECF_CREDIT_PREPARATION_FAILED");
    }
  }

  async returnSale(
    requestUser: TenantUser,
    saleId: string,
    dto: CreateSaleReturnDto = {},
    requestMetadata?: FinancialClientMetadata,
  ) {
    const companyId = requireTenant(requestUser);
    const canReturn =
      requestUser.role === Role.ADMIN ||
      requestUser.adminAuthorized === true ||
      requestUser.authorizedPermissions?.includes("refundSales") === true;
    if (!canReturn) {
      throw new ForbiddenException(
        "Solo un administrador puede devolver ventas",
      );
    }

    try {
      const clientRequestId = dto.clientRequestId?.trim() || undefined;
      if (clientRequestId) {
        const existing = await this.prisma.sale.findFirst({
          where: { companyId, clientRequestId, kind: "refund" },
          include: this.saleInclude(),
        });
        if (existing) {
          if (existing.refundedSaleId !== saleId) throw new ConflictException("SALE_RETURN_IDEMPOTENCY_ORIGINAL_MISMATCH");
          const ecfCreditNote = await this.prepareRefundCreditNote(
            requestUser,
            companyId,
            saleId,
            existing.id,
            dto.reason,
          );
          return this.withRefundFiscalOutcome(existing, ecfCreditNote);
        }
      }

      const refundPath = classifyFinancialContract(
        {
          originalSaleCashSessionId: dto.originalSaleCashSessionId,
          operationCashSessionId: dto.operationCashSessionId,
          operationOccurredAt: dto.operationOccurredAt,
        },
        [
          "originalSaleCashSessionId",
          "operationCashSessionId",
          "operationOccurredAt",
        ],
      );
      if (refundPath === "INVALID_PARTIAL_REQUEST") {
        throw partialFinancialContractRejected("refund");
      }
      if (
        refundPath === "LEGACY_COMPAT_PATH" &&
        !financialLegacyCompatEnabled()
      ) {
        this.logger.warn(
          `OFFLINE_REFUND_LEGACY_MISSING_SESSION company=${companyId} userId=${requestUser.id} saleId=${saleId}`,
        );
        throw legacyCompatRejected();
      }
      const operationSession =
        refundPath === "SAFE_NEW_PATH"
          ? await this.resolveOperationCashSession(
              requestUser,
              companyId,
              dto.operationCashSessionId,
              "REFUND",
              this.resolveSaleOccurredAt(dto.operationOccurredAt),
            )
          : await this.resolveLegacyCurrentOpenSession(
              requestUser,
              companyId,
              "refund",
              this.resolveSaleOccurredAt(dto.operationOccurredAt),
            );
      if (refundPath === "LEGACY_COMPAT_PATH") {
        this.logLegacyFinancialRequest({
          operation: "refund",
          companyId,
          userId: requestUser.id,
          clientRequestId,
          resolvedCashSessionId: operationSession.id,
          ...requestMetadata,
        });
        this.logger.warn(
          `LEGACY_REFUND_CONTEXT_RESOLUTION company=${companyId} userId=${requestUser.id} saleId=${saleId} operationSessionId=${operationSession.id}`,
        );
      }
      const operationOccurredAt = this.resolveSaleOccurredAt(
        dto.operationOccurredAt,
      );

      const returned = await this.prisma.$transaction(async (tx) => {
        await this.lockReturnableSale(tx, companyId, saleId);
        const sale = await tx.sale.findFirst({
          where: { id: saleId, companyId },
          include: {
            items: true,
            creditPayments: true,
          },
        });
        if (!sale || sale.isDeleted || sale.kind !== "invoice") {
          throw new NotFoundException("Venta no encontrada");
        }
        const originalSaleCashSessionId = dto.originalSaleCashSessionId?.trim();
        if (
          refundPath === "SAFE_NEW_PATH" &&
          sale.cashSessionId !== originalSaleCashSessionId
        ) {
          this.logger.warn(
            `OFFLINE_REFUND_ORIGINAL_SESSION_MISMATCH company=${companyId} userId=${requestUser.id} saleId=${saleId} expected=${sale.cashSessionId} received=${originalSaleCashSessionId}`,
          );
          throw new ConflictException({
            code: "ORIGIN_SESSION_NOT_FOUND",
            errorCode: "ORIGIN_SESSION_NOT_FOUND",
            message:
              "Esta operación pertenece a un turno que necesita revisión antes de sincronizarse.",
          });
        }
        if (sale.cancelledAt || sale.inventoryRestoredAt) {
          throw new BadRequestException({
            code: "SALE_CANCELLED",
            message: "Esta venta ya fue cancelada y no puede devolverse.",
          });
        }
        if (clientRequestId) {
          const existing = await tx.sale.findFirst({
            where: { companyId, clientRequestId, kind: "refund" },
            include: this.saleInclude(),
          });
          if (existing) {
            if (existing.refundedSaleId !== saleId) throw new ConflictException("SALE_RETURN_IDEMPOTENCY_ORIGINAL_MISMATCH");
            return existing;
          }
        }

        const originalItems = new Map(
          sale.items.map((item) => [item.id, item]),
        );
        const { financialReturned, inventoryReturned, financialAmounts } = await this.returnQuantityMaps(
          tx, companyId, saleId, sale.items.map((item) => item.id),
        );
        const requestedInput =
          dto.items && dto.items.length
            ? dto.items.map((item) => ({
                saleItemId: item.saleItemId,
                qty: new Prisma.Decimal(item.qty),
              }))
            : sale.items.map((item) => ({
                saleItemId: item.id,
                qty: new Prisma.Decimal(item.qty).minus(financialReturned.get(item.id) ?? 0),
              })).filter(item => item.qty.gt(0));
        if (requestedInput.length === 0) throw new BadRequestException({ code: "SALE_ALREADY_FULLY_RETURNED",
          message: "Esta factura ya fue devuelta completamente." });

        const requestedByItem = new Map<string, Prisma.Decimal>();
        for (const item of requestedInput) {
          requestedByItem.set(
            item.saleItemId,
            (
              requestedByItem.get(item.saleItemId) ?? new Prisma.Decimal(0)
            ).plus(item.qty),
          );
        }
        const requestedItems = [...requestedByItem.entries()].map(
          ([saleItemId, qty]) => ({ saleItemId, qty }),
        );
        const restoreInventory = dto.restoreInventory !== false;
        const validatedRefundItems = requestedItems.map((request, index) => {
          const original = originalItems.get(request.saleItemId);
          if (!original) {
            throw new BadRequestException(
              `Item inválido en devolución #${index + 1}`,
            );
          }
          if (request.qty.lte(0)) {
            throw new BadRequestException(
              `Cantidad inválida en devolución #${index + 1}`,
            );
          }
          validateQuantityForUnit({
            quantity: request.qty,
            unit: {
              code: original.unitCodeSnapshot,
              name: original.unitNameSnapshot,
              symbol: original.unitSymbolSnapshot,
              precision: original.unitPrecisionSnapshot,
              allowDecimals: original.unitPrecisionSnapshot > 0,
            },
            label: `devolución #${index + 1}`,
          });
          const alreadyFinancialReturned =
            financialReturned.get(original.id) ?? new Prisma.Decimal(0);
          const remainingFinancialQty = original.qty.minus(
            alreadyFinancialReturned,
          );
          if (request.qty.greaterThan(remainingFinancialQty)) {
            throw new BadRequestException({
              code: remainingFinancialQty.lte(0)
                ? "SALE_ALREADY_FULLY_RETURNED"
                : "RETURN_QUANTITY_EXCEEDED",
              message: remainingFinancialQty.lte(0)
                ? "Esta venta ya fue devuelta completamente."
                : `La devolución de ${original.productNameSnapshot} supera la cantidad disponible.`,
            });
          }
          if (restoreInventory && original.inventoryTrackedSnapshot === true) {
            const alreadyInventoryReturned =
              inventoryReturned.get(original.id) ?? new Prisma.Decimal(0);
            const remainingInventoryQty = original.qty.minus(
              alreadyInventoryReturned,
            );
            if (request.qty.greaterThan(remainingInventoryQty)) {
              throw new BadRequestException({
                code: "RETURN_QUANTITY_EXCEEDED",
                message: `La devolución de ${original.productNameSnapshot} supera la cantidad disponible para restaurar inventario.`,
              });
            }
          }
          return { original, request };
        });
        let allocated: ReturnType<typeof allocateRefundMoney>;
        try {
          const fiscalTotal = sale.items.reduce((sum, item) => sum.plus(item.taxableBase).plus(item.exemptAmount).plus(item.taxAmount), new Prisma.Decimal(0));
          allocated = allocateRefundMoney({ originals: sale.items.map(item => ({ ...item,
            // Legacy rows may store net subtotalSold; the frozen header and tax
            // components together must prove the gross amount before using it.
            subtotalSold: fiscalTotal.eq(sale.totalSold) ? item.taxableBase.plus(item.exemptAmount).plus(item.taxAmount) : item.subtotalSold,
            taxExempt: item.taxExempt || !sale.fiscalTaxEnabled,
          })), previous: financialAmounts, requested: requestedItems });
        }
        catch (error) {
          if (!(error instanceof RefundMoneyAllocationError)) throw error;
          throw new BadRequestException({ code: error.message,
            message: "Los importes ya devueltos necesitan revisión antes de otra devolución. No se registró ningún cambio." });
        }
        const refundItems = validatedRefundItems.map(({ original, request }) => {
          const amounts = allocated.get(original.id)!;
          const subtotalCost = amounts.cost.neg();
          const lineTotal = amounts.total.neg();
          const taxableBase = amounts.base.neg();
          const taxAmount = amounts.tax.neg();
          const exemptAmount = amounts.exempt.neg();
          const lineDiscountAmount = amounts.discount.neg();
          const grossAmount = amounts.gross.neg();
          const commercialProfit = lineTotal.minus(subtotalCost);
          const netTaxProfit = taxableBase
            .plus(exemptAmount)
            .minus(subtotalCost);
          return {
            original,
            data: {
              refundedSaleItemId: original.id,
              productId: original.productId,
              productSource: original.productSource,
              sourceProductId: original.sourceProductId,
              warehouseId: original.warehouseId,
              warehouseNameSnapshot: original.warehouseNameSnapshot,
              warehouseCodeSnapshot: original.warehouseCodeSnapshot,
              productNameSnapshot: original.productNameSnapshot,
              productImageSnapshot: original.productImageSnapshot,
              qty: request.qty,
              inventoryTrackedSnapshot:
                (original as any).inventoryTrackedSnapshot ??
                (Boolean(original.productId) &&
                  (!original.productSource ||
                    original.productSource === ProductSource.LOCAL)),
              unitCodeSnapshot: original.unitCodeSnapshot,
              unitNameSnapshot: original.unitNameSnapshot,
              unitSymbolSnapshot: original.unitSymbolSnapshot,
              unitPrecisionSnapshot: original.unitPrecisionSnapshot,
              priceSoldUnit: original.priceSoldUnit,
              grossAmount,
              lineDiscountAmount,
              taxableBase,
              taxRate: original.taxRate,
              taxAmount,
              exemptAmount,
              taxIncluded: original.taxIncluded,
              taxExempt: original.taxExempt,
              costUnitSnapshot: original.costUnitSnapshot,
              subtotalSold: lineTotal,
              subtotalCost,
              profit: commercialProfit,
              commercialProfit,
              netTaxProfit,
            },
          };
        });

        let legacyWarehouse: ResolvedSaleWarehouse | null = null;
        for (const item of refundItems) {
          if (!restoreInventory) continue;
          if (item.original.inventoryTrackedSnapshot !== true) continue;
          if (
            item.original.productSource &&
            item.original.productSource !== "LOCAL"
          ) {
            throw new BadRequestException(
              "Las devoluciones de productos FULLPOS requieren integración writable validada.",
            );
          }
          if (!item.original.productId || item.original.warehouseId) continue;
          {
            legacyWarehouse ??= await this.resolveLegacyCancellationWarehouse(
              tx,
              companyId,
            );
            item.data.warehouseId = legacyWarehouse.id;
            item.data.warehouseNameSnapshot = legacyWarehouse.name;
            item.data.warehouseCodeSnapshot = legacyWarehouse.code;
          }
        }

        const totalSold = refundItems
          .reduce(
            (sum, item) => sum.plus(item.data.subtotalSold),
            new Prisma.Decimal(0),
          )
          .toDecimalPlaces(2);
        const totalCost = refundItems
          .reduce(
            (sum, item) => sum.plus(item.data.subtotalCost),
            new Prisma.Decimal(0),
          )
          .toDecimalPlaces(2);
        const taxableBase = refundItems
          .reduce(
            (sum, item) => sum.plus(item.data.taxableBase),
            new Prisma.Decimal(0),
          )
          .toDecimalPlaces(2);
        const taxAmount = refundItems
          .reduce(
            (sum, item) => sum.plus(item.data.taxAmount),
            new Prisma.Decimal(0),
          )
          .toDecimalPlaces(2);
        const exemptAmount = refundItems
          .reduce(
            (sum, item) => sum.plus(item.data.exemptAmount),
            new Prisma.Decimal(0),
          )
          .toDecimalPlaces(2);
        const discountAmount = refundItems
          .reduce(
            (sum, item) => sum.plus(item.data.lineDiscountAmount),
            new Prisma.Decimal(0),
          )
          .toDecimalPlaces(2);
        const totalProfit = totalSold.minus(totalCost).toDecimalPlaces(2);
        const netTaxRevenue = taxableBase.plus(exemptAmount);
        const netTaxProfit = netTaxRevenue.minus(totalCost).toDecimalPlaces(2);
        const commercialMargin = totalSold.abs().gt(0)
          ? totalProfit.div(totalSold.abs()).toDecimalPlaces(4)
          : new Prisma.Decimal(0);
        const netTaxMargin = netTaxRevenue.abs().gt(0)
          ? netTaxProfit.div(netTaxRevenue.abs()).toDecimalPlaces(4)
          : new Prisma.Decimal(0);
        const paymentAllocation = this.allocateRefundPayment(sale, totalSold);

        const returned = await tx.sale.create({
          data: {
            userId: requestUser.id,
            companyId,
            clientRequestId,
            refundedSaleId: saleId,
            customerId: sale.customerId,
            cashSessionId: operationSession.id,
            saleDate: operationOccurredAt,
            note:
              dto.reason?.trim() ||
              (restoreInventory
                ? "DEVOLUCION: venta devuelta desde historial."
                : "REEMBOLSO FINANCIERO: no restaura inventario."),
            paymentMethod: "refund",
            paymentCashAmount: paymentAllocation.paymentCashAmount,
            paymentTransferAmount: paymentAllocation.paymentTransferAmount,
            creditAmount: paymentAllocation.creditAmount,
            creditPaidAmount: paymentAllocation.creditPaidAmount,
            creditBalance: paymentAllocation.creditBalance,
            creditStatus: "none",
            kind: "refund",
            status: "RETURNED",
            totalSold,
            fiscalTaxEnabled: sale.fiscalTaxEnabled,
            fiscalPriceMode: sale.fiscalPriceMode,
            taxableBase,
            taxAmount,
            exemptAmount,
            discountAmount,
            fiscalVoucherType: sale.fiscalVoucherType,
            issuerNameSnapshot: sale.issuerNameSnapshot,
            issuerTaxIdSnapshot: sale.issuerTaxIdSnapshot,
            issuerAddressSnapshot: sale.issuerAddressSnapshot,
            issuerPhoneSnapshot: sale.issuerPhoneSnapshot,
            issuerEmailSnapshot: sale.issuerEmailSnapshot,
            fiscalCustomerTaxId: sale.fiscalCustomerTaxId,
            fiscalCustomerName: sale.fiscalCustomerName,
            customerAddressSnapshot: sale.customerAddressSnapshot,
            customerPhoneSnapshot: sale.customerPhoneSnapshot,
            totalCost,
            totalProfit,
            commercialProfit: totalProfit,
            netTaxProfit,
            commercialMargin,
            netTaxMargin,
            commissionRate: new Prisma.Decimal(0),
            commissionAmount: new Prisma.Decimal(0),
            items: {
              create: refundItems.map((item) => item.data),
            },
          },
          include: this.saleInclude(),
        });

        if (paymentAllocation.originalCreditUpdate) {
          await tx.sale.update({
            where: { id: saleId },
            data: paymentAllocation.originalCreditUpdate,
          });
        }

        if (restoreInventory) {
          for (const refundItem of returned.items) {
            const item = refundItems.find(
              (candidate) =>
                candidate.original.id === refundItem.refundedSaleItemId,
            );
            if (
              !item ||
              !item.original.productId ||
              item.original.inventoryTrackedSnapshot !== true
            ) {
              continue;
            }
            const warehouseId =
              item.original.warehouseId ?? item.data.warehouseId;
            if (!warehouseId) {
              throw new BadRequestException(
                "No se pudo resolver el almacen original de la devolucion.",
              );
            }
            const reason =
              !item.original.warehouseId && item.data.warehouseId
                ? "LEGACY_MAIN_WAREHOUSE_FALLBACK"
                : dto.reason?.trim() || "SALE_RETURN";

            await this.inventoryMutationService().increaseStockInTransaction(
              tx,
              {
                companyId,
                productId: item.original.productId,
                warehouseId,
                quantity: refundItem.qty,
                type: InventoryMovementType.RETURN,
                sourceType: "SALE_RETURN",
                sourceId: returned.id,
                sourceItemId: refundItem.id,
                reason,
                createdByUserId: requestUser.id,
              },
            );
          }
        }

        return tx.sale.findUniqueOrThrow({
          where: { id: returned.id },
          include: this.saleInclude(),
        });
      }, SALE_RETURN_TRANSACTION_OPTIONS);
      this.emitSaleEvent(companyId, "sale.returned", saleId, {
        userId: requestUser.id,
        cashSessionId: returned.cashSessionId,
        saleDate: returned.saleDate,
      });
      const ecfCreditNote = await this.prepareRefundCreditNote(
        requestUser,
        companyId,
        saleId,
        returned.id,
        dto.reason,
      );
      return this.withRefundFiscalOutcome(returned, ecfCreditNote);
    } catch (error) {
      if (
        error instanceof Prisma.PrismaClientKnownRequestError &&
        error.code === "P2002" &&
        dto.clientRequestId
      ) {
        const existing = await this.prisma.sale.findFirst({
          where: {
            companyId,
            clientRequestId: dto.clientRequestId.trim(),
            kind: "refund",
          },
          include: this.saleInclude(),
        });
        if (existing) {
          if (existing.refundedSaleId !== saleId) throw new ConflictException("SALE_RETURN_IDEMPOTENCY_ORIGINAL_MISMATCH");
          return this.withRefundFiscalOutcome(existing, await this.prepareRefundCreditNote(requestUser, companyId, saleId, existing.id, dto.reason));
        }
      }
      if (!this.isSchemaMismatch(error)) throw error;
      throw new NotFoundException("Venta no encontrada");
    }
  }

  async listCredits(user: TenantUser, includePaid = false) {
    const companyId = requireTenant(user);
    const where: Prisma.SaleWhereInput = {
      companyId,
      isDeleted: false,
      creditStatus: includePaid ? { in: ["open", "paid"] } : "open",
    };

    return this.findManySalesWithFallback(where, this.saleInclude());
  }

  async getById(user: TenantUser, saleId: string) {
    const companyId = requireTenant(user);
    const sale = await this.prisma.sale.findFirst({
      where: { id: saleId, companyId, isDeleted: false },
      include: this.saleInclude(),
    });
    if (!sale) throw new NotFoundException('Venta no encontrada');
    const [result] = await this.withElectronicIdentities(companyId, [sale]);
    return result;
  }

  async addCreditPayment(
    user: TenantUser,
    saleId: string,
    dto: AddCreditPaymentDto,
    requestMetadata?: FinancialClientMetadata,
  ) {
    const companyId = requireTenant(user);
    const paymentPath = classifyFinancialContract(
      {
        operationId: dto.operationId,
        operationCashSessionId: dto.operationCashSessionId,
        paidAt: dto.paidAt,
      },
      ["operationId", "operationCashSessionId", "paidAt"],
    );
    if (paymentPath === "INVALID_PARTIAL_REQUEST") {
      throw partialFinancialContractRejected("credit.payment");
    }
    if (
      paymentPath === "LEGACY_COMPAT_PATH" &&
      !financialLegacyCompatEnabled()
    ) {
      this.logger.warn(
        `OFFLINE_CREDIT_PAYMENT_LEGACY_MISSING_OPERATION company=${companyId} userId=${user.id} saleId=${saleId}`,
      );
      throw legacyCompatRejected();
    }
    const operationId = (dto.operationId ?? "").trim();
    const assertPaymentIdentity = (payment: {
      saleId: string; userId: string; cashSessionId: string | null;
      cashAmount: Prisma.Decimal; transferAmount: Prisma.Decimal; paidAt: Date;
    }) => {
      if (payment.saleId !== saleId || payment.userId !== user.id ||
          payment.cashSessionId !== dto.operationCashSessionId ||
          !payment.cashAmount.equals(dto.cashAmount ?? 0) ||
          !payment.transferAmount.equals(dto.transferAmount ?? 0) ||
          payment.paidAt.getTime() !== new Date(dto.paidAt!).getTime()) {
        throw new ConflictException('La referencia del abono corresponde a otra operación. Comprueba el crédito antes de continuar.');
      }
    };
    if (paymentPath === "SAFE_NEW_PATH") {
      const existingPayment = await this.prisma.saleCreditPayment.findFirst({
        where: { companyId, operationId },
        include: { sale: { include: this.saleInclude() } },
      });
      if (existingPayment) {
        assertPaymentIdentity(existingPayment);
        return { payment: existingPayment, sale: existingPayment.sale };
      }
    }

    const sale = await this.prisma.sale.findFirst({
      where: { id: saleId, companyId },
      include: { customer: true },
    });
    if (!sale || sale.isDeleted || sale.creditStatus === "none") {
      throw new NotFoundException("Crédito no encontrado");
    }

    const operationSession =
      paymentPath === "SAFE_NEW_PATH"
        ? await this.resolveOperationCashSession(
            user,
            companyId,
            dto.operationCashSessionId,
            "CREDIT_PAYMENT",
            this.resolveSaleOccurredAt(dto.paidAt),
          )
        : await this.resolveLegacyCurrentOpenSession(
            user,
            companyId,
            "credit.payment",
            this.resolveSaleOccurredAt(dto.paidAt),
          );
    if (paymentPath === "LEGACY_COMPAT_PATH") {
      this.logLegacyFinancialRequest({
        operation: "credit.payment",
        companyId,
        userId: user.id,
        resolvedCashSessionId: operationSession.id,
        ...requestMetadata,
      });
      this.logger.warn(
        `LEGACY_CREDIT_PAYMENT company=${companyId} userId=${user.id} saleId=${saleId} operationSessionId=${operationSession.id}`,
      );
    }
    const paidAt = this.resolveSaleOccurredAt(dto.paidAt);

    const cashAmount = new Prisma.Decimal(dto.cashAmount ?? 0);
    const transferAmount = new Prisma.Decimal(dto.transferAmount ?? 0);
    const amount = cashAmount.plus(transferAmount);
    if (amount.lte(0)) {
      throw new BadRequestException("El abono debe ser mayor que cero.");
    }
    if (amount.greaterThan(sale.creditBalance)) {
      throw new BadRequestException(
        "El abono no puede superar el saldo pendiente.",
      );
    }

    let result;
    try {
      result = await this.prisma.$transaction(async (tx) => {
        const payment = await tx.saleCreditPayment.create({
          data: {
            saleId,
            companyId,
            userId: user.id,
            cashSessionId: operationSession.id,
            operationId: operationId || null,
            amount,
            cashAmount,
            transferAmount,
            note: dto.note?.trim() || null,
            paidAt,
          },
        });
        const nextPaid = sale.creditPaidAmount.plus(amount);
        const nextBalance = sale.creditBalance.minus(amount);
        const nextStatus = nextBalance.lte(0) ? "paid" : "open";
        // Compare the financial snapshot atomically. A concurrent collection,
        // refund or cancellation must not overwrite another confirmed balance.
        const updated = await tx.sale.updateMany({
          where: { id: saleId, companyId, isDeleted: false,
            creditStatus: sale.creditStatus,
            creditBalance: sale.creditBalance,
            creditPaidAmount: sale.creditPaidAmount,
            paymentCashAmount: sale.paymentCashAmount,
            paymentTransferAmount: sale.paymentTransferAmount,
          },
          data: {
            paymentCashAmount: sale.paymentCashAmount.plus(cashAmount),
            paymentTransferAmount:
              sale.paymentTransferAmount.plus(transferAmount),
            creditPaidAmount: nextPaid,
            creditBalance: nextBalance,
            creditStatus: nextStatus,
            status: nextStatus === "paid" ? "PAID" : "CREDIT",
          },
        });
        if (updated.count !== 1) {
          throw new ConflictException({ code: 'CREDIT_BALANCE_CHANGED', message: 'El saldo cambió mientras registrabas el abono. Actualiza el crédito y comprueba los pagos antes de continuar.' });
        }
        const updatedSale = await tx.sale.findFirstOrThrow({
          where: { id: saleId, companyId }, include: this.saleInclude(),
        });
        return { payment, sale: updatedSale };
      });
    } catch (error) {
      if (
        operationId &&
        error instanceof Prisma.PrismaClientKnownRequestError &&
        error.code === "P2002"
      ) {
        const existing = await this.prisma.saleCreditPayment.findFirst({
          where: { companyId, operationId },
          include: { sale: { include: this.saleInclude() } },
        });
        if (existing) {
          assertPaymentIdentity(existing);
          return { payment: existing, sale: existing.sale };
        }
      }
      throw error;
    }
    this.emitSaleEvent(companyId, "sale.credit_payment.created", saleId, {
      userId: user.id,
      cashSessionId: operationSession.id,
      saleDate: result.sale.saleDate,
    });
    return result;
  }

  private async resolveOperationCashSession(
    user: TenantUser,
    companyId: string,
    operationCashSessionId: string | undefined,
    operationType: "REFUND" | "CREDIT_PAYMENT",
    occurredAt: Date = new Date(),
  ) {
    const requested = operationCashSessionId?.trim();
    if (!requested) {
      this.logger.warn(
        `OFFLINE_${operationType}_LEGACY_MISSING_SESSION company=${companyId} userId=${user.id}`,
      );
      throw new ConflictException({
        code: "LEGACY_MISSING_SESSION",
        errorCode: "LEGACY_MISSING_SESSION",
        message: "Actualiza Fullpos para completar esta operación.",
      });
    }

    const session = await this.prisma.cashSession.findFirst({
      where: { id: requested, companyId, openedByUserId: user.id },
    });
    if (!session) {
      this.logger.warn(
        `OFFLINE_${operationType}_SESSION_NOT_FOUND company=${companyId} userId=${user.id} operationSessionId=${requested}`,
      );
      throw new ConflictException({
        code: "ORIGIN_SESSION_NOT_FOUND",
        errorCode: "ORIGIN_SESSION_NOT_FOUND",
        message:
          "Esta operación pertenece a un turno que necesita revisión antes de sincronizarse.",
      });
    }
    if (session.status !== "OPEN" || session.closedAt != null) {
      this.logger.warn(
        `OFFLINE_${operationType}_SESSION_CLOSED company=${companyId} userId=${user.id} operationSessionId=${requested} status=${session.status}`,
      );
      throw new ConflictException({
        code: "ORIGIN_SESSION_CLOSED",
        errorCode: "ORIGIN_SESSION_CLOSED",
        message:
          "Esta operación pertenece a un turno que ya fue cerrado y necesita revisión.",
      });
    }
    const window = evaluateShiftOperationWindow({ occurredAt, session });
    if (!window.allowed) {
      this.logger.warn(
        `OFFLINE_${operationType}_SESSION_OUT_OF_WINDOW company=${companyId} userId=${user.id} operationSessionId=${requested} code=${window.code} sessionBusinessDate=${session.businessDate ?? "null"} occurredAt=${occurredAt.toISOString()}`,
      );
      throw new ConflictException(
        shiftWindowRejected(window.code, window.reason, session.id),
      );
    }
    return session;
  }

  private async resolveLegacyCurrentOpenSession(
    user: TenantUser,
    companyId: string,
    operation: string,
    occurredAt: Date = new Date(),
  ) {
    const session = await this.prisma.cashSession.findFirst({
      where: {
        openedByUserId: user.id,
        companyId,
        status: "OPEN",
        closedAt: null,
      },
      orderBy: { openedAt: "desc" },
    });
    if (!session) {
      throw new BadRequestException(
        operation === "refund"
          ? "Debes abrir caja antes de registrar una devolución."
          : operation === "credit.payment"
            ? "Debes abrir caja antes de registrar un abono."
            : "Debes abrir caja antes de facturar.",
      );
    }
    // El fallback legacy (cliente antiguo sin sessionId) NO puede seguir
    // imputando operaciones a un turno de días anteriores: mismo blindaje que
    // el camino nuevo, para que un cliente viejo quede protegido sin actualizar.
    const window = evaluateShiftOperationWindow({ occurredAt, session });
    if (!window.allowed) {
      this.logger.warn(
        `LEGACY_${operation}_SESSION_OUT_OF_WINDOW company=${companyId} userId=${user.id} session=${session.id} code=${window.code} sessionBusinessDate=${session.businessDate ?? "null"} occurredAt=${occurredAt.toISOString()}`,
      );
      throw new ConflictException(
        shiftWindowRejected(window.code, window.reason, session.id),
      );
    }
    return session;
  }

  private logLegacyFinancialRequest(
    context: {
      operation: string;
      companyId: string;
      userId: string;
      clientRequestId?: string | null;
      resolvedCashSessionId?: string | null;
    } & FinancialClientMetadata,
  ) {
    this.logger.warn(JSON.stringify(legacyFinancialLogPayload(context)));
  }

  async purgeAllForDebug(user: TenantUser) {
    if (!isAdminLike(user)) {
      throw new ForbiddenException(
        "Solo un administrador puede limpiar ventas.",
      );
    }

    const companyId = requireTenant(user);
    const deleted = await this.prisma.sale.deleteMany({ where: { companyId } });
    return {
      ok: true,
      deletedSales: deleted.count,
    };
  }

  private normalizeItem(
    item: CreateSaleItemDto,
    index: number,
    productMap: Map<
      string,
      {
        id: string;
        nombre: string;
        imagen: string | null;
        costo: Prisma.Decimal;
        stock: Prisma.Decimal;
        taxTreatment: "INHERIT" | "TAXABLE" | "EXEMPT";
        taxRate: Prisma.Decimal | null;
        taxPriceMode: "NO_TAX" | "TAX_ADDED" | "TAX_INCLUDED" | null;
        itemType?: ProductItemType;
        trackInventory?: boolean;
        unitOfMeasure: UnitOfMeasureSnapshot | null;
      }
    >,
    companyInventoryEnabled = true,
  ): NormalizedSaleItem {
    const qty = new Prisma.Decimal(item.qty);
    const priceSoldUnit = new Prisma.Decimal(item.priceSoldUnit);
    const rawOriginal = item.originalUnitPriceSnapshot === undefined
      ? undefined : new Prisma.Decimal(item.originalUnitPriceSnapshot);
    if (!priceSoldUnit.eq(priceSoldUnit.toDecimalPlaces(2)) ||
        (rawOriginal !== undefined && !rawOriginal.eq(rawOriginal.toDecimalPlaces(2)))) {
      throw new BadRequestException({
        code: "SALE_UNIT_PRICE_PRECISION_UNSUPPORTED",
        message: `El precio comercial del item #${index + 1} debe expresarse en centavos. Revisa el descuento antes de cobrar.`,
      });
    }
    const originalUnitPriceSnapshot = rawOriginal === undefined
      ? undefined : Prisma.Decimal.max(rawOriginal, priceSoldUnit);

    if (qty.lte(0)) {
      throw new BadRequestException(`Cantidad inválida en item #${index + 1}`);
    }

    if (priceSoldUnit.lt(0)) {
      throw new BadRequestException(`Precio inválido en item #${index + 1}`);
    }

    if (item.productId) {
      const product = productMap.get(item.productId);
      if (!product) {
        throw new BadRequestException(
          `Producto inválido en item #${index + 1}`,
        );
      }
      validateQuantityForUnit({
        quantity: qty,
        unit: product.unitOfMeasure,
        label: `item #${index + 1}`,
      });

      const costUnitSnapshot = new Prisma.Decimal(product.costo);
      const subtotalSold = qty.mul(priceSoldUnit).toDecimalPlaces(2);
      const subtotalCost = qty.mul(costUnitSnapshot).toDecimalPlaces(2);
      const profit = subtotalSold.minus(subtotalCost);

      return {
        productId: product.id,
        productSource: ProductSource.LOCAL,
        sourceProductId: product.id,
        productNameSnapshot: product.nombre,
        productImageSnapshot: product.imagen,
        qty,
        ...unitSnapshotFields(product.unitOfMeasure),
        priceSoldUnit,
        manualUnitPriceOverride: item.manualUnitPriceOverride === true,
        originalUnitPriceSnapshot,
        ...this.priceListSnapshotFields(item),
        costUnitSnapshot,
        subtotalSold,
        subtotalCost,
        profit,
        taxTreatment: product.taxTreatment,
        taxRate: product.taxRate,
        taxPriceMode: product.taxPriceMode,
        // Fuente autoritativa: el producto leído de la BD en esta operación.
        // Nunca se toma del DTO del cliente.
        itemTypeSnapshot: product.itemType ?? null,
        inventoryTrackedSnapshot: this.resolveInventoryTrackedSnapshot(
          item,
          product,
          companyInventoryEnabled,
        ),
      };
    }

    const productName = item.productName?.trim();
    if (!productName) {
      throw new BadRequestException(
        `Nombre requerido para item fuera de inventario #${index + 1}`,
      );
    }

    if (item.costUnitSnapshot === undefined || item.costUnitSnapshot === null) {
      throw new BadRequestException(
        `Costo unitario requerido en item fuera de inventario #${index + 1}`,
      );
    }

    const rawCostUnit = new Prisma.Decimal(item.costUnitSnapshot);
    if (rawCostUnit.lt(0)) {
      throw new BadRequestException(`Costo inválido en item #${index + 1}`);
    }
    const costUnitSnapshot = rawCostUnit.toDecimalPlaces(2);
    const externalUnit = this.externalUnitSnapshot(item);
    if (this.hasExternalUnitSnapshot(item)) {
      validateQuantityForUnit({
        quantity: qty,
        unit: externalUnit,
        label: `item #${index + 1}`,
      });
    }

    const subtotalSold = qty.mul(priceSoldUnit).toDecimalPlaces(2);
    const subtotalCost = qty.mul(costUnitSnapshot).toDecimalPlaces(2);
    const profit = subtotalSold.minus(subtotalCost);

    return {
      productId: null,
      productSource: this.externalProductSource(item),
      sourceProductId: this.cleanSourceProductId(item.sourceProductId),
      productNameSnapshot: productName,
      productImageSnapshot: null,
      qty,
      ...unitSnapshotFields(externalUnit),
      priceSoldUnit,
      manualUnitPriceOverride: item.manualUnitPriceOverride === true,
      originalUnitPriceSnapshot,
      ...this.priceListSnapshotFields(item),
      costUnitSnapshot,
      subtotalSold,
      subtotalCost,
      profit,
      taxTreatment: "INHERIT" as const,
      taxRate: null,
      taxPriceMode: null,
      // Declaración explícita del vendedor; nunca implica controlar inventario.
      // Los clientes anteriores sin declaración conservan el valor desconocido.
      itemTypeSnapshot: item.manualItemType ?? null,
      inventoryTrackedSnapshot: false,
    };
  }

  private quotationAlreadyInvoiced(saleId: string) {
    return new ConflictException({ code: "SOURCE_QUOTATION_ALREADY_INVOICED",
      message: "Esta cotización ya tiene una venta registrada. Consulta esa venta; no vuelvas a cobrarla.", saleId });
  }

  private priceListSnapshotFields(item: CreateSaleItemDto) {
    const snapshot: Prisma.InputJsonValue | undefined =
      item.appliedPriceListId || item.appliedPricingRuleId || item.manualUnitPriceOverride
        ? {
            ...(item.manualUnitPriceOverride === true ? { manualUnitPriceOverride: true } : {}),
            priceListId: item.appliedPriceListId ?? null,
            priceListName: item.appliedPriceListNameSnapshot ?? null,
            ruleId: item.appliedPricingRuleId ?? null,
            ruleMode: item.appliedPricingRuleMode ?? null,
          }
        : undefined;
    return {
      appliedPriceListId: item.appliedPriceListId ?? null,
      appliedPriceListNameSnapshot:
        item.appliedPriceListNameSnapshot?.trim() || null,
      appliedPricingRuleId: item.appliedPricingRuleId ?? null,
      appliedPricingRuleMode: item.appliedPricingRuleMode ?? null,
      appliedPricingSnapshot: snapshot,
    };
  }

  private async resolveWholesalePricingForSale(
    companyId: string,
    user: TenantUser,
    customerId: string | null,
    dto: CreateSaleDto,
    items: NormalizedSaleItem[],
  ) {
    if (!this.priceLists) {
      const hasWholesalePayload =
        Boolean(dto.priceListId) ||
        dto.priceListManualOverride === true ||
        dto.items.some(
          (item) => item.appliedPriceListId || item.appliedPricingRuleId || item.manualUnitPriceOverride,
        );
      if (hasWholesalePayload) {
        throw new BadRequestException(
          "El módulo de listas de precios no está disponible.",
        );
      }
      return {
        priceListId: null,
        priceListName: null,
        manualOverride: false,
        lines: new Map<number, never>(),
      };
    }
    return this.priceLists.resolveDocumentPricing({
      companyId,
      user,
      customerId,
      requestedPriceListId: dto.priceListId ?? null,
      requestedPriceListManualOverride: dto.priceListManualOverride,
      lines: items.map((item, index) => ({
        index,
        productId: item.productId,
        quantity: item.qty,
        unitPrice: item.priceSoldUnit,
        manualUnitPriceOverride: item.manualUnitPriceOverride,
        appliedPriceListId: item.appliedPriceListId,
        appliedPricingRuleId: item.appliedPricingRuleId,
      })),
    });
  }

  private resolveInventoryTrackedSnapshot(
    item: Pick<
      CreateSaleItemDto,
      "productId" | "productSource" | "inventoryTrackedSnapshot"
    >,
    product:
      | {
          id: string;
          itemType?: ProductItemType;
          trackInventory?: boolean;
        }
      | undefined,
    companyInventoryEnabled: boolean,
  ) {
    if (!item.productId) return false;
    const productSource = item.productSource ?? ProductSource.LOCAL;
    if (productSource !== ProductSource.LOCAL) return false;
    if (product?.itemType === ProductItemType.SERVICE) return false;
    if (item.inventoryTrackedSnapshot !== undefined) {
      return item.inventoryTrackedSnapshot === true;
    }
    return companyInventoryEnabled && product?.trackInventory !== false;
  }

  private assertNoUnsupportedExternalStockMutation(
    items: NormalizedSaleItem[],
  ) {
    const external = items.find(
      (item) =>
        item.productSource && item.productSource !== ProductSource.LOCAL,
    );
    if (!external) return;
    throw new BadRequestException(
      "Ventas de productos FULLPOS requieren stock writable validado e idempotente antes de registrarse.",
    );
  }

  private externalUnitSnapshot(item: CreateSaleItemDto): UnitOfMeasureSnapshot {
    const code = item.unitCodeSnapshot?.trim() || DEFAULT_UNIT_OF_MEASURE.code;
    const precision = Number(item.unitPrecisionSnapshot ?? 0);
    return {
      code,
      name: item.unitNameSnapshot?.trim() || DEFAULT_UNIT_OF_MEASURE.name,
      symbol: item.unitSymbolSnapshot?.trim() || DEFAULT_UNIT_OF_MEASURE.symbol,
      precision,
      allowDecimals: precision > 0,
    };
  }

  private hasExternalUnitSnapshot(item: CreateSaleItemDto): boolean {
    return (
      item.unitCodeSnapshot !== undefined ||
      item.unitNameSnapshot !== undefined ||
      item.unitSymbolSnapshot !== undefined ||
      item.unitPrecisionSnapshot !== undefined
    );
  }

  private externalProductSource(item: CreateSaleItemDto): ProductSource | null {
    if (!item.productSource) return null;
    if (item.productSource === "LOCAL") return ProductSource.LOCAL;
    return item.productSource as ProductSource;
  }

  private cleanSourceProductId(value: unknown) {
    const text = String(value ?? "").trim();
    return text.length > 0 ? text : null;
  }

  private resolveSaleOccurredAt(value?: string | null) {
    const text = value?.trim();
    if (!text) return new Date();
    const parsed = parseServerInstant(text);
    const now = Date.now();
    if (parsed.getTime() > now + 5 * 60 * 1000) {
      throw new BadRequestException({
        code: "SALE_OPERATION_IN_FUTURE",
        message: "La fecha de la operación está adelantada. Revisa el reloj del equipo y conserva la operación para revisión.",
      });
    }
    return parsed;
  }

  private logOfflineSyncConflictIfSafe(
    error: unknown,
    context: {
      companyId: string;
      clientRequestId: string | null;
      terminalId?: string | null;
      warehouseId?: string | null;
    },
  ) {
    const response =
      typeof (error as { getResponse?: unknown }).getResponse === "function"
        ? (error as { getResponse: () => unknown }).getResponse()
        : null;
    const body =
      response && typeof response === "object"
        ? (response as Record<string, unknown>)
        : null;
    const code = String(body?.errorCode ?? body?.code ?? "").trim();
    if (
      !code.includes("STOCK") &&
      !code.includes("WAREHOUSE") &&
      !code.includes("TERMINAL")
    ) {
      return;
    }
    const details =
      body?.details && typeof body.details === "object"
        ? (body.details as Record<string, unknown>)
        : {};
    // eslint-disable-next-line no-console
    console.warn("[offline-sync-conflict]", {
      companyId: context.companyId,
      clientRequestId: context.clientRequestId,
      conflictType: code,
      productId: details.productId,
      warehouseId: details.warehouseId ?? context.warehouseId,
      terminalId: context.terminalId,
    });
  }

  private toNumber(
    value: Prisma.Decimal | number | string | null | undefined,
  ): number {
    if (value === null || value === undefined) return 0;
    if (typeof value === "number") return value;
    return Number(value);
  }

  private normalizeSalePayment(dto: CreateSaleDto, totalSold: Prisma.Decimal) {
    const allowed = new Set(["cash", "transfer", "mixed", "credit"]);
    const requestedMethod = (dto.paymentMethod ?? "cash").trim();
    const paymentMethod = allowed.has(requestedMethod)
      ? (requestedMethod as "cash" | "transfer" | "mixed" | "credit")
      : "cash";
    const cashWasProvided = dto.paymentCashAmount !== undefined;
    const transferWasProvided = dto.paymentTransferAmount !== undefined;
    const total = totalSold.toDecimalPlaces(2);

    let paymentCashAmount = new Prisma.Decimal(
      dto.paymentCashAmount ??
        (paymentMethod === "cash" ? total.toNumber() : 0),
    ).toDecimalPlaces(2);
    let paymentTransferAmount = new Prisma.Decimal(
      dto.paymentTransferAmount ??
        (paymentMethod === "transfer" ? total.toNumber() : 0),
    ).toDecimalPlaces(2);

    if (paymentCashAmount.lt(0) || paymentTransferAmount.lt(0)) {
      throw new BadRequestException(
        "Los montos de pago no pueden ser negativos.",
      );
    }

    if (paymentMethod === "cash") {
      paymentCashAmount = total;
      paymentTransferAmount = new Prisma.Decimal(0);
    }

    if (paymentMethod === "transfer") {
      paymentCashAmount = new Prisma.Decimal(0);
      paymentTransferAmount = total;
    }

    const paidAmount = paymentCashAmount.plus(paymentTransferAmount);

    if (paymentMethod === "mixed") {
      if (!cashWasProvided || !transferWasProvided) {
        throw new BadRequestException(
          "El pago mixto requiere monto en efectivo y monto por transferencia.",
        );
      }
      if (paymentCashAmount.lte(0) || paymentTransferAmount.lte(0)) {
        throw new BadRequestException(
          "El pago mixto debe tener efectivo y transferencia mayores que cero.",
        );
      }
      if (paidAmount.minus(total).abs().greaterThan(0.009)) {
        throw new BadRequestException(
          "En pago mixto, efectivo + transferencia debe coincidir con el total.",
        );
      }
    }

    const requestedCreditAmount = new Prisma.Decimal(
      dto.creditAmount ?? 0,
    ).toDecimalPlaces(2);
    const computedCreditAmount = total.minus(paidAmount);
    if (
      paymentMethod === "credit" &&
      requestedCreditAmount.minus(computedCreditAmount).gt(MONEY_EPSILON)
    ) {
      throw new BadRequestException(
        "El monto a crédito no puede superar el saldo pendiente de la factura.",
      );
    }
    // El crédito financiado es SIEMPRE el saldo real de la factura. Un
    // `creditAmount` del cliente por encima de `total - pagado` (API client
    // hostil/desactualizado) inflaba `creditBalance` y la cuenta por cobrar.
    const creditAmount =
      paymentMethod === "credit" ? computedCreditAmount : new Prisma.Decimal(0);
    const creditBalance =
      paymentMethod === "credit" ? creditAmount : new Prisma.Decimal(0);

    if (
      paymentMethod !== "credit" &&
      paidAmount.minus(total).abs().greaterThan(0.009)
    ) {
      throw new BadRequestException(
        "El monto pagado debe coincidir con el total de la factura.",
      );
    }
    if (paymentMethod === "credit" && paidAmount.greaterThan(total)) {
      throw new BadRequestException(
        "El abono inicial no puede superar el total de la factura.",
      );
    }

    // Tender (efectivo recibido) y devuelta. Son OPCIONALES: cuando el cliente
    // (versión legada) no los envía se conservan NULL para no fabricar un
    // tender histórico inexistente. paymentCashAmount permanece como el
    // efectivo NETO retenido por la venta.
    const tender = deriveCashTenderChange({
      cashReceived: dto.cashReceived,
      changeAmount: dto.changeAmount,
      paymentCashAmount,
    });

    return {
      paymentMethod,
      paymentCashAmount,
      paymentTransferAmount,
      cashReceived: tender.cashReceived,
      changeAmount: tender.changeAmount,
      paidAmount,
      creditAmount,
      creditBalance,
    };
  }

  private buildDateRange(
    from?: string,
    to?: string,
  ): { saleDate?: Prisma.DateTimeFilter } {
    const saleDate: Prisma.DateTimeFilter = {};

    if (from) {
      const fromDate = this.parseDateBoundary(from, true);
      if (Number.isNaN(fromDate.getTime())) {
        throw new BadRequestException("Parámetro from inválido");
      }
      saleDate.gte = fromDate;
    }

    if (to) {
      const toDate = this.parseDateBoundary(to, false);
      if (Number.isNaN(toDate.getTime())) {
        throw new BadRequestException("Parámetro to inválido");
      }
      saleDate.lt = toDate;
    }

    return Object.keys(saleDate).length ? { saleDate } : {};
  }

  private parseDateBoundary(value: string, isStart: boolean): Date {
    const trimmed = value.trim();
    if (/^\d{4}-\d{2}-\d{2}$/.test(trimmed)) {
      const date = new Date(`${trimmed}T00:00:00.000-04:00`);
      if (isStart) return date;
      return new Date(date.getTime() + 24 * 60 * 60 * 1000);
    }
    return new Date(trimmed);
  }

  private emitSaleEvent(
    companyId: string,
    type: string,
    saleId: string,
    extra: Record<string, unknown> = {},
  ) {
    this.realtime.emitCompany(companyId, "sales.event", {
      eventId: crypto.randomUUID(),
      type,
      saleId,
      companyId,
      emittedAt: new Date().toISOString(),
      ...extra,
    });
  }
}
