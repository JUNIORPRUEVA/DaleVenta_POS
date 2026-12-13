import 'dart:convert';

import 'package:daleventa_pos/modules/ventas/domain/sale_outcome.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contrato de clasificación de resultados de venta.
///
/// Cada caso cita la garantía del backend: antes de la transacción, o dentro de
/// una transacción que se revierte completa. Si un código nuevo entra al flujo
/// de venta sin estar aquí, el resultado por defecto es `uncertain`: se conserva
/// el intento y se verifica, nunca se libera a ciegas.
void main() {
  SaleOutcomeClass classify(int? status, Object? data) =>
      classifySaleHttpFailure(statusCode: status, responseData: data);

  group('rechazos definitivos verificados en el backend', () {
    test('existencias insuficientes: dentro de la transacción, se revierte', () {
      expect(
        classify(409, {
          'code': 'INSUFFICIENT_WAREHOUSE_STOCK',
          'errorCode': 'INSUFFICIENT_WAREHOUSE_STOCK',
          'details': {'productName': 'presidente mediana dura'},
        }),
        SaleOutcomeClass.definitivelyRejected,
      );
    });

    test('clasificación manual pendiente: antes de la transacción', () {
      expect(
        classify(400, {'code': 'ECF_LINE_CLASSIFICATION_UNCONFIRMED'}),
        SaleOutcomeClass.definitivelyRejected,
      );
      expect(
        classify(409, {'code': 'ECF_LINE_CLASSIFICATION_UNCONFIRMED'}),
        SaleOutcomeClass.definitivelyRejected,
      );
    });

    test('habilitación fiscal y numeración: antes o al inicio de la transacción', () {
      for (final code in const [
        'ECF_SALE_NOT_READY',
        'ECF_EMISSION_CONTRACT_BLOCKED',
        'ECF_SALE_TOTALS_MISMATCH',
        'ECF_LINE_AMOUNT_NOT_REPRESENTABLE',
        'ECF_QUANTITY_PRECISION_UNSUPPORTED',
        'ECF_SEQUENCE_EXPIRY_MISMATCH',
        'ECF_NORMAL_SALES_DISABLED',
        'SOURCE_QUOTATION_ALREADY_INVOICED',
        'SOURCE_QUOTATION_CHANGED',
        'SOURCE_QUOTATION_TOTALS_MISMATCH',
      ]) {
        expect(
          classify(409, {'code': code, 'errorCode': code}),
          SaleOutcomeClass.definitivelyRejected,
          reason: '$code no deja efectos pendientes',
        );
      }
    });

    test('guardián de caja: se evalúa antes de abrir la transacción', () {
      for (final code in const [
        'CASH_SESSION_STALE',
        'CASH_OPERATION_BEFORE_SHIFT',
        'CASH_OPERATION_AFTER_CLOSE',
        'ORIGIN_SESSION_NOT_FOUND',
        'ORIGIN_SESSION_CLOSED',
        'LEGACY_MISSING_SESSION',
        'INVALID_PARTIAL_FINANCIAL_REQUEST',
      ]) {
        expect(
          classify(409, {'code': code}),
          SaleOutcomeClass.definitivelyRejected,
          reason: '$code se rechaza antes de tocar datos',
        );
      }
    });

    test('validación, sesión y permisos son rechazos definitivos', () {
      for (final status in const [400, 401, 403, 404, 422]) {
        expect(
          classify(status, {'message': 'sin code'}),
          SaleOutcomeClass.definitivelyRejected,
          reason: 'HTTP $status no llega a escribir datos de negocio',
        );
      }
    });

    test('un cuerpo de texto sin JSON sigue la regla del estado HTTP', () {
      expect(classify(400, 'La venta requiere al menos 1 item'),
          SaleOutcomeClass.definitivelyRejected);
    });
  });

  group('conflictos: la operación original pudo registrarse', () {
    test('misma identidad con otro contenido', () {
      expect(
        classify(409, {
          'code': 'IDEMPOTENCY_PAYLOAD_MISMATCH',
          'errorCode': 'IDEMPOTENCY_PAYLOAD_MISMATCH',
        }),
        SaleOutcomeClass.conflict,
      );
    });

    test('intención fiscal distinta para la misma identidad', () {
      expect(
        classify(409, {'code': 'SALE_FISCAL_INTENT_MISMATCH'}),
        SaleOutcomeClass.conflict,
      );
    });

    test('saldo de crédito cambiado durante el abono', () {
      expect(
        classify(409, {'code': 'CREDIT_BALANCE_CHANGED'}),
        SaleOutcomeClass.conflict,
      );
    });

    test('un conflicto manda sobre el estado HTTP 400', () {
      // Aunque el estado sea de validación, si el backend identifica un
      // conflicto de identidad no se puede liberar el intento.
      expect(
        classify(400, {'code': 'CASH_SESSION_REQUIRES_REVIEW'}),
        SaleOutcomeClass.conflict,
      );
    });
  });

  group('sin evidencia suficiente: se conserva y se verifica', () {
    test('a transport failure overrides a purported definitive business code', () {
      for (final status in <int?>[null, 500, 502, 503, 408, 429]) {
        for (final code in ['INSUFFICIENT_WAREHOUSE_STOCK', 'ECF_EMISSION_CONTRACT_BLOCKED']) {
          expect(classify(status, {'code': code}), SaleOutcomeClass.uncertain);
        }
      }
    });

    test('contradictory codes are uncertain even on HTTP 400', () {
      expect(classify(400, {
        'code': 'CASH_SESSION_STALE',
        'errorCode': 'IDEMPOTENCY_PAYLOAD_MISMATCH',
      }), SaleOutcomeClass.uncertain);
    });

    test('5xx, 408 y 429 pueden haber procesado la venta', () {
      for (final status in const [500, 502, 503, 504, 408, 429]) {
        expect(
          classify(status, {'message': 'servicio no disponible'}),
          SaleOutcomeClass.uncertain,
          reason: 'HTTP $status no demuestra ausencia de efectos',
        );
      }
    });

    test('sin respuesta (timeout, DNS, red) no hay evidencia', () {
      expect(classify(null, null), SaleOutcomeClass.uncertain);
    });

    test('409 con código desconocido se conserva', () {
      expect(
        classify(409, {'code': 'ALGO_NUEVO_DEL_BACKEND'}),
        SaleOutcomeClass.uncertain,
      );
    });

    test('402 y estados inesperados no liberan el intento', () {
      for (final status in const [402, 405, 409, 418, 425]) {
        expect(classify(status, null), SaleOutcomeClass.uncertain);
      }
    });
  });

  group('normalización del código', () {
    test('acepta cuerpo serializado como texto (cola offline)', () {
      final payload = jsonEncode({
        'code': 'INSUFFICIENT_WAREHOUSE_STOCK',
        'errorCode': 'INSUFFICIENT_WAREHOUSE_STOCK',
      });
      expect(classify(409, payload), SaleOutcomeClass.definitivelyRejected);
      expect(saleFailureCode(payload), 'INSUFFICIENT_WAREHOUSE_STOCK');
    });

    test('usa errorCode cuando falta code y normaliza mayúsculas', () {
      expect(
        classify(409, {'errorCode': 'insufficient_warehouse_stock'}),
        SaleOutcomeClass.definitivelyRejected,
      );
    });

    test('un texto que no es JSON no inventa códigos', () {
      expect(saleFailureCode('Error interno del servidor'), isNull);
    });

    test('code y errorCode en desacuerdo no es un rechazo tipado', () {
      // Respuesta inconsistente: no se puede saber si el rechazo es de caja o
      // de idempotencia. Se conserva el intento, igual que antes de centralizar.
      expect(
        classify(409, {
          'code': 'CASH_SESSION_STALE',
          'errorCode': 'IDEMPOTENCY_CONFLICT',
        }),
        SaleOutcomeClass.uncertain,
      );
      expect(saleFailureCode({
        'code': 'CASH_SESSION_STALE',
        'errorCode': 'IDEMPOTENCY_CONFLICT',
      }), isNull);
    });

    test('isDefinitiveSaleRejection es solo un atajo de la misma regla', () {
      expect(
        isDefinitiveSaleRejection(
          statusCode: 409,
          responseData: {'code': 'INSUFFICIENT_WAREHOUSE_STOCK'},
        ),
        isTrue,
      );
      expect(
        isDefinitiveSaleRejection(
          statusCode: 409,
          responseData: {'code': 'IDEMPOTENCY_PAYLOAD_MISMATCH'},
        ),
        isFalse,
      );
    });
  });
}
