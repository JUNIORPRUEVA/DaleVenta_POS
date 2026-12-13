import { Prisma } from "@prisma/client";
import type { EcfLine } from "./ecf-fiscal-document";
import { dec, money } from "./ecf-money";

export class EcfLineRepresentationError extends Error {
  constructor(readonly code: "ECF_QUANTITY_PRECISION_UNSUPPORTED" | "ECF_LINE_AMOUNT_NOT_REPRESENTABLE") {
    super(code);
    this.name = "EcfLineRepresentationError";
  }
}

/** Preserve the frozen cent amount using only the precision the contract permits. */
export function representEcfLine(line: Pick<EcfLine, "quantity" | "unitPrice" | "discountAmount">) {
  const quantity = dec(line.quantity);
  if (!quantity.isFinite() || quantity.lte(0) || !quantity.eq(quantity.toDecimalPlaces(2))) {
    throw new EcfLineRepresentationError("ECF_QUANTITY_PRECISION_UNSUPPORTED");
  }
  const price = dec(line.unitPrice);
  const discount = money(line.discountAmount ?? 0);
  if (!price.isFinite() || price.lt(0) || !discount.isFinite() || discount.lt(0)) {
    throw new EcfLineRepresentationError("ECF_LINE_AMOUNT_NOT_REPRESENTABLE");
  }
  const expectedNet = money(quantity.mul(price).minus(discount));
  const candidates = [Prisma.Decimal.ROUND_HALF_UP, Prisma.Decimal.ROUND_FLOOR, Prisma.Decimal.ROUND_CEIL]
    .map(rounding => price.toDecimalPlaces(4, rounding));
  for (const unitPrice of candidates) {
    const grossAmount = money(quantity.mul(unitPrice));
    const netAmount = money(grossAmount.minus(discount));
    if (grossAmount.gte(discount) && netAmount.eq(expectedNet)) {
      return { quantity, unitPrice, discount, grossAmount, netAmount };
    }
  }
  throw new EcfLineRepresentationError("ECF_LINE_AMOUNT_NOT_REPRESENTABLE");
}
