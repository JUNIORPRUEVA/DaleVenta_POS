import type { Prisma } from "@prisma/client";

/** Serializes writes even before the company's ticket-state row exists. */
export async function lockOpenSalesTickets(tx: Prisma.TransactionClient, companyId: string) {
  await tx.$queryRaw`SELECT pg_advisory_xact_lock(hashtext(${`fullpos:open-tickets:${companyId}`})) IS NULL AS locked`;
}
