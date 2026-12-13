import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import '../debug/app_error_reporter.dart';
import '../config/uat_identity.dart';
import '../debug/trace_log.dart';
import '../storage/resilient_local_database.dart';
import '../storage/local_migration_backup.dart';
import 'pending_sync_action.dart';
import 'sale_attempt_audit.dart';
import 'sale_registration_closure.dart';
import 'pos_sale_identity.dart';

class OfflineStore {
  OfflineStore._({String? databaseFileName})
    : _databaseFileName =
          databaseFileName ?? UatIdentity.offlineDatabaseFileName();

  static final OfflineStore instance = OfflineStore._();

  @visibleForTesting
  factory OfflineStore.forTesting(String databaseFileName) {
    return OfflineStore._(databaseFileName: databaseFileName);
  }

  static String get _webCachePrefix => UatIdentity.webCachePrefix();
  static String get _webPendingKey => UatIdentity.storageKey('ft_db_pending_actions');
  static String get _webOfflineSalesKey =>
      UatIdentity.storageKey('ft_db_offline_sales');
  static String get _webSaleAttemptAuditKey =>
      UatIdentity.storageKey('ft_db_sale_attempt_audit');
  static const int _maxWebAuditEntries = 200;

  final String _databaseFileName;
  Database? _database;
  Future<Database>? _opening;
  bool _preferencesFallbackEnabled = false;

  Future<Database?> _dbOrNull() async {
    if (kIsWeb || _preferencesFallbackEnabled) return null;
    if (_database != null) return _database;
    if (_opening != null) {
      try {
        return await _opening!;
      } catch (_) {
        if (!kIsWeb && Platform.isWindows) rethrow;
        return null;
      }
    }

    _opening = _openDatabase();
    try {
      final db = await _opening!;
      _database = db;
      return db;
    } catch (error, stackTrace) {
      if (!kIsWeb && Platform.isWindows) rethrow;
      _enablePreferencesFallback(error, stackTrace);
      return null;
    } finally {
      _opening = null;
    }
  }

  Future<Database> _openDatabase() async {
    TraceLog.log('offline_store', 'opening sqlite db path=$_databaseFileName');
    return openResilientLocalDatabase(
      fileName: _databaseFileName,
      version: 5,
      allowInMemoryFallback: false,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE cache_entries (
            cache_key TEXT PRIMARY KEY,
            payload TEXT NOT NULL,
            updated_at INTEGER NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE pending_actions (
            id TEXT PRIMARY KEY,
            type TEXT NOT NULL,
            scope TEXT NOT NULL,
            company_id TEXT,
            user_id TEXT,
            terminal_id TEXT,
            entity_type TEXT,
            entity_id TEXT,
            idempotency_key TEXT,
            payload TEXT NOT NULL,
            status TEXT NOT NULL,
            attempts INTEGER NOT NULL DEFAULT 0,
            error TEXT,
            next_attempt_at INTEGER,
            last_attempt_at INTEGER,
            permanent INTEGER NOT NULL DEFAULT 0,
            operation_fingerprint TEXT,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
          )
        ''');
        await _createOfflineSalesTables(db);
        await _createSaleAttemptAuditTable(db);
        await _createSaleCartOverrideTable(db);
        await _createIndexes(db);
        await _createPendingActionFingerprintIndex(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        await backupLocalDatabaseBeforeMigration(
          fileName: _databaseFileName, label: 'offline_outbox', targetVersion: newVersion);
        if (oldVersion < 2) {
          await _addColumnIfMissing(db, 'pending_actions', 'company_id TEXT');
          await _addColumnIfMissing(db, 'pending_actions', 'user_id TEXT');
          await _addColumnIfMissing(db, 'pending_actions', 'terminal_id TEXT');
          await _addColumnIfMissing(db, 'pending_actions', 'entity_type TEXT');
          await _addColumnIfMissing(db, 'pending_actions', 'entity_id TEXT');
          await _addColumnIfMissing(
            db,
            'pending_actions',
            'idempotency_key TEXT',
          );
          await _addColumnIfMissing(
            db,
            'pending_actions',
            'next_attempt_at INTEGER',
          );
          await _addColumnIfMissing(
            db,
            'pending_actions',
            'last_attempt_at INTEGER',
          );
          await _addColumnIfMissing(
            db,
            'pending_actions',
            'permanent INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (oldVersion < 3) {
          await _createOfflineSalesTables(db);
          await _createIndexes(db);
        }
        if (oldVersion < 4) {
          // Aditivo e idempotente: no toca filas existentes.
          await _addColumnIfMissing(
            db,
            'pending_actions',
            'operation_fingerprint TEXT',
          );
          await _createSaleAttemptAuditTable(db);
          await _createPendingActionFingerprintIndex(db);
        }
        if (oldVersion < 5) {
          await _createSaleCartOverrideTable(db);
        }
      },
    );
  }

  Future<void> _createOfflineSalesTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS offline_sales (
        local_id TEXT PRIMARY KEY,
        company_id TEXT NOT NULL,
        user_id TEXT NOT NULL,
        server_id TEXT,
        client_request_id TEXT NOT NULL,
        status TEXT NOT NULL,
        payload TEXT NOT NULL,
        total_sold REAL NOT NULL DEFAULT 0,
        sale_occurred_at INTEGER NOT NULL,
        synced_at INTEGER,
        error TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS offline_sale_items (
        id TEXT PRIMARY KEY,
        sale_local_id TEXT NOT NULL,
        company_id TEXT NOT NULL,
        product_id TEXT,
        product_name_snapshot TEXT NOT NULL,
        qty REAL NOT NULL,
        unit_price REAL NOT NULL,
        payload TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        FOREIGN KEY (sale_local_id) REFERENCES offline_sales(local_id)
          ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS offline_sale_payments (
        id TEXT PRIMARY KEY,
        sale_local_id TEXT NOT NULL,
        company_id TEXT NOT NULL,
        method TEXT NOT NULL,
        cash_amount REAL NOT NULL DEFAULT 0,
        transfer_amount REAL NOT NULL DEFAULT 0,
        credit_amount REAL NOT NULL DEFAULT 0,
        payload TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        FOREIGN KEY (sale_local_id) REFERENCES offline_sales(local_id)
          ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS offline_inventory_intents (
        id TEXT PRIMARY KEY,
        sale_local_id TEXT NOT NULL,
        company_id TEXT NOT NULL,
        product_id TEXT,
        quantity_delta REAL NOT NULL,
        idempotency_key TEXT NOT NULL,
        status TEXT NOT NULL,
        payload TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        FOREIGN KEY (sale_local_id) REFERENCES offline_sales(local_id)
          ON DELETE CASCADE
      )
    ''');
  }

  Future<void> _createSaleAttemptAuditTable(Database db) async {
    // Auditoría APPEND-ONLY de intentos de cobro. Nunca se actualiza ni se
    // borra: es el rastro que impide que un cobro incierto desaparezca.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sale_attempt_audit (
        id TEXT PRIMARY KEY,
        pending_action_id TEXT NOT NULL,
        client_request_id TEXT NOT NULL,
        company_id TEXT,
        user_id TEXT,
        decision TEXT NOT NULL,
        server_status TEXT,
        guidance TEXT,
        voided INTEGER NOT NULL DEFAULT 0,
        sale_id TEXT,
        total_sold REAL,
        payment_method TEXT,
        movement_id TEXT,
        actor_user_id TEXT,
        actor_role TEXT,
        note TEXT,
        operation_fingerprint TEXT,
        mechanism TEXT NOT NULL,
        checked_at INTEGER NOT NULL
      )
    ''');
    // Los índices van DENTRO del creador de la tabla: así las migraciones
    // antiguas (v1/v2→v3) nunca intentan indexar una tabla inexistente.
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_sale_attempt_audit_scope
      ON sale_attempt_audit(company_id, client_request_id, checked_at)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_sale_attempt_audit_action
      ON sale_attempt_audit(pending_action_id, checked_at)
    ''');
  }

  /// Autoriza, con rastro del encargado, una venta NUEVA con el mismo contenido
  /// que un intento sin resolver. No cierra el incidente ni toca el intento.
  Future<void> grantSameCartOverride({
    required String companyId,
    required String operationFingerprint,
    String? actorUserId,
    String? actorRole,
    String? note,
  }) async {
    final cleanCompany = companyId.trim();
    final cleanFingerprint = operationFingerprint.trim();
    if (cleanCompany.isEmpty || cleanFingerprint.isEmpty) return;

    final db = await _dbOrNull();
    if (db == null) {
      throw StateError('No pudimos registrar la autorización en este equipo. Pide ayuda a soporte.');
    }
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    await db.insert('sale_cart_override', {
      'id': 'override_${cleanCompany}_${cleanFingerprint}_$now',
      'company_id': cleanCompany,
      'operation_fingerprint': cleanFingerprint,
      'granted_by_user_id': actorUserId,
      'granted_by_role': actorRole,
      'note': note,
      'granted_at': now,
      'consumed_at': null,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Consume (un solo uso) una autorización vigente. Debe ejecutarse dentro de
  /// la misma transacción de la reserva para que no pueda usarse dos veces.
  Future<bool> _consumeSameCartOverrideInTxn(
    DatabaseExecutor txn, {
    required String companyId,
    required String fingerprint,
    required DateTime nowUtc,
  }) async {
    final cutoff = nowUtc
        .subtract(sameCartOverrideWindow)
        .millisecondsSinceEpoch;
    final rows = await txn.query(
      'sale_cart_override',
      columns: ['id'],
      where:
          'company_id = ? AND operation_fingerprint = ? '
          'AND consumed_at IS NULL AND granted_at >= ?',
      whereArgs: [companyId, fingerprint, cutoff],
      orderBy: 'granted_at DESC',
      limit: 1,
    );
    if (rows.isEmpty) return false;
    final updated = await txn.update(
      'sale_cart_override',
      {'consumed_at': nowUtc.millisecondsSinceEpoch},
      where: 'id = ? AND consumed_at IS NULL',
      whereArgs: [rows.first['id']],
    );
    return updated == 1;
  }

  Future<void> _createPendingActionFingerprintIndex(Database db) async {
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_pending_actions_attempt_fingerprint
      ON pending_actions(company_id, type, operation_fingerprint, status)
    ''');
  }

  /// Autorizaciones de un encargado para iniciar una venta NUEVA con el mismo
  /// contenido que un intento sin resolver. De un solo uso y con caducidad.
  Future<void> _createSaleCartOverrideTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sale_cart_override (
        id TEXT PRIMARY KEY,
        company_id TEXT NOT NULL,
        operation_fingerprint TEXT NOT NULL,
        granted_by_user_id TEXT,
        granted_by_role TEXT,
        note TEXT,
        granted_at INTEGER NOT NULL,
        consumed_at INTEGER
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_sale_cart_override_lookup
      ON sale_cart_override(company_id, operation_fingerprint, consumed_at)
    ''');
  }

  Future<void> _createIndexes(Database db) async {
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_pending_actions_scope_status_next
      ON pending_actions(company_id, user_id, status, next_attempt_at, created_at)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_pending_actions_type_entity
      ON pending_actions(type, entity_type, entity_id)
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_pending_actions_scope_idempotency
      ON pending_actions(company_id, idempotency_key)
      WHERE idempotency_key IS NOT NULL
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_cache_entries_updated
      ON cache_entries(updated_at)
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_offline_sales_scope_request
      ON offline_sales(company_id, client_request_id)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_offline_sales_scope_status
      ON offline_sales(company_id, user_id, status, sale_occurred_at)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_offline_sale_items_sale
      ON offline_sale_items(sale_local_id)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_offline_sale_payments_sale
      ON offline_sale_payments(sale_local_id)
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_offline_inventory_intents_once
      ON offline_inventory_intents(company_id, idempotency_key)
    ''');
  }

  Future<void> _addColumnIfMissing(
    Database db,
    String table,
    String columnDefinition,
  ) async {
    try {
      await db.execute('ALTER TABLE $table ADD COLUMN $columnDefinition');
    } catch (error) {
      final message = error.toString().toLowerCase();
      if (!message.contains('duplicate column') &&
          !message.contains('already exists')) {
        rethrow;
      }
    }
  }

  void _enablePreferencesFallback(Object error, StackTrace stackTrace) {
    if (_preferencesFallbackEnabled) return;
    _preferencesFallbackEnabled = true;
    TraceLog.log(
      'offline_store',
      'sqlite unavailable, switching to shared preferences fallback',
      error: error,
      stackTrace: stackTrace,
    );
    AppErrorReporter.instance.record(
      error,
      stackTrace,
      context: 'OfflineStore.SQLite',
      title: 'Trabajo sin internet limitado',
      userMessage:
          'No pudimos abrir los datos guardados en este equipo. Algunas operaciones sin internet no estarán disponibles. Pide ayuda a soporte antes de continuar; no borres los datos de la aplicación.',
      technicalDetails:
          'SQLite no pudo abrir el archivo local; se activo el fallback de SharedPreferences para evitar bloqueo del sistema.',
      severity: AppErrorSeverity.warning,
      dedupeKey: 'offline-store-sqlite-open-failed',
    );
  }

  Future<Map<String, dynamic>?> readCacheEntry(
    String key, {
    Duration? maxAge,
  }) async {
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_webCachePrefix$key');
      if (raw == null || raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final updatedAtMs = (decoded['updatedAtMs'] as num?)?.toInt();
      if (maxAge != null && updatedAtMs != null) {
        final age = DateTime.now().difference(
          DateTime.fromMillisecondsSinceEpoch(updatedAtMs),
        );
        if (age > maxAge) return null;
      }
      final payload = decoded['payload'];
      if (payload is Map) return payload.cast<String, dynamic>();
      return null;
    }

    final db = await _dbOrNull();
    if (db == null) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_webCachePrefix$key');
      if (raw == null || raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final updatedAtMs = (decoded['updatedAtMs'] as num?)?.toInt();
      if (maxAge != null && updatedAtMs != null) {
        final age = DateTime.now().difference(
          DateTime.fromMillisecondsSinceEpoch(updatedAtMs),
        );
        if (age > maxAge) return null;
      }
      final payload = decoded['payload'];
      if (payload is Map) return payload.cast<String, dynamic>();
      return null;
    }

    final rows = await db.query(
      'cache_entries',
      columns: ['payload', 'updated_at'],
      where: 'cache_key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;

    final row = rows.first;
    final updatedAtMs = (row['updated_at'] as num?)?.toInt();
    if (maxAge != null && updatedAtMs != null) {
      final age = DateTime.now().difference(
        DateTime.fromMillisecondsSinceEpoch(updatedAtMs),
      );
      if (age > maxAge) return null;
    }

    final payload = jsonDecode((row['payload'] ?? '{}').toString());
    if (payload is Map) return payload.cast<String, dynamic>();
    return null;
  }

  Future<void> writeCacheEntry(String key, Map<String, dynamic> payload) async {
    final updatedAtMs = DateTime.now().millisecondsSinceEpoch;

    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '$_webCachePrefix$key',
        jsonEncode({'payload': payload, 'updatedAtMs': updatedAtMs}),
      );
      return;
    }

    final db = await _dbOrNull();
    if (db == null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '$_webCachePrefix$key',
        jsonEncode({'payload': payload, 'updatedAtMs': updatedAtMs}),
      );
      return;
    }

    await db.insert('cache_entries', {
      'cache_key': key,
      'payload': jsonEncode(payload),
      'updated_at': updatedAtMs,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> removeCacheEntry(String key) async {
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('$_webCachePrefix$key');
      return;
    }

    final db = await _dbOrNull();
    if (db == null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('$_webCachePrefix$key');
      return;
    }

    await db.delete('cache_entries', where: 'cache_key = ?', whereArgs: [key]);
  }

  Future<void> clearCacheEntries() async {
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs
          .getKeys()
          .where((key) => key.startsWith(_webCachePrefix))
          .toList(growable: false);
      for (final key in keys) {
        await prefs.remove(key);
      }
      return;
    }

    final db = await _dbOrNull();
    if (db == null) {
      final prefs = await SharedPreferences.getInstance();
      final keys = prefs
          .getKeys()
          .where((key) => key.startsWith(_webCachePrefix))
          .toList(growable: false);
      for (final key in keys) {
        await prefs.remove(key);
      }
      return;
    }

    await db.delete('cache_entries');
  }

  Future<void> clearAll({bool includePendingActions = true}) async {
    await clearCacheEntries();
    if (!includePendingActions) return;

    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_webPendingKey);
      await prefs.remove(_webOfflineSalesKey);
      await prefs.remove(_webSaleAttemptAuditKey);
      return;
    }

    final db = await _dbOrNull();
    if (db == null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_webPendingKey);
      await prefs.remove(_webOfflineSalesKey);
      await prefs.remove(_webSaleAttemptAuditKey);
      return;
    }

    await db.delete('pending_actions');
    await db.delete('offline_inventory_intents');
    await db.delete('offline_sale_payments');
    await db.delete('offline_sale_items');
    await db.delete('offline_sales');
  }

  /// Solo para pruebas: la auditoría de intentos es append-only y NO se borra
  /// en [clearAll] ni al cambiar de empresa, porque es el rastro que impide que
  /// un cobro incierto desaparezca.
  @visibleForTesting
  Future<void> clearSaleAttemptAuditForTests() async {
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_webSaleAttemptAuditKey);
      return;
    }
    final db = await _dbOrNull();
    if (db == null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_webSaleAttemptAuditKey);
      return;
    }
    await db.delete('sale_attempt_audit');
  }

  Future<void> saveOfflineSaleAtomically({
    required String localSaleId,
    required String companyId,
    required String userId,
    required String clientRequestId,
    required Map<String, dynamic> salePayload,
    required List<Map<String, dynamic>> itemPayloads,
    required Map<String, dynamic> paymentPayload,
    required PendingSyncAction pendingAction,
    required double totalSold,
    DateTime? saleOccurredAt,
    String? remoteAttemptId,
  }) async {
    final cleanCompanyId = companyId.trim();
    final cleanUserId = userId.trim();
    final cleanLocalSaleId = localSaleId.trim();
    final cleanRequestId = clientRequestId.trim();
    if (cleanCompanyId.isEmpty ||
        cleanUserId.isEmpty ||
        cleanLocalSaleId.isEmpty ||
        cleanRequestId.isEmpty ||
        itemPayloads.isEmpty) {
      throw StateError('Offline sale requires company, user, id and items');
    }

    final occurredAt = (saleOccurredAt ?? DateTime.now()).toUtc();
    final now = DateTime.now().toUtc();

    if (kIsWeb) {
      await _saveOfflineSaleInPreferences(
        localSaleId: cleanLocalSaleId,
        companyId: cleanCompanyId,
        userId: cleanUserId,
        clientRequestId: cleanRequestId,
        salePayload: salePayload,
        itemPayloads: itemPayloads,
        paymentPayload: paymentPayload,
        pendingAction: pendingAction,
        totalSold: totalSold,
        saleOccurredAt: occurredAt,
        now: now,
      );
      return;
    }

    final db = await _dbOrNull();
    if (db == null) {
      await _saveOfflineSaleInPreferences(
        localSaleId: cleanLocalSaleId,
        companyId: cleanCompanyId,
        userId: cleanUserId,
        clientRequestId: cleanRequestId,
        salePayload: salePayload,
        itemPayloads: itemPayloads,
        paymentPayload: paymentPayload,
        pendingAction: pendingAction,
        totalSold: totalSold,
        saleOccurredAt: occurredAt,
        now: now,
      );
      return;
    }

    await db.transaction((txn) async {
      await _assertPendingOwner(txn, pendingAction);
      await txn.insert('offline_sales', {
        'local_id': cleanLocalSaleId,
        'company_id': cleanCompanyId,
        'user_id': cleanUserId,
        'server_id': null,
        'client_request_id': cleanRequestId,
        'status': 'pending',
        'payload': jsonEncode(salePayload),
        'total_sold': totalSold,
        'sale_occurred_at': occurredAt.millisecondsSinceEpoch,
        'synced_at': null,
        'error': null,
        'created_at': now.millisecondsSinceEpoch,
        'updated_at': now.millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);

      await txn.delete(
        'offline_sale_items',
        where: 'sale_local_id = ?',
        whereArgs: [cleanLocalSaleId],
      );
      for (var index = 0; index < itemPayloads.length; index += 1) {
        final item = itemPayloads[index];
        await txn.insert('offline_sale_items', {
          'id': '${cleanLocalSaleId}_item_$index',
          'sale_local_id': cleanLocalSaleId,
          'company_id': cleanCompanyId,
          'product_id': item['productId']?.toString(),
          'product_name_snapshot':
              (item['productName'] ?? item['productNameSnapshot'] ?? 'Producto')
                  .toString(),
          'qty': _asDouble(item['qty']),
          'unit_price': _asDouble(item['priceSoldUnit']),
          'payload': jsonEncode(item),
          'created_at': now.millisecondsSinceEpoch,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }

      await txn.delete(
        'offline_sale_payments',
        where: 'sale_local_id = ?',
        whereArgs: [cleanLocalSaleId],
      );
      await txn.insert('offline_sale_payments', {
        'id': '${cleanLocalSaleId}_payment',
        'sale_local_id': cleanLocalSaleId,
        'company_id': cleanCompanyId,
        'method': (paymentPayload['paymentMethod'] ?? 'cash').toString(),
        'cash_amount': _asDouble(paymentPayload['paymentCashAmount']),
        'transfer_amount': _asDouble(paymentPayload['paymentTransferAmount']),
        'credit_amount': _asDouble(paymentPayload['creditAmount']),
        'payload': jsonEncode(paymentPayload),
        'created_at': now.millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);

      await txn.delete(
        'offline_inventory_intents',
        where: 'sale_local_id = ?',
        whereArgs: [cleanLocalSaleId],
      );
      for (var index = 0; index < itemPayloads.length; index += 1) {
        final item = itemPayloads[index];
        final productId = item['productId']?.toString().trim();
        if (productId == null || productId.isEmpty) continue;
        if (_asBool(
              item['inventoryTrackedSnapshot'] ??
                  item['inventory_tracked_snapshot'],
              fallback: true,
            ) ==
            false) {
          continue;
        }
        await txn.insert(
          'offline_inventory_intents',
          {
            'id': '${cleanLocalSaleId}_inventory_$index',
            'sale_local_id': cleanLocalSaleId,
            'company_id': cleanCompanyId,
            'product_id': productId,
            'quantity_delta': -_asDouble(item['qty']),
            'idempotency_key': '$cleanRequestId:inventory:$index',
            'status': 'pending',
            'payload': jsonEncode({
              'saleLocalId': cleanLocalSaleId,
              'productId': productId,
              'quantityDelta': -_asDouble(item['qty']),
            }),
            'created_at': now.millisecondsSinceEpoch,
            'updated_at': now.millisecondsSinceEpoch,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      await txn.insert('pending_actions', {
        'id': pendingAction.id,
        'type': pendingAction.type,
        'scope': pendingAction.scope,
        'company_id': pendingAction.companyId,
        'user_id': pendingAction.userId,
        'terminal_id': pendingAction.terminalId,
        'entity_type': pendingAction.entityType,
        'entity_id': pendingAction.entityId,
        'idempotency_key': pendingAction.idempotencyKey,
        'payload': jsonEncode(pendingAction.payload),
        'status': pendingAction.status,
        'attempts': pendingAction.attempts,
        'error': pendingAction.error,
        'next_attempt_at': pendingAction.nextAttemptAt?.millisecondsSinceEpoch,
        'last_attempt_at': pendingAction.lastAttemptAt?.millisecondsSinceEpoch,
        'permanent': pendingAction.permanent ? 1 : 0,
        'created_at': pendingAction.createdAt.millisecondsSinceEpoch,
        'updated_at': pendingAction.updatedAt.millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (remoteAttemptId != null) {
        await txn.delete('pending_actions',
          where: 'id = ? AND company_id = ? AND user_id = ? AND type = ?',
          whereArgs: [remoteAttemptId, cleanCompanyId, cleanUserId, 'sales.attempt']);
      }
    });
  }

  /// Ventana durante la cual se considera que un intento del MISMO carrito es
  /// una repetición accidental. 30 minutos cubre el doble toque y el reintento
  /// inmediato sin impedir que el mismo cliente compre lo mismo más tarde.
  static const Duration sameCartBlockWindow = Duration(minutes: 30);

  /// Validez de una autorización del encargado para vender el mismo contenido
  /// mientras el intento anterior sigue sin resolver.
  static const Duration sameCartOverrideWindow = Duration(minutes: 10);

  /// Reuse the current attempt across retries/restarts. Advance only across
  /// server-confirmed withdrawals; retain all original payloads and decisions.
  Future<int> saleAttemptRevisionForTicket({
    required String companyId,
    required String userId,
    required String deviceId,
    required String ticketId,
  }) async {
    final actions = await listPendingActions(
      companyId: companyId, userId: userId, limit: null, includeUnscoped: false,
    );
    final byKey = {
      for (final action in actions)
        if (action.type == 'sales.attempt' || action.type == 'sales.create')
          action.idempotencyKey: action,
    };
    var revision = 0;
    while (revision <= actions.length) {
      final key = posSaleRequestId(companyId: companyId, userId: userId,
        deviceId: deviceId, ticketId: ticketId, attemptRevision: revision);
      if (key == null) throw StateError('No se pudo identificar el ticket.');
      final previous = byKey[key];
      if (previous == null) return revision;
      if (previous.status != 'review_resolved' ||
          (previous.payload['recoveryReviewStatus'] != 'RESOLVED_NOT_PERFORMED' &&
              !isClosedUnregisteredAttempt(previous)) ||
          (previous.payload['recoveryReviewId'] is! String) ||
          (previous.payload['recoveryReviewId'] as String).trim().isEmpty) {
        return revision;
      }
      // Do not accept a malformed/mismatched archived ticket as permission.
      if (previous.payload['posTicketId'] != ticketId ||
          previous.payload['deviceFingerprint'] != deviceId ||
          posSaleAttemptRevision(previous.payload) != revision) {
        throw StateError('La revisión no coincide con el ticket original.');
      }
      revision++;
    }
    throw StateError('No se pudo comprobar el historial de este cobro.');
  }

  /// Duradero: es un INTENTO, no una venta. Un resultado remoto desconocido
  /// exige resolución supervisada y nunca lo ejecuta el worker genérico.
  ///
  /// Aislamiento por operación (no por usuario): se rechaza repetir **la misma**
  /// operación (mismo `clientRequestId`) o **el mismo carrito** mientras exista
  /// un intento sin resolver de esa huella. Cualquier venta independiente sigue
  /// permitida: un incidente antiguo ya no bloquea el POS.
  Future<void> reserveRemoteSaleAttempt(PendingSyncAction attempt) async {
    final db = await _dbOrNull();
    if (db == null) throw StateError('No pudimos guardar el intento de cobro en este equipo. No continúes con el cobro y pide ayuda a soporte.');
    if (attempt.type != 'sales.attempt' ||
        (attempt.companyId ?? '').isEmpty || (attempt.userId ?? '').isEmpty ||
        (attempt.idempotencyKey ?? '').isEmpty || attempt.status != 'requires_action') {
      throw StateError('Faltan datos para comprobar este cobro. Verifica tu sesión y pide ayuda al encargado antes de continuar.');
    }
    final fingerprint = (attempt.operationFingerprint ?? '').trim();
    await db.transaction((txn) async {
      // 1) La MISMA operación ya está reservada: repetirla podría duplicar.
      final sameOperation = await txn.query('pending_actions', columns: ['id', 'status'],
        where: 'company_id = ? AND idempotency_key = ?',
        whereArgs: [attempt.companyId, attempt.idempotencyKey], limit: 1);
      if (sameOperation.isNotEmpty) {
        if (sameOperation.single['status'] == 'review_resolved') {
          throw StateError('Este cobro ya fue revisado. Consulta su resultado en el Centro de recuperación.');
        }
        throw StateError('Este mismo cobro ya está pendiente de verificar. Revisa su resultado antes de volver a cobrar.');
      }

      // 2) El MISMO carrito tiene un intento RECIENTE sin resolver. Se bloquea
      //    solo esa repetición accidental (doble toque, reintento inmediato).
      //    Excepción: si un encargado autorizó una venta NUEVA (un solo uso y
      //    con caducidad), se consume la autorización y se permite. La venta
      //    nueva lleva su propio `clientRequestId`: el intento original NO se
      //    reenvía ni se modifica.
      //    Pasada la ventana, el mismo carrito vuelve a venderse sin trámite.
      if (fingerprint.isNotEmpty) {
        final nowUtc = DateTime.now().toUtc();
        final cutoff = nowUtc
            .subtract(sameCartBlockWindow)
            .millisecondsSinceEpoch;
        final sameCart = await txn.query('pending_actions', columns: ['id', 'payload', 'user_id', 'idempotency_key'],
          where:
              'company_id = ? AND type = ? AND operation_fingerprint = ? '
              'AND status = ? AND created_at >= ?',
          whereArgs: [
            attempt.companyId,
            'sales.attempt',
            fingerprint,
            'requires_action',
            cutoff,
          ],
          );
        String? trustedTicket(Map<String, dynamic> payload, String? key, String? userId) {
          final ticket = payload['posTicketId'] as String?;
          final expected = posSaleRequestId(companyId: attempt.companyId, userId: userId,
            deviceId: payload['deviceFingerprint'] as String?, ticketId: ticket,
            attemptRevision: posSaleAttemptRevision(payload));
          return expected != null && key == expected ? ticket : null;
        }
        final newTicket = trustedTicket(attempt.payload, attempt.idempotencyKey, attempt.userId);
        final independentTickets = newTicket != null && sameCart.every((row) {
          try {
            final oldPayload = Map<String, dynamic>.from(jsonDecode(row['payload'] as String) as Map);
            final oldTicket = trustedTicket(oldPayload, row['idempotency_key'] as String?, row['user_id'] as String?);
            return oldTicket != null && (oldTicket != newTicket || row['user_id'] != attempt.userId);
          } catch (_) { return false; }
        });
        if (sameCart.isNotEmpty && !independentTickets) {
          final authorized = await _consumeSameCartOverrideInTxn(
            txn,
            companyId: attempt.companyId!,
            fingerprint: fingerprint,
            nowUtc: nowUtc,
          );
          if (!authorized) {
            throw StateError('Ya hay un cobro sin confirmar con este mismo contenido. Verifica su resultado, o pide al encargado que autorice una venta nueva.');
          }
        }
      }

      await txn.insert('pending_actions', {
        'id': attempt.id, 'type': attempt.type, 'scope': attempt.scope,
        'company_id': attempt.companyId, 'user_id': attempt.userId,
        'terminal_id': attempt.terminalId, 'entity_type': 'sale_attempt',
        'entity_id': attempt.entityId, 'idempotency_key': attempt.idempotencyKey,
        'operation_fingerprint': fingerprint.isEmpty ? null : fingerprint,
        'payload': jsonEncode(attempt.payload), 'status': 'requires_action',
        'attempts': 0, 'permanent': 0,
        'error': 'No pudimos confirmar el resultado de este cobro. Revisa el historial con el encargado antes de volver a cobrar; conserva el intento original.',
        'created_at': attempt.createdAt.millisecondsSinceEpoch,
        'updated_at': attempt.updatedAt.millisecondsSinceEpoch,
      });
    });
  }

  /// Intentos de cobro SIN resolver del ámbito indicado.
  Future<List<PendingSyncAction>> listUnresolvedSaleAttempts({
    String? companyId,
    String? userId,
  }) async {
    final actions = await listPendingActions(
      limit: null,
      companyId: companyId,
      userId: userId,
      includeUnscoped: false,
    );
    return actions
        .where(
          (action) =>
              action.type == 'sales.attempt' &&
              action.status == 'requires_action',
        )
        .toList(growable: false);
  }

  Future<int> countUnresolvedSaleAttempts({
    required String companyId,
    required String userId,
  }) async {
    final actions = await listUnresolvedSaleAttempts(
      companyId: companyId,
      userId: userId,
    );
    return actions.length;
  }

  /// Escribe una fila de auditoría. IDEMPOTENTE: repetir la misma comprobación
  /// no duplica el rastro.
  Future<void> appendSaleAttemptAudit(SaleAttemptAuditEntry entry) async {
    final row = entry.toRow();
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_webSaleAttemptAuditKey);
      final decoded = raw == null || raw.trim().isEmpty
          ? const <dynamic>[]
          : jsonDecode(raw);
      final rows = decoded is List ? decoded : const <dynamic>[];
      final next = <dynamic>[row, ...rows];
      if (next.length > _maxWebAuditEntries) {
        next.removeRange(_maxWebAuditEntries, next.length);
      }
      await prefs.setString(_webSaleAttemptAuditKey, jsonEncode(next));
      return;
    }

    final db = await _dbOrNull();
    if (db == null) {
      throw StateError('No pudimos registrar la evidencia en este equipo. No cierres la incidencia; pide ayuda a soporte.');
    }
    await db.insert(
      'sale_attempt_audit',
      row,
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  /// Cierra la incidencia en UNA sola transacción: guarda la evidencia y retira
  /// el aviso. Si algo falla, no queda ni evidencia huérfana ni intento
  /// borrado sin rastro (recuperable tras un corte de energía).
  Future<bool> resolveSaleAttemptAtomically({
    required String pendingActionId,
    required SaleAttemptAuditEntry entry,
  }) async {
    if (kIsWeb) {
      await appendSaleAttemptAudit(entry);
      if (entry.decision.isManual) {
        final rows = await listPendingActions(limit: null);
        final found = rows.where((a) => a.id == pendingActionId &&
          a.companyId == entry.companyId && a.userId == entry.userId);
        if (found.isEmpty) return false;
        await updatePendingAction(found.single.copyWith(status: 'review_resolved', permanent: true));
      } else {
        final prefs=await SharedPreferences.getInstance();
        final raw=prefs.getString(_webPendingKey);
        final rows=raw==null?<dynamic>[]:jsonDecode(raw) as List;
        final found=rows.whereType<Map>().where((row)=>row['id']==pendingActionId &&
          row['companyId']==entry.companyId && row['userId']==entry.userId);
        if(found.isEmpty)return false;
        if(found.any((row)=>isWithdrawnSaleRegistration(PendingSyncAction.fromMap(Map<String,dynamic>.from(row)))))return true;
        // No await between this read and set invocation: preserve a newly
        // archived identity against an overlapping callback in this app.
        if(!await prefs.setString(_webPendingKey,jsonEncode(rows.where((row)=>row is! Map ||
            row['id']!=pendingActionId || row['companyId']!=entry.companyId || row['userId']!=entry.userId).toList()))) {
          throw StateError('No se pudo conservar la resolución del intento.');
        }
      }
      return true;
    }

    final db = await _dbOrNull();
    if (db == null) {
      throw StateError('No pudimos cerrar la incidencia en este equipo. Pide ayuda a soporte; no borres los datos de la aplicación.');
    }

    var removed = false;
    await db.transaction((txn) async {
      await txn.insert(
        'sale_attempt_audit',
        entry.toRow(),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      final archivedRows=await txn.query('pending_actions',where:'id = ? AND company_id = ? AND user_id = ?',
        whereArgs:[pendingActionId,entry.companyId,entry.userId],limit:1);
      if(archivedRows.isEmpty)return;
      if(archivedRows.isNotEmpty && isWithdrawnSaleRegistration(PendingSyncAction.fromMap({
        ...archivedRows.single,'payload':jsonDecode('${archivedRows.single['payload']??'{}'}'),
      }))) {
        removed=true;return;
      }
      if (entry.decision.isManual) {
        removed = await txn.update('pending_actions', {
          'status': 'review_resolved', 'permanent': 1,
          'updated_at': DateTime.now().toUtc().millisecondsSinceEpoch,
        }, where: 'id = ? AND company_id = ? AND user_id = ?', whereArgs: [pendingActionId,entry.companyId,entry.userId]) > 0;
        return;
      }
      final deleted = await txn.delete(
        'pending_actions',
        where: 'id = ? AND company_id = ? AND user_id = ?',
        whereArgs: [pendingActionId,entry.companyId,entry.userId],
      );
      removed = deleted > 0;
    });
    return removed;
  }

  /// Historial de auditoría del ámbito. Solo lectura.
  Future<List<SaleAttemptAuditEntry>> listSaleAttemptAudit({
    String? companyId,
    String? clientRequestId,
    int limit = 100,
  }) async {
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_webSaleAttemptAuditKey);
      final decoded = raw == null || raw.trim().isEmpty
          ? const <dynamic>[]
          : jsonDecode(raw);
      final rows = decoded is List ? decoded : const <dynamic>[];
      return rows
          .whereType<Map>()
          .map((row) => row.cast<String, Object?>())
          .where(
            (row) =>
                (companyId == null ||
                    row['company_id']?.toString() == companyId) &&
                (clientRequestId == null ||
                    row['client_request_id']?.toString() ==
                        clientRequestId),
          )
          .take(limit)
          .map(SaleAttemptAuditEntry.fromRow)
          .toList(growable: false);
    }

    final db = await _dbOrNull();
    if (db == null) return const [];
    final where = <String>[];
    final whereArgs = <Object?>[];
    if (companyId != null) {
      where.add('company_id = ?');
      whereArgs.add(companyId);
    }
    if (clientRequestId != null) {
      where.add('client_request_id = ?');
      whereArgs.add(clientRequestId);
    }
    final rows = await db.query(
      'sale_attempt_audit',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
      orderBy: 'checked_at DESC',
      limit: limit,
    );
    return rows.map(SaleAttemptAuditEntry.fromRow).toList(growable: false);
  }

  Future<void> _saveOfflineSaleInPreferences({
    required String localSaleId,
    required String companyId,
    required String userId,
    required String clientRequestId,
    required Map<String, dynamic> salePayload,
    required List<Map<String, dynamic>> itemPayloads,
    required Map<String, dynamic> paymentPayload,
    required PendingSyncAction pendingAction,
    required double totalSold,
    required DateTime saleOccurredAt,
    required DateTime now,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_webOfflineSalesKey);
    final decoded = raw == null || raw.trim().isEmpty
        ? const <dynamic>[]
        : jsonDecode(raw);
    final rows = decoded is List ? decoded : const <dynamic>[];
    final nextRows = [
      for (final row in rows)
        if (row is! Map ||
            row['localId']?.toString() != localSaleId ||
            row['companyId']?.toString() != companyId)
          row,
      {
        'localId': localSaleId,
        'companyId': companyId,
        'userId': userId,
        'serverId': null,
        'clientRequestId': clientRequestId,
        'status': 'pending',
        'payload': salePayload,
        'items': itemPayloads,
        'payment': paymentPayload,
        'inventoryIntents': [
          for (var index = 0; index < itemPayloads.length; index += 1)
            if ((itemPayloads[index]['productId']?.toString().trim() ?? '')
                    .isNotEmpty &&
                _asBool(
                  itemPayloads[index]['inventoryTrackedSnapshot'] ??
                      itemPayloads[index]['inventory_tracked_snapshot'],
                  fallback: true,
                ))
              {
                'id': '${localSaleId}_inventory_$index',
                'productId': itemPayloads[index]['productId']?.toString(),
                'quantityDelta': -_asDouble(itemPayloads[index]['qty']),
                'idempotencyKey': '$clientRequestId:inventory:$index',
                'status': 'pending',
              },
        ],
        'totalSold': totalSold,
        'saleOccurredAt': saleOccurredAt.toIso8601String(),
        'createdAt': now.toIso8601String(),
        'updatedAt': now.toIso8601String(),
      },
    ];
    await prefs.setString(_webOfflineSalesKey, jsonEncode(nextRows));
    await putPendingAction(pendingAction);
  }

  Future<void> markOfflineSaleSynced({
    required String companyId,
    required String clientRequestId,
    required String serverSaleId,
  }) async {
    final cleanCompanyId = companyId.trim();
    final cleanRequestId = clientRequestId.trim();
    final cleanServerId = serverSaleId.trim();
    if (cleanCompanyId.isEmpty ||
        cleanRequestId.isEmpty ||
        cleanServerId.isEmpty) {
      return;
    }
    final now = DateTime.now().toUtc();

    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_webOfflineSalesKey);
      if (raw == null || raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final nextRows = decoded
          .map((row) {
            if (row is! Map) return row;
            if (row['companyId']?.toString() != cleanCompanyId ||
                row['clientRequestId']?.toString() != cleanRequestId) {
              return row;
            }
            return {
              ...row.cast<String, dynamic>(),
              'serverId': cleanServerId,
              'status': 'synced',
              'syncedAt': now.toIso8601String(),
              'updatedAt': now.toIso8601String(),
            };
          })
          .toList(growable: false);
      await prefs.setString(_webOfflineSalesKey, jsonEncode(nextRows));
      return;
    }

    final db = await _dbOrNull();
    if (db == null) return;
    await db.transaction((txn) async {
      await txn.update(
        'offline_sales',
        {
          'server_id': cleanServerId,
          'status': 'synced',
          'synced_at': now.millisecondsSinceEpoch,
          'updated_at': now.millisecondsSinceEpoch,
        },
        where: 'company_id = ? AND client_request_id = ?',
        whereArgs: [cleanCompanyId, cleanRequestId],
      );
      await txn.update(
        'offline_inventory_intents',
        {'status': 'synced', 'updated_at': now.millisecondsSinceEpoch},
        where: 'company_id = ? AND sale_local_id IN '
            '(SELECT local_id FROM offline_sales WHERE company_id = ? AND client_request_id = ?) AND status != ?',
        whereArgs: [cleanCompanyId, cleanCompanyId, cleanRequestId, 'synced'],
      );
    });
  }

  Future<void> markOfflineSaleConflict({
    required String companyId,
    required String clientRequestId,
    required Map<String, dynamic> conflict,
    bool protectSynced = false,
  }) async {
    final cleanCompanyId = companyId.trim();
    final cleanRequestId = clientRequestId.trim();
    if (cleanCompanyId.isEmpty || cleanRequestId.isEmpty) return;
    final now = DateTime.now().toUtc();
    final encoded = jsonEncode(conflict);

    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_webOfflineSalesKey);
      if (raw == null || raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final nextRows = decoded
          .map((row) {
            if (row is! Map) return row;
            if (protectSynced && row['status'] == 'synced') return row;
            if (row['companyId']?.toString() != cleanCompanyId ||
                row['clientRequestId']?.toString() != cleanRequestId) {
              return row;
            }
            return {
              ...row.cast<String, dynamic>(),
              'status': 'conflict',
              'error': encoded,
              'updatedAt': now.toIso8601String(),
            };
          })
          .toList(growable: false);
      await prefs.setString(_webOfflineSalesKey, jsonEncode(nextRows));
      return;
    }

    final db = await _dbOrNull();
    if (db == null) return;
    await db.transaction((txn) async {
      final changed = await txn.update(
        'offline_sales',
        {
          'status': 'conflict',
          'error': encoded,
          'updated_at': now.millisecondsSinceEpoch,
        },
        where: 'company_id = ? AND client_request_id = ?${protectSynced ? " AND status != 'synced'" : ""}',
        whereArgs: [cleanCompanyId, cleanRequestId],
      );
      if (protectSynced && changed == 0) return;
      await txn.update(
        'offline_inventory_intents',
        {'status': 'conflict', 'updated_at': now.millisecondsSinceEpoch},
        where: 'company_id = ? AND sale_local_id IN '
            '(SELECT local_id FROM offline_sales WHERE company_id = ? AND client_request_id = ?) AND status != ?',
        whereArgs: [cleanCompanyId, cleanCompanyId, cleanRequestId, 'synced'],
      );
    });
  }

  Future<void> recoverStaleSyncingActions({
    required Duration olderThan,
    String? companyId,
    String? userId,
  }) async {
    final cutoff = DateTime.now()
        .toUtc()
        .subtract(olderThan)
        .millisecondsSinceEpoch;

    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_webPendingKey);
      if (raw == null || raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final next = decoded
          .whereType<Map>()
          .map((row) => PendingSyncAction.fromMap(row.cast<String, dynamic>()))
          .map((action) {
            final lastAttemptMs = action.lastAttemptAt?.millisecondsSinceEpoch;
            final matchesCompany =
                companyId == null || action.companyId == companyId;
            final matchesUser = userId == null || action.userId == userId;
            final stale =
                action.status == 'syncing' &&
                matchesCompany &&
                matchesUser &&
                (lastAttemptMs == null || lastAttemptMs <= cutoff);
            return stale
                ? action.copyWith(
                    status: 'pending',
                    clearError: true,
                    clearNextAttemptAt: true,
                    updatedAt: DateTime.now().toUtc(),
                  )
                : action;
          })
          .map((action) => action.toMap())
          .toList(growable: false);
      await prefs.setString(_webPendingKey, jsonEncode(next));
      return;
    }

    final db = await _dbOrNull();
    if (db == null) return;
    final where = <String>[
      'status = ?',
      '(last_attempt_at IS NULL OR last_attempt_at <= ?)',
    ];
    final whereArgs = <Object?>['syncing', cutoff];
    if (companyId != null) {
      where.add('company_id = ?');
      whereArgs.add(companyId);
    }
    if (userId != null) {
      where.add('user_id = ?');
      whereArgs.add(userId);
    }
    await db.update(
      'pending_actions',
      {
        'status': 'pending',
        'error': null,
        'next_attempt_at': null,
        'updated_at': DateTime.now().toUtc().millisecondsSinceEpoch,
      },
      where: where.join(' AND '),
      whereArgs: whereArgs,
    );
  }

  Future<List<Map<String, dynamic>>> listOfflineSales({
    required String companyId,
    String? userId,
    String? status,
    int limit = 100,
  }) async {
    final cleanCompanyId = companyId.trim();
    final cleanUserId = userId?.trim();
    final cleanStatus = status?.trim();
    if (cleanCompanyId.isEmpty) return const [];

    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_webOfflineSalesKey);
      if (raw == null || raw.trim().isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((row) => row.cast<String, dynamic>())
          .where(
            (row) =>
                row['companyId']?.toString() == cleanCompanyId &&
                ((cleanUserId ?? '').isEmpty ||
                    row['userId']?.toString() == cleanUserId) &&
                ((cleanStatus ?? '').isEmpty ||
                    row['status']?.toString() == cleanStatus),
          )
          .take(limit)
          .toList(growable: false);
    }

    final db = await _dbOrNull();
    if (db == null) return const [];
    final where = <String>['company_id = ?'];
    final whereArgs = <Object?>[cleanCompanyId];
    if ((cleanUserId ?? '').isNotEmpty) {
      where.add('user_id = ?');
      whereArgs.add(cleanUserId);
    }
    if ((cleanStatus ?? '').isNotEmpty) {
      where.add('status = ?');
      whereArgs.add(cleanStatus);
    }
    final rows = await db.query(
      'offline_sales',
      where: where.join(' AND '),
      whereArgs: whereArgs,
      orderBy: 'sale_occurred_at DESC',
      limit: limit,
    );
    return rows.map(_offlineSaleRowToMap).toList(growable: false);
  }

  Future<Map<String, dynamic>?> getOfflineSaleAggregate({
    required String companyId,
    required String localSaleId,
  }) async {
    final cleanCompanyId = companyId.trim();
    final cleanLocalSaleId = localSaleId.trim();
    if (cleanCompanyId.isEmpty || cleanLocalSaleId.isEmpty) return null;

    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_webOfflineSalesKey);
      if (raw == null || raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      for (final row in decoded.whereType<Map>()) {
        if (row['companyId']?.toString() == cleanCompanyId &&
            row['localId']?.toString() == cleanLocalSaleId) {
          return row.cast<String, dynamic>();
        }
      }
      return null;
    }

    final db = await _dbOrNull();
    if (db == null) return null;
    final saleRows = await db.query(
      'offline_sales',
      where: 'company_id = ? AND local_id = ?',
      whereArgs: [cleanCompanyId, cleanLocalSaleId],
      limit: 1,
    );
    if (saleRows.isEmpty) return null;
    final items = await db.query(
      'offline_sale_items',
      where: 'company_id = ? AND sale_local_id = ?',
      whereArgs: [cleanCompanyId, cleanLocalSaleId],
      orderBy: 'created_at ASC',
    );
    final payments = await db.query(
      'offline_sale_payments',
      where: 'company_id = ? AND sale_local_id = ?',
      whereArgs: [cleanCompanyId, cleanLocalSaleId],
      orderBy: 'created_at ASC',
    );
    final inventoryIntents = await db.query(
      'offline_inventory_intents',
      where: 'company_id = ? AND sale_local_id = ?',
      whereArgs: [cleanCompanyId, cleanLocalSaleId],
      orderBy: 'created_at ASC',
    );
    return {
      ..._offlineSaleRowToMap(saleRows.single),
      'items': items
          .map((row) => jsonDecode((row['payload'] ?? '{}').toString()))
          .whereType<Map>()
          .map((row) => row.cast<String, dynamic>())
          .toList(growable: false),
      'payments': payments
          .map((row) => jsonDecode((row['payload'] ?? '{}').toString()))
          .whereType<Map>()
          .map((row) => row.cast<String, dynamic>())
          .toList(growable: false),
      'inventoryIntents': inventoryIntents
          .map((row) => jsonDecode((row['payload'] ?? '{}').toString()))
          .whereType<Map>()
          .map((row) => row.cast<String, dynamic>())
          .toList(growable: false),
    };
  }

  Future<void> closeForTesting() async {
    await _database?.close();
    _database = null;
    _opening = null;
    _preferencesFallbackEnabled = false;
  }

  Future<void> putPendingAction(
    PendingSyncAction action, {
    String? cacheKey,
    Map<String, dynamic>? cachePayload,
    bool requireDatabase = false,
  }) async {
    if (requireDatabase && kIsWeb) {
      throw StateError(
        'Esta operación sin internet necesita la aplicación instalada. Abre la aplicación o conéctate a internet para continuar.',
      );
    }
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final items = await listPendingActions(limit: null);
      _assertPendingOwners(items, action);
      final next = [
        for (final item in items)
          if (item.id != action.id) item,
        action,
      ];
      await prefs.setString(
        _webPendingKey,
        jsonEncode(next.map((item) => item.toMap()).toList()),
      );
      return;
    }

    final db = await _dbOrNull();
    if (db == null) {
      if (requireDatabase) {
        throw StateError('No pudimos guardar esta operación en el equipo. No la des por completada; conserva la pantalla y pide ayuda a soporte.');
      }
      final prefs = await SharedPreferences.getInstance();
      final items = await listPendingActions(limit: null);
      _assertPendingOwners(items, action);
      final next = [
        for (final item in items)
          if (item.id != action.id) item,
        action,
      ];
      await prefs.setString(
        _webPendingKey,
        jsonEncode(next.map((item) => item.toMap()).toList()),
      );
      return;
    }

    await db.transaction((tx) async {
      await _assertPendingOwner(tx, action);
      await tx.insert('pending_actions', {
        'id': action.id,
        'type': action.type,
        'scope': action.scope,
        'company_id': action.companyId,
        'user_id': action.userId,
        'terminal_id': action.terminalId,
        'entity_type': action.entityType,
        'entity_id': action.entityId,
        'idempotency_key': action.idempotencyKey,
        'operation_fingerprint': action.operationFingerprint,
        'payload': jsonEncode(action.payload),
        'status': action.status,
        'attempts': action.attempts,
        'error': action.error,
        'next_attempt_at': action.nextAttemptAt?.millisecondsSinceEpoch,
        'last_attempt_at': action.lastAttemptAt?.millisecondsSinceEpoch,
        'permanent': action.permanent ? 1 : 0,
        'created_at': action.createdAt.millisecondsSinceEpoch,
        'updated_at': action.updatedAt.millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (cacheKey != null && cachePayload != null) {
        await tx.insert('cache_entries', {
          'cache_key': cacheKey,
          'payload': jsonEncode(cachePayload),
          'updated_at': DateTime.now().toUtc().millisecondsSinceEpoch,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }

  void _assertPendingOwners(List<PendingSyncAction> items, PendingSyncAction action) {
    for (final existing in items) {
      if (existing.id == action.id && (existing.companyId != action.companyId ||
          existing.userId != action.userId || existing.type != action.type)) {
        throw StateError('El identificador pertenece a otra operación local. No se reemplazó ningún registro; solicita revisión.');
      }
    }
  }

  Future<void> _assertPendingOwner(DatabaseExecutor db, PendingSyncAction action) async {
    final rows = await db.query('pending_actions', columns:['company_id','user_id','type'],
      where:'id = ?',whereArgs:[action.id],limit:1);
    if (rows.isEmpty) return;
    final existing = rows.single;
    if (existing['company_id'] != action.companyId || existing['user_id'] != action.userId ||
        existing['type'] != action.type) {
      throw StateError('El identificador pertenece a otra operación local. No se reemplazó ningún registro; solicita revisión.');
    }
  }

  Future<List<PendingSyncAction>> listPendingActions({
    int? limit = 50,
    String? companyId,
    String? userId,
    bool includeUnscoped = false,
    bool dueOnly = false,
    bool processableOnly = false,
  }) async {
    bool matchesScope(PendingSyncAction action) {
      final actionCompany = action.companyId?.trim();
      final actionUser = action.userId?.trim();
      final companyMatches = companyId == null
          ? true
          : actionCompany == companyId ||
                (includeUnscoped && actionCompany == null);
      final userMatches = userId == null
          ? true
          : actionUser == userId || (includeUnscoped && actionUser == null);
      if (!companyMatches || !userMatches) return false;
      if (processableOnly && !action.isAutomaticallyRetryable) return false;
      if (!dueOnly) return true;
      final next = action.nextAttemptAt;
      return next == null || !next.isAfter(DateTime.now().toUtc());
    }

    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_webPendingKey);
      if (raw == null || raw.trim().isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final actions = decoded
          .whereType<Map>()
          .map((row) => PendingSyncAction.fromMap(row.cast<String, dynamic>()))
          .where(matchesScope)
          .toList(growable: false)
        ..sort(PendingSyncAction.compareOrder);
      return limit == null ? actions : actions.take(limit).toList();
    }

    final db = await _dbOrNull();
    if (db == null) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_webPendingKey);
      if (raw == null || raw.trim().isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final actions = decoded
          .whereType<Map>()
          .map((row) => PendingSyncAction.fromMap(row.cast<String, dynamic>()))
          .where(matchesScope)
          .toList(growable: false)
        ..sort(PendingSyncAction.compareOrder);
      return limit == null ? actions : actions.take(limit).toList();
    }

    final where = <String>[];
    final whereArgs = <Object?>[];
    if (companyId != null) {
      where.add(
        includeUnscoped
            ? '(company_id = ? OR company_id IS NULL)'
            : 'company_id = ?',
      );
      whereArgs.add(companyId);
    }
    if (userId != null) {
      where.add(
        includeUnscoped ? '(user_id = ? OR user_id IS NULL)' : 'user_id = ?',
      );
      whereArgs.add(userId);
    }
    if (dueOnly) {
      where.add('(next_attempt_at IS NULL OR next_attempt_at <= ?)');
      whereArgs.add(DateTime.now().toUtc().millisecondsSinceEpoch);
    }
    if (processableOnly) {
      where.add("COALESCE(permanent, 0) = 0 AND status IN ('pending', 'error')");
    }

    final rows = await db.query(
      'pending_actions',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
      orderBy: 'created_at ASC, id ASC',
      limit: limit,
    );
    return rows
        .map(
          (row) => PendingSyncAction.fromMap({
            'id': row['id'],
            'type': row['type'],
            'scope': row['scope'],
            'companyId': row['company_id'],
            'userId': row['user_id'],
            'terminalId': row['terminal_id'],
            'entityType': row['entity_type'],
            'entityId': row['entity_id'],
            'idempotencyKey': row['idempotency_key'],
            'operationFingerprint': row['operation_fingerprint'],
            'payload': jsonDecode((row['payload'] ?? '{}').toString()),
            'status': row['status'],
            'attempts': row['attempts'],
            'error': row['error'],
            'nextAttemptAt': row['next_attempt_at'],
            'lastAttemptAt': row['last_attempt_at'],
            'permanent': row['permanent'],
            'createdAt': DateTime.fromMillisecondsSinceEpoch(
              (row['created_at'] as num?)?.toInt() ?? 0,
            ).toUtc().toIso8601String(),
            'updatedAt': DateTime.fromMillisecondsSinceEpoch(
              (row['updated_at'] as num?)?.toInt() ?? 0,
            ).toUtc().toIso8601String(),
          }),
        )
        .toList(growable: false);
  }

  Future<void> removePendingAction(String id) async {
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final next = (await listPendingActions(limit: null))
          .where((item) => item.id != id)
          .map((item) => item.toMap())
          .toList(growable: false);
      await prefs.setString(_webPendingKey, jsonEncode(next));
      return;
    }

    final db = await _dbOrNull();
    if (db == null) {
      final prefs = await SharedPreferences.getInstance();
      final next = (await listPendingActions(limit: null))
          .where((item) => item.id != id)
          .map((item) => item.toMap())
          .toList(growable: false);
      await prefs.setString(_webPendingKey, jsonEncode(next));
      return;
    }

    await db.delete('pending_actions', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> updatePendingAction(PendingSyncAction action) async {
    await putPendingAction(action);
  }

  /// A delayed administrative response cannot recreate a resolved/deleted row
  /// or overwrite evidence written by the financial synchronizer.
  Future<bool> updatePendingActionIfUnchanged(
    PendingSyncAction previous,
    PendingSyncAction next,
  ) async {
    if (previous.id != next.id || previous.companyId != next.companyId ||
        previous.userId != next.userId) { return false; }
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_webPendingKey);
      if (raw == null) return false;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return false;
      final matches = <int>[];
      for (var i = 0; i < decoded.length; i++) {
        final value = decoded[i];
        if (value is Map && value['id'] == previous.id) matches.add(i);
      }
      if (matches.length != 1) return false;
      final index = matches.single;
      final current = PendingSyncAction.fromMap(Map<String,dynamic>.from(decoded[index] as Map));
      if (current.companyId != previous.companyId || current.userId != previous.userId ||
          current.status != previous.status || current.updatedAt.millisecondsSinceEpoch != previous.updatedAt.millisecondsSinceEpoch ||
          jsonEncode(current.payload) != jsonEncode(previous.payload)) { return false; }
      // No await between reading/comparing the current preferences snapshot and
      // submitting its update: delayed callbacks in this app cannot revive rows.
      decoded[index] = next.toMap();
      return prefs.setString(_webPendingKey, jsonEncode(decoded));
    }
    final db = await _dbOrNull();
    if (db == null) return false; // Financial recovery requires durable storage.
    return await db.update('pending_actions', {
      'status': next.status,
      'permanent': next.permanent ? 1 : 0,
      'updated_at': next.updatedAt.millisecondsSinceEpoch,
      'payload': jsonEncode(next.payload),
      'error': next.error,
      'next_attempt_at': next.nextAttemptAt?.millisecondsSinceEpoch,
      'last_attempt_at': next.lastAttemptAt?.millisecondsSinceEpoch,
    }, where: 'id = ? AND company_id = ? AND user_id = ? AND status = ? '
        'AND updated_at = ? AND payload = ?', whereArgs: [
      previous.id, previous.companyId, previous.userId, previous.status,
      previous.updatedAt.millisecondsSinceEpoch, jsonEncode(previous.payload),
    ]) == 1;
  }

  /// Reviewed rows remain durable evidence, but no longer represent estimated
  /// pending money in local sale lists or cash summaries.
  Future<Set<String>> reviewedFinancialOperationIds({
    required String companyId,
    String? userId,
    required String type,
    bool onlyNotPerformed = false,
  }) async {
    final actions = await listPendingActions(companyId: companyId, userId: userId, limit: null);
    return {
      for (final action in actions)
        if (action.type == type && action.status == 'review_resolved' &&
            (!onlyNotPerformed || action.payload['recoveryReviewStatus'] == 'RESOLVED_NOT_PERFORMED' ||
                isClosedUnregisteredAttempt(action)))
          (action.idempotencyKey ?? action.payload['clientRequestId'] ?? action.payload['operationId'] ?? action.id).toString(),
    };
  }

  /// Administrative withdrawal of a permanently rejected declaration only.
  /// Keep the entire original operation; never cancel uncertain/in-flight work.
  Future<void> archiveFailedDeclaration({required String id, required String companyId,
    required String userId, required String actorRole, required String note}) async {
    if (actorRole != 'ADMIN' || note.trim().length < 10 || note.length > 500) {
      throw StateError('Se requiere administrador y un motivo válido.');
    }
    PendingSyncAction archive(PendingSyncAction action) {
      if (action.companyId != companyId || action.userId != userId ||
          action.type != 'sales.declaration' || action.status != 'failed' || !action.permanent) {
        throw StateError('La declaración cambió o no es un rechazo definitivo. Se conserva pendiente.');
      }
      return action.copyWith(status: 'review_resolved', permanent: true, payload: {
        ...action.payload, 'administrativeWithdrawal': {
          'kind': 'REJECTED_DECLARATION_WITHDRAWN', 'actorUserId': userId, 'actorRole': actorRole,
          'note': note.trim(), 'recordedAt': DateTime.now().toUtc().toIso8601String(),
        },
      });
    }
    if (kIsWeb) {
      final rows = await listPendingActions(companyId: companyId, userId: userId, limit: null);
      final current = rows.singleWhere((a) => a.id == id);
      await updatePendingAction(archive(current));
      return;
    }
    final db = await _dbOrNull();
    if (db == null) throw StateError('No se pudo conservar la evidencia. No se retiró la declaración.');
    await db.transaction((tx) async {
      final rows = await tx.query('pending_actions', where: 'id = ? AND company_id = ? AND user_id = ?',
        whereArgs: [id, companyId, userId]);
      if (rows.length != 1) throw StateError('No se encontró la declaración original en esta cuenta.');
      final row = rows.single;
      final action = PendingSyncAction(id: id, type: row['type'] as String, scope: row['scope'] as String,
        companyId: companyId, userId: userId, payload: Map<String,dynamic>.from(jsonDecode(row['payload'] as String) as Map),
        status: row['status'] as String, permanent: row['permanent'] == 1, attempts: row['attempts'] as int,
        createdAt: DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int, isUtc: true),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(row['updated_at'] as int, isUtc: true));
      final updated = archive(action);
      await tx.update('pending_actions', {'status': updated.status, 'payload': jsonEncode(updated.payload)},
        where: 'id = ? AND company_id = ? AND user_id = ?', whereArgs: [id, companyId, userId]);
    });
  }

  Future<Map<String, int>> pendingActionStats({
    String? companyId,
    String? userId,
    bool includeUnscoped = false,
  }) async {
    final actions = await listPendingActions(
      limit: null,
      companyId: companyId,
      userId: userId,
      includeUnscoped: includeUnscoped,
    );
    var pending = 0;
    var syncing = 0;
    var error = 0;
    var conflict = 0;
    var blocked = 0;

    for (final action in actions) {
      switch (action.status) {
        case 'review_resolved':
          break;
        case 'syncing':
          syncing++;
          break;
        case 'conflict':
        case 'requires_action':
          conflict++;
          break;
        case 'failed':
        case 'auth_blocked':
        case 'obsolete':
        case 'tenant_mismatch':
          blocked++;
          break;
        case 'error':
          if (action.permanent) {
            blocked++;
          } else {
            error++;
          }
          break;
        default:
          pending++;
          break;
      }
    }

    TraceLog.log(
      'offline_store',
      'pending stats pending=$pending syncing=$syncing error=$error conflict=$conflict',
    );
    return {
      'pending': pending,
      'syncing': syncing,
      'error': error,
      'conflict': conflict,
      'blocked': blocked,
    };
  }

  Map<String, dynamic> _offlineSaleRowToMap(Map<String, Object?> row) {
    return {
      'localId': row['local_id']?.toString(),
      'companyId': row['company_id']?.toString(),
      'userId': row['user_id']?.toString(),
      'serverId': row['server_id']?.toString(),
      'clientRequestId': row['client_request_id']?.toString(),
      'status': row['status']?.toString(),
      'payload': jsonDecode((row['payload'] ?? '{}').toString()),
      'totalSold': _asDouble(row['total_sold']),
      'saleOccurredAt': DateTime.fromMillisecondsSinceEpoch(
        (row['sale_occurred_at'] as num?)?.toInt() ?? 0,
      ).toUtc().toIso8601String(),
      'syncedAt': (row['synced_at'] as num?) == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              (row['synced_at'] as num).toInt(),
            ).toUtc().toIso8601String(),
      'error': row['error']?.toString(),
      'createdAt': DateTime.fromMillisecondsSinceEpoch(
        (row['created_at'] as num?)?.toInt() ?? 0,
      ).toUtc().toIso8601String(),
      'updatedAt': DateTime.fromMillisecondsSinceEpoch(
        (row['updated_at'] as num?)?.toInt() ?? 0,
      ).toUtc().toIso8601String(),
    };
  }

  double _asDouble(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? 0;
  }

  bool _asBool(dynamic value, {required bool fallback}) {
    if (value == null) return fallback;
    if (value is bool) return value;
    if (value is num) return value != 0;
    final text = value.toString().trim().toLowerCase();
    if (text.isEmpty) return fallback;
    return text == 'true' || text == '1' || text == 'yes' || text == 'si';
  }
}
