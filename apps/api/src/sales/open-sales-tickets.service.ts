import { Injectable } from "@nestjs/common";
import { Prisma } from "@prisma/client";
import { PrismaService } from "../prisma/prisma.service";
import { requireTenant, type TenantUser } from "../auth/tenant-context";
import {
  mergeOpenTicketDocuments,
  resolveOpenTicketActiveId,
} from "./open-sales-tickets.merge";

@Injectable()
export class OpenSalesTicketsService {
  constructor(private readonly prisma: PrismaService) {}

  async getState(user: TenantUser) {
    const companyId = requireTenant(user);
    const row = await this.prisma.openSalesTicketState.findUnique({
      where: { companyId },
    });

    return {
      companyId,
      activeId: row?.activeTicketId ?? null,
      tickets: Array.isArray(row?.tickets) ? row.tickets : [],
      updatedAt: row?.updatedAt?.toISOString() ?? null,
      updatedByUserId: row?.updatedByUserId ?? null,
    };
  }

  async replaceState(user: TenantUser, dto: unknown) {
    const companyId = requireTenant(user);
    const body = this.asRecord(dto);
    const activeId = this.optionalString(body["activeId"]);
    const rawTickets = Array.isArray(body["tickets"]) ? body["tickets"] : [];
    const tickets = rawTickets
      .filter((row): row is Record<string, unknown> => this.isRecord(row))
      .map((row) => this.sanitizeTicket(row, companyId, user));

    const saved = await this.prisma.openSalesTicketState.upsert({
      where: { companyId },
      create: {
        companyId,
        activeTicketId: activeId,
        tickets: tickets as Prisma.InputJsonValue,
        updatedByUserId: user.id,
      },
      update: {
        activeTicketId: activeId,
        tickets: tickets as Prisma.InputJsonValue,
        updatedByUserId: user.id,
      },
    });

    return {
      companyId,
      activeId: saved.activeTicketId,
      tickets,
      updatedAt: saved.updatedAt.toISOString(),
      updatedByUserId: saved.updatedByUserId,
    };
  }

  /**
   * Fusiona los tickets del equipo con los guardados, sin reemplazar la lista.
   *
   * Es lo que impide que un dispositivo con pocos tickets borre los de los
   * demás. La fila se bloquea dentro de la transacción para que dos equipos
   * simultáneos no se pisen; si la fila aún no existe, un choque de clave se
   * reintenta una vez.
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
          const merged = mergeOpenTicketDocuments(existing, incoming);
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

  private sanitizeTicket(
    row: Record<string, unknown>,
    companyId: string,
    user: TenantUser,
  ) {
    const ticket = { ...row };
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
