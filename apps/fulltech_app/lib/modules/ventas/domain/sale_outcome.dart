/// Clasificación AUTORITATIVA de la respuesta de `POST /sales`.
///
/// Un solo lugar decide si un fallo del servidor permite liberar el intento de
/// cobro o si, por el contrario, hay que conservarlo y verificarlo. Antes esta
/// regla vivía repartida entre `ventas_repository` (lista de 409 «de caja») y
/// `sync_queue_service` (`_requiresHumanAction`), y las dos listas no coincidían:
/// un rechazo por existencias se conservaba como cobro incierto y generaba una
/// incidencia que ninguna consulta podía cerrar, porque la venta nunca existió.
///
/// Un rechazo definitivo exige una respuesta HTTP fiable y un código de negocio
/// auditado. Un código dentro de un error de transporte no prueba el rechazo:
///
///  - `definitivelyRejected` — el backend garantiza que no hubo venta, pago,
///    movimiento de caja, descuento de inventario ni documento fiscal con
///    efectos externos. El rechazo ocurre antes de la transacción o dentro de
///    ella (que se revierte completa). Es seguro liberar el intento, conservar
///    el ticket editable y NO abrir incidencia.
///  - `conflict` — el servidor detectó que la MISMA identidad de operación ya
///    se usó con otro contenido, o que un saldo cambió. La operación original
///    pudo haberse registrado: requiere revisión, jamás liberar en silencio.
///  - `uncertain` — no hay evidencia suficiente (5xx, timeout, 429, 409 sin
///    código conocido). Se conserva el intento y se verifica.
///
/// Evidencia backend (auditada el 2026-12-08 sobre `production-main` 8cc2b2e32):
///
///  - `INSUFFICIENT_WAREHOUSE_STOCK` → `inventory-mutation.service.ts`, lanzado
///    por `decreaseStockForSaleInTransaction` DENTRO del `$transaction` de
///    `sales.service.ts` (línea ~2275): la venta, sus partidas y el movimiento
///    de inventario se revierten juntos.
///  - `ECF_LINE_CLASSIFICATION_UNCONFIRMED` → `sales.service.ts` (~2059), antes
///    del `$transaction` (~2079).
///  - `ECF_SALE_NOT_READY`, `ECF_SEQUENCE_EXPIRY_MISMATCH` → antes del alta o
///    al inicio del `$transaction`, que se revierte.
///  - `ECF_NORMAL_SALES_DISABLED` → antes del `$transaction`.
///  - `ECF_EMISSION_CONTRACT_BLOCKED` → preparación local dentro del
///    `$transaction` de la venta; revierte numeración, venta y existencias.
///    No se aplica a fallos de envío fiscal posteriores al commit.
///  - `CASH_SESSION_STALE`, `CASH_OPERATION_BEFORE_SHIFT`,
///    `CASH_OPERATION_AFTER_CLOSE` → `cash-operation-window.ts`, invocados por
///    `resolveOriginCashSessionForSale` ANTES del `$transaction`.
///  - `ORIGIN_SESSION_NOT_FOUND`, `ORIGIN_SESSION_CLOSED`,
///    `LEGACY_MISSING_SESSION`, `INVALID_PARTIAL_FINANCIAL_REQUEST` → mismo
///    guardián previo a la transacción.
///  - `IDEMPOTENCY_PAYLOAD_MISMATCH` y `SALE_FISCAL_INTENT_MISMATCH` →
///    conflictos de identidad: la primera petición pudo completarse.
///
/// La preparación fiscal (`ecf-preparation.service.ts`) no llama a ningún
/// proveedor externo: reserva numeración y metadatos en la misma base. Por eso
/// un fallo de preparación dentro de la transacción no deja efectos fuera de
/// PostgreSQL. La emisión al proveedor es un paso posterior y NO forma parte de
/// esta clasificación: sus fallos son siempre `uncertain`.
library;

import 'dart:convert';

/// Resultado de clasificar un fallo del servidor al cobrar.
enum SaleOutcomeClass {
  /// No hubo venta ni efectos pendientes. Liberar el intento es seguro.
  definitivelyRejected,

  /// La identidad de la operación ya se usó con otro contenido, o un saldo
  /// cambió. La operación original pudo registrarse: revisar, nunca liberar.
  conflict,

  /// Sin evidencia suficiente. Conservar el intento y verificar.
  uncertain,
}

/// Rechazos que el backend emite ANTES de escribir o dentro de una transacción
/// que se revierte por completo. Ver la evidencia en la cabecera del archivo.
const Set<String> definitiveSaleRejectionCodes = {
  'SALE_ATTEMPT_CLOSED_UNREGISTERED',
  'SOURCE_QUOTATION_ALREADY_INVOICED',
  'SOURCE_QUOTATION_CHANGED',
  'SOURCE_QUOTATION_TOTALS_MISMATCH',
  'POS_TICKET_ID_REQUIRED',
  'POS_TICKET_ALREADY_SETTLED',
  'INSUFFICIENT_WAREHOUSE_STOCK',
  'ECF_LINE_CLASSIFICATION_UNCONFIRMED',
  'ECF_SALE_NOT_READY',
  'ECF_EMISSION_CONTRACT_BLOCKED',
  // Returned only by local preparation inside POST /sales' transaction;
  // the sale, stock and numbering are rolled back before provider dispatch.
  'ECF_SALE_TOTALS_MISMATCH',
  'ECF_LINE_AMOUNT_NOT_REPRESENTABLE',
  'ECF_QUANTITY_PRECISION_UNSUPPORTED',
  'ECF_SEQUENCE_EXPIRY_MISMATCH',
  'ECF_NORMAL_SALES_DISABLED',
  'CASH_SESSION_STALE',
  'CASH_OPERATION_BEFORE_SHIFT',
  'CASH_OPERATION_AFTER_CLOSE',
  'ORIGIN_SESSION_NOT_FOUND',
  'ORIGIN_SESSION_CLOSED',
  'LEGACY_MISSING_SESSION',
  'INVALID_PARTIAL_FINANCIAL_REQUEST',
};

/// Conflictos donde la operación ORIGINAL pudo haberse registrado.
const Set<String> conflictingSaleCodes = {
  'IDEMPOTENCY_PAYLOAD_MISMATCH',
  'SALE_FISCAL_INTENT_MISMATCH',
  'CREDIT_BALANCE_CHANGED',
  'CASH_MOVEMENT_IDENTITY_MISMATCH',
  'CASH_SESSION_REQUIRES_REVIEW',
};

/// Códigos HTTP que el backend usa para rechazar una petición antes de tocar
/// datos de negocio: validación del DTO, sesión, permisos o recurso inexistente.
/// Un 404 de ruta tampoco creó nada.
const Set<int> definitiveSaleRejectionStatuses = {
  400,
  401,
  403,
  404,
  422,
};

/// Extrae el código de negocio de una respuesta del backend.
///
/// Acepta `code` o `errorCode` (el backend emite ambos en los rechazos
/// tipados) y también el cuerpo como texto JSON, porque la cola offline
/// conserva el error serializado.
///
/// Si el cuerpo trae LOS DOS campos y no coinciden, el código no es fiable: la
/// respuesta es inconsistente y se trata como `uncertain`. Un rechazo tipado
/// jamás puede depender de cuál de los dos campos se lea primero.
String? saleFailureCode(Object? responseData) {
  Object? data = responseData;
  if (data is String) {
    final text = data.trim();
    if (!text.startsWith('{')) return null;
    data = _tryDecodeJsonMap(text);
  }
  if (data is! Map) return null;
  final map = data;

  String? read(String key) {
    final value = map[key];
    if (value == null) return null;
    final code = value.toString().trim();
    return code.isEmpty ? null : code.toUpperCase();
  }

  final code = read('code');
  final errorCode = read('errorCode');
  if (code != null && errorCode != null && code != errorCode) {
    return null;
  }
  return code ?? errorCode;
}

/// Clasifica un fallo de `POST /sales`.
///
/// [statusCode] es el código HTTP (null si no hubo respuesta). [responseData]
/// es el cuerpo (mapa o JSON serializado).
SaleOutcomeClass classifySaleHttpFailure({
  required int? statusCode,
  required Object? responseData,
}) {
  final code = saleFailureCode(responseData);

  // Un código de conflicto manda sobre el estado HTTP: la operación original
  // pudo registrarse y ninguna lista de «rechazos definitivos» debe liberarla.
  if (code != null && conflictingSaleCodes.contains(code)) {
    return SaleOutcomeClass.conflict;
  }

  // Transport failure cannot establish a definitive rejection, even if an
  // intermediary included a stale business code in its response body.
  if (statusCode == null ||
      statusCode >= 500 ||
      statusCode == 408 ||
      statusCode == 429) {
    return SaleOutcomeClass.uncertain;
  }

  Object? data = responseData;
  if (data is String) data = _tryDecodeJsonMap(data);
  if (data is Map && data['code'] != null && data['errorCode'] != null &&
      code == null) {
    return SaleOutcomeClass.uncertain;
  }

  if (code != null && definitiveSaleRejectionCodes.contains(code)) {
    return SaleOutcomeClass.definitivelyRejected;
  }

  if (definitiveSaleRejectionStatuses.contains(statusCode)) {
    return SaleOutcomeClass.definitivelyRejected;
  }

  // 409 genérico, 402, 3xx inesperado, etc.: sin evidencia suficiente.
  return SaleOutcomeClass.uncertain;
}

/// Azúcar sintáctica para la decisión que más se repite.
bool isDefinitiveSaleRejection({
  required int? statusCode,
  required Object? responseData,
}) =>
    classifySaleHttpFailure(statusCode: statusCode, responseData: responseData) ==
    SaleOutcomeClass.definitivelyRejected;

Map<String, dynamic>? _tryDecodeJsonMap(String text) {
  try {
    final decoded = jsonDecode(text);
    return decoded is Map ? decoded.cast<String, dynamic>() : null;
  } catch (_) {
    return null;
  }
}
