/**
 * Fusión de tickets abiertos de facturación.
 *
 * Cada dispositivo (Windows, PWA, móvil) sincroniza su lista de tickets con la
 * misma fila del servidor. Reemplazar la lista completa hacía que un equipo con
 * pocos tickets borrara los de los demás. Aquí se fusiona **por ticket**:
 *
 *  - Gana la versión con `updatedAt` más reciente.
 *  - Una eliminación (`deletedAt`) solo gana si no es anterior a la edición
 *    activa; así un borrado antiguo no resucita ni borra cambios posteriores.
 *  - Las lápidas se conservan 30 días para que todos los equipos las vean y
 *    luego se descartan.
 *  - Sin marcas de tiempo (tickets antiguos) se decide por contenido: gana la
 *    copia con más datos reales, nunca una vacía.
 */

export interface OpenTicketRecord extends Record<string, unknown> {
  id?: unknown;
  createdAt?: unknown;
  updatedAt?: unknown;
  deletedAt?: unknown;
}

export const TOMBSTONE_RETENTION_MS = 30 * 24 * 60 * 60 * 1000;

const isRecord = (value: unknown): value is OpenTicketRecord =>
  typeof value === "object" && value !== null && !Array.isArray(value);

const asTimestamp = (value: unknown): number => {
  if (typeof value !== "string" || value.trim().length === 0) return 0;
  const parsed = Date.parse(value);
  return Number.isFinite(parsed) ? parsed : 0;
};

export const openTicketId = (record: OpenTicketRecord): string | null => {
  const value = record.id;
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed.length > 0 ? trimmed : null;
};

export const isOpenTicketTombstone = (record: OpenTicketRecord): boolean =>
  typeof record.deletedAt === "string" && record.deletedAt.trim().length > 0;

const hasText = (value: unknown): boolean =>
  typeof value === "string" && value.trim().length > 0;

/**
 * Ticket vírgen: no tiene carrito, cliente, nota ni datos fiscales.
 *
 * Cada dispositivo abre uno vacío al arrancar; sincronizarlos llenaría la
 * lista compartida de tickets fantasma. Se descartan de la fusión.
 */
export const isPristineOpenTicket = (record: OpenTicketRecord): boolean => {
  if (isOpenTicketTombstone(record)) return false;
  if (Array.isArray(record.items) && record.items.length > 0) return false;
  if (hasText(record.selectedClientId)) return false;
  const clientName = typeof record.selectedClientName === "string"
    ? record.selectedClientName.trim()
    : "";
  if (clientName.length > 0 && clientName !== "Sin cliente") return false;
  if (hasText(record.selectedClientPhone)) return false;
  if (hasText(record.note)) return false;
  if (hasText(record.fiscalVoucherType)) return false;
  if (hasText(record.fiscalCustomerTaxId)) return false;
  if (hasText(record.fiscalCustomerName)) return false;
  if (hasText(record.editingId)) return false;
  if (typeof record.globalDiscountAmount === "number" && record.globalDiscountAmount !== 0) {
    return false;
  }
  if (Array.isArray(record.selectedCategories) && record.selectedCategories.length > 0) {
    return false;
  }
  const title = typeof record.title === "string" ? record.title.trim() : "";
  if (title.length > 0 && !/^Ticket \d+$/.test(title)) return false;
  return true;
};

const ticketTime = (record: OpenTicketRecord): number => {
  const updated = asTimestamp(record.updatedAt);
  if (updated > 0) return updated;
  return asTimestamp(record.createdAt);
};

/** Contenido real del ticket; una copia vacía nunca debe ganar por empate. */
export const openTicketContentScore = (record: OpenTicketRecord): number => {
  const items = Array.isArray(record.items) ? record.items.length : 0;
  let score = items * 4;
  const clientId = typeof record.selectedClientId === "string"
    ? record.selectedClientId.trim()
    : "";
  if (clientId.length > 0) score += 3;
  const clientName = typeof record.selectedClientName === "string"
    ? record.selectedClientName.trim()
    : "";
  if (clientName.length > 0 && clientName !== "Sin cliente") score += 3;
  const phone = typeof record.selectedClientPhone === "string"
    ? record.selectedClientPhone.trim()
    : "";
  if (phone.length > 0) score += 1;
  const note = typeof record.note === "string" ? record.note.trim() : "";
  if (note.length > 0) score += 1;
  const voucher = typeof record.fiscalVoucherType === "string"
    ? record.fiscalVoucherType.trim()
    : "";
  if (voucher.length > 0) score += 1;
  if (
    typeof record.globalDiscountAmount === "number" &&
    record.globalDiscountAmount !== 0
  ) {
    score += 1;
  }
  if (
    Array.isArray(record.selectedCategories) &&
    record.selectedCategories.length > 0
  ) {
    score += 1;
  }
  const search = typeof record.searchQuery === "string"
    ? record.searchQuery.trim()
    : "";
  if (search.length > 0) score += 1;
  return score;
};

/**
 * ¿La versión entrante debe reemplazar a la existente para el mismo ticket?
 */
export const shouldReplaceOpenTicket = (
  current: OpenTicketRecord,
  next: OpenTicketRecord,
): boolean => {
  const currentTombstone = isOpenTicketTombstone(current);
  const nextTombstone = isOpenTicketTombstone(next);

  if (currentTombstone !== nextTombstone) {
    const tombstone = currentTombstone ? current : next;
    const active = currentTombstone ? next : current;
    const deletedAt = asTimestamp(tombstone.deletedAt);
    const activeAt = ticketTime(active);
    if (currentTombstone) {
      // Resucita solo si la edición es posterior al borrado.
      return activeAt > deletedAt;
    }
    // Borra solo si la lápida es igual o posterior a la última edición.
    return deletedAt >= activeAt;
  }

  if (currentTombstone && nextTombstone) {
    return asTimestamp(next.deletedAt) > asTimestamp(current.deletedAt);
  }

  const currentTime = ticketTime(current);
  const nextTime = ticketTime(next);
  if (nextTime !== currentTime) return nextTime > currentTime;

  // Sin marcas de tiempo útiles: gana la copia con más contenido; en empate,
  // la entrante (el equipo acaba de escribir).
  return openTicketContentScore(next) >= openTicketContentScore(current);
};

/**
 * Fusiona dos listas de tickets (existentes y entrantes) sin perder ninguno.
 * Devuelve las lápidas dentro de la misma lista, igual que llegan del cliente.
 */
export const mergeOpenTicketDocuments = (
  existing: readonly unknown[],
  incoming: readonly unknown[],
  now: number = Date.now(),
): OpenTicketRecord[] => {
  const byId = new Map<string, OpenTicketRecord>();
  for (const record of existing) {
    if (!isRecord(record)) continue;
    const id = openTicketId(record);
    if (!id) continue;
    byId.set(id, record);
  }
  for (const record of incoming) {
    if (!isRecord(record)) continue;
    const id = openTicketId(record);
    if (!id) continue;
    const current = byId.get(id);
    if (!current || shouldReplaceOpenTicket(current, record)) {
      byId.set(id, record);
    }
  }

  const merged: OpenTicketRecord[] = [];
  for (const record of byId.values()) {
    if (!isOpenTicketTombstone(record) && isPristineOpenTicket(record)) {
      continue;
    }
    if (
      isOpenTicketTombstone(record) &&
      now - asTimestamp(record.deletedAt) > TOMBSTONE_RETENTION_MS
    ) {
      continue;
    }
    merged.push(record);
  }
  merged.sort((left, right) => {
    const byTime = ticketTime(left) - ticketTime(right);
    if (byTime !== 0) return byTime;
    return String(left.id ?? "").localeCompare(String(right.id ?? ""));
  });
  return merged;
};

/** Elige un ticket activo que exista y no esté eliminado. */
export const resolveOpenTicketActiveId = (
  preferred: string | null,
  tickets: readonly OpenTicketRecord[],
  fallback: string | null = null,
): string | null => {
  const activeIds = new Set<string>();
  for (const ticket of tickets) {
    if (isOpenTicketTombstone(ticket)) continue;
    const id = openTicketId(ticket);
    if (id) activeIds.add(id);
  }
  if (preferred && activeIds.has(preferred)) return preferred;
  if (fallback && activeIds.has(fallback)) return fallback;
  for (const ticket of tickets) {
    if (isOpenTicketTombstone(ticket)) continue;
    const id = openTicketId(ticket);
    if (id) return id;
  }
  return null;
};
