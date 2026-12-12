import 'package:daleventa_pos/modules/cotizaciones/cotizaciones_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('selectBillingDraftSnapshotForRestore', () {
    test('conserva el carrito local y descarta el ticket vacio del otro equipo', () {
      final remote = {
        'activeId': 'remote-ticket',
        'tickets': [
          {
            'id': 'remote-ticket',
            'title': 'Ticket 1',
            'items': const [],
            'selectedClientName': 'Sin cliente',
          },
        ],
      };
      final local = {
        'activeId': 'local-ticket',
        'updatedAt': '2026-10-13T20:00:00.000Z',
        'tickets': [
          {
            'id': 'local-ticket',
            'title': 'Ticket 1',
            'updatedAt': '2026-10-13T20:00:00.000Z',
            'items': [
              {'id': 'p-1', 'name': 'Producto UAT', 'qty': 2},
            ],
            'selectedClientId': 'client-1',
            'selectedClientName': 'Cliente UAT',
          },
        ],
      };

      final selected = selectBillingDraftSnapshotForRestore(
        remote: remote,
        local: local,
      );
      final ids = (selected?['tickets'] as List)
          .map((row) => (row as Map)['id'])
          .toList();

      expect(ids, ['local-ticket']);
      expect(selected?['activeId'], 'local-ticket');
    });

    test('conserva varios tickets locales sin perder los del servidor', () {
      final remote = {
        'activeId': 'remote-ticket',
        'tickets': [
          {'id': 'remote-ticket', 'title': 'Ticket 1', 'items': const []},
        ],
      };
      final local = {
        'activeId': 'ticket-2',
        'updatedAt': '2026-10-13T20:05:00.000Z',
        'tickets': [
          {
            'id': 'ticket-1',
            'updatedAt': '2026-10-13T20:01:00.000Z',
            'items': [
              {'id': 'p-1', 'qty': 1},
            ],
          },
          {
            'id': 'ticket-2',
            'updatedAt': '2026-10-13T20:02:00.000Z',
            'items': [
              {'id': 'p-2', 'qty': 3},
            ],
            'selectedClientName': 'Cliente 2',
          },
        ],
      };

      final selected = selectBillingDraftSnapshotForRestore(
        remote: remote,
        local: local,
      );

      expect(selected?['tickets'], hasLength(2));
      expect(selected?['activeId'], 'ticket-2');
    });

    test('nunca borra tickets del servidor que este equipo no conoce', () {
      final remote = {
        'activeId': 'remote-1',
        'tickets': [
          {
            'id': 'remote-1',
            'updatedAt': '2026-10-13T20:00:00.000Z',
            'items': [
              {'id': 'p-1', 'qty': 1},
            ],
          },
          {
            'id': 'remote-2',
            'updatedAt': '2026-10-13T20:01:00.000Z',
            'items': [
              {'id': 'p-2', 'qty': 1},
            ],
          },
        ],
      };
      final local = {
        'activeId': 'local-ticket',
        'updatedAt': '2026-10-13T20:10:00.000Z',
        'tickets': [
          {
            'id': 'local-ticket',
            'updatedAt': '2026-10-13T20:10:00.000Z',
            'items': [
              {'id': 'p-3', 'qty': 1},
            ],
          },
        ],
      };

      final selected = selectBillingDraftSnapshotForRestore(
        remote: remote,
        local: local,
      );
      final ids = (selected?['tickets'] as List)
          .map((row) => (row as Map)['id'])
          .toList();

      expect(ids, containsAll(['remote-1', 'remote-2', 'local-ticket']));
      expect(ids, hasLength(3));
      expect(selected?['activeId'], 'local-ticket');
    });

    test('conserva el ticket local vacio activo junto al remoto con contenido', () {
      final remote = {
        'activeId': 'remote-ticket',
        'tickets': [
          {
            'id': 'remote-ticket',
            'updatedAt': '2026-10-13T20:00:00.000Z',
            'items': [
              {'id': 'p-1', 'qty': 1},
              {'id': 'p-2', 'qty': 1},
            ],
          },
        ],
      };
      final local = {
        'activeId': 'local-ticket',
        'updatedAt': '2026-10-13T20:10:00.000Z',
        'tickets': [
          {'id': 'local-ticket', 'title': 'Ticket 1', 'items': const []},
        ],
      };

      final selected = selectBillingDraftSnapshotForRestore(
        remote: remote,
        local: local,
      );
      final rows = (selected?['tickets'] as List).whereType<Map>().toList();

      expect(rows, hasLength(2));
      expect(rows.map((row) => row['id']), containsAll(['local-ticket', 'remote-ticket']));
      expect(selected?['activeId'], 'local-ticket');
    });

    test('para el mismo ticket gana la version mas reciente', () {
      final remote = {
        'activeId': 'shared',
        'tickets': [
          {
            'id': 'shared',
            'updatedAt': '2026-10-13T20:00:00.000Z',
            'items': [
              {'id': 'p-1', 'qty': 1},
            ],
            'note': 'remoto',
          },
        ],
      };
      final localNewer = {
        'activeId': 'shared',
        'updatedAt': '2026-10-13T20:15:00.000Z',
        'tickets': [
          {
            'id': 'shared',
            'updatedAt': '2026-10-13T20:15:00.000Z',
            'items': [
              {'id': 'p-1', 'qty': 2},
            ],
            'note': 'local',
          },
        ],
      };
      final localOlder = {
        'activeId': 'shared',
        'updatedAt': '2026-10-13T19:00:00.000Z',
        'tickets': [
          {
            'id': 'shared',
            'updatedAt': '2026-10-13T19:00:00.000Z',
            'items': [
              {'id': 'p-1', 'qty': 5},
            ],
            'note': 'local-viejo',
          },
        ],
      };

      final localWins = selectBillingDraftSnapshotForRestore(
        remote: remote,
        local: localNewer,
      );
      expect((localWins?['tickets'] as List).single['note'], 'local');

      final remoteWins = selectBillingDraftSnapshotForRestore(
        remote: remote,
        local: localOlder,
      );
      expect((remoteWins?['tickets'] as List).single['note'], 'remoto');
    });
  });
}
