import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:daleventa_pos/core/api/api_offline_circuit_breaker.dart';
import 'package:daleventa_pos/core/offline/offline_store.dart';
import 'package:daleventa_pos/core/offline/sync_queue_service.dart';
import 'package:daleventa_pos/core/storage/local_database_path.dart';
import 'package:daleventa_pos/modules/cotizaciones/cotizacion_models.dart';
import 'package:daleventa_pos/modules/cotizaciones/data/cotizaciones_local_repository.dart';
import 'package:daleventa_pos/modules/cotizaciones/data/cotizaciones_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test(
    'SQLite distinguishes explicit zero rate from inherited and legacy zero',
    () async {
      final repo = CotizacionesLocalRepository(
        databaseFileName:
            'tax_rate_${DateTime.now().microsecondsSinceEpoch}.db',
      );
      final base = _quote('tax-rate-quote', 'Sintético');
      await repo.upsert(
        base.copyWith(
          items: [
            base.items.single,
            base.items.single.copyWith(taxRateInherited: true),
            base.items.single.copyWith(taxRateInherited: false, taxRate: 0),
          ],
        ),
        companyId: 'company-tax-rate',
      );
      final restored = (await repo.listAll(
        companyId: 'company-tax-rate',
      )).single;
      expect(restored.items.map((item) => item.taxRateInherited), [
        null,
        true,
        false,
      ]);
      expect(restored.items.map((item) => item.effectiveTaxRate), [
        null,
        null,
        0,
      ]);
      expect(restored.items.last.toCreateDto()['taxRate'], 0);
    },
  );

  test('version 8 migration leaves old rate inheritance unknown', () async {
    final dbName = 'tax_rate_v8_${DateTime.now().microsecondsSinceEpoch}.db';
    final path = await resolveLocalDatabasePath(dbName);
    final old = await openDatabase(
      path,
      version: 8,
      onCreate: (db, _) async {
        await db.execute(
          'CREATE TABLE cotizaciones (id TEXT PRIMARY KEY, company_id TEXT, legacy_quarantined INTEGER DEFAULT 0, created_at TEXT, updated_at TEXT, customer_name TEXT, is_draft INTEGER DEFAULT 0, total REAL)',
        );
        await db.execute(
          'CREATE TABLE cotizacion_items (id INTEGER PRIMARY KEY, cotizacion_id TEXT, company_id TEXT, legacy_quarantined INTEGER DEFAULT 0, product_id TEXT, nombre TEXT, qty REAL, unit_price REAL, tax_rate REAL, line_total REAL)',
        );
        await db.insert('cotizaciones', {
          'id': 'v8',
          'company_id': 'company-old',
          'created_at': '2026-01-01',
          'updated_at': '2026-01-01',
          'customer_name': 'Sintético',
          'total': 118,
        });
        await db.insert('cotizacion_items', {
          'id': 1,
          'cotizacion_id': 'v8',
          'company_id': 'company-old',
          'product_id': 'manual',
          'nombre': 'Partida',
          'qty': 1,
          'unit_price': 100,
          'tax_rate': 0,
          'line_total': 118,
        });
      },
    );
    await old.close();
    final repo = CotizacionesLocalRepository(databaseFileName: dbName);
    final restored = (await repo.listAll(companyId: 'company-old')).single;
    expect(restored.items.single.taxRateInherited, null);
    expect(restored.items.single.effectiveTaxRate, null);
    expect(restored.items.single.total, 118);
    final upgraded = await openDatabase(path);
    expect(await upgraded.getVersion(), 9);
    expect(
      (await upgraded.query('cotizacion_items')).single['tax_rate_inherited'],
      null,
    );
    await upgraded.close();
  });

  test(
    'SQLite conserva por separado la herencia y NO_TAX explícito sin modificar snapshots',
    () async {
      final repo = CotizacionesLocalRepository(
        databaseFileName:
            'tax_modes_${DateTime.now().microsecondsSinceEpoch}.db',
      );
      final base = _quote('tax-mode-quote', 'Sintético');
      await repo.upsert(
        base.copyWith(
          items: [
            base.items.single,
            base.items.single.copyWith(
              taxPriceMode: 'NO_TAX',
              lineTotalSnapshot: 100,
              exemptAmount: 100,
              taxExempt: true,
            ),
          ],
        ),
        companyId: 'company-tax-mode',
      );
      final restored = (await repo.listAll(
        companyId: 'company-tax-mode',
      )).single;
      expect(restored.items.map((item) => item.taxPriceMode), ['', 'NO_TAX']);
      expect(
        restored.items.first.toCreateDto().containsKey('taxPriceMode'),
        isFalse,
      );
      expect(restored.items.last.toCreateDto()['taxPriceMode'], 'NO_TAX');
      expect(restored.items.last.total, 100);
      expect(restored.items.last.exemptAmount, 100);
    },
  );

  test(
    'manual override survives SQLite quotation and draft roundtrip',
    () async {
      final dbName = 'manual_price_${DateTime.now().microsecondsSinceEpoch}.db';
      final repo = CotizacionesLocalRepository(databaseFileName: dbName);
      final base = _quote('manual-quote', 'Cliente sintético');
      final quote = base.copyWith(
        items: [base.items.single.copyWith(manualUnitPriceOverride: true)],
      );
      await repo.upsert(quote, companyId: 'company-manual');
      await repo.saveDraft(
        quote.copyWith(id: 'manual-draft'),
        companyId: 'company-manual',
      );
      final restored = (await repo.listAll(companyId: 'company-manual')).single;
      expect(restored.items.single.manualUnitPriceOverride, true);
      expect(
        (await repo.getDraft(
          companyId: 'company-manual',
        ))?.items.single.manualUnitPriceOverride,
        true,
      );
      final path = await resolveLocalDatabasePath(dbName);
      final db = await openDatabase(path);
      expect(await db.getVersion(), 9);
      await db.close();
    },
  );

  test(
    'version 7 upgrade defaults old line flag to false and preserves totals',
    () async {
      final dbName =
          'manual_price_v7_${DateTime.now().microsecondsSinceEpoch}.db';
      final path = await resolveLocalDatabasePath(dbName);
      final old = await openDatabase(
        path,
        version: 7,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE cotizaciones (id TEXT PRIMARY KEY, company_id TEXT, legacy_quarantined INTEGER DEFAULT 0, created_at TEXT, updated_at TEXT, customer_name TEXT, is_draft INTEGER DEFAULT 0, total REAL)',
          );
          await db.execute(
            'CREATE TABLE cotizacion_items (id INTEGER PRIMARY KEY, cotizacion_id TEXT, company_id TEXT, legacy_quarantined INTEGER DEFAULT 0, product_id TEXT, nombre TEXT, qty REAL, unit_price REAL, line_total REAL)',
          );
          await db.insert('cotizaciones', {
            'id': 'v7',
            'company_id': 'company-old',
            'created_at': '2026-01-01',
            'updated_at': '2026-01-01',
            'customer_name': 'Sintético',
            'total': 188.8,
          });
          await db.insert('cotizacion_items', {
            'id': 1,
            'cotizacion_id': 'v7',
            'company_id': 'company-old',
            'product_id': 'manual',
            'nombre': 'Partida',
            'qty': 2,
            'unit_price': 80,
            'line_total': 188.8,
          });
        },
      );
      await old.close();
      final repo = CotizacionesLocalRepository(databaseFileName: dbName);
      final restored = (await repo.listAll(companyId: 'company-old')).single;
      expect(restored.items.single.manualUnitPriceOverride, false);
      expect(restored.items.single.total, 188.8);
      expect(restored.total, 188.8);
      final upgraded = await openDatabase(path);
      expect(await upgraded.getVersion(), 9);
      await upgraded.close();
    },
  );

  test('create DTO omite customerId local no conciliado', () {
    final dto = _quote(
      'q-local-client',
      'Cliente Local',
    ).copyWith(customerId: 'local_1791939693146043').toCreateDto();

    expect(dto, isNot(contains('customerId')));
    expect(dto, containsPair('customerName', 'Cliente Local'));
  });

  test('create DTO conserva customerId UUID remoto', () {
    final dto = _quote('q-remote-client', 'Cliente Remoto')
        .copyWith(customerId: '11111111-1111-4111-8111-111111111111')
        .toCreateDto();

    expect(
      dto,
      containsPair('customerId', '11111111-1111-4111-8111-111111111111'),
    );
  });

  test('stores and reads quotations only inside the active company', () async {
    final dbName = 'tenant_quotes_${DateTime.now().microsecondsSinceEpoch}.db';
    final repo = CotizacionesLocalRepository(databaseFileName: dbName);

    await repo.upsert(_quote('q-a', 'Cliente A'), companyId: 'company-a');
    await repo.upsert(_quote('q-b', 'Cliente B'), companyId: 'company-b');
    await repo.saveDraft(
      _quote('draft-a', 'Borrador A'),
      companyId: 'company-a',
    );
    await repo.saveDraft(
      _quote('draft-b', 'Borrador B'),
      companyId: 'company-b',
    );

    expect(
      (await repo.listAll(companyId: 'company-a')).map((item) => item.id),
      ['q-a'],
    );
    expect(
      (await repo.listAll(companyId: 'company-b')).map((item) => item.id),
      ['q-b'],
    );
    expect((await repo.getDraft(companyId: 'company-a'))?.id, 'draft-a');
    expect((await repo.getDraft(companyId: 'company-b'))?.id, 'draft-b');
  });

  test('draft replacement is scoped to the active company only', () async {
    final dbName =
        'tenant_quote_drafts_${DateTime.now().microsecondsSinceEpoch}.db';
    final repo = CotizacionesLocalRepository(databaseFileName: dbName);

    await repo.saveDraft(
      _quote('draft-a-1', 'Borrador A 1'),
      companyId: 'company-a',
    );
    await repo.saveDraft(
      _quote('draft-b-1', 'Borrador B 1'),
      companyId: 'company-b',
    );
    await repo.saveDraft(
      _quote('draft-a-2', 'Borrador A 2'),
      companyId: 'company-a',
    );

    expect((await repo.getDraft(companyId: 'company-a'))?.id, 'draft-a-2');
    expect((await repo.getDraft(companyId: 'company-b'))?.id, 'draft-b-1');
  });

  test('delete and clear operations cannot affect another company', () async {
    final dbName =
        'tenant_quote_delete_${DateTime.now().microsecondsSinceEpoch}.db';
    final repo = CotizacionesLocalRepository(databaseFileName: dbName);

    await repo.upsert(_quote('shared-id', 'Cliente A'), companyId: 'company-a');
    await repo.upsert(_quote('shared-id', 'Cliente B'), companyId: 'company-b');
    await repo.upsert(_quote('only-b', 'Cliente B 2'), companyId: 'company-b');

    await repo.deleteById('shared-id', companyId: 'company-a');

    expect(await repo.listAll(companyId: 'company-a'), isEmpty);
    expect(
      (await repo.listAll(companyId: 'company-b')).map((item) => item.id),
      unorderedEquals(['only-b', 'shared-id']),
    );

    await repo.clearAll(companyId: 'company-b');

    expect(await repo.listAll(companyId: 'company-a'), isEmpty);
    expect(await repo.listAll(companyId: 'company-b'), isEmpty);
  });

  test('quarantines legacy rows without assigning ownership', () async {
    final dbName = 'legacy_quotes_${DateTime.now().microsecondsSinceEpoch}.db';
    final path = await resolveLocalDatabasePath(dbName);
    final legacyDb = await openDatabase(
      path,
      version: 6,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE cotizaciones (
            id TEXT PRIMARY KEY,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            customer_id TEXT,
            customer_name TEXT NOT NULL,
            customer_phone TEXT,
            note TEXT,
            include_itbis INTEGER NOT NULL DEFAULT 0,
            itbis_rate REAL NOT NULL DEFAULT 0.18,
            fiscal_tax_enabled INTEGER NOT NULL DEFAULT 0,
            fiscal_price_mode TEXT NOT NULL DEFAULT 'NO_TAX',
            taxable_base REAL NOT NULL DEFAULT 0,
            tax_amount REAL NOT NULL DEFAULT 0,
            exempt_amount REAL NOT NULL DEFAULT 0,
            discount_amount REAL NOT NULL DEFAULT 0,
            total REAL,
            global_discount_amount REAL NOT NULL DEFAULT 0,
            total_cost REAL,
            total_profit REAL,
            is_draft INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE cotizacion_items (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            cotizacion_id TEXT NOT NULL,
            product_id TEXT NOT NULL,
            nombre TEXT NOT NULL,
            unit_price REAL NOT NULL,
            qty REAL NOT NULL
          )
        ''');
        await db.insert('cotizaciones', {
          'id': 'legacy-q',
          'created_at': DateTime(2026, 1, 1).toIso8601String(),
          'updated_at': DateTime(2026, 1, 1).toIso8601String(),
          'customer_name': 'Legacy',
          'note': '',
          'is_draft': 0,
        });
      },
    );
    await legacyDb.close();

    final repo = CotizacionesLocalRepository(databaseFileName: dbName);

    expect(await repo.listAll(companyId: 'company-a'), isEmpty);

    final upgraded = await openDatabase(path);
    final rows = await upgraded.query(
      'cotizaciones',
      columns: ['id', 'company_id', 'legacy_quarantined'],
      where: 'id = ?',
      whereArgs: ['legacy-q'],
    );
    await upgraded.close();

    expect(rows, hasLength(1));
    expect(rows.single['company_id'], isNull);
    expect(rows.single['legacy_quarantined'], 1);

    final reopenedRepo = CotizacionesLocalRepository(databaseFileName: dbName);
    expect(await reopenedRepo.listAll(companyId: 'company-a'), isEmpty);
  });

  test(
    'historial offline devuelve cotizaciones locales sin tocar red',
    () async {
      final dbName =
          'offline_quote_history_${DateTime.now().microsecondsSinceEpoch}.db';
      final localRepo = CotizacionesLocalRepository(databaseFileName: dbName);
      await localRepo.upsert(
        _quote('q-local-1', 'Cliente Offline UAT'),
        companyId: 'company-offline',
      );
      final circuit = ApiOfflineCircuitState()..markOffline();
      final captured = <RequestOptions>[];
      final repo = CotizacionesRepository(
        Dio()
          ..httpClientAdapter = _FakeHttpClientAdapter((options) async {
            captured.add(options);
            throw StateError('historial offline no debe tocar red');
          }),
        localRepo,
        SyncQueueService(OfflineStore.instance),
        () => 'company-offline',
        circuit,
      );

      final page = await repo.listPage(search: 'offline');

      expect(captured, isEmpty);
      expect(page.items, hasLength(1));
      expect(page.items.single.id, 'q-local-1');
      expect(page.total, 1);
    },
  );
}

CotizacionModel _quote(String id, String customerName) {
  return CotizacionModel(
    id: id,
    createdAt: DateTime(2026, 1, 1),
    customerId: null,
    customerName: customerName,
    customerPhone: null,
    note: '',
    includeItbis: false,
    itbisRate: 0.18,
    items: const [
      CotizacionItem(
        productId: 'p-1',
        nombre: 'Producto',
        imageUrl: null,
        unitPrice: 100,
        qty: 1,
      ),
    ],
  );
}

class _FakeHttpClientAdapter implements HttpClientAdapter {
  _FakeHttpClientAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    return _handler(options);
  }

  @override
  void close({bool force = false}) {}
}
