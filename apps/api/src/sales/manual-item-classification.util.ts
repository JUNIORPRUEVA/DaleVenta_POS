import { Prisma } from "@prisma/client";

export type ManualItemClassification = "PRODUCT" | "SERVICE";

type DecimalLike = number | string | Prisma.Decimal;

/** Línea de venta tal como la envía el cliente del POS. */
export interface SaleLineDeclaration {
  productId?: string | null;
  productName?: string | null;
  qty?: DecimalLike | null;
  priceSoldUnit?: DecimalLike | null;
  manualItemType?: string | null;
}

/** Partida manual congelada en una cotización guardada. */
export interface QuotationLineSnapshot {
  productId?: string | null;
  productNameSnapshot: string;
  qty: DecimalLike;
  unitPrice: DecimalLike;
}

const isManualItemClassification = (
  value: string | null | undefined,
): value is ManualItemClassification =>
  value === "PRODUCT" || value === "SERVICE";

const lineKey = (name: string, qty: DecimalLike, price: DecimalLike) =>
  `${name.trim()}|${new Prisma.Decimal(qty).toString()}|${new Prisma.Decimal(
    price,
  ).toString()}`;

/**
 * Empareja las declaraciones del vendedor con las partidas manuales de una
 * cotización por CONTENIDO (nombre, cantidad y precio), nunca por posición.
 *
 * `orderBy createdAt` empata entre filas creadas en la misma transacción, así
 * que el orden devuelto por la base no está garantizado; fiarse del índice
 * podría asignar la clasificación de una línea a otra. Una declaración nunca se
 * reutiliza para dos partidas y, si no hay coincidencia exacta, devuelve
 * `null`: el cobro electrónico se detiene en lugar de adivinar.
 */
export function resolveQuotationLineClassifications(
  saleLines: readonly SaleLineDeclaration[],
  quotationLines: readonly QuotationLineSnapshot[],
): Array<ManualItemClassification | null> {
  const pending = new Map<string, ManualItemClassification[]>();
  for (const line of saleLines) {
    // Un producto de catálogo manda su tipo real; la declaración no lo pisa.
    if (line.productId) continue;
    if (!isManualItemClassification(line.manualItemType)) continue;
    if (line.qty == null || line.priceSoldUnit == null) continue;
    const key = lineKey(line.productName ?? "", line.qty, line.priceSoldUnit);
    const queue = pending.get(key) ?? [];
    queue.push(line.manualItemType);
    pending.set(key, queue);
  }
  return quotationLines.map((line) => {
    if (line.productId) return null;
    const queue = pending.get(
      lineKey(line.productNameSnapshot, line.qty, line.unitPrice),
    );
    if (!queue || queue.length === 0) return null;
    const next = queue.shift();
    return next ?? null;
  });
}
