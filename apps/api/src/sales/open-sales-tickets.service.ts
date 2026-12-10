import { Injectable } from "@nestjs/common";
import { Prisma } from "@prisma/client";
import { PrismaService } from "../prisma/prisma.service";
import { requireTenant, type TenantUser } from "../auth/tenant-context";
import {
  mergeOpenTicketDocuments,
  resolveOpenTicketActiveId,
} from "./open-sales-tickets.merge";
import { lockOpenSalesTickets } from "./open-sales-ticket-lock";

@Injectable()
export class OpenSalesTicketsService {
  constructor(private readonly prisma: PrismaService) {}

  async getState(user: TenantUser) {
    const companyId = requireTenant(user);
    const row = await this.prisma.openSalesTicketState.findUnique({
      where: { companyId },
    });

    const tickets = await this.withSettledTicketsClosed(this.prisma, companyId,
      Array.isArray(row?.tickets) ? row.tickets : []);
    return {
      companyId,
      activeId: resolveOpenTicketActiveId(null, tickets, row?.activeTicketId ?? null),
      tickets,
      updatedAt: row?.updatedAt?.toISOString() ?? null,
      updatedByUserId: row?.updatedByUserId ?? null,
    };
  }

  async replaceState(user: TenantUser, dto: unknown) {
    // Older apps send a partial local list through PUT. Absence from that list
    // cannot prove deletion: protect other devices with the same locked merge.
    // Explicit deletions require timestamped tombstones from an updated app.
    return this.mergeState(user, dto);
  }

  /**
   * Fusiona los tickets del equipo con los guardados, sin reemplazar la lista.
   *
   * Es lo que impide que un dispositivo con pocos tickets borre los de los
   * demás. La fila se bloquea dentro de la transacción para que dos equipos
   * simultáneos no se pisen. El candado por empresa protege también la primera
   * escritura, cuando todavía no hay una fila que bloquear.
   */
  async mergeState(user: TenantUser, dto: unknown) {
    const companyId = requireTenant(user);
    const body = this.asRecord(dto);
    const preferredActiveId = this.optionalString(body["activeId"]);
    const rawTickets = Array.isArray(body["tickets"]) ? body["tickets"] : [];
    const incoming = rawTickets
      .filter((row): row is Record<string, unknown> => this.isRecord(row))
      .map((row) => this.sanitizeTicket(row, companyId, user));

    for (let attempt = 0; attempt < 2; attempt += 1) {
      try {
        return await this.prisma.$transaction(async (tx) => {
          await lockOpenSalesTickets(tx, companyId);
          await tx.$queryRaw`SELECT company_id FROM open_sales_ticket_states WHERE company_id = ${companyId}::uuid FOR UPDATE`;
          const current = await tx.openSalesTicketState.findUnique({
            where: { companyId },
          });
          const existing = (Array.isArray(current?.tickets)
            ? current.tickets
            : []
          ).filter(
            (row) =>
              this.isRecord(row) &&
              (typeof row.companyId !== "string" ||
                row.companyId.trim().length === 0 ||
                row.companyId.trim() === companyId),
          );
          const merged = await this.withSettledTicketsClosed(
            tx, companyId, mergeOpenTicketDocuments(existing, incoming),
          );
          const activeId = resolveOpenTicketActiveId(
            preferredActiveId,
            merged,
            current?.activeTicketId ?? null,
          );
          const saved = await tx.openSalesTicketState.upsert({
            where: { companyId },
            create: {
              companyId,
              activeTicketId: activeId,
              tickets: merged as Prisma.InputJsonValue,
              updatedByUserId: user.id,
            },
            update: {
              activeTicketId: activeId,
              tickets: merged as Prisma.InputJsonValue,
              updatedByUserId: user.id,
            },
          });
          return {
            companyId,
            activeId: saved.activeTicketId,
            tickets: merged,
            updatedAt: saved.updatedAt.toISOString(),
            updatedByUserId: saved.updatedByUserId,
          };
        });
      } catch (error) {
        if (attempt === 0 && this.isUniqueViolation(error)) continue;
        throw error;
      }
    }
    throw new Error("OPEN_TICKETS_MERGE_UNREACHABLE");
  }

  /** Called in the same transaction as the sale, stock and fiscal preparation. */
  async closeSettledTicketInTransaction(
    tx: Prisma.TransactionClient, user: TenantUser, ticketId: string,
  ) {
    const companyId = requireTenant(user);
    await lockOpenSalesTickets(tx, companyId);
    const current = await tx.openSalesTicketState.findUnique({ where: { companyId } });
    const existing = (Array.isArray(current?.tickets) ? current.tickets : [])
      .filter(row => this.isRecord(row) && row.id !== ticketId &&
        (typeof row.companyId !== "string" || !row.companyId.trim() || row.companyId === companyId));
    const stamp = new Date().toISOString();
    const merged = mergeOpenTicketDocuments(existing, [{
      id: ticketId, companyId, createdAt: stamp, updatedAt: stamp, deletedAt: stamp, closedBySale: true,
    }]);
    const activeTicketId = resolveOpenTicketActiveId(null, merged, current?.activeTicketId ?? null);
    await tx.openSalesTicketState.upsert({
      where: { companyId },
      create: { companyId, activeTicketId, tickets: merged as Prisma.InputJsonValue, updatedByUserId: user.id },
      update: { activeTicketId, tickets: merged as Prisma.InputJsonValue, updatedByUserId: user.id },
    });
  }

  private async withSettledTicketsClosed(
    tx: Prisma.TransactionClient, companyId: string, rawTickets: readonly unknown[],
  ) {
    const tickets = rawTickets.filter((value): value is Record<string, unknown> =>
      this.isRecord(value) && (typeof value.companyId !== "string" ||
        !value.companyId.trim() || value.companyId.trim() === companyId));
    const ids = tickets.map(row => this.optionalString(row.id)).filter((id): id is string => id !== null);
    if (!ids.length) return tickets;
    const settled = await tx.sale.findMany({
      where: { companyId, posTicketId: { in: ids } }, select: { posTicketId: true, createdAt: true },
    });
    const closed = new Map(settled.map(row => [row.posTicketId, row.createdAt.toISOString()]));
    return tickets.map(row => {
      const stamp = closed.get(this.optionalString(row.id));
      if (stamp) return { id: row.id, companyId, createdAt: row.createdAt ?? stamp,
        updatedAt: stamp, deletedAt: stamp, closedBySale: true };
      const unsettled = { ...row };
      delete unsettled.closedBySale;
      return unsettled;
    });
  }

  private sanitizeTicket(
    row: Record<string, unknown>,
    companyId: string,
    user: TenantUser,
  ) {
    const ticket = { ...row };
    delete ticket.closedBySale;
    ticket["companyId"] = companyId;
    ticket["id"] = this.optionalString(ticket["id"]) || `${Date.now()}`;
    ticket["title"] = this.optionalString(ticket["title"]) || "Ticket";
    ticket["createdAt"] =
      this.optionalString(ticket["createdAt"]) || new Date().toISOString();
    ticket["createdByUserId"] =
      this.optionalString(ticket["createdByUserId"]) || user.id;
    ticket["createdByUserName"] =
      this.optionalString(ticket["createdByUserName"]) ||
      this.optionalString((user as { email?: string }).email) ||
      "Usuario";
    ticket["items"] = Array.isArray(ticket["items"]) ? ticket["items"] : [];
    ticket["selectedCategories"] = Array.isArray(ticket["selectedCategories"])
      ? ticket["selectedCategories"]
      : [];
    // Marcas de tiempo para la fusión entre equipos. Una lápida usa el
    // momento del borrado si el cliente no envió `updatedAt`.
    const deletedAt = this.optionalString(ticket["deletedAt"]);
    if (deletedAt) {
      ticket["deletedAt"] = deletedAt;
    } else {
      delete ticket["deletedAt"];
    }
    ticket["updatedAt"] =
      this.optionalString(ticket["updatedAt"]) ??
      this.optionalString(ticket["createdAt"]) ??
      deletedAt ??
      new Date().toISOString();
    return ticket;
  }

  private asRecord(value: unknown): Record<string, unknown> {
    return this.isRecord(value) ? value : {};
  }

  private isRecord(value: unknown): value is Record<string, unknown> {
    return typeof value === "object" && value !== null && !Array.isArray(value);
  }

  private optionalString(value: unknown): string | null {
    if (typeof value !== "string") return null;
    const trimmed = value.trim();
    return trimmed.length > 0 ? trimmed : null;
  }

  private isUniqueViolation(error: unknown): boolean {
    return (
      error instanceof Prisma.PrismaClientKnownRequestError &&
      error.code === "P2002"
    );
  }
}
