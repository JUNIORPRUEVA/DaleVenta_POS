import { BadRequestException, ConflictException } from "@nestjs/common";
import type { FinancialClientMetadata } from "../common/financial-legacy-compat";

const POS_PLATFORMS = new Set(["windows", "android", "ios", "web", "pwa"]);

/** Run only after the lookup of an already-confirmed clientRequestId. */
export function posTicketCheckoutIdentity(
  dto: { clientRequestId?: string; posTicketId?: string },
  client?: FinancialClientMetadata,
): string | null {
  const ticket = dto.posTicketId?.trim() || null;
  const request = dto.clientRequestId?.trim() || null;
  const officialClient = Boolean(client?.appVersion?.trim()) &&
    POS_PLATFORMS.has(client?.platform?.trim().toLowerCase() ?? "");
  if ((ticket && (!request || ticket.length > 128)) ||
      (!ticket && (request?.startsWith("pos_") || officialClient))) {
    throw new BadRequestException({
      code: "POS_TICKET_ID_REQUIRED",
      errorCode: "POS_TICKET_ID_REQUIRED",
      message: "Actualiza FullPOS antes de cobrar este ticket. No se registró una venta nueva.",
    });
  }
  return ticket;
}

export function posTicketAlreadySettled() {
  return new ConflictException({
    code: "POS_TICKET_ALREADY_SETTLED",
    errorCode: "POS_TICKET_ALREADY_SETTLED",
    message: "Este ticket ya fue cobrado. Revisa el historial; no se creó otra venta.",
  });
}
