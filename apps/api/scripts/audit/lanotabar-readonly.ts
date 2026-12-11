/**
 * Auditoría de SOLO LECTURA del incidente de cobro (LANOTABAR y alcance).
 *
 * Este script NO escribe nada: no hay ningún `create`, `update`, `delete`,
 * `upsert`, `$executeRaw` ni migración. Solo `findFirst`, `findMany`, `count`
 * y `aggregate`, todos acotados por empresa y fecha.
 *
 * Uso (contra una copia o con una credencial de solo lectura):
 *
 *   DATABASE_URL='postgresql://usuario:***@host:5432/base' \
 *     npx ts-node --transpile-only -P tsconfig.scripts.json \
 *     scripts/audit/lanotabar-readonly.ts \
 *       --slug lanotabar --amount 2033 --days 14 \
 *       --product "presidente mediana dura" \
 *       [--request-id <clientRequestId copiado de la app>]
 *
 * Qué responde:
 *  1. ¿Existe una venta por el importe indicado en la ventana de fechas?
 *  2. ¿Tiene partidas, movimiento de caja, movimiento de inventario o
 *     documento fiscal asociados?
 *  3. ¿Existe un intento de idempotencia con ese clientRequestId?
 *  4. Alcance: ¿hay movimientos de caja con `operation_id` que no correspondan
 *     a ninguna venta (la firma del «resultado incierto») en OTRAS empresas?
 *
 * Límites honestos:
 *  - Un intento de cobro que el servidor rechazó antes de escribir NO deja
 *    rastro en PostgreSQL: vive solo en el SQLite del dispositivo. Si no hay
 *    venta ni movimiento, este informe NO demuestra que el cajero no cobró en
 *    efectivo; demuestra que el servidor no registró nada.
 *  - Las consultas están acotadas (`take`), así que un volumen mayor se
 *    informa como truncado en lugar de escanear la tabla completa.
 */
import { PrismaService } from "../../src/prisma/prisma.service";

type Args = {
  slug: string;
  amount: number;
  days: number;
  product?: string;
  requestId?: string;
};

const MAX_ROWS = 200;
const MAX_SYSTEMIC_SCAN = 5000;

function parseArgs(argv: string[]): Args {
  const read = (name: string): string | undefined => {
    const index = argv.indexOf(`--${name}`);
    if (index === -1) return undefined;
    const value = argv[index + 1];
    return value && !value.startsWith("--") ? value : undefined;
  };
  const slug = read("slug") ?? "lanotabar";
  const amount = Number(read("amount") ?? "2033");
  const days = Number(read("days") ?? "14");
  if (!Number.isFinite(amount) || amount <= 0) {
    throw new Error("--amount debe ser un número positivo");
  }
  if (!Number.isFinite(days) || days <= 0 || days > 365) {
    throw new Error("--days debe estar entre 1 y 365");
  }
  return {
    slug,
    amount,
    days: Math.trunc(days),
    product: read("product"),
    requestId: read("request-id"),
  };
}

function decimalText(value: unknown): string {
  if (value === null || value === undefined) return "null";
  return typeof value === "object" && "toString" in (value as object)
    ? String((value as { toString(): string }).toString())
    : String(value);
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const prisma = new PrismaService();
  const since = new Date(Date.now() - args.days * 24 * 60 * 60 * 1000);
  const tolerance = 1; // RD$1 de margen por redondeos de ITBIS/descuentos
  const report: Record<string, unknown> = {
    audit: "lanotabar-readonly",
    generatedAt: new Date().toISOString(),
    readOnly: true,
    filters: {
      slug: args.slug,
      amount: args.amount,
      days: args.days,
      since: since.toISOString(),
      product: args.product ?? null,
      requestId: args.requestId ?? null,
    },
  };

  try {
    await prisma.$connect();

    const company = await prisma.company.findFirst({
      where: { slug: { equals: args.slug, mode: "insensitive" } },
      select: { id: true, name: true, slug: true, status: true },
    });
    report.company = company;
    if (!company) {
      console.log(JSON.stringify(report, null, 2));
      return;
    }

    const sales = await prisma.sale.findMany({
      where: {
        companyId: company.id,
        saleDate: { gte: since },
        totalSold: {
          gte: args.amount - tolerance,
          lte: args.amount + tolerance,
        },
      },
      select: {
        id: true,
        saleDate: true,
        totalSold: true,
        paymentMethod: true,
        paymentCashAmount: true,
        paymentTransferAmount: true,
        creditAmount: true,
        clientRequestId: true,
        kind: true,
        status: true,
        isDeleted: true,
        cancelledAt: true,
        fiscalVoucherType: true,
        ncf: true,
        terminalNameSnapshot: true,
        userId: true,
      },
      orderBy: { saleDate: "desc" },
      take: MAX_ROWS,
    });
    report.salesMatchingAmount = sales.map((sale) => ({
      ...sale,
      totalSold: decimalText(sale.totalSold),
      paymentCashAmount: decimalText(sale.paymentCashAmount),
      paymentTransferAmount: decimalText(sale.paymentTransferAmount),
      creditAmount: decimalText(sale.creditAmount),
    }));
    report.salesMatchingAmountTruncated = sales.length === MAX_ROWS;

    const saleIds = sales.map((sale) => sale.id);
    if (saleIds.length > 0) {
      const items = await prisma.saleItem.findMany({
        where: { saleId: { in: saleIds } },
        select: {
          saleId: true,
          productNameSnapshot: true,
          qty: true,
          subtotalSold: true,
        },
        take: MAX_ROWS * 5,
      });
      report.itemsOfThoseSales = items.map((item) => ({
        saleId: item.saleId,
        product: item.productNameSnapshot,
        qty: decimalText(item.qty),
        subtotal: decimalText(item.subtotalSold),
      }));
      const fiscal = await prisma.ecfElectronicDocument.findMany({
        where: { companyId: company.id, sourceId: { in: saleIds } },
        select: {
          id: true,
          sourceId: true,
          documentType: true,
          status: true,
        },
        take: MAX_ROWS,
      });
      report.fiscalDocumentsOfThoseSales = fiscal;
    } else {
      report.itemsOfThoseSales = [];
      report.fiscalDocumentsOfThoseSales = [];
    }

    // Movimientos de caja por importe en la ventana.
    const movements = await prisma.cashMovement.findMany({
      where: {
        companyId: company.id,
        createdAt: { gte: since },
        amount: {
          gte: args.amount - tolerance,
          lte: args.amount + tolerance,
        },
      },
      select: {
        id: true,
        operationId: true,
        type: true,
        movementType: true,
        amount: true,
        createdAt: true,
      },
      orderBy: { createdAt: "desc" },
      take: MAX_ROWS,
    });
    report.cashMovementsMatchingAmount = movements.map((movement) => ({
      ...movement,
      amount: decimalText(movement.amount),
    }));

    // Intento concreto, si se conoce su clientRequestId.
    if (args.requestId) {
      report.requestIdLookup = {
        sale: await prisma.sale.findFirst({
          where: {
            companyId: company.id,
            clientRequestId: args.requestId,
          },
          select: {
            id: true,
            saleDate: true,
            totalSold: true,
            status: true,
            isDeleted: true,
          },
        }),
        cashMovement: await prisma.cashMovement.findFirst({
          where: { companyId: company.id, operationId: args.requestId },
          select: { id: true, amount: true, type: true, createdAt: true },
        }),
      };
    }

    // Producto mencionado: existencias y movimientos recientes (contexto).
    if (args.product) {
      const products = await prisma.product.findMany({
        where: {
          companyId: company.id,
          nombre: { contains: args.product, mode: "insensitive" },
        },
        select: { id: true, nombre: true, stock: true, trackInventory: true },
        take: 20,
      });
      report.productsMatchingName = products.map((product) => ({
        ...product,
        stock: decimalText(product.stock),
      }));
      const productIds = products.map((product) => product.id);
      if (productIds.length > 0) {
        const stockRows = await prisma.warehouseStock.findMany({
          where: { companyId: company.id, productId: { in: productIds } },
          select: {
            productId: true,
            warehouseId: true,
            quantity: true,
          },
          take: MAX_ROWS,
        });
        report.warehouseStockOfThoseProducts = stockRows.map((row) => ({
          ...row,
          quantity: decimalText(row.quantity),
        }));
        const inventory = await prisma.inventoryMovement.findMany({
          where: {
            companyId: company.id,
            productId: { in: productIds },
            createdAt: { gte: since },
          },
          select: {
            id: true,
            productId: true,
            warehouseId: true,
            type: true,
            quantityDelta: true,
            sourceType: true,
            sourceId: true,
            createdAt: true,
          },
          orderBy: { createdAt: "desc" },
          take: MAX_ROWS,
        });
        report.inventoryMovementsOfThoseProducts = inventory.map((row) => ({
          ...row,
          quantityDelta: decimalText(row.quantityDelta),
        }));
      }
    }

    // Alcance: movimientos de caja cuyo operation_id no corresponde a ninguna
    // venta de la misma empresa. Es la firma que deja un intento que llegó a
    // caja pero no se convirtió en venta (posible resultado incierto).
    const recentMovements = await prisma.cashMovement.findMany({
      where: {
        createdAt: { gte: since },
        operationId: { not: null },
      },
      select: { id: true, companyId: true, operationId: true, amount: true },
      take: MAX_SYSTEMIC_SCAN,
    });
    const operationIds = Array.from(
      new Set(
        recentMovements
          .map((movement) => movement.operationId)
          .filter((id): id is string => typeof id === "string" && id.length > 0),
      ),
    );
    const matchingSales =
      operationIds.length === 0
        ? []
        : await prisma.sale.findMany({
            where: { clientRequestId: { in: operationIds } },
            select: { companyId: true, clientRequestId: true },
            take: MAX_SYSTEMIC_SCAN,
          });
    const saleKeys = new Set(
      matchingSales.map((sale) => `${sale.companyId}:${sale.clientRequestId}`),
    );
    const orphanByCompany = new Map<string, number>();
    for (const movement of recentMovements) {
      const operationId = movement.operationId;
      if (!operationId) continue;
      if (saleKeys.has(`${movement.companyId}:${operationId}`)) continue;
      orphanByCompany.set(
        movement.companyId,
        (orphanByCompany.get(movement.companyId) ?? 0) + 1,
      );
    }
    report.systemic = {
      scannedCashMovements: recentMovements.length,
      scanTruncated: recentMovements.length === MAX_SYSTEMIC_SCAN,
      companiesWithCashMovementsWithoutSale: Array.from(
        orphanByCompany.entries(),
      ).map(([companyId, count]) => ({ companyId, count })),
    };

    console.log(JSON.stringify(report, null, 2));
  } finally {
    await prisma.$disconnect();
  }
}

main().catch((error) => {
  console.error(
    JSON.stringify({
      audit: "lanotabar-readonly",
      ok: false,
      error: error instanceof Error ? error.message : String(error),
    }),
  );
  process.exitCode = 1;
});
