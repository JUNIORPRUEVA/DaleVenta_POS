import 'package:daleventa_pos/modules/cotizaciones/data/billing_ticket_sync.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> ticket(
  String id, {
  String? updatedAt,
  String? deletedAt,
  List<Map<String, dynamic>>? items,
  String? clientId,
  String? clientName,
  String? note,
  String title = 'Ticket 1',
}) =>
    {
      'id': id,
      'title': title,
      'createdAt': '2026-12-01T10:00:00.000Z',
      if (updatedAt != null) 'updatedAt': updatedAt,
      if (deletedAt != null) 'deletedAt': deletedAt,
      'items': items ?? const [
        {'productId': 'p-1', 'qty': 1},
      ],
      if (clientId != null) 'selectedClientId': clientId,
      'selectedClientName': clientName ?? 'Sin cliente',
      if (note != null) 'note': note,
    };

Map<String, dynamic> snapshot(String? activeId, List<Map<String, dynamic>> rows) =>
    {'activeId': activeId, 'tickets': rows};

void main() {
  group('mergeBillingDraftSnapshots', () {
    test('a confirmed server settlement wins over a future local edit', () {
      final paid = ticket('paid', deletedAt: '2026-12-10T10:00:00Z')
        ..['closedBySale'] = true;
      final result = mergeBillingDraftSnapshots(
        remote: snapshot(null, [paid]),
        local: snapshot('paid', [ticket('paid', updatedAt: '2099-01-01T00:00:00Z')]),
        now: DateTime.utc(2026, 12, 10),
      );
      expect(result['activeId'], isNull);
      expect((result['tickets'] as List).single['closedBySale'], isTrue);
      expect(billingTicketIsTombstone((result['tickets'] as List).single), isTrue);
    });
    test('an old paid tombstone still clears the stale editor before local pruning', () {
      final paid = ticket('paid', deletedAt: '2026-01-01T10:00:00Z')
        ..['closedBySale'] = true;
      final result = mergeBillingDraftSnapshots(
        remote: snapshot(null, [paid]), local: snapshot('paid', [ticket('paid')]),
        now: DateTime.utc(2026, 12, 10),
      );
      expect(result['activeId'], isNull);
      expect((result['tickets'] as List).single['closedBySale'], isTrue);
    });
    test('another company cannot clear a local ticket with a settlement flag', () {
      final paid = ticket('same-id', deletedAt: '2026-12-10T10:00:00Z')
        ..['closedBySale'] = true ..['companyId'] = 'company-b';
      final result = mergeBillingDraftSnapshots(
        remote: snapshot(null, [paid]), local: snapshot('same-id', [ticket('same-id')]),
        companyId: 'company-a', now: DateTime.utc(2026, 12, 10),
      );
      expect(result['activeId'], 'same-id');
    });
    test('no pierde tickets que solo conoce el servidor', () {
      final remote = snapshot('a', [
        ticket('a'),
        ticket('b'),
        ticket('c'),
      ]);
      final local = snapshot('a', [ticket('a')]);

      final merged = mergeBillingDraftSnapshots(remote: remote, local: local);
      final ids = (merged['tickets'] as List)
          .map((row) => (row as Map)['id'])
          .toList();

      expect(ids, containsAll(['a', 'b', 'c']));
      expect(ids, hasLength(3));
    });

    test('agrega un ticket nuevo creado en este equipo', () {
      final remote = snapshot('server', [ticket('server')]);
      final local = snapshot('local', [ticket('local')]);

      final merged = mergeBillingDraftSnapshots(remote: remote, local: local);
      final ids = (merged['tickets'] as List)
          .map((row) => (row as Map)['id'])
          .toList();

      expect(ids, containsAll(['server', 'local']));
    });

    test('para el mismo ticket gana la edición más reciente', () {
      final remote = snapshot('a', [
        ticket('a', updatedAt: '2026-12-07T10:00:00.000Z', note: 'viejo'),
      ]);
      final local = snapshot('a', [
        ticket('a', updatedAt: '2026-12-07T10:05:00.000Z', note: 'nuevo'),
      ]);

      final merged = mergeBillingDraftSnapshots(remote: remote, local: local);
      final rows = (merged['tickets'] as List).whereType<Map>().toList();

      expect(rows, hasLength(1));
      expect(rows.single['note'], 'nuevo');
    });

    test('una edición local más antigua no pisa la remota', () {
      final remote = snapshot('a', [
        ticket('a', updatedAt: '2026-12-07T10:10:00.000Z', note: 'remoto'),
      ]);
      final local = snapshot('a', [
        ticket('a', updatedAt: '2026-12-07T10:00:00.000Z', note: 'local'),
      ]);

      final merged = mergeBillingDraftSnapshots(remote: remote, local: local);
      final rows = (merged['tickets'] as List).whereType<Map>().toList();

      expect(rows.single['note'], 'remoto');
    });

    test('propaga el borrado y no resucita el ticket', () {
      final tombstone = ticket(
        'a',
        updatedAt: '2026-12-07T10:01:00.000Z',
        deletedAt: '2026-12-07T10:01:00.000Z',
      );
      final active = ticket('a', updatedAt: '2026-12-07T10:00:00.000Z');

      final server = mergeBillingDraftSnapshots(
        remote: snapshot('a', [active]),
        local: snapshot(null, [tombstone]),
      );
      expect((server['tickets'] as List), hasLength(1));
      expect((server['tickets'] as List).single['deletedAt'], isNotNull);
      expect(server['activeId'], isNull);

      final other = mergeBillingDraftSnapshots(
        remote: server,
        local: snapshot('a', [active]),
      );
      expect((other['tickets'] as List).single['deletedAt'], isNotNull);
    });

    test('resucita si la edición es posterior al borrado', () {
      final tombstone = ticket(
        'a',
        updatedAt: '2026-12-07T10:00:00.000Z',
        deletedAt: '2026-12-07T10:00:00.000Z',
      );
      final edited = ticket('a', updatedAt: '2026-12-07T10:05:00.000Z');

      final merged = mergeBillingDraftSnapshots(
        remote: snapshot(null, [tombstone]),
        local: snapshot('a', [edited]),
      );
      final row = (merged['tickets'] as List).single;

      expect(row['deletedAt'], isNull);
      expect(merged['activeId'], 'a');
    });

    test('sin marcas de tiempo prefiere la copia con contenido real', () {
      final empty = snapshot('a', [
        ticket('a', items: const [], clientName: 'Sin cliente'),
      ]);
      final full = snapshot('a', [
        ticket('a', clientId: 'c-1', clientName: 'Cliente real'),
      ]);

      expect(
        (mergeBillingDraftSnapshots(remote: empty, local: full)['tickets']
                as List)
            .single['selectedClientName'],
        'Cliente real',
      );
      expect(
        (mergeBillingDraftSnapshots(remote: full, local: empty)['tickets']
                as List)
            .single['selectedClientName'],
        'Cliente real',
      );
    });

    test('no sincroniza tickets vacíos de cada dispositivo', () {
      final pristine = ticket('empty-device', items: const []);
      final real = ticket('real');

      final merged = mergeBillingDraftSnapshots(
        remote: snapshot('empty-device', [pristine]),
        local: snapshot('real', [real]),
      );
      final ids = (merged['tickets'] as List)
          .map((row) => (row as Map)['id'])
          .toList();

      expect(ids, ['real']);
      expect(merged['activeId'], 'real');
    });

    test('conserva un ticket con cliente aunque no tenga artículos', () {
      final withClient = ticket(
        'client-only',
        items: const [],
        clientId: 'c-1',
        clientName: 'Cliente real',
      );

      final merged = mergeBillingDraftSnapshots(
        remote: snapshot(null, []),
        local: snapshot('client-only', [withClient]),
      );

      expect((merged['tickets'] as List).single['id'], 'client-only');
    });

    test('elige un ticket activo que siga existiendo', () {
      final merged = mergeBillingDraftSnapshots(
        remote: snapshot('remote', [ticket('remote')]),
        local: snapshot('borrado', [
          ticket(
            'borrado',
            updatedAt: '2026-12-07T10:01:00.000Z',
            deletedAt: '2026-12-07T10:01:00.000Z',
          ),
        ]),
      );

      expect(merged['activeId'], 'remote');
    });

    test('descarta filas de otra empresa cuando se indica companyId', () {
      final foreign = {
        ...ticket('foreign'),
        'companyId': 'other-company',
      };

      final merged = mergeBillingDraftSnapshots(
        remote: snapshot('own', [ticket('own')]),
        local: snapshot('foreign', [foreign]),
        companyId: 'company-a',
      );
      final ids = (merged['tickets'] as List)
          .map((row) => (row as Map)['id'])
          .toList();

      expect(ids, ['own']);
    });

    test('conserva filas sin companyId porque son del propio equipo', () {
      final merged = mergeBillingDraftSnapshots(
        remote: snapshot(null, []),
        local: snapshot('legacy', [ticket('legacy')]),
        companyId: 'company-a',
      );
      final ids = (merged['tickets'] as List)
          .map((row) => (row as Map)['id'])
          .toList();

      expect(ids, ['legacy']);
    });
  });
}
