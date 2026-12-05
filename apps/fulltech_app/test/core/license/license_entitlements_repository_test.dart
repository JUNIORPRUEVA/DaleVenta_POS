import 'dart:convert';
import 'dart:typed_data';
import 'package:daleventa_pos/core/license/license_repository.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.data);
  final Map<String, Object?> data;
  String? requestedPath;
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? stream,
      Future<void>? cancelFuture) async {
    requestedPath = options.path;
    return ResponseBody.fromString(jsonEncode(data), 200,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
  }
  @override
  void close({bool force = false}) {}
}

void main() {
  test('usa los derechos efectivos del servidor, incluidos los extras del CRM', () async {
    final adapter = _Adapter({'source': 'plan', 'features': {
      'ecf': true, 'taxes': true, 'wholesale': false, 'uom': true,
    }, 'multiWarehouse': false});
    final repository = LicenseRepository(Dio()..httpClientAdapter = adapter);
    expect(await repository.getEffectiveFeatures(), {
      'ecf': true, 'taxes': true, 'wholesale': false, 'uom': true, 'multiWarehouse': false,
    });
    expect(adapter.requestedPath, '/license/entitlements');
  });
  test('un plan inválido no se convierte en permisos de cliente antiguo', () async {
    final repository = LicenseRepository(Dio()..httpClientAdapter = _Adapter({'source': 'invalid'}));
    expect((await repository.getEffectiveFeatures()).values, everyElement(isFalse));
  });
  test('conserva la política explícita de compatibilidad sin plan', () async {
    final repository = LicenseRepository(Dio()..httpClientAdapter = _Adapter({'source': 'none'}));
    expect((await repository.getEffectiveFeatures()).values, everyElement(isTrue));
  });
}
