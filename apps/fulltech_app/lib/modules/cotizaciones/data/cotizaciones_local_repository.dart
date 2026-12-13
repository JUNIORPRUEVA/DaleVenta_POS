import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite/sqflite.dart';

import '../../../core/storage/local_migration_backup.dart';
import '../../../core/storage/resilient_local_database.dart';
import '../cotizacion_models.dart';

final cotizacionesLocalRepositoryProvider =
    Provider<CotizacionesLocalRepository>((ref) {
      return CotizacionesLocalRepository();
    });

class CotizacionesLocalRepository {
  static const _dbName = 'cotizaciones_local.db';
  static const _dbVersion = 9;
  static const _tableCotizaciones = 'cotizaciones';
  static const _tableItems = 'cotizacion_items';

  CotizacionesLocalRepository({String? databaseFileName})
    : _databaseFileName = databaseFileName ?? _dbName;

  final String _databaseFileName;
  Database? _database;
  final Map<String, List<CotizacionModel>> _memoryQuotesByCompany = {};
  final Map<String, CotizacionModel> _memoryDraftByCompany = {};

  Future<Database> get _db async {
    if (_database != null) return _database!;
    await backupLocalDatabaseBeforeMigration(
      fileName: _databaseFileName,
      label: 'cotizaciones_local',
      targetVersion: _dbVersion,
    );
    _database = await openResilientLocalDatabase(
      fileName: _databaseFileName,
      version: _dbVersion,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE $_tableCotizaciones (
            id TEXT PRIMARY KEY,
            company_id TEXT,
            legacy_quarantined INTEGER NOT NULL DEFAULT 0,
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
          CREATE TABLE $_tableItems (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            cotizacion_id TEXT NOT NULL,
            company_id TEXT,
            legacy_quarantined INTEGER NOT NULL DEFAULT 0,
            product_id TEXT NOT NULL,
            product_source TEXT,
            source_product_id TEXT,
            nombre TEXT NOT NULL,
            image_url TEXT,
            original_unit_price REAL,
            manual_unit_price_override INTEGER NOT NULL DEFAULT 0,
            cost_unit REAL,
            external_cost_unit REAL,
            subtotal_cost_snapshot REAL,
            profit_snapshot REAL,
            tax_treatment TEXT NOT NULL DEFAULT 'INHERIT',
            tax_price_mode TEXT NOT NULL DEFAULT 'NO_TAX',
            gross_amount REAL NOT NULL DEFAULT 0,
            line_discount_amount REAL NOT NULL DEFAULT 0,
            taxable_base REAL NOT NULL DEFAULT 0,
            tax_rate REAL NOT NULL DEFAULT 0,
            tax_rate_inherited INTEGER,
            tax_amount REAL NOT NULL DEFAULT 0,
            exempt_amount REAL NOT NULL DEFAULT 0,
            line_total REAL,
            tax_included INTEGER NOT NULL DEFAULT 0,
            tax_exempt INTEGER NOT NULL DEFAULT 0,
            unit_price REAL NOT NULL,
            qty REAL NOT NULL
          )
        ''');

        await db.execute(
          'CREATE INDEX idx_cotizacion_items_quote ON $_tableItems(cotizacion_id)',
        );
        await db.execute(
          'CREATE INDEX idx_cotizaciones_company_draft ON $_tableCotizaciones(company_id, is_draft, updated_at)',
        );
        await db.execute(
          'CREATE INDEX idx_cotizacion_items_company_quote ON $_tableItems(company_id, cotizacion_id)',
        );
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await _addColumnIfMissing(
            db,
            tableName: _tableItems,
            columnName: 'original_unit_price',
            definition: 'REAL',
          );
        }
        if (oldVersion < 3) {
          await _addColumnIfMissing(
            db,
            tableName: _tableCotizaciones,
            columnName: 'global_discount_amount',
            definition: 'REAL NOT NULL DEFAULT 0',
          );
        }
        if (oldVersion < 4) {
          await _addColumnIfMissing(
            db,
            tableName: _tableCotizaciones,
            columnName: 'total_cost',
            definition: 'REAL',
          );
          await _addColumnIfMissing(
            db,
            tableName: _tableCotizaciones,
            columnName: 'total_profit',
            definition: 'REAL',
          );
          await _addColumnIfMissing(
            db,
            tableName: _tableItems,
            columnName: 'cost_unit',
            definition: 'REAL',
          );
          await _addColumnIfMissing(
            db,
            tableName: _tableItems,
            columnName: 'external_cost_unit',
            definition: 'REAL',
          );
          await _addColumnIfMissing(
            db,
            tableName: _tableItems,
            columnName: 'subtotal_cost_snapshot',
            definition: 'REAL',
          );
          await _addColumnIfMissing(
            db,
            tableName: _tableItems,
            columnName: 'profit_snapshot',
            definition: 'REAL',
          );
        }
        if (oldVersion < 5) {
          for (final column in const [
            ('fiscal_tax_enabled', 'INTEGER NOT NULL DEFAULT 0'),
            ('fiscal_price_mode', "TEXT NOT NULL DEFAULT 'NO_TAX'"),
            ('taxable_base', 'REAL NOT NULL DEFAULT 0'),
            ('tax_amount', 'REAL NOT NULL DEFAULT 0'),
            ('exempt_amount', 'REAL NOT NULL DEFAULT 0'),
            ('discount_amount', 'REAL NOT NULL DEFAULT 0'),
            ('total', 'REAL'),
          ]) {
            await _addColumnIfMissing(
              db,
              tableName: _tableCotizaciones,
              columnName: column.$1,
              definition: column.$2,
            );
          }
          for (final column in const [
            ('tax_treatment', "TEXT NOT NULL DEFAULT 'INHERIT'"),
            ('tax_price_mode', "TEXT NOT NULL DEFAULT 'NO_TAX'"),
            ('gross_amount', 'REAL NOT NULL DEFAULT 0'),
            ('line_discount_amount', 'REAL NOT NULL DEFAULT 0'),
            ('taxable_base', 'REAL NOT NULL DEFAULT 0'),
            ('tax_rate', 'REAL NOT NULL DEFAULT 0'),
            ('tax_amount', 'REAL NOT NULL DEFAULT 0'),
            ('exempt_amount', 'REAL NOT NULL DEFAULT 0'),
            ('line_total', 'REAL'),
            ('tax_included', 'INTEGER NOT NULL DEFAULT 0'),
            ('tax_exempt', 'INTEGER NOT NULL DEFAULT 0'),
          ]) {
            await _addColumnIfMissing(
              db,
              tableName: _tableItems,
              columnName: column.$1,
              definition: column.$2,
            );
          }
        }
        if (oldVersion < 6) {
          for (final column in const [
            ('product_source', 'TEXT'),
            ('source_product_id', 'TEXT'),
          ]) {
            await _addColumnIfMissing(
              db,
              tableName: _tableItems,
              columnName: column.$1,
              definition: column.$2,
            );
          }
          await db.execute(
            'UPDATE $_tableItems SET product_source = ? WHERE product_id IS NOT NULL AND product_id != ? AND product_source IS NULL',
            ['LOCAL', ''],
          );
          await db.execute(
            'UPDATE $_tableItems SET source_product_id = product_id WHERE product_id IS NOT NULL AND product_id != ? AND source_product_id IS NULL',
            [''],
          );
        }
        if (oldVersion < 7) {
          await _addTenantColumnsAndQuarantineLegacy(db);
        }
        if (oldVersion < 8) {
          await _addColumnIfMissing(
            db,
            tableName: _tableItems,
            columnName: 'manual_unit_price_override',
            definition: 'INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (oldVersion < 9) {
          await _addColumnIfMissing(
            db,
            tableName: _tableItems,
            columnName: 'tax_rate_inherited',
            definition: 'INTEGER',
          );
        }
      },
      onOpen: (db) async {
        await _addTenantColumnsAndQuarantineLegacy(db);
      },
    );
    return _database!;
  }

  Future<void> _addTenantColumnsAndQuarantineLegacy(DatabaseExecutor db) async {
    await _addColumnIfMissing(
      db,
      tableName: _tableCotizaciones,
      columnName: 'company_id',
      definition: 'TEXT',
    );
    await _addColumnIfMissing(
      db,
      tableName: _tableCotizaciones,
      columnName: 'legacy_quarantined',
      definition: 'INTEGER NOT NULL DEFAULT 0',
    );
    await _addColumnIfMissing(
      db,
      tableName: _tableItems,
      columnName: 'company_id',
      definition: 'TEXT',
    );
    await _addColumnIfMissing(
      db,
      tableName: _tableItems,
      columnName: 'legacy_quarantined',
      definition: 'INTEGER NOT NULL DEFAULT 0',
    );
    await db.execute(
      'UPDATE $_tableCotizaciones SET legacy_quarantined = 1 WHERE company_id IS NULL OR TRIM(company_id) = ?',
      [''],
    );
    await db.execute(
      'UPDATE $_tableItems SET legacy_quarantined = 1 WHERE company_id IS NULL OR TRIM(company_id) = ?',
      [''],
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cotizaciones_company_draft ON $_tableCotizaciones(company_id, is_draft, updated_at)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cotizacion_items_company_quote ON $_tableItems(company_id, cotizacion_id)',
    );
  }

  Future<void> _addColumnIfMissing(
    DatabaseExecutor db, {
    required String tableName,
    required String columnName,
    required String definition,
  }) async {
    final columns = await db.rawQuery('PRAGMA table_info($tableName)');
    final alreadyExists = columns.any(
      (row) => (row['name'] ?? '').toString().trim() == columnName,
    );
    if (alreadyExists) {
      return;
    }

    await db.execute(
      'ALTER TABLE $tableName ADD COLUMN $columnName $definition',
    );
  }

  Future<List<CotizacionModel>> listAll({
    required String companyId,
    int limit = 200,
    int offset = 0,
  }) async {
    final scope = _normalizeCompanyId(companyId);
    if (scope.isEmpty) return const [];
    final boundedLimit = limit.clamp(1, 200).toInt();
    final boundedOffset = offset < 0 ? 0 : offset;
    if (kIsWeb) {
      final draft = _memoryDraftByCompany[scope];
      final items =
          (_memoryQuotesByCompany[scope] ?? const <CotizacionModel>[])
              .where((item) => draft?.id != item.id)
              .toList(growable: false)
            ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return items
          .skip(boundedOffset)
          .take(boundedLimit)
          .toList(growable: false);
    }

    final db = await _db;
    final rows = await db.query(
      _tableCotizaciones,
      where: 'company_id = ? AND legacy_quarantined = ? AND is_draft = ?',
      whereArgs: [scope, 0, 0],
      orderBy: 'created_at DESC',
      limit: boundedLimit,
      offset: boundedOffset,
    );

    final itemsByQuote = await _loadItemsGrouped(
      rows.map((row) => (row['id'] ?? '').toString()).toList(),
      companyId: scope,
    );

    return rows
        .map(
          (row) => _toModel(
            row,
            itemsByQuote[(row['id'] ?? '').toString()] ?? const [],
          ),
        )
        .toList();
  }

  Future<void> upsert(
    CotizacionModel cotizacion, {
    required String companyId,
  }) async {
    final scope = _requireCompanyId(companyId);
    if (kIsWeb) {
      final existing = _memoryQuotesByCompany[scope] ?? const [];
      final next = [
        ...existing.where((item) => item.id != cotizacion.id),
        cotizacion,
      ];
      next.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      _memoryQuotesByCompany[scope] = next;
      if (_memoryDraftByCompany[scope]?.id == cotizacion.id) {
        _memoryDraftByCompany.remove(scope);
      }
      return;
    }

    await _upsert(cotizacion, companyId: scope, isDraft: false);
  }

  Future<void> saveDraft(
    CotizacionModel cotizacion, {
    required String companyId,
  }) async {
    final scope = _requireCompanyId(companyId);
    if (kIsWeb) {
      _memoryDraftByCompany[scope] = cotizacion;
      return;
    }

    final db = await _db;
    await db.delete(
      _tableCotizaciones,
      where: 'company_id = ? AND legacy_quarantined = ? AND is_draft = ?',
      whereArgs: [scope, 0, 1],
    );
    await db.delete(
      _tableItems,
      where: 'cotizacion_id NOT IN (SELECT id FROM $_tableCotizaciones)',
    );
    await _upsert(cotizacion, companyId: scope, isDraft: true);
  }

  Future<CotizacionModel?> getDraft({required String companyId}) async {
    final scope = _normalizeCompanyId(companyId);
    if (scope.isEmpty) return null;
    if (kIsWeb) {
      return _memoryDraftByCompany[scope];
    }

    final db = await _db;
    final rows = await db.query(
      _tableCotizaciones,
      where: 'company_id = ? AND legacy_quarantined = ? AND is_draft = ?',
      whereArgs: [scope, 0, 1],
      orderBy: 'updated_at DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;

    final row = rows.first;
    final quoteId = (row['id'] ?? '').toString();
    final itemRows = await db.query(
      _tableItems,
      where: 'company_id = ? AND legacy_quarantined = ? AND cotizacion_id = ?',
      whereArgs: [scope, 0, quoteId],
      orderBy: 'id ASC',
    );

    return _toModel(row, itemRows);
  }

  Future<void> clearDraft({required String companyId}) async {
    final scope = _normalizeCompanyId(companyId);
    if (scope.isEmpty) return;
    if (kIsWeb) {
      _memoryDraftByCompany.remove(scope);
      return;
    }

    final db = await _db;
    final draftRows = await db.query(
      _tableCotizaciones,
      columns: ['id'],
      where: 'company_id = ? AND legacy_quarantined = ? AND is_draft = ?',
      whereArgs: [scope, 0, 1],
    );

    for (final row in draftRows) {
      final id = (row['id'] ?? '').toString();
      await db.delete(
        _tableItems,
        where:
            'company_id = ? AND legacy_quarantined = ? AND cotizacion_id = ?',
        whereArgs: [scope, 0, id],
      );
    }

    await db.delete(
      _tableCotizaciones,
      where: 'company_id = ? AND legacy_quarantined = ? AND is_draft = ?',
      whereArgs: [scope, 0, 1],
    );
  }

  Future<void> deleteById(String id, {required String companyId}) async {
    final scope = _normalizeCompanyId(companyId);
    if (scope.isEmpty) return;
    if (kIsWeb) {
      _memoryQuotesByCompany[scope] =
          (_memoryQuotesByCompany[scope] ?? const [])
              .where((item) => item.id != id)
              .toList(growable: false);
      if (_memoryDraftByCompany[scope]?.id == id) {
        _memoryDraftByCompany.remove(scope);
      }
      return;
    }

    final db = await _db;
    await db.transaction((txn) async {
      await txn.delete(
        _tableItems,
        where:
            'company_id = ? AND legacy_quarantined = ? AND cotizacion_id = ?',
        whereArgs: [scope, 0, id],
      );
      await txn.delete(
        _tableCotizaciones,
        where: 'company_id = ? AND legacy_quarantined = ? AND id = ?',
        whereArgs: [scope, 0, id],
      );
    });
  }

  Future<void> clearAll({required String companyId}) async {
    final scope = _normalizeCompanyId(companyId);
    if (scope.isEmpty) return;
    _memoryQuotesByCompany.remove(scope);
    _memoryDraftByCompany.remove(scope);

    if (kIsWeb) {
      return;
    }

    final db = await _db;
    await db.transaction((txn) async {
      await txn.delete(
        _tableItems,
        where: 'company_id = ? AND legacy_quarantined = ?',
        whereArgs: [scope, 0],
      );
      await txn.delete(
        _tableCotizaciones,
        where: 'company_id = ? AND legacy_quarantined = ?',
        whereArgs: [scope, 0],
      );
    });
  }

  Future<void> _upsert(
    CotizacionModel cotizacion, {
    required String companyId,
    required bool isDraft,
  }) async {
    final db = await _db;
    final now = DateTime.now().toIso8601String();

    await db.transaction((txn) async {
      await txn.insert(_tableCotizaciones, {
        'id': cotizacion.id,
        'company_id': companyId,
        'legacy_quarantined': 0,
        'created_at': cotizacion.createdAt.toIso8601String(),
        'updated_at': now,
        'customer_id': cotizacion.customerId,
        'customer_name': cotizacion.customerName,
        'customer_phone': cotizacion.customerPhone,
        'note': cotizacion.note,
        'include_itbis': cotizacion.includeItbis ? 1 : 0,
        'itbis_rate': cotizacion.itbisRate,
        'fiscal_tax_enabled': cotizacion.fiscalTaxEnabled ? 1 : 0,
        'fiscal_price_mode': cotizacion.fiscalPriceMode,
        'taxable_base': cotizacion.taxableBase,
        'tax_amount': cotizacion.taxAmount,
        'exempt_amount': cotizacion.exemptAmount,
        'discount_amount': cotizacion.fiscalDiscountAmount,
        'total': cotizacion.totalSnapshot,
        'global_discount_amount': cotizacion.globalDiscountAmount,
        'total_cost': cotizacion.totalCost,
        'total_profit': cotizacion.totalProfit,
        'is_draft': isDraft ? 1 : 0,
      }, conflictAlgorithm: ConflictAlgorithm.replace);

      await txn.delete(
        _tableItems,
        where: 'company_id = ? AND cotizacion_id = ?',
        whereArgs: [companyId, cotizacion.id],
      );

      for (final item in cotizacion.items) {
        await txn.insert(_tableItems, {
          'cotizacion_id': cotizacion.id,
          'company_id': companyId,
          'legacy_quarantined': 0,
          'product_id': item.productId,
          'product_source': item.productSource,
          'source_product_id': item.sourceProductId,
          'nombre': item.nombre,
          'image_url': item.imageUrl,
          'original_unit_price': item.originalUnitPrice,
          'manual_unit_price_override': item.manualUnitPriceOverride ? 1 : 0,
          'cost_unit': item.costUnit,
          'external_cost_unit': item.externalCostUnit,
          'subtotal_cost_snapshot': item.subtotalCostSnapshot,
          'profit_snapshot': item.profitSnapshot,
          'tax_treatment': item.taxTreatment,
          'tax_price_mode': item.taxPriceMode,
          'gross_amount': item.grossAmount,
          'line_discount_amount': item.lineDiscountAmount,
          'taxable_base': item.taxableBase,
          'tax_rate': item.taxRate,
          'tax_rate_inherited': item.taxRateInherited == null
              ? null
              : (item.taxRateInherited! ? 1 : 0),
          'tax_amount': item.taxAmount,
          'exempt_amount': item.exemptAmount,
          'line_total': item.lineTotalSnapshot,
          'tax_included': item.taxIncluded ? 1 : 0,
          'tax_exempt': item.taxExempt ? 1 : 0,
          'unit_price': item.unitPrice,
          'qty': item.qty,
        });
      }
    });
  }

  Future<Map<String, List<Map<String, Object?>>>> _loadItemsGrouped(
    List<String> quoteIds, {
    required String companyId,
  }) async {
    if (quoteIds.isEmpty) return {};

    final db = await _db;
    final placeholders = List.filled(quoteIds.length, '?').join(',');
    final rows = await db.rawQuery(
      'SELECT * FROM $_tableItems WHERE company_id = ? AND legacy_quarantined = 0 AND cotizacion_id IN ($placeholders) ORDER BY id ASC',
      [companyId, ...quoteIds],
    );

    final result = <String, List<Map<String, Object?>>>{};
    for (final row in rows) {
      final id = (row['cotizacion_id'] ?? '').toString();
      result.putIfAbsent(id, () => <Map<String, Object?>>[]).add(row);
    }
    return result;
  }

  CotizacionModel _toModel(
    Map<String, Object?> row,
    List<Map<String, Object?>> itemRows,
  ) {
    return CotizacionModel(
      id: (row['id'] ?? '').toString(),
      createdAt:
          DateTime.tryParse((row['created_at'] ?? '').toString()) ??
          DateTime.now(),
      customerId: row['customer_id']?.toString(),
      customerName: (row['customer_name'] ?? '').toString(),
      customerPhone: row['customer_phone']?.toString(),
      note: (row['note'] ?? '').toString(),
      includeItbis: (row['include_itbis'] as num?)?.toInt() == 1,
      itbisRate: (row['itbis_rate'] as num?)?.toDouble() ?? 0.18,
      globalDiscountAmount:
          (row['global_discount_amount'] as num?)?.toDouble() ?? 0,
      fiscalTaxEnabled: (row['fiscal_tax_enabled'] as num?)?.toInt() == 1,
      fiscalPriceMode: (row['fiscal_price_mode'] ?? 'NO_TAX').toString(),
      taxableBase: (row['taxable_base'] as num?)?.toDouble() ?? 0,
      taxAmount: (row['tax_amount'] as num?)?.toDouble() ?? 0,
      exemptAmount: (row['exempt_amount'] as num?)?.toDouble() ?? 0,
      fiscalDiscountAmount: (row['discount_amount'] as num?)?.toDouble() ?? 0,
      totalSnapshot: (row['total'] as num?)?.toDouble(),
      totalCost: (row['total_cost'] as num?)?.toDouble(),
      totalProfit: (row['total_profit'] as num?)?.toDouble(),
      items: itemRows
          .map(
            (itemRow) => CotizacionItem(
              productId: (itemRow['product_id'] ?? '').toString(),
              productSource: itemRow['product_source']?.toString(),
              sourceProductId: itemRow['source_product_id']?.toString(),
              nombre: (itemRow['nombre'] ?? '').toString(),
              imageUrl: itemRow['image_url']?.toString(),
              manualUnitPriceOverride:
                  itemRow['manual_unit_price_override'] == 1,
              originalUnitPrice: (itemRow['original_unit_price'] as num?)
                  ?.toDouble(),
              costUnit: (itemRow['cost_unit'] as num?)?.toDouble(),
              externalCostUnit: (itemRow['external_cost_unit'] as num?)
                  ?.toDouble(),
              subtotalCostSnapshot: (itemRow['subtotal_cost_snapshot'] as num?)
                  ?.toDouble(),
              profitSnapshot: (itemRow['profit_snapshot'] as num?)?.toDouble(),
              taxTreatment: (itemRow['tax_treatment'] ?? 'INHERIT').toString(),
              taxPriceMode: (itemRow['tax_price_mode'] ?? '').toString(),
              grossAmount: (itemRow['gross_amount'] as num?)?.toDouble() ?? 0,
              lineDiscountAmount:
                  (itemRow['line_discount_amount'] as num?)?.toDouble() ?? 0,
              taxableBase: (itemRow['taxable_base'] as num?)?.toDouble() ?? 0,
              taxRate: (itemRow['tax_rate'] as num?)?.toDouble() ?? 0,
              taxRateInherited: itemRow['tax_rate_inherited'] == null
                  ? null
                  : itemRow['tax_rate_inherited'] == 1,
              taxAmount: (itemRow['tax_amount'] as num?)?.toDouble() ?? 0,
              exemptAmount: (itemRow['exempt_amount'] as num?)?.toDouble() ?? 0,
              lineTotalSnapshot: (itemRow['line_total'] as num?)?.toDouble(),
              taxIncluded: (itemRow['tax_included'] as num?)?.toInt() == 1,
              taxExempt: (itemRow['tax_exempt'] as num?)?.toInt() == 1,
              unitPrice: (itemRow['unit_price'] as num?)?.toDouble() ?? 0,
              qty: (itemRow['qty'] as num?)?.toDouble() ?? 0,
            ),
          )
          .toList(),
    );
  }

  String _normalizeCompanyId(String companyId) => companyId.trim();

  String _requireCompanyId(String companyId) {
    final normalized = _normalizeCompanyId(companyId);
    if (normalized.isEmpty) {
      throw StateError('Empresa activa requerida para cotizaciones locales.');
    }
    return normalized;
  }
}
