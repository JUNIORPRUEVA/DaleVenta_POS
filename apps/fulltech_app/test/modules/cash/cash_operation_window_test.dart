import 'package:daleventa_pos/modules/cash/cash_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final openedAt = DateTime.parse('2026-11-30T15:00:00Z'); // 11am RD.
  final session = ActiveCashSession(
    userId: 'user-a', shiftId: 'shift-a', openedAt: openedAt,
    status: 'OPEN', userName: 'Fixture', businessDate: '2026-11-30',
  );

  for (final cached in [false, true]) {
    test('turno de 11am a 2am permite cobrar, caché=$cached', () {
      final gate = CashGateState(businessDate: '2026-12-01',
        canOperate: true, activeSession: session, fromCache: cached);
      expect(gate.checkoutBlockReason(now: DateTime.parse('2026-12-01T06:00:00Z')), isNull);
      expect(session.businessDate, '2026-11-30');
    });

    test('vence a las 24h aunque el último snapshot autorice, caché=$cached', () {
      final gate = CashGateState(businessDate: '2026-11-30',
        canOperate: true, activeSession: session, fromCache: cached);
      expect(gate.checkoutBlockReason(now: openedAt.add(const Duration(hours: 24))
          .subtract(const Duration(milliseconds: 1))), isNull);
      for (final elapsed in [const Duration(hours: 24), const Duration(days: 2)]) {
        expect(gate.checkoutBlockReason(now: openedAt.add(elapsed)), isNotNull);
      }
      // Vencer no cierra ni elimina el turno: sigue disponible para conciliar.
      expect(gate.activeSession, same(session));
      expect(session.isOpen, isTrue);
    });
  }

  test('8am a 8am y cruces de mes/año siguen exactamente 24h', () {
    for (final start in ['2026-11-30T12:00:00Z', '2026-12-31T22:00:00Z']) {
      final opened = DateTime.parse(start);
      final shift = ActiveCashSession(userId: 'u', shiftId: 's', openedAt: opened,
        status: 'OPEN', userName: 'Fixture', businessDate: start.substring(0, 10));
      expect(shift.isWithinOperationWindow(now: opened.add(const Duration(hours: 23, minutes: 59))), isTrue);
      expect(shift.isWithinOperationWindow(now: opened.add(const Duration(hours: 24))), isFalse);
    }
  });

  test('no permite operar antes de la apertura fuera de la tolerancia', () {
    expect(session.isWithinOperationWindow(now: openedAt.subtract(const Duration(minutes: 2))), isTrue);
    expect(session.isWithinOperationWindow(now: openedAt.subtract(const Duration(minutes: 6))), isFalse);
  });

  test('un timestamp ausente o inválido no renueva la vigencia al cargar', () {
    for (final value in [null, 'fecha-inválida']) {
      final gate = CashGateState.fromJson({
        'canOperate': true,
        'activeSession': {'shiftId': 's', 'status': 'OPEN', 'openedAt': value},
      });
      expect(gate.checkoutBlockReason(now: openedAt), isNotNull);
    }
  });

  test('la ventana no anula rechazos del servidor, revisión o cierre pendiente', () {
    final now = openedAt.add(const Duration(hours: 1));
    for (final gate in [
      CashGateState(businessDate: '', canOperate: false, activeSession: session),
      CashGateState(businessDate: '', canOperate: true, activeSession: session, requiresReview: true),
      CashGateState(businessDate: '', canOperate: true, activeSession: session, pendingClose: true),
      CashGateState(businessDate: '', canOperate: true, activeSession: session, requiresClosure: true),
    ]) {
      expect(gate.checkoutBlockReason(now: now), isNotNull);
    }
  });
}
