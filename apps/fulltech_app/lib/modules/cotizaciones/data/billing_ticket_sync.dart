/// Fusión de tickets abiertos entre dispositivos.
///
/// Copia en Dart de las reglas del servidor (`open-sales-tickets.merge.ts`):
///  - Gana la versión con `updatedAt` más reciente.
///  - Una lápida (`deletedAt`) solo gana si no es anterior a la edición.
///  - Sin marcas de tiempo (tickets antiguos) gana la copia con más contenido.
///  - Nunca se descarta un ticket que solo conoce el otro equipo.
library;

const Duration billingTicketTombstoneRetention = Duration(days: 30);

typedef BillingTicketRow = Map<String, dynamic>;

DateTime? billingTicketTime(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  return DateTime.tryParse(trimmed)?.toUtc();
}

String? billingTicketId(BillingTicketRow row) {
  final value = row['id'];
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

bool billingTicketIsTombstone(BillingTicketRow row) =>
    billingTicketTime(row['deletedAt']) != null;

bool _hasText(Object? value) => value is String && value.trim().isNotEmpty;

/// Ticket vírgen: sin carrito, cliente, nota ni datos fiscales.
///
/// Cada dispositivo abre uno vacío al arrancar; sincronizarlos llenaría la
/// lista compartida de tickets fantasma. Se descartan de la fusión.
bool billingTicketIsPristine(BillingTicketRow row) {
  if (billingTicketIsTombstone(row)) return false;
  final items = row['items'];
  if (items is List && items.isNotEmpty) return false;
  if (_hasText(row['selectedClientId'])) return false;
  final clientName = (row['selectedClientName'] ?? '').toString().trim();
  if (clientName.isNotEmpty && clientName != 'Sin cliente') return false;
  if (_hasText(row['selectedClientPhone'])) return false;
  if (_hasText(row['note'])) return false;
  if (_hasText(row['fiscalVoucherType'])) return false;
  if (_hasText(row['fiscalCustomerTaxId'])) return false;
  if (_hasText(row['fiscalCustomerName'])) return false;
  if (_hasText(row['editingId'])) return false;
  final discount = row['globalDiscountAmount'];
  if (discount is num && discount != 0) return false;
  final categories = row['selectedCategories'];
  if (categories is List && categories.isNotEmpty) return false;
  final title = (row['title'] ?? '').toString().trim();
  if (title.isNotEmpty && !RegExp(r'^Ticket \d+$').hasMatch(title)) {
    return false;
  }
  return true;
}

DateTime? _ticketSortTime(BillingTicketRow row) =>
    billingTicketTime(row['updatedAt']) ?? billingTicketTime(row['createdAt']);

int billingTicketContentScore(BillingTicketRow row) {
  final items = row['items'];
  var score = items is List ? items.length * 4 : 0;
  final clientId = (row['selectedClientId'] ?? '').toString().trim();
  if (clientId.isNotEmpty) score += 3;
  final clientName = (row['selectedClientName'] ?? '').toString().trim();
  if (clientName.isNotEmpty && clientName != 'Sin cliente') score += 3;
  final phone = (row['selectedClientPhone'] ?? '').toString().trim();
  if (phone.isNotEmpty) score += 1;
  final note = (row['note'] ?? '').toString().trim();
  if (note.isNotEmpty) score += 1;
  if ((row['fiscalVoucherType'] ?? '').toString().trim().isNotEmpty) {
    score += 1;
  }
  final discount = row['globalDiscountAmount'];
  if (discount is num && discount != 0) score += 1;
  final categories = row['selectedCategories'];
  if (categories is List && categories.isNotEmpty) score += 1;
  if ((row['searchQuery'] ?? '').toString().trim().isNotEmpty) score += 1;
  return score;
}

bool _shouldReplaceTicket(BillingTicketRow current, BillingTicketRow next) {
  final currentTombstone = billingTicketIsTombstone(current);
  final nextTombstone = billingTicketIsTombstone(next);

  if (currentTombstone != nextTombstone) {
    final tombstone = currentTombstone ? current : next;
    final active = currentTombstone ? next : current;
    final deletedAt = billingTicketTime(tombstone['deletedAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final activeAt = _ticketSortTime(active) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    if (currentTombstone) {
      return activeAt.isAfter(deletedAt);
    }
    return !deletedAt.isBefore(activeAt);
  }

  if (currentTombstone && nextTombstone) {
    final currentAt = billingTicketTime(current['deletedAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final nextAt = billingTicketTime(next['deletedAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return nextAt.isAfter(currentAt);
  }

  final currentAt = _ticketSortTime(current);
  final nextAt = _ticketSortTime(next);
  if (currentAt != null && nextAt != null && currentAt != nextAt) {
    return nextAt.isAfter(currentAt);
  }
  return billingTicketContentScore(next) >= billingTicketContentScore(current);
}

List<BillingTicketRow> mergeBillingTicketRows({
  required Iterable<BillingTicketRow> existing,
  required Iterable<BillingTicketRow> incoming,
  DateTime? now,
  Set<String> retainedPristineTicketIds = const {},
}) {
  final byId = <String, BillingTicketRow>{};
  for (final row in existing) {
    final id = billingTicketId(row);
    if (id == null) continue;
    byId[id] = row;
  }
  for (final row in incoming) {
    final id = billingTicketId(row);
    if (id == null) continue;
    final current = byId[id];
    if (current == null || _shouldReplaceTicket(current, row)) {
      byId[id] = row;
    }
  }

  final reference = (now ?? DateTime.now()).toUtc();
  final merged = <BillingTicketRow>[];
  for (final row in byId.values) {
    if (!billingTicketIsTombstone(row) &&
        billingTicketIsPristine(row) &&
        !retainedPristineTicketIds.contains(billingTicketId(row))) {
      continue;
    }
    if (billingTicketIsTombstone(row)) {
      final deletedAt = billingTicketTime(row['deletedAt']);
      if (row['closedBySale'] != true &&
          deletedAt != null &&
          reference.difference(deletedAt) > billingTicketTombstoneRetention) {
        continue;
      }
    }
    merged.add(row);
  }
  merged.sort((left, right) {
    final leftAt = _ticketSortTime(left);
    final rightAt = _ticketSortTime(right);
    if (leftAt != null && rightAt != null) {
      final byTime = leftAt.compareTo(rightAt);
      if (byTime != 0) return byTime;
    } else if (leftAt != null) {
      return -1;
    } else if (rightAt != null) {
      return 1;
    }
    return (billingTicketId(left) ?? '').compareTo(billingTicketId(right) ?? '');
  });
  return merged;
}

/// Fusiona dos instantáneas completas (`{activeId, tickets}`) sin perder filas.
///
/// Cuando se indica `companyId`, se descartan las filas que declaren otra
/// empresa; las filas sin empresa (lápidas o formatos antiguos) se conservan.
Map<String, dynamic> mergeBillingDraftSnapshots({
  required Map<String, dynamic>? remote,
  required Map<String, dynamic>? local,
  DateTime? now,
  String? companyId,
  // Only the editor/cache retains its own empty tabs. Shared snapshots still
  // exclude pristine tickets, and explicit server closures remain authoritative.
  bool retainLocalPristineTickets = false,
}) {
  final serverRows = _rowsOf(remote, companyId).toList(growable: false);
  final localRows = _rowsOf(local, companyId).toList(growable: false);
  final settledIds = serverRows
      .where(
        (row) => row['closedBySale'] == true && billingTicketIsTombstone(row),
      )
      .map(billingTicketId)
      .whereType<String>()
      .toSet();
  final merged = mergeBillingTicketRows(
    existing: serverRows,
    // A confirmed server settlement wins even over an incorrectly future-dated
    // local edit. Local flags alone never establish that a ticket was paid.
    incoming: localRows.where(
      (row) => !settledIds.contains(billingTicketId(row)),
    ),
    now: now,
    retainedPristineTicketIds: retainLocalPristineTickets
        ? localRows
              .where(billingTicketIsPristine)
              .map(billingTicketId)
              .whereType<String>()
              .toSet()
        : const {},
  );
  final activeIds = <String>{};
  for (final row in merged) {
    if (billingTicketIsTombstone(row)) continue;
    final id = billingTicketId(row);
    if (id != null) activeIds.add(id);
  }
  final preferred = (local?['activeId'] ?? '').toString().trim();
  final fallback = (remote?['activeId'] ?? '').toString().trim();
  String? activeId;
  if (preferred.isNotEmpty && activeIds.contains(preferred)) {
    activeId = preferred;
  } else if (fallback.isNotEmpty && activeIds.contains(fallback)) {
    activeId = fallback;
  } else {
    for (final row in merged) {
      if (billingTicketIsTombstone(row)) continue;
      final id = billingTicketId(row);
      if (id != null) {
        activeId = id;
        break;
      }
    }
  }
  return {
    'activeId': activeId,
    'tickets': merged,
    'updatedAt': (now ?? DateTime.now()).toUtc().toIso8601String(),
  };
}

Iterable<BillingTicketRow> _rowsOf(
  Map<String, dynamic>? snapshot,
  String? companyId,
) {
  final raw = snapshot?['tickets'];
  if (raw is! List) return const <BillingTicketRow>[];
  final normalizedCompanyId = (companyId ?? '').trim();
  return raw.whereType<Map>().map((row) => row.cast<String, dynamic>()).where(
    (row) {
      if (normalizedCompanyId.isEmpty) return true;
      final rowCompanyId = (row['companyId'] ?? '').toString().trim();
      return rowCompanyId.isEmpty || rowCompanyId == normalizedCompanyId;
    },
  );
}
