import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

/// Valor de la columna `users.password` cuando la contraseña la gestiona Supabase Auth.
const String authManagedPassword = 'SUPABASE_AUTH';

/// Archivo compartido de versiones anteriores. Pertenece a la primera cuenta que lo
/// reclama y es también el que se usa mientras no hay sesión.
const String _legacyDbFile = 'stockealo_v2.db';
/// Supabase Auth id de la cuenta dueña de [_legacyDbFile]
const String _ownerAuthIdKey = 'db_owner_auth_id';
/// Correo de quien tenía la sesión abierta al actualizar a v3, para que reclame su archivo
const String _ownerEmailKey = 'db_owner_email';

class AppDatabase {
  static const int _schemaVersion = 43;

  static final AppDatabase instance = AppDatabase._init();
  static Database? _database;
  static String _openFile = _legacyDbFile;

  AppDatabase._init();

  Future<Database> get database async {
    // Puede quedar cerrada por fuera (deleteDatabase, restaurar un respaldo): se reabre
    final db = _database;
    if (db != null && db.isOpen) return db;
    _database = await _initDB(_openFile);
    return _database!;
  }

  /// Aísla los datos locales por cuenta: cada una usa su propio archivo SQLite, así
  /// una cuenta no ve en el dispositivo los negocios de otra y nada se borra al salir.
  /// [authUserId] null vuelve al archivo compartido (sin sesión).
  Future<void> useAccount(String? authUserId, [String? email]) async {
    final file = authUserId == null ? _legacyDbFile : await _fileForAccount(authUserId, email);
    if (file == _openFile && _database?.isOpen == true) return;

    final previous = _database;
    _database = null;
    _openFile = file;
    await previous?.close();
  }

  Future<String> _fileForAccount(String authUserId, String? email) async {
    // openDatabase devuelve la misma instancia si el archivo compartido ya está abierto
    final legacy = await _initDB(_legacyDbFile);
    try {
      final owner = await _readSetting(legacy, _ownerAuthIdKey);
      if (owner != null) return owner == authUserId ? _legacyDbFile : _accountFile(authUserId);

      final ownerEmail = await _readSetting(legacy, _ownerEmailKey);
      final cleanEmail = email?.trim().toLowerCase();
      if (ownerEmail != null && ownerEmail != cleanEmail) return _accountFile(authUserId);

      await legacy.insert(
        'app_settings',
        {'key': _ownerAuthIdKey, 'value': authUserId},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return _legacyDbFile;
    } finally {
      if (!identical(legacy, _database)) await legacy.close();
    }
  }

  /// Ajustes de ESTE equipo (el color y el modo oscuro): van al archivo compartido, que es
  /// el que se lee al abrir la app. En el archivo de una segunda cuenta se perdían al
  /// volver a abrir (0.18.26).
  Future<void> saveDeviceSettings(Map<String, String> values) async {
    await database;
    final shared = _openFile == _legacyDbFile ? _database! : await _initDB(_legacyDbFile);
    try {
      final batch = shared.batch();
      values.forEach((key, value) {
        batch.insert('app_settings', {'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);
      });
      await batch.commit(noResult: true);
    } finally {
      if (!identical(shared, _database)) await shared.close();
    }
  }

  /// Lee un ajuste de ESTE equipo ([saveDeviceSettings]), sin importar la cuenta abierta
  Future<String?> deviceSetting(String key) async {
    await database;
    final shared = _openFile == _legacyDbFile ? _database! : await _initDB(_legacyDbFile);
    try {
      return await _readSetting(shared, key);
    } finally {
      if (!identical(shared, _database)) await shared.close();
    }
  }

  static String _accountFile(String authUserId) => 'stockealo_$authUserId.db';

  /// Archivo SQLite de la cuenta en uso (las copias automáticas se guardan por archivo)
  String get openFile => _openFile;

  static Future<String?> _readSetting(Database db, String key) async {
    final res = await db.query('app_settings', where: 'key = ?', whereArgs: [key], limit: 1);
    return res.isNotEmpty ? res.first['value'] as String? : null;
  }

  Future<Database> _initDB(String filePath) async {
    if (kIsWeb) {
      databaseFactory = databaseFactoryFfiWeb;
    } else if (defaultTargetPlatform == TargetPlatform.windows || defaultTargetPlatform == TargetPlatform.linux) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }

    final dbPath = await getDatabasesPath();
    final path = p.join(dbPath, filePath);

    return await openDatabase(
      path,
      version: _schemaVersion,
      onCreate: _createDB,
      onUpgrade: _upgradeDB,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
    );
  }

  Future<void> _upgradeDB(Database db, int oldVersion, int newVersion) =>
      upgradeSchema(db, oldVersion, newVersion);

  static const String _createPendingSync = '''
    CREATE TABLE IF NOT EXISTS pending_sync (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      operation TEXT NOT NULL,
      payload TEXT NOT NULL,
      attempts INTEGER NOT NULL DEFAULT 0,
      last_error TEXT,
      created_at TEXT NOT NULL
    )
  ''';

  static const String _createCashSessions = '''
    CREATE TABLE IF NOT EXISTS cash_sessions (
      id TEXT PRIMARY KEY,
      business_id TEXT NOT NULL,
      opened_by TEXT NOT NULL,
      opened_at TEXT NOT NULL,
      opening_amount REAL NOT NULL,
      closed_at TEXT,
      expected_amount REAL,
      counted_amount REAL,
      notes TEXT,
      closed_by TEXT,
      summary TEXT,
      updated_at TEXT,
      FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
    )
  ''';

  /// Entradas y salidas de efectivo a mano durante un turno de caja (0.12.0)
  static const String _createCashMovements = '''
    CREATE TABLE IF NOT EXISTS cash_movements (
      id TEXT PRIMARY KEY,
      business_id TEXT NOT NULL,
      session_id TEXT NOT NULL,
      kind TEXT NOT NULL,
      reason TEXT NOT NULL,
      amount REAL NOT NULL,
      note TEXT,
      created_by TEXT,
      date TEXT NOT NULL,
      FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
    )
  ''';

  /// Registro de actividad del equipo; se sube a la nube (business_activity) con la cola
  static const String _createActivityLog = '''
    CREATE TABLE IF NOT EXISTS activity_log (
      id TEXT PRIMARY KEY,
      business_id TEXT NOT NULL,
      actor_email TEXT NOT NULL,
      actor_name TEXT,
      action TEXT NOT NULL,
      summary TEXT NOT NULL,
      data TEXT,
      created_at TEXT NOT NULL,
      FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
    )
  ''';

  static const String _createActivityIndex =
      'CREATE INDEX IF NOT EXISTS activity_log_business_created ON activity_log (business_id, created_at)';

  /// Proveedores del negocio (opcional: quien no los usa no ve nada)
  static const String _createSuppliers = '''
    CREATE TABLE IF NOT EXISTS suppliers (
      id TEXT PRIMARY KEY,
      business_id TEXT NOT NULL,
      name TEXT NOT NULL,
      contact_name TEXT,
      phone TEXT,
      email TEXT,
      tax_id TEXT,
      visit_day TEXT,
      delivery_days INTEGER,
      min_order REAL,
      payment_terms TEXT NOT NULL DEFAULT 'CONTADO',
      credit_days INTEGER,
      notes TEXT,
      is_active INTEGER NOT NULL DEFAULT 1,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
    )
  ''';

  /// Entradas de mercancía; los renglones van en `items` (JSON)
  static const String _createPurchases = '''
    CREATE TABLE IF NOT EXISTS purchases (
      id TEXT PRIMARY KEY,
      business_id TEXT NOT NULL,
      supplier_id TEXT,
      supplier_name TEXT,
      invoice_number TEXT,
      date TEXT NOT NULL,
      items TEXT NOT NULL,
      total REAL NOT NULL DEFAULT 0,
      payment_terms TEXT NOT NULL DEFAULT 'CONTADO',
      due_date TEXT,
      is_paid INTEGER NOT NULL DEFAULT 1,
      payments TEXT,
      photo_path TEXT,
      order_id TEXT,
      notes TEXT,
      created_by TEXT,
      created_at TEXT NOT NULL,
      FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
    )
  ''';

  /// Pedidos enviados a proveedores; se comparan con lo que llega
  static const String _createSupplierOrders = '''
    CREATE TABLE IF NOT EXISTS supplier_orders (
      id TEXT PRIMARY KEY,
      business_id TEXT NOT NULL,
      supplier_id TEXT,
      supplier_name TEXT,
      items TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'ENVIADO',
      created_by TEXT,
      created_at TEXT NOT NULL,
      received_at TEXT,
      FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
    )
  ''';

  /// Servicios que ofrece el negocio (lavado, corte...): precio, duración y comisión
  static const String _createServices = '''
    CREATE TABLE IF NOT EXISTS services (
      id TEXT PRIMARY KEY,
      business_id TEXT NOT NULL,
      name TEXT NOT NULL,
      price REAL NOT NULL DEFAULT 0,
      duration_min INTEGER,
      commission_pct REAL NOT NULL DEFAULT 0,
      is_active INTEGER NOT NULL DEFAULT 1,
      sort_order INTEGER NOT NULL DEFAULT 0,
      prices TEXT,
      staff_ids TEXT,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
    )
  ''';

  /// Empleados: personas que hacen los servicios (no necesitan cuenta en la app)
  static const String _createStaff = '''
    CREATE TABLE IF NOT EXISTS staff (
      id TEXT PRIMARY KEY,
      business_id TEXT NOT NULL,
      name TEXT NOT NULL,
      phone TEXT,
      document TEXT,
      commission_pct REAL,
      is_active INTEGER NOT NULL DEFAULT 1,
      member_email TEXT,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
    )
  ''';

  /// Tablero de órdenes (motos en el lavadero, clientes en la barbería...)
  static const String _createWorkOrders = '''
    CREATE TABLE IF NOT EXISTS work_orders (
      id TEXT PRIMARY KEY,
      business_id TEXT NOT NULL,
      number TEXT NOT NULL,
      plate TEXT,
      vehicle TEXT,
      vehicle_kind TEXT,
      customer_name TEXT,
      customer_phone TEXT,
      status TEXT NOT NULL DEFAULT 'ESPERA',
      lines TEXT NOT NULL,
      notes TEXT,
      status_times TEXT,
      total REAL NOT NULL DEFAULT 0,
      discount REAL NOT NULL DEFAULT 0,
      tip REAL NOT NULL DEFAULT 0,
      payment_method TEXT,
      sale_ids TEXT,
      created_by TEXT,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
    )
  ''';

  /// Asistencia del día de cada empleado: llegó o no vino, salida y pausas (0.12.0)
  static const String _createStaffAttendance = '''
    CREATE TABLE IF NOT EXISTS staff_attendance (
      id TEXT PRIMARY KEY,
      business_id TEXT NOT NULL,
      staff_id TEXT NOT NULL,
      day TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'LLEGO',
      arrived_at TEXT,
      left_at TEXT,
      pauses TEXT,
      updated_at TEXT NOT NULL,
      UNIQUE (business_id, staff_id, day),
      FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
    )
  ''';

  /// Comisiones por servicio cobrado, propinas y ajustes (0.12.0)
  static const String _createCommissions = '''
    CREATE TABLE IF NOT EXISTS commissions (
      id TEXT PRIMARY KEY,
      business_id TEXT NOT NULL,
      staff_id TEXT NOT NULL,
      work_order_id TEXT,
      sale_id TEXT,
      kind TEXT NOT NULL DEFAULT 'SERVICIO',
      label TEXT NOT NULL,
      base REAL NOT NULL DEFAULT 0,
      pct REAL NOT NULL DEFAULT 0,
      amount REAL NOT NULL DEFAULT 0,
      date TEXT NOT NULL,
      payout_id TEXT,
      updated_at TEXT NOT NULL,
      FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
    )
  ''';

  /// Liquidaciones: lo que se le pagó a cada persona (0.12.0)
  static const String _createStaffPayouts = '''
    CREATE TABLE IF NOT EXISTS staff_payouts (
      id TEXT PRIMARY KEY,
      business_id TEXT NOT NULL,
      staff_id TEXT NOT NULL,
      from_date TEXT NOT NULL,
      to_date TEXT NOT NULL,
      commissions REAL NOT NULL DEFAULT 0,
      tips REAL NOT NULL DEFAULT 0,
      total REAL NOT NULL DEFAULT 0,
      paid_at TEXT NOT NULL,
      paid_by TEXT,
      FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
    )
  ''';

  static const String _createAppSettings = '''
    CREATE TABLE IF NOT EXISTS app_settings (
      key TEXT PRIMARY KEY,
      value TEXT
    )
  ''';

  /// Agrega una columna solo si falta (SQLite no tiene ADD COLUMN IF NOT EXISTS)
  static Future<void> _addColumnIfMissing(Database db, String table, String column, String definition) async {
    final columns = await db.rawQuery('PRAGMA table_info($table)');
    // Tabla inexistente (base muy antigua o parcial): no hay nada que completar
    if (columns.isEmpty || columns.any((c) => c['name'] == column)) return;
    await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
  }

  @visibleForTesting
  static Future<void> upgradeSchema(Database db, int oldVersion, int newVersion) async {
    // Bases muy antiguas no tenían app_settings y algunos pasos la usan
    await db.execute(_createAppSettings);

    if (oldVersion < 2) {
      try {
        await db.execute('ALTER TABLE users ADD COLUMN name TEXT');
      } catch (_) {}
      try {
        await db.execute('ALTER TABLE users ADD COLUMN phone TEXT');
      } catch (_) {}
      try {
        await db.execute('ALTER TABLE users ADD COLUMN avatar_path TEXT');
      } catch (_) {}

      await db.execute('''
        CREATE TABLE IF NOT EXISTS business_members (
          id TEXT PRIMARY KEY,
          business_id TEXT NOT NULL,
          user_id TEXT,
          email TEXT NOT NULL,
          name TEXT,
          role TEXT NOT NULL DEFAULT 'CASHIER',
          status TEXT NOT NULL DEFAULT 'ACTIVE',
          created_at TEXT NOT NULL,
          FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
        )
      ''');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_members_biz ON business_members(business_id)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_members_email ON business_members(email)');
    }
    if (oldVersion < 3) {
      // Las credenciales pasan a Supabase Auth: se eliminan los hashes guardados en el dispositivo.
      // La columna se conserva (NOT NULL) con un marcador para no reconstruir la tabla.
      await db.update('users', {'password': authManagedPassword});
      try {
        // Antes de olvidar la sesión, recordar de quién es este archivo (ver useAccount)
        final active = await db.rawQuery('''
          SELECT u.email FROM app_settings s JOIN users u ON u.id = s.value
          WHERE s.key = 'active_user_id'
        ''');
        final email = (active.isNotEmpty ? active.first['email'] as String? : null)?.trim().toLowerCase();
        if (email != null && email.isNotEmpty) {
          await db.insert(
            'app_settings',
            {'key': _ownerEmailKey, 'value': email},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        await db.delete('app_settings', where: 'key = ?', whereArgs: ['active_user_id']);
      } catch (_) {}
    }
    if (oldVersion < 4 && newVersion >= 4) {
      // Columnas y tablas que antes se agregaban en cada apertura (onOpen) ocultando errores
      await _addColumnIfMissing(db, 'businesses', 'is_deleted', 'INTEGER NOT NULL DEFAULT 0');
      await _addColumnIfMissing(db, 'businesses', 'deleted_at', 'TEXT');
      await _addColumnIfMissing(db, 'businesses', 'description', 'TEXT');
      await _addColumnIfMissing(db, 'business_members', 'name', 'TEXT');
      await _addColumnIfMissing(db, 'products', 'has_variants', 'INTEGER DEFAULT 0');
      for (final column in ['product_photo_path', 'seller_name', 'invoice_number', 'variant_id', 'variant_name']) {
        await _addColumnIfMissing(db, 'sales', column, 'TEXT');
      }
      await _addColumnIfMissing(db, 'sales', 'discount_amount', 'REAL DEFAULT 0.0');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS product_variants (
          id TEXT PRIMARY KEY,
          business_id TEXT NOT NULL,
          product_id TEXT NOT NULL,
          attribute_name TEXT NOT NULL DEFAULT 'Talla',
          attribute_value TEXT NOT NULL,
          sku_or_barcode TEXT,
          stock INTEGER NOT NULL DEFAULT 0,
          additional_price REAL DEFAULT 0.0,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          is_synced INTEGER DEFAULT 0,
          FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE
        )
      ''');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_variants_product ON product_variants(product_id)');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_variants_barcode ON product_variants(sku_or_barcode)');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS quotations (
          id TEXT PRIMARY KEY,
          business_id TEXT NOT NULL,
          quotation_number TEXT NOT NULL,
          customer_name TEXT,
          customer_phone TEXT,
          total_amount REAL NOT NULL,
          discount_amount REAL NOT NULL DEFAULT 0.0,
          notes TEXT,
          status TEXT NOT NULL DEFAULT 'PENDIENTE',
          valid_until TEXT,
          created_at TEXT NOT NULL,
          seller_name TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS quotation_items (
          id TEXT PRIMARY KEY,
          quotation_id TEXT NOT NULL,
          product_id TEXT NOT NULL,
          product_name TEXT NOT NULL,
          quantity INTEGER NOT NULL,
          unit_price REAL NOT NULL,
          subtotal REAL NOT NULL,
          variant_id TEXT,
          variant_name TEXT
        )
      ''');
      await _addColumnIfMissing(db, 'quotation_items', 'variant_id', 'TEXT');
      await _addColumnIfMissing(db, 'quotation_items', 'variant_name', 'TEXT');
    }
    if (oldVersion < 5 && newVersion >= 5) {
      // Cola de escrituras pendientes hacia la nube (ver SyncQueue)
      await db.execute(_createPendingSync);
    }
    if (oldVersion < 6 && newVersion >= 6) {
      // Arqueo de caja (turnos con base inicial y conteo al cierre)
      await db.execute(_createCashSessions);
    }
    if (oldVersion < 7 && newVersion >= 7) {
      // Identidad del negocio: país, ícono, color, logo y arqueo de caja opcional
      await _addColumnIfMissing(db, 'businesses', 'country', "TEXT NOT NULL DEFAULT 'CO'");
      await _addColumnIfMissing(db, 'businesses', 'icon', 'TEXT');
      await _addColumnIfMissing(db, 'businesses', 'color', 'TEXT');
      await _addColumnIfMissing(db, 'businesses', 'logo_url', 'TEXT');
      await _addColumnIfMissing(db, 'businesses', 'cash_register_enabled', 'INTEGER NOT NULL DEFAULT 0');
      // País según la moneda que ya tenía (igual que la migración de la nube)
      await db.execute('''
        UPDATE businesses SET country = CASE currency
          WHEN 'MXN' THEN 'MX' WHEN 'PEN' THEN 'PE' WHEN 'ARS' THEN 'AR'
          WHEN 'CLP' THEN 'CL' WHEN 'EUR' THEN 'ES' WHEN 'USD' THEN 'US'
          ELSE 'CO' END
      ''');
      // Quien ya usó el arqueo lo conserva; para los demás queda apagado
      await db.execute('''
        UPDATE businesses SET cash_register_enabled = 1
        WHERE id IN (SELECT DISTINCT business_id FROM cash_sessions)
      ''');
      // La nube no sabe de esas cajas (son locales): se encola subir esos negocios,
      // así la siguiente descarga no vuelve a apagar el arqueo
      await db.execute(_createPendingSync);
      final withCash = await db.query('businesses', where: 'cash_register_enabled = 1');
      for (final row in withCash) {
        await db.insert('pending_sync', {
          'operation': 'upsert_business',
          'payload': jsonEncode({...row, '_edited_at': DateTime.now().toUtc().toIso8601String()}),
          'attempts': 0,
          'created_at': DateTime.now().toIso8601String(),
        });
      }
    }
    if (oldVersion < 8 && newVersion >= 8) {
      // Registro de actividad del equipo
      await db.execute(_createActivityLog);
      await db.execute(_createActivityIndex);
    }
    if (oldVersion < 9 && newVersion >= 9) {
      // Variantes con dos datos (Talla + Color) y muestra de color
      for (final column in ['attribute2_name', 'attribute2_value', 'color_hex', 'color_hex2']) {
        await _addColumnIfMissing(db, 'product_variants', column, 'TEXT');
      }
      await repairVariantFlags(db);
    }
    if (oldVersion < 10 && newVersion >= 10) {
      // Proveedores y entradas de mercancía
      await db.execute(_createSuppliers);
      await db.execute(_createPurchases);
      await _addColumnIfMissing(db, 'products', 'supplier_id', 'TEXT');
      await _addColumnIfMissing(db, 'purchases', 'payments', 'TEXT');
      await _addColumnIfMissing(db, 'purchases', 'photo_path', 'TEXT');
      await _addColumnIfMissing(db, 'purchases', 'order_id', 'TEXT');
      await db.execute(_createSupplierOrders);
    }
    if (oldVersion < 11 && newVersion >= 11) {
      // Negocios de servicios: lavaderos, barberías, talleres
      await _addColumnIfMissing(db, 'businesses', 'services_enabled', 'INTEGER NOT NULL DEFAULT 0');
      await _addColumnIfMissing(db, 'businesses', 'service_type', 'TEXT');
      for (final column in ['service_id', 'work_order_id', 'staff_ids']) {
        await _addColumnIfMissing(db, 'sales', column, 'TEXT');
      }
      await db.execute(_createServices);
      await db.execute(_createStaff);
      await db.execute(_createWorkOrders);
    }
    if (oldVersion < 12 && newVersion >= 12) {
      // Módulo Servicios (0.12.0): precio por tipo de vehículo, quién hace cada
      // servicio, tipo de vehículo de cada trabajo y asistencia del día
      await _addColumnIfMissing(db, 'services', 'prices', 'TEXT');
      await _addColumnIfMissing(db, 'businesses', 'service_messages', 'TEXT');
      await _addColumnIfMissing(db, 'services', 'staff_ids', 'TEXT');
      await _addColumnIfMissing(db, 'work_orders', 'vehicle_kind', 'TEXT');
      await db.execute(_createStaffAttendance);
      await db.execute(_createCommissions);
      await db.execute(_createStaffPayouts);
      // Arqueo de caja mejorado: quién cerró, resumen del cierre y movimientos
      await db.execute(_createCashSessions);
      await _addColumnIfMissing(db, 'cash_sessions', 'closed_by', 'TEXT');
      await _addColumnIfMissing(db, 'cash_sessions', 'summary', 'TEXT');
      await _addColumnIfMissing(db, 'cash_sessions', 'updated_at', 'TEXT');
      await db.execute(_createCashMovements);
      // Quien ya usaba la app ve una vez «Dónde quedó cada cosa» (las instalaciones nuevas no)
      await db.execute("INSERT OR REPLACE INTO app_settings (key, value) VALUES ('where_moved_pending', '1')");
    }
    if (oldVersion < 13 && newVersion >= 13) await salesV13(db);
    if (oldVersion < 14 && newVersion >= 14) await schedulesV14(db);
    if (oldVersion < 15 && newVersion >= 15) await promotionsV15(db);
    if (oldVersion < 16 && newVersion >= 16) await ordersSeenV16(db);
    if (oldVersion < 17 && newVersion >= 17) await servicesV17(db);
    if (oldVersion < 18 && newVersion >= 18) await appointmentsV18(db);
    if (oldVersion < 19 && newVersion >= 19) await workOrdersV19(db);
    if (oldVersion < 20 && newVersion >= 20) await chairRentV20(db);
    if (oldVersion < 21 && newVersion >= 21) await variantPhotosV21(db);
    if (oldVersion < 22 && newVersion >= 22) await rolesV22(db);
    if (oldVersion < 23 && newVersion >= 23) await roleLimitsV23(db);
    if (oldVersion < 24 && newVersion >= 24) await accessScheduleV24(db);
    if (oldVersion < 25 && newVersion >= 25) await ticketInfoV25(db);
    if (oldVersion < 26 && newVersion >= 26) await salesReturnsV26(db);
    if (oldVersion < 27 && newVersion >= 27) await salesGoalsV27(db);
    if (oldVersion < 28 && newVersion >= 28) await productBrandV28(db);
    if (oldVersion < 29 && newVersion >= 29) await productLotsV29(db);
    if (oldVersion < 30 && newVersion >= 30) await businessTimeZoneV30(db);
    if (oldVersion < 31 && newVersion >= 31) await categoryIconsV31(db);
    if (oldVersion < 32 && newVersion >= 32) await priceTiersV32(db);
    if (oldVersion < 33 && newVersion >= 33) await branchesV33(db);
    if (oldVersion < 34 && newVersion >= 34) await variantOrderV34(db);
    if (oldVersion < 35 && newVersion >= 35) await saleLineDiscountV35(db);
    if (oldVersion < 36 && newVersion >= 36) await transferAlertsBranchesV36(db);
    if (oldVersion < 37 && newVersion >= 37) await servicesBranchesV37(db);
    if (oldVersion < 38 && newVersion >= 38) await cashCloseDaysV38(db);
    if (oldVersion < 39 && newVersion >= 39) await deliveriesV39(db);
    if (oldVersion < 40 && newVersion >= 40) await heldOrdersV40(db);
    if (oldVersion < 41 && newVersion >= 41) await payoutMethodV41(db);
    if (oldVersion < 42 && newVersion >= 42) await packsSuppliesAlertsV42(db);
    if (oldVersion < 43 && newVersion >= 43) await supplyCostV43(db);
  }

  /// 0.18.37: un insumo abierto guarda lo que costaba ese día
  static Future<void> supplyCostV43(Database db) => _addColumnIfMissing(db, 'stock_movements', 'unit_cost', 'REAL');

  /// 0.18.37: paquetes, insumos y el interruptor general de avisos de stock
  static Future<void> packsSuppliesAlertsV42(Database db) async {
    await _addColumnIfMissing(db, 'products', 'pack_units', 'INTEGER');
    await _addColumnIfMissing(db, 'products', 'pack_price', 'REAL');
    await _addColumnIfMissing(db, 'products', 'pack_code', 'TEXT');
    await _addColumnIfMissing(db, 'products', 'alert_in_packs', 'INTEGER NOT NULL DEFAULT 0');
    await _addColumnIfMissing(db, 'products', 'is_supply', 'INTEGER NOT NULL DEFAULT 0');
    await _addColumnIfMissing(db, 'sales', 'pack_units', 'INTEGER');
    await _addColumnIfMissing(db, 'quotation_items', 'pack_units', 'INTEGER');
    await _addColumnIfMissing(db, 'businesses', 'stock_alerts', 'INTEGER NOT NULL DEFAULT 1');
  }

  /// 0.18.35: con qué se le pagó a cada empleado y cuánto salió por ese medio
  static Future<void> payoutMethodV41(Database db) async {
    await _addColumnIfMissing(db, 'staff_payouts', 'payment_method', 'TEXT');
    await _addColumnIfMissing(db, 'staff_payouts', 'paid_amount', 'REAL');
  }

  /// 0.18.27: el pedido de la tienda que tiene apartado otro equipo (su marca, quién y
  /// desde cuándo) y cuándo llegó a este
  static Future<void> heldOrdersV40(Database db) async {
    for (final column in ['held_mark', 'held_by', 'held_at', 'arrived_at']) {
      await _addColumnIfMissing(db, 'quotations', column, 'TEXT');
    }
  }

  /// 0.18.22, domicilios: cómo se entrega el pedido de la tienda, el costo del domicilio
  /// (del domiciliario, no suma en ventas) y cuándo se cobró un «Paga al recibir»
  static Future<void> deliveriesV39(Database db) async {
    await _addColumnIfMissing(db, 'quotations', 'delivery_method', 'TEXT');
    await _addColumnIfMissing(db, 'quotations', 'delivery_address', 'TEXT');
    await _addColumnIfMissing(db, 'quotations', 'delivery_fee', 'REAL');
    await _addColumnIfMissing(db, 'sales', 'delivery_fee', 'REAL NOT NULL DEFAULT 0');
    await _addColumnIfMissing(db, 'sales', 'paid_at', 'TEXT');
  }

  /// 0.18.16: cada cuántos días cierra la caja el negocio (1 = cada día, 7 = cada semana)
  static Future<void> cashCloseDaysV38(Database db) async {
    await _addColumnIfMissing(db, 'businesses', 'cash_close_days', 'INTEGER NOT NULL DEFAULT 1');
  }

  /// 0.18.13 (docs/plan-0.18.13.md): Servicios por sede. branch_id vacío = Principal en
  /// trabajos, asistencia, comisiones, liquidaciones, citas y personas de Servicios; y en
  /// los precios por sede, el precio por tipo de vehículo y «no se ofrece en esta sede».
  static Future<void> servicesBranchesV37(Database db) async {
    for (final table in ['work_orders', 'staff_attendance', 'commissions', 'staff_payouts', 'appointments', 'staff']) {
      await _addColumnIfMissing(db, table, 'branch_id', 'TEXT');
    }
    await _addColumnIfMissing(db, 'branch_prices', 'prices', 'TEXT');
    await _addColumnIfMissing(db, 'branch_prices', 'is_offered', 'INTEGER NOT NULL DEFAULT 1');
  }

  /// 0.18.12 (docs/plan-0.18.12.md):
  /// - banco y referencia de la transferencia en ventas y abonos;
  /// - interruptor «Avisar cuando quede poco» en productos y categorías;
  /// - fiados por sede: sede del abono y lo que se debe en cada sede extra
  ///   (customers.debt_balance sigue siendo el total; la Principal = total − extras);
  /// - precios por sede: precio propio de una sede extra (la Principal usa el de hoy).
  static Future<void> transferAlertsBranchesV36(Database db) async {
    for (final table in ['sales', 'customer_payments']) {
      await _addColumnIfMissing(db, table, 'transfer_bank', 'TEXT');
      await _addColumnIfMissing(db, table, 'transfer_ref', 'TEXT');
    }
    await _addColumnIfMissing(db, 'products', 'stock_alert', 'INTEGER NOT NULL DEFAULT 1');
    await _addColumnIfMissing(db, 'categories', 'stock_alert', 'INTEGER NOT NULL DEFAULT 1');
    await _addColumnIfMissing(db, 'customer_payments', 'branch_id', 'TEXT');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS customer_branch_debts (
        customer_id TEXT NOT NULL,
        branch_id TEXT NOT NULL,
        business_id TEXT NOT NULL,
        balance REAL NOT NULL DEFAULT 0,
        updated_at TEXT,
        PRIMARY KEY (customer_id, branch_id)
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_customer_branch_debts_biz ON customer_branch_debts(business_id)');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS branch_prices (
        branch_id TEXT NOT NULL,
        business_id TEXT NOT NULL,
        item_id TEXT NOT NULL,
        price REAL NOT NULL,
        updated_at TEXT,
        PRIMARY KEY (branch_id, item_id)
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_branch_prices_biz ON branch_prices(business_id)');
  }

  /// 0.18.11: lo que se bajó a mano en esa línea («Precio en esta venta» o su
  /// descuento). El recibo muestra el precio de lista tachado y el que se cobró.
  static Future<void> saleLineDiscountV35(Database db) async {
    await _addColumnIfMissing(db, 'sales', 'line_discount', 'REAL NOT NULL DEFAULT 0');
  }

  /// 0.18.0, sedes (docs/plan-sedes.md): las columnas de hoy siguen siendo de la sede
  /// Principal; branch_id vacío = Principal. branch_stock guarda solo las sedes extra.
  /// 0.18.7: orden de las tallas. null = por created_at, como hasta hoy
  static Future<void> variantOrderV34(Database db) async {
    await _addColumnIfMissing(db, 'product_variants', 'sort_order', 'INTEGER');
  }

  static Future<void> branchesV33(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS branches (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        name TEXT NOT NULL,
        address TEXT,
        phone TEXT,
        schedule TEXT,
        status TEXT NOT NULL DEFAULT 'ACTIVE',
        usable INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        closed_at TEXT
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_branches_biz ON branches(business_id)');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS branch_stock (
        branch_id TEXT NOT NULL,
        business_id TEXT NOT NULL,
        product_id TEXT NOT NULL,
        variant_key TEXT NOT NULL DEFAULT '',
        stock INTEGER NOT NULL DEFAULT 0,
        min_stock INTEGER,
        updated_at TEXT,
        PRIMARY KEY (branch_id, product_id, variant_key)
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_branch_stock_biz ON branch_stock(business_id)');
    for (final table in ['sales', 'cash_sessions', 'cash_movements', 'purchases', 'product_lots', 'stock_movements', 'quotations', 'business_members']) {
      await _addColumnIfMissing(db, table, 'branch_id', 'TEXT');
    }
    await _addColumnIfMissing(db, 'businesses', 'main_branch_name', 'TEXT');
    // Sede elegida para leer (una sola fila). «sales_here» = ventas vigentes de esa sede
    // (o de todas). Sin sedes, branch_id es vacío en todo y da lo mismo que sales_ok.
    await db.execute('CREATE TABLE IF NOT EXISTS app_scope (id INTEGER PRIMARY KEY CHECK (id = 1), branch_id TEXT, all_branches INTEGER NOT NULL DEFAULT 0)');
    await db.execute('INSERT OR IGNORE INTO app_scope (id, branch_id, all_branches) VALUES (1, NULL, 0)');
    await db.execute('''
      CREATE VIEW IF NOT EXISTS sales_here AS SELECT * FROM sales
      WHERE voided_at IS NULL
        AND ((SELECT all_branches FROM app_scope WHERE id = 1) = 1 OR branch_id IS (SELECT branch_id FROM app_scope WHERE id = 1))
    ''');
  }

  /// 0.17.0, precios al por mayor (Pro): escalones en JSON
  static Future<void> priceTiersV32(Database db) async {
    await _addColumnIfMissing(db, 'products', 'price_tiers', 'TEXT');
  }

  /// 0.16.8, íconos de categoría (#28): clave del dibujo; vacío = sin elegir
  static Future<void> categoryIconsV31(Database db) async {
    await _addColumnIfMissing(db, 'categories', 'icon', 'TEXT');
  }

  /// 0.16.6, hora del negocio: zona elegida en países con varias (EE. UU., México).
  /// Vacía = la del país.
  static Future<void> businessTimeZoneV30(Database db) async {
    await _addColumnIfMissing(db, 'businesses', 'time_zone', 'TEXT');
  }

  /// Re-diseño 0.13.0 (bloque 4): una venta anulada queda en el historial («Anulada»,
  /// con motivo y quién) y el pago mixto guarda cuánto entró por cada medio.
  /// `sales_ok` son las ventas que cuentan: todos los totales leen de ahí.
  /// 0.16.0, fase 2b: lotes con vencimiento y cambios con el proveedor
  static Future<void> productLotsV29(Database db) async {
    await _addColumnIfMissing(db, 'products', 'tracks_expiry', 'INTEGER NOT NULL DEFAULT 0');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_lots (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        product_id TEXT NOT NULL,
        code TEXT,
        expires_on TEXT NOT NULL,
        quantity INTEGER NOT NULL DEFAULT 0,
        initial_quantity INTEGER NOT NULL DEFAULT 0,
        cost REAL NOT NULL DEFAULT 0,
        source TEXT NOT NULL DEFAULT 'ENTRADA',
        purchase_id TEXT,
        status TEXT NOT NULL DEFAULT 'ACTIVE',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_lots_product ON product_lots(product_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_lots_biz ON product_lots(business_id)');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS lot_exchanges (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        product_id TEXT NOT NULL,
        product_name TEXT NOT NULL,
        lot_id TEXT NOT NULL,
        supplier_id TEXT,
        supplier_name TEXT,
        quantity INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'PENDING',
        new_lot_id TEXT,
        created_at TEXT NOT NULL,
        closed_at TEXT
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_exchanges_biz ON lot_exchanges(business_id)');
  }

  /// 0.16.0: la marca de cada producto
  static Future<void> productBrandV28(Database db) async {
    await _addColumnIfMissing(db, 'products', 'brand', 'TEXT');
  }

  /// 0.16.0: metas de ventas (semanal o mensual, del negocio o de una persona)
  static Future<void> salesGoalsV27(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_goals (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        period TEXT NOT NULL,
        member_user_id TEXT,
        member_name TEXT,
        amount REAL NOT NULL DEFAULT 0,
        starts_on TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_goals_biz ON sales_goals(business_id)');
  }

  /// 0.15.0: devolución parcial (la venta negativa dice de cuál venta es)
  static Future<void> salesReturnsV26(Database db) async {
    await _addColumnIfMissing(db, 'sales', 'return_of', 'TEXT');
  }

  /// 0.15.0: datos del tiquete del negocio (NIT, dirección, teléfono y despedida)
  static Future<void> ticketInfoV25(Database db) async {
    await _addColumnIfMissing(db, 'businesses', 'ticket_info', 'TEXT');
  }

  /// 0.15.0: horario de acceso de cada persona del equipo
  static Future<void> accessScheduleV24(Database db) async {
    await _addColumnIfMissing(db, 'business_members', 'access_schedule', 'TEXT');
  }

  /// 0.15.0: límites con números de cada rol
  static Future<void> roleLimitsV23(Database db) async {
    await _addColumnIfMissing(db, 'business_roles', 'limits', "TEXT NOT NULL DEFAULT '{}'");
  }

  /// 0.15.0: roles propios del negocio y el rol propio de cada persona
  static Future<void> rolesV22(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS business_roles (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        name TEXT NOT NULL,
        base_role TEXT NOT NULL DEFAULT 'CASHIER',
        builtin TEXT,
        perms TEXT NOT NULL DEFAULT '[]',
        template_id TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_roles_biz ON business_roles(business_id)');
    await _addColumnIfMissing(db, 'business_members', 'role_id', 'TEXT');
  }

  /// 0.15.0: una foto por color
  static Future<void> variantPhotosV21(Database db) async {
    await _addColumnIfMissing(db, 'product_variants', 'image_url', 'TEXT');
  }

  /// 0.14.0: alquiler de silla
  static Future<void> chairRentV20(Database db) async {
    await _addColumnIfMissing(db, 'staff', 'chair_rent', 'REAL');
    await _addColumnIfMissing(db, 'staff', 'rent_period', 'TEXT');
  }

  /// 0.14.0: datos extra de la orden (taller, servicio técnico y lavandería)
  static Future<void> workOrdersV19(Database db) async {
    await _addColumnIfMissing(db, 'work_orders', 'extra', 'TEXT');
  }

  /// 0.14.0: agenda de citas
  static Future<void> appointmentsV18(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS appointments (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        customer_name TEXT NOT NULL,
        customer_phone TEXT,
        service_ids TEXT,
        service_names TEXT,
        staff_id TEXT,
        starts_at TEXT NOT NULL,
        duration_min INTEGER NOT NULL DEFAULT 30,
        status TEXT NOT NULL DEFAULT 'CONFIRMADA',
        source TEXT NOT NULL DEFAULT 'LOCAL',
        notes TEXT,
        work_order_id TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_appointments_day ON appointments (business_id, starts_at)');
  }

  /// 0.14.0: «Habilitar múltiples servicios» vive en el negocio (antes solo en el aparato)
  static Future<void> servicesV17(Database db) async {
    await _addColumnIfMissing(db, 'businesses', 'services_multi', 'INTEGER NOT NULL DEFAULT 0');
  }

  /// 0.13.5: cuándo se abrió cada pedido (la marca «Nuevo» se quita al abrirlo)
  static Future<void> ordersSeenV16(Database db) async {
    await _addColumnIfMissing(db, 'quotations', 'opened_at', 'TEXT');
  }

  /// 0.13.4: promociones (% de descuento y lleva X, paga Y) y su rastro en cada venta
  static Future<void> promotionsV15(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS promotions (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        name TEXT NOT NULL,
        kind TEXT NOT NULL,
        percent_off REAL NOT NULL DEFAULT 0,
        buy_qty INTEGER NOT NULL DEFAULT 2,
        pay_qty INTEGER NOT NULL DEFAULT 1,
        scope TEXT NOT NULL DEFAULT 'ALL',
        category TEXT,
        product_ids TEXT,
        starts_at TEXT NOT NULL,
        ends_at TEXT NOT NULL,
        is_active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await _addColumnIfMissing(db, 'sales', 'promotion_id', 'TEXT');
    await _addColumnIfMissing(db, 'sales', 'promotion_name', 'TEXT');
    await _addColumnIfMissing(db, 'sales', 'promotion_discount', 'REAL NOT NULL DEFAULT 0');
    // Pedidos de la tienda y «Por entregar»: de dónde vino la cotización y la entrega
    await _addColumnIfMissing(db, 'quotations', 'source', "TEXT NOT NULL DEFAULT 'LOCAL'");
    await _addColumnIfMissing(db, 'sales', 'delivery_status', 'TEXT');
    await _addColumnIfMissing(db, 'sales', 'delivery_note', 'TEXT');
    await _addColumnIfMissing(db, 'sales', 'delivered_at', 'TEXT');
  }

  /// 0.13.1: horario de los empleados (del negocio y propio de cada uno)
  static Future<void> schedulesV14(Database db) async {
    await _addColumnIfMissing(db, 'staff', 'schedule', 'TEXT');
    await _addColumnIfMissing(db, 'businesses', 'services_schedule', 'TEXT');
  }

  static Future<void> salesV13(Database db) async {
    for (final column in ['voided_at', 'void_reason', 'voided_by', 'payment_split']) {
      await _addColumnIfMissing(db, 'sales', column, 'TEXT');
    }
    // Tienda en línea (bloque 8): precio de antes, para mostrar la oferta
    await _addColumnIfMissing(db, 'products', 'compare_price', 'REAL');
    await db.execute('CREATE VIEW IF NOT EXISTS sales_ok AS SELECT * FROM sales WHERE voided_at IS NULL');
  }

  /// La descarga de la nube reescribía los productos sin `has_variants` y sus
  /// variantes dejaban de mostrarse. Vuelve a marcar los que sí tienen variantes.
  static Future<void> repairVariantFlags(DatabaseExecutor db) async {
    try {
      await db.execute(
        'UPDATE products SET has_variants = 1 '
        'WHERE has_variants = 0 AND id IN (SELECT DISTINCT product_id FROM product_variants)',
      );
    } catch (_) {}
  }

  Future<void> _createDB(Database db, int version) async {
    await db.execute(_createAppSettings);
    await db.execute(_createPendingSync);
    await db.execute(_createCashSessions);
    await db.execute(_createActivityLog);
    await db.execute(_createActivityIndex);
    await db.execute(_createSuppliers);
    await db.execute(_createPurchases);
    await db.execute(_createSupplierOrders);
    await db.execute(_createServices);
    await db.execute(_createStaff);
    await db.execute(_createWorkOrders);
    await db.execute(_createStaffAttendance);
    await db.execute(_createCommissions);
    await db.execute(_createStaffPayouts);
    await db.execute(_createCashMovements);

    // 1. Tabla de Usuarios (Cuentas)
    await db.execute('''
      CREATE TABLE users (
        id TEXT PRIMARY KEY,
        email TEXT UNIQUE NOT NULL,
        password TEXT NOT NULL,
        name TEXT,
        phone TEXT,
        avatar_path TEXT,
        created_at TEXT NOT NULL
      )
    ''');

    // 2. Tabla de Empresas / Negocios (vinculadas a usuario)
    await db.execute('''
      CREATE TABLE businesses (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        name TEXT NOT NULL,
        currency TEXT NOT NULL DEFAULT 'COP',
        country TEXT NOT NULL DEFAULT 'CO',
        icon TEXT,
        color TEXT,
        logo_url TEXT,
        cash_register_enabled INTEGER NOT NULL DEFAULT 0,
        services_enabled INTEGER NOT NULL DEFAULT 0,
        service_type TEXT,
        service_messages TEXT,
        description TEXT,
        created_at TEXT NOT NULL,
        is_synced INTEGER NOT NULL DEFAULT 0,
        is_deleted INTEGER NOT NULL DEFAULT 0,
        deleted_at TEXT,
        FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
      )
    ''');

    // 2.1 Tabla de Miembros / Empleados por Empresa
    await db.execute('''
      CREATE TABLE business_members (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        user_id TEXT,
        email TEXT NOT NULL,
        name TEXT,
        role TEXT NOT NULL DEFAULT 'CASHIER',
        status TEXT NOT NULL DEFAULT 'ACTIVE',
        created_at TEXT NOT NULL,
        FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
      )
    ''');

    // 3. Tabla de Categorías (creadas exclusivamente por el usuario)
    await db.execute('''
      CREATE TABLE categories (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        name TEXT NOT NULL,
        color_hex TEXT,
        icon TEXT,
        FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
      )
    ''');

    // 4. Tabla de Productos (aislados por empresa)
    await db.execute('''
      CREATE TABLE products (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        code TEXT NOT NULL,
        name TEXT NOT NULL,
        description TEXT,
        category TEXT NOT NULL,
        purchase_price REAL NOT NULL DEFAULT 0.0,
        sale_price REAL NOT NULL DEFAULT 0.0,
        stock INTEGER NOT NULL DEFAULT 0,
        min_stock INTEGER NOT NULL DEFAULT 0,
        photo_path TEXT,
        is_active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        is_synced INTEGER NOT NULL DEFAULT 0,
        has_variants INTEGER NOT NULL DEFAULT 0,
        supplier_id TEXT,
        FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
      )
    ''');

    // 4.1 Tabla de Variantes de Producto (Tallas / Colores / Presentaciones)
    await db.execute('''
      CREATE TABLE product_variants (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        product_id TEXT NOT NULL,
        attribute_name TEXT NOT NULL DEFAULT 'Talla',
        attribute_value TEXT NOT NULL,
        attribute2_name TEXT,
        attribute2_value TEXT,
        color_hex TEXT,
        color_hex2 TEXT,
        sku_or_barcode TEXT,
        stock INTEGER NOT NULL DEFAULT 0,
        additional_price REAL DEFAULT 0.0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        is_synced INTEGER DEFAULT 0,
        FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_variants_product ON product_variants(product_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_variants_barcode ON product_variants(sku_or_barcode)');

    // 5. Tabla de Clientes (aislados por empresa)
    await db.execute('''
      CREATE TABLE customers (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        name TEXT NOT NULL,
        phone TEXT,
        address TEXT,
        debt_balance REAL NOT NULL DEFAULT 0.0,
        created_at TEXT NOT NULL,
        is_synced INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
      )
    ''');

    // 6. Tabla de Ventas (aisladas por empresa)
    await db.execute('''
      CREATE TABLE sales (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        product_id TEXT,
        product_name TEXT NOT NULL,
        product_photo_path TEXT,
        quantity INTEGER NOT NULL DEFAULT 1,
        customer_id TEXT,
        customer_name TEXT,
        date TEXT NOT NULL,
        total REAL NOT NULL,
        total_cost REAL NOT NULL,
        net_profit REAL NOT NULL,
        payment_method TEXT NOT NULL, -- EFECTIVO | TRANSFERENCIA | FIADO
        payment_status TEXT NOT NULL DEFAULT 'PAGADO',
        seller_name TEXT,
        notes TEXT,
        invoice_number TEXT,
        discount_amount REAL DEFAULT 0.0,
        variant_id TEXT,
        variant_name TEXT,
        service_id TEXT,
        work_order_id TEXT,
        staff_ids TEXT,
        created_at TEXT NOT NULL,
        is_synced INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE,
        FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE SET NULL,
        FOREIGN KEY (customer_id) REFERENCES customers (id) ON DELETE SET NULL
      )
    ''');

    // 7. Detalle de Ventas
    await db.execute('''
      CREATE TABLE sale_items (
        id TEXT PRIMARY KEY,
        sale_id TEXT NOT NULL,
        product_id TEXT NOT NULL,
        quantity INTEGER NOT NULL,
        unit_price REAL NOT NULL,
        unit_cost REAL NOT NULL,
        subtotal REAL NOT NULL,
        FOREIGN KEY (sale_id) REFERENCES sales (id) ON DELETE CASCADE,
        FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE RESTRICT
      )
    ''');

    // 8. Abonos de Deuda (aislados por empresa)
    await db.execute('''
      CREATE TABLE customer_payments (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        customer_id TEXT NOT NULL,
        sale_id TEXT,
        amount REAL NOT NULL,
        payment_method TEXT NOT NULL,
        date TEXT NOT NULL,
        notes TEXT,
        FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE,
        FOREIGN KEY (customer_id) REFERENCES customers (id) ON DELETE CASCADE,
        FOREIGN KEY (sale_id) REFERENCES sales (id) ON DELETE SET NULL
      )
    ''');

    // 9. Kardex y Movimientos de Stock (aislados por empresa)
    await db.execute('''
      CREATE TABLE stock_movements (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        product_id TEXT NOT NULL,
        type TEXT NOT NULL,
        quantity INTEGER NOT NULL,
        resulting_stock INTEGER NOT NULL,
        reason TEXT,
        date TEXT NOT NULL,
        FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE,
        FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE
      )
    ''');

    // 10. Tabla de Cotizaciones / Proformas (aisladas por empresa)
    await db.execute('''
      CREATE TABLE quotations (
        id TEXT PRIMARY KEY,
        business_id TEXT NOT NULL,
        quotation_number TEXT NOT NULL,
        customer_name TEXT,
        customer_phone TEXT,
        total_amount REAL NOT NULL,
        discount_amount REAL NOT NULL DEFAULT 0.0,
        notes TEXT,
        status TEXT NOT NULL DEFAULT 'PENDIENTE',
        valid_until TEXT,
        created_at TEXT NOT NULL,
        seller_name TEXT,
        FOREIGN KEY (business_id) REFERENCES businesses (id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE quotation_items (
        id TEXT PRIMARY KEY,
        quotation_id TEXT NOT NULL,
        product_id TEXT NOT NULL,
        product_name TEXT NOT NULL,
        quantity INTEGER NOT NULL,
        unit_price REAL NOT NULL,
        subtotal REAL NOT NULL,
        variant_id TEXT,
        variant_name TEXT,
        FOREIGN KEY (quotation_id) REFERENCES quotations (id) ON DELETE CASCADE
      )
    ''');

    // Índices de alto rendimiento
    await db.execute('CREATE INDEX idx_businesses_user ON businesses(user_id)');
    await db.execute('CREATE INDEX idx_products_business ON products(business_id)');
    await db.execute('CREATE INDEX idx_products_code_business ON products(business_id, code)');
    await db.execute('CREATE INDEX idx_products_name_business ON products(business_id, name)');
    await db.execute('CREATE INDEX idx_sales_business ON sales(business_id)');
    await db.execute('CREATE INDEX idx_sales_date_business ON sales(business_id, date)');
    await db.execute('CREATE INDEX idx_customers_business ON customers(business_id)');
    await db.execute('CREATE INDEX idx_members_biz ON business_members(business_id)');
    await db.execute('CREATE INDEX idx_members_email ON business_members(email)');
    await db.execute('CREATE INDEX idx_quotations_biz ON quotations(business_id)');
    await salesV13(db);
    await schedulesV14(db);
    await promotionsV15(db);
    await ordersSeenV16(db);
    await servicesV17(db);
    await appointmentsV18(db);
    await workOrdersV19(db);
    await chairRentV20(db);
    await variantPhotosV21(db);
    await rolesV22(db);
    await roleLimitsV23(db);
    await accessScheduleV24(db);
    await ticketInfoV25(db);
    await salesReturnsV26(db);
    await salesGoalsV27(db);
    await productBrandV28(db);
    await productLotsV29(db);
    await businessTimeZoneV30(db);
    await priceTiersV32(db);
    await branchesV33(db);
    await variantOrderV34(db);
    await saleLineDiscountV35(db);
    await transferAlertsBranchesV36(db);
    await servicesBranchesV37(db);
    await cashCloseDaysV38(db);
    await deliveriesV39(db);
    await heldOrdersV40(db);
    await payoutMethodV41(db);
    await packsSuppliesAlertsV42(db);
    await supplyCostV43(db);

    // NOTA: NO se inserta ninguna empresa ni categoría por defecto.
    // El usuario crea todo desde cero.
  }

  /// Lee un valor de configuración persistente
  Future<String?> getSetting(String key) async {
    final db = await database;
    final res = await db.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (res.isNotEmpty) {
      return res.first['value'] as String?;
    }
    return null;
  }

  /// Guarda o elimina un valor de configuración persistente
  Future<void> setSetting(String key, String? value) async {
    final db = await database;
    if (value == null) {
      await db.delete('app_settings', where: 'key = ?', whereArgs: [key]);
    } else {
      await db.insert(
        'app_settings',
        {'key': key, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  /// Copia consistente de la base de la cuenta en uso (sirve aunque esté abierta)
  Future<void> exportTo(String destinationPath) async {
    final file = File(destinationPath);
    if (await file.exists()) await file.delete();
    final db = await database;
    await db.execute('VACUUM INTO ?', [destinationPath]);
  }

  /// Reemplaza la base de la cuenta en uso por un respaldo. Valida antes que sea
  /// una base de Stockealo; los cambios pendientes de subir se descartan porque
  /// pertenecen a los datos que se reemplazan.
  Future<void> restoreFrom(String backupPath) async {
    await _validateBackup(backupPath);

    final target = p.join(await getDatabasesPath(), _openFile);
    await close();
    await File(backupPath).copy(target);
    final journal = File('$target-journal');
    if (await journal.exists()) await journal.delete();

    // Al reabrir se aplican las migraciones si el respaldo es de una versión anterior
    final db = await database;
    await db.delete('pending_sync');
    await db.delete('app_settings', where: 'key = ?', whereArgs: ['initial_upload_done']);
  }

  static Future<void> _validateBackup(String path) async {
    Database? backup;
    try {
      backup = await openDatabase(path, readOnly: true, singleInstance: false);
      final tables = (await backup.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'"))
          .map((r) => r['name'] as String)
          .toSet();
      if (!tables.containsAll(['businesses', 'products', 'sales'])) {
        throw Exception('El archivo no es un respaldo de Stockealo.');
      }
      if (await backup.getVersion() > _schemaVersion) {
        throw Exception('El respaldo es de una versión más nueva de la app. Actualiza Stockealo primero.');
      }
    } on DatabaseException {
      throw Exception('El archivo no es un respaldo de Stockealo.');
    } finally {
      await backup?.close();
    }
  }

  Future<void> close() async {
    final db = _database;
    _database = null;
    await db?.close();
  }
}
