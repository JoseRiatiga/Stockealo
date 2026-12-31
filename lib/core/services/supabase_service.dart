import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/business_clock.dart';
import '../../features/products/models/price_tier.dart';
import '../database/app_database.dart';
import '../../features/products/models/product_variant.dart';
import '../../features/store/data/store_order_claims.dart';
import 'error_reporter.dart';
import 'late_columns.dart';
import 'cloud_pages.dart';
import 'maintenance_service.dart';
import 'sync_queue.dart';
import 'package:sqflite/sqflite.dart';

class SyncResult {
  final bool success;
  final int businessesCount;
  final int productsCount;
  final int customersCount;
  final int salesCount;
  final int membersCount;
  final String? errorMessage;

  const SyncResult({
    required this.success,
    this.businessesCount = 0,
    this.productsCount = 0,
    this.customersCount = 0,
    this.salesCount = 0,
    this.membersCount = 0,
    this.errorMessage,
  });
}

/// Lo que ve el cliente cuando «Sincronizar ahora» no puede subir todo
const syncFailedMessage = 'No se pudo subir todo a la nube. Lo que haces cada día sigue guardado; '
    'intenta de nuevo en un rato. Si sigue pasando, escríbenos.';

class SupabaseService {
  SupabaseService._();
  static final SupabaseService instance = SupabaseService._();

  static const String supabaseUrl = 'https://evdwwmkafwjyfawsufjb.supabase.co';
  static const String supabaseAnonKey =
      'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImV2ZHd3bWthZndqeWZhd3N1ZmpiIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTE3OTE0MTYsImV4cCI6MjEwNzM2NzQxNn0.frOJQKnpqXI-ssLtcRxtVgvrDPYeMVZ4grExaQwmeZQ';

  bool _isInitialized = false;
  bool get isInitialized => _isInitialized;

  /// Las pruebas ponen aquí su nube
  @visibleForTesting
  static SupabaseClient? debugClient;

  SupabaseClient? get client {
    if (debugClient != null) return debugClient;
    if (!_isInitialized) return null;
    return Supabase.instance.client;
  }

  Future<bool> initialize() async {
    try {
      // ignore: deprecated_member_use
      await Supabase.initialize(
        url: supabaseUrl,
        // ignore: deprecated_member_use
        anonKey: supabaseAnonKey,
        // 0.18.0: esta app sabe de sedes. Sin esta cabecera (app vieja) la nube solo
        // deja ver y tocar lo de la sede Principal (supabase/migrations/…_branches.sql).
        // 0.18.13: «2» = también Servicios por sede (…_services_branches.sql). Se cambia
        // el valor y no el nombre, para no tocar los CORS de las funciones.
        headers: const {'x-stockealo-branches': '2'},
      );
      _isInitialized = true;
      debugPrint('Supabase inicializado correctamente.');
      return true;
    } catch (e) {
      debugPrint('Error al inicializar Supabase: $e');
      _isInitialized = false;
      return false;
    }
  }

  /// Verifica la conexión con el servidor de Supabase
  Future<Map<String, dynamic>> testConnection() async {
    try {
      if (!_isInitialized) {
        final ok = await initialize();
        if (!ok) {
          return {
            'success': false,
            'message': 'No se pudo inicializar el cliente de Supabase.',
          };
        }
      }

      // Consulta de prueba a la tabla businesses
      final response = await client!.from('businesses').select().limit(1);
      return {
        'success': true,
        'message': '¡Conexión establecida con éxito! Supabase está en línea y las tablas responden.',
        'data': response,
      };
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST205' || e.message.contains('schema cache')) {
        return {
          'success': false,
          'needsTables': true,
          'message':
              'Conexión exitosa al servidor, pero las tablas aún no están creadas en Supabase. Debes ejecutar el script SQL en el SQL Editor de Supabase.',
        };
      }
      return {
        'success': false,
        'message': 'Error de Supabase: ${e.message}',
      };
    } catch (e) {
      return {
        'success': false,
        'message': 'Error al conectar con Supabase: $e',
      };
    }
  }

  /// En la web la nube va siempre encendida: los datos del navegador se pierden al
  /// borrar los datos de navegación y el negocio debe existir en la nube para Pro.
  static bool get cloudSyncForced => kIsWeb;

  /// Comprueba si el usuario tiene activada la sincronización en la nube (False por defecto = Local-First)
  Future<bool> isCloudSyncEnabled() async {
    if (cloudSyncForced) return true;
    final val = await AppDatabase.instance.getSetting('cloud_sync_enabled');
    if (val == 'true') return true;

    // Auto-detección: si la base de datos ya contiene miembros de equipo (>1),
    // la sincronización en la nube se activa automáticamente para garantizar multi-dispositivo.
    try {
      final db = await AppDatabase.instance.database;
      final count = Sqflite.firstIntValue(
        await db.rawQuery('SELECT COUNT(*) FROM business_members'),
      ) ?? 0;
      if (count > 1) {
        await setCloudSyncEnabled(true);
        return true;
      }
    } catch (_) {}

    return false;
  }

  /// Pro, la tienda y los pagos viven en el servidor: el negocio tiene que existir en
  /// la nube. Si no está (nube apagada o datos aún sin subir), enciende la nube y lo
  /// sube. Devuelve false si después de intentarlo sigue sin estar.
  Future<bool> ensureBusinessInCloud(String businessId) async {
    final db = client;
    if (db == null || db.auth.currentSession == null) return false;
    await ensureFreshSession();
    Future<bool> inCloud() async =>
        await db.from('businesses').select('id').eq('id', businessId).maybeSingle() != null;
    try {
      if (await inCloud()) return true;
      await setCloudSyncEnabled(true);
      final result = await syncToCloud();
      if (!result.success) return false;
      return await inCloud();
    } catch (e) {
      debugPrint('No se pudo subir el negocio a la nube: $e');
      return false;
    }
  }

  /// Activa o desactiva la sincronización en la nube
  Future<void> setCloudSyncEnabled(bool enabled) async {
    if (cloudSyncForced && !enabled) return;
    // 0.18.8: al encender la nube después de trabajar sin ella, lo que se cambió en
    // ese tiempo no pasó por la cola. La primera subida completa manda entonces la
    // copia de este equipo tal cual (como antes); las siguientes ya no pisan nada.
    final wasOn = cloudSyncForced || await AppDatabase.instance.getSetting('cloud_sync_enabled') == 'true';
    if (enabled && !wasOn) await AppDatabase.instance.setSetting(pushLocalOnceKey, '1');
    await AppDatabase.instance.setSetting('cloud_sync_enabled', enabled ? 'true' : 'false');
  }

  /// Hay cambios hechos con la nube apagada: la próxima subida completa los manda
  /// aunque la fila ya esté en la nube (0.18.8)
  static const pushLocalOnceKey = 'cloud_push_local_once';

  /// Sincroniza todos los datos locales de SQLite hacia Supabase
  Future<SyncResult> syncToCloud() async {
    // Mantenimiento con la nube en pausa: se trabaja en el equipo y se sube después
    if (MaintenanceService.instance.cloudPaused) {
      return const SyncResult(success: false, errorMessage: 'La nube está en mantenimiento. Tus datos se guardan en este equipo.');
    }
    try {
      // 1. Verificar si el usuario tiene activada la sincronización en la nube
      if (!(await isCloudSyncEnabled())) {
        return const SyncResult(
          success: true,
          errorMessage: 'Modo Local Privado activo. Sincronización en la nube desactivada.',
        );
      }

      if (!_isInitialized) {
        final ok = await initialize();
        if (!ok) {
          return const SyncResult(
            success: false,
            errorMessage: 'Supabase no está inicializado.',
          );
        }
      }

      final db = await AppDatabase.instance.database;

      // 0.18.8: la subida completa solo crea lo que falta en la nube (onlyMissing).
      // Excepción: la primera después de encender la nube, cuando este equipo tiene
      // cambios que nunca pasaron por la cola.
      final pushLocal = await AppDatabase.instance.getSetting(pushLocalOnceKey) == '1';
      final onlyMissing = !pushLocal;

      // Solo se suben filas de negocios donde la cuenta es miembro, y según su rol:
      // con RLS, una sola fila no permitida haría fallar el lote completo.
      final myEmail = client!.auth.currentUser?.email?.toLowerCase();
      if (myEmail == null) {
        return const SyncResult(
          success: false,
          errorMessage: 'Inicia sesión para sincronizar con la nube.',
        );
      }
      final myRoles = <String, String>{};
      final myMemberships = await db.query(
        'business_members',
        columns: ['business_id', 'role'],
        where: 'LOWER(email) = ?',
        whereArgs: [myEmail],
      );
      for (final m in myMemberships) {
        myRoles[m['business_id'] as String] = ((m['role'] as String?) ?? 'CASHIER').toUpperCase();
      }
      final memberIds = myRoles.keys.toList();
      final managedIds = [
        for (final e in myRoles.entries)
          if (e.value == 'OWNER' || e.value == 'ADMIN') e.key,
      ];
      final ownedIds = [
        for (final e in myRoles.entries)
          if (e.value == 'OWNER') e.key,
      ];

      Future<List<Map<String, dynamic>>> rowsOf(
        String table,
        List<String> businessIds, {
        String idColumn = 'business_id',
        String? where,
      }) async {
        if (businessIds.isEmpty) return [];
        final marks = List.filled(businessIds.length, '?').join(', ');
        return db.query(
          table,
          where: '$idColumn IN ($marks)${where == null ? '' : ' AND $where'}',
          whereArgs: businessIds,
        );
      }

      // Lo que está en la cola sube por la cola, completo y en orden (0.18.24): si la nube
      // no aceptó una venta, aquí hacía fallar toda la subida
      final queued = await SyncQueue.instance.queuedRecords();
      List<Map<String, dynamic>> notQueued(String table, List<Map<String, dynamic>> rows) => [
            for (final r in rows)
              if (!queued.contains('$table:${r['id']}')) r,
          ];

      // 0. Sincronizar el perfil de la cuenta en sesión (nunca credenciales ni perfiles ajenos)
      try {
        final sessionEmail = client!.auth.currentUser?.email?.toLowerCase();
        if (sessionEmail != null) {
          final localUsers = await db.query(
            'users',
            where: 'LOWER(email) = ?',
            whereArgs: [sessionEmail],
            limit: 1,
          );
          if (localUsers.isNotEmpty) {
            await upsertUserToCloud(localUsers.first);
          }
        }
      } catch (e) {
        debugPrint('Nota: error o tabla users no configurada en Supabase: $e');
      }

      // 1. Sincronizar Businesses
      final localBusinesses = await rowsOf('businesses', managedIds, idColumn: 'id', where: 'is_deleted = 0');
      if (localBusinesses.isNotEmpty) {
        final formattedBusinesses = localBusinesses.map((b) => {
          'id': b['id'],
          ..._businessCloudFields(b),
          'created_at': b['created_at'],
        }).toList();

        // 0.18.8: lo que ya está en la nube no se pisa con la copia de este equipo, que
        // puede estar vieja (un nombre, color o zona horaria cambiado en otro equipo se
        // perdía). Los cambios llegan por la cola. Solo los que faltaban se suben
        // completos: create_business_with_owner los crea solo con nombre y tipo.
        final ids = [for (final b in localBusinesses) b['id'] as String];
        final inCloud = await _existingIds(client!, 'businesses', ids);

        // Con RLS un negocio nuevo no puede crearse con upsert: primero se asegura
        // en el servidor que exista con su dueño (no hace nada si ya existe)
        for (final b in localBusinesses.where((b) => ownedIds.contains(b['id']) && !inCloud.contains(b['id']))) {
          await _createBusinessWithOwner(client!, b);
        }
        // Solo los propios: uno ajeno que no se ve (acceso quitado, copia vieja) no se
        // puede crear desde aquí y su fila haría fallar toda la subida
        final toSend = formattedBusinesses
            .where((b) => (pushLocal && inCloud.contains(b['id'])) || (!inCloud.contains(b['id']) && ownedIds.contains(b['id'])))
            .toList();
        if (toSend.isNotEmpty) {
          try {
            await _upsertGrouped(client!, 'businesses', toSend);
          } catch (e) {
            // La nube sin el interruptor de avisos (0.18.37): se sube el resto
            if (!LateColumns.missing(e, LateColumns.business)) rethrow;
            await _upsertGrouped(client!, 'businesses', [
              for (final b in toSend) {...b}..removeWhere((k, _) => LateColumns.business.contains(k)),
            ]);
            await LateColumns.add('businesses', [for (final b in toSend) b['id'] as String]);
          }
        }
      }

      // 1.1 Sincronizar Categories
      try {
        final localCategories = await rowsOf('categories', managedIds);
        if (localCategories.isNotEmpty) {
          // El ícono sube solo si el equipo lo tiene: un equipo que viene de antes de la
          // 0.16.8 no borra el que ya se eligió en otro (dos tandas, cada una con sus columnas)
          Map<String, dynamic> row(Map<String, dynamic> c, {bool icon = false}) => {
                'id': c['id'],
                'business_id': c['business_id'],
                'name': c['name'],
                'color_hex': c['color_hex'] ?? '0xFF059669',
                if (icon) 'icon': c['icon'],
              };
          final withIcon = [for (final c in localCategories) if ((c['icon'] as String? ?? '').isNotEmpty) row(c, icon: true)];
          final withoutIcon = [for (final c in localCategories) if ((c['icon'] as String? ?? '').isEmpty) row(c)];
          // 0.18.8: solo las que faltan; un nombre o ícono cambiado en otro equipo se respeta
          if (withIcon.isNotEmpty) await client!.from('categories').upsert(withIcon, onConflict: 'id', ignoreDuplicates: onlyMissing);
          if (withoutIcon.isNotEmpty) {
            await client!.from('categories').upsert(withoutIcon, onConflict: 'id', ignoreDuplicates: onlyMissing);
          }
        }
      } catch (e) {
        debugPrint('Nota: error o tabla categories no configurada en Supabase: $e');
      }

      // 1.2 Sincronizar Miembros de Equipos (business_members)
      int localMembersCount = 0;
      try {
        final localMembers = await rowsOf('business_members', ownedIds);
        if (localMembers.isNotEmpty) {
          final formattedMembers = localMembers.map((m) {
            final email = (m['email'] ?? '').toString();
            final rawUserId = m['user_id'] as String?;
            final memberName = (m['name'] as String?)?.trim();
            return {
              'id': m['id'],
              'business_id': m['business_id'],
              'user_id': (rawUserId != null && rawUserId.trim().isNotEmpty) ? rawUserId.trim() : '',
              'user_email': email,
              'user_name': (memberName != null && memberName.isNotEmpty)
                  ? memberName
                  : (email.isNotEmpty ? email.split('@').first : 'Colaborador'),
              'role': m['role'] ?? 'CASHIER',
              'created_at': m['created_at'] ?? DateTime.now().toIso8601String(),
            };
          }).toList();

          // 0.18.8: solo las personas que faltan. Antes el rol de este equipo pisaba el de
          // la nube: un permiso quitado desde otro equipo volvía con su copia vieja.
          await client!.from('business_members').upsert(
            formattedMembers,
            onConflict: 'id',
            ignoreDuplicates: onlyMissing,
          );
          localMembersCount = formattedMembers.length;
        }
      } catch (e) {
        debugPrint('Nota: error o tabla business_members no configurada en Supabase: $e');
      }

      // 2. Sincronizar Products
      // Primero eliminar de Supabase los productos que fueron eliminados localmente (is_active = 0)
      final inactiveProducts = await rowsOf('products', managedIds, where: 'is_active = 0');
      if (inactiveProducts.isNotEmpty) {
        final inactiveIds = inactiveProducts.map((p) => p['id'] as String).toList();
        await client!.from('products').delete().inFilter('id', inactiveIds);
      }

      // Luego sincronizar únicamente los productos activos (is_active = 1)
      final localProducts = notQueued('products', await rowsOf('products', managedIds, where: 'is_active = 1'));
      if (localProducts.isNotEmpty) {
        final List<Map<String, dynamic>> formattedProducts = [];
        for (final p in localProducts) {
          String? imageUrl = p['photo_path'] as String?;
          if (imageUrl != null && imageUrl.isNotEmpty && !imageUrl.startsWith('http')) {
            final uploadedUrl = await uploadProductImage(
              businessId: p['business_id'] as String,
              productId: p['id'] as String,
              localFilePath: imageUrl,
            );
            if (uploadedUrl != null) {
              imageUrl = uploadedUrl;
              await db.update(
                'products',
                {'photo_path': uploadedUrl},
                where: 'id = ?',
                whereArgs: [p['id']],
              );
            }
          }

          formattedProducts.add({
            'id': p['id'],
            'business_id': p['business_id'],
            'name': p['name'],
            'sku': p['code'] ?? '',
            'category': p['category'] ?? 'General',
            'cost_price': (p['purchase_price'] as num?)?.toDouble() ?? 0.0,
            'sale_price': (p['sale_price'] as num?)?.toDouble() ?? 0.0,
            'current_stock': (p['stock'] as num?)?.toInt() ?? 0,
            'min_stock_alert': (p['min_stock'] as num?)?.toInt() ?? 0,
            'image_url': imageUrl,
            'has_variants': (p['has_variants'] as int? ?? 0) == 1,
            'description': p['description'],
            'created_at': p['created_at'],
            ...LateColumns.productToCloud(p),
          });
        }

        // Solo crea los que faltan: el stock de los existentes cambia por diferencia
        // (ventas) y pisarlo con el de este teléfono borraría ventas de otros
        Future<void> create(List<Map<String, dynamic>> rows) =>
            client!.from('products').upsert(rows, onConflict: 'id', ignoreDuplicates: true);
        try {
          await create(formattedProducts);
        } catch (e) {
          // La nube sin las columnas de paquetes e insumos (0.18.37): se sube el resto
          if (!LateColumns.missing(e, LateColumns.product)) rethrow;
          await create([
            for (final p in formattedProducts) {...p}..removeWhere((k, _) => LateColumns.product.contains(k)),
          ]);
          await LateColumns.add('products', [
            for (final p in formattedProducts)
              if (p['pack_units'] != null || p['is_supply'] == true) p['id'] as String,
          ]);
        }

        // Los productos que ya estaban en la nube no se tocan arriba: se les marca aquí
        // que tienen variantes (antes la nube no guardaba ese dato)
        final withVariants = [
          for (final p in localProducts)
            if ((p['has_variants'] as int? ?? 0) == 1) p['id'] as String,
        ];
        if (withVariants.isNotEmpty) {
          await client!.from('products').update({'has_variants': true}).inFilter('id', withVariants);
          final marks = List.filled(withVariants.length, '?').join(', ');
          final localVariants = await db.query(
            'product_variants',
            where: 'product_id IN ($marks)',
            whereArgs: withVariants,
          );
          if (localVariants.isNotEmpty) {
            // Como el stock del producto: solo se crean las que faltan; las existentes
            // cambian por diferencia con cada venta
            await client!.from('product_variants').upsert(
              [for (final v in localVariants) ProductVariant.cloudRow(v)],
              onConflict: 'id',
              ignoreDuplicates: true,
            );
          }
        }
      }

      // 3. Sincronizar Customers
      final localCustomers = notQueued('customers', await rowsOf('customers', memberIds));
      if (localCustomers.isNotEmpty) {
        final formattedCustomers = localCustomers.map((c) => {
          'id': c['id'],
          'business_id': c['business_id'],
          'name': c['name'],
          'phone': c['phone'],
          'address': c['address'],
          'debt_balance': (c['debt_balance'] as num?)?.toDouble() ?? 0.0,
          'created_at': c['created_at'],
        }).toList();

        // Igual que los productos: la deuda de los existentes no se pisa
        await client!.from('customers').upsert(
          formattedCustomers,
          onConflict: 'id',
          ignoreDuplicates: true,
        );
      }

      // 4. Sincronizar Sales
      final localSales = notQueued('sales', await rowsOf('sales', memberIds));
      if (localSales.isNotEmpty) {
        final formattedSales = localSales.map((s) {
          final qty = (s['quantity'] as num?)?.toInt() ?? 1;
          final totalAmount = (s['total'] as num?)?.toDouble() ?? (s['total_amount'] as num?)?.toDouble() ?? 0.0;
          final totalCost = (s['total_cost'] as num?)?.toDouble() ?? 0.0;
          final unitPrice = qty > 0 ? (totalAmount / qty) : 0.0;
          final unitCost = qty > 0 ? (totalCost / qty) : 0.0;

          return {
            'id': s['id'],
            'business_id': s['business_id'],
            'product_id': s['product_id'],
            'product_name': s['product_name'],
            'quantity': qty,
            'unit_price': unitPrice,
            'unit_cost': unitCost,
            'total_amount': totalAmount,
            'payment_method': s['payment_method'] ?? 'Efectivo',
            'customer_id': s['customer_id'],
            'customer_name': s['customer_name'],
            'sale_date': s['date'] ?? s['created_at'] ?? DateTime.now().toIso8601String(),
            // Sin la sede, la venta de una sede extra quedaba en la Principal (0.18.24)
            if ((s['branch_id'] as String?)?.isNotEmpty == true) 'branch_id': s['branch_id'],
            ..._saleVariantFields(s),
          };
        }).toList();

        try {
          // 0.18.8: solo las ventas que faltan; una entrega, anulación o cambio de pago
          // hecho en otro equipo no vuelve atrás con la copia de este
          try {
            await _upsertGrouped(client!, 'sales', formattedSales, ignoreDuplicates: onlyMissing);
          } catch (e) {
            // La nube sin la columna del paquete (0.18.37): se suben sin ella
            if (!e.toString().contains('pack_units')) rethrow;
            for (final s in formattedSales) {
              s.remove('pack_units');
            }
            await _upsertGrouped(client!, 'sales', formattedSales, ignoreDuplicates: onlyMissing);
          }
        } catch (e) {
          if (e.toString().contains('product_name') ||
              e.toString().contains('customer_name') ||
              e.toString().contains('variant_') ||
              _saleV13Columns.any(e.toString().contains) ||
              e.toString().contains('42703')) {
            final fallbackSales = formattedSales.map((m) {
              final copy = Map<String, dynamic>.from(m);
              copy.remove('product_name');
              copy.remove('customer_name');
              copy.remove('variant_id');
              copy.remove('variant_name');
              copy.remove('service_id');
              copy.remove('work_order_id');
              copy.remove('staff_ids');
              _saleV13Columns.forEach(copy.remove);
              return copy;
            }).toList();
            await _upsertGrouped(client!, 'sales', fallbackSales, ignoreDuplicates: onlyMissing);
          } else {
            rethrow;
          }
        }
      }

      if (pushLocal) await AppDatabase.instance.setSetting(pushLocalOnceKey, null);
      return SyncResult(
        success: true,
        businessesCount: localBusinesses.length,
        productsCount: localProducts.length,
        customersCount: localCustomers.length,
        salesCount: localSales.length,
        membersCount: localMembersCount,
      );
    } catch (e, st) {
      // El detalle técnico va al panel (Errores); al cliente, un mensaje claro (24 nov)
      unawaited(ErrorReporter.instance.report(e, st, kind: 'sync'));
      return const SyncResult(success: false, errorMessage: syncFailedMessage);
    }
  }

  /// La descarga en curso: al abrir la app varias pantallas la piden a la vez y cada
  /// una bajaba y escribía todo al mismo tiempo, compitiendo con lo que se ve primero
  /// (0.16.8, #42). Ahora van una tras otra: si ya hay una, queda UNA más en fila (por
  /// si algo cambió en la nube mientras tanto) y las demás esperan esa.
  Future<SyncResult>? _syncing;
  Future<SyncResult>? _syncQueued;
  String? _syncingUser;

  /// Descarga todos los datos desde Supabase hacia la base de datos local SQLite
  Future<SyncResult> syncFromCloud(String userId, [String? userEmail]) {
    final running = _syncing;
    if (running != null) {
      // Otra cuenta (cambio de sesión): espera su turno; nunca dos escribiendo a la vez
      if (_syncingUser != userId) return running.then((_) => syncFromCloud(userId, userEmail));
      return _syncQueued ??= running.then((_) {
        _syncQueued = null;
        return syncFromCloud(userId, userEmail);
      });
    }
    final next = _syncFromCloud(userId, userEmail);
    _syncing = next;
    _syncingUser = userId;
    next.whenComplete(() {
      if (identical(_syncing, next)) {
        _syncing = null;
        _syncingUser = null;
      }
    }).ignore();
    return next;
  }

  Future<SyncResult> _syncFromCloud(String userId, [String? userEmail]) async {
    if (MaintenanceService.instance.cloudPaused) {
      return const SyncResult(success: false, errorMessage: 'La nube está en mantenimiento. Tus datos se guardan en este equipo.');
    }
    try {
      if (!_isInitialized && debugClient == null) {
        final ok = await initialize();
        if (!ok) {
          return const SyncResult(
            success: false,
            errorMessage: 'Supabase no está inicializado.',
          );
        }
      }

      // Subir antes de bajar: la descarga reemplaza filas locales y borraría
      // cambios que todavía no llegaron a la nube (por ejemplo, ventas sin conexión)
      await _initialUploadOnce();
      await _backfillReceiptsOnce();
      final pending = await flushPendingSync();
      if (pending != 0) {
        return const SyncResult(
          success: false,
          errorMessage: 'Hay cambios sin enviar a la nube; se descargará cuando se envíen.',
        );
      }

      // Lo de este equipo que la nube no aceptó todavía (0.18.24): bajar no lo pisa
      final held = await SyncQueue.instance.heldRecords();

      final db = await AppDatabase.instance.database;
      try {
        await db.execute('PRAGMA foreign_keys = OFF');
      } catch (_) {}

      // Las tablas grandes se guardan de una (0.18.35): fila por fila, un negocio con miles
      // de ventas demoraba minutos en un equipo nuevo
      int businessesCount = 0;
      int productsCount = 0;
      int customersCount = 0;
      int salesCount = 0;

      // 1. Descargar Empresas
      try {
        final List<dynamic> cloudBusinesses = await CloudPages.all(client!, 'businesses', eq: {'is_deleted': 0});
        final lateBusinesses = await LateColumns.waiting('businesses');
        final resend = <String>[];

        for (final b in cloudBusinesses) {
          final existing = await db.query('businesses', where: 'id = ?', whereArgs: [b['id']], limit: 1);
          final existingUserId = existing.isNotEmpty ? existing.first['user_id'] as String? : null;

          final rawBizUserId = b['user_id']?.toString().trim();
          final targetUserId = (rawBizUserId != null && rawBizUserId.isNotEmpty)
              ? rawBizUserId
              : (existingUserId ?? (userId.trim().isNotEmpty ? userId.trim() : 'remote_owner'));

          // Asegurar que el usuario exista en la tabla local 'users' para preservar integridad referencial (FK)
          final userCheck = await db.query('users', where: 'id = ?', whereArgs: [targetUserId], limit: 1);
          if (userCheck.isEmpty) {
            await db.insert(
              'users',
              {
                'id': targetUserId,
                'email': targetUserId == userId
                    ? (userEmail ?? '$targetUserId@stockealo.local')
                    : '$targetUserId@stockealo.remote',
                'password': 'EXTERNAL_OR_REMOTE_USER',
                'name': targetUserId == userId ? 'Usuario' : 'Propietario Cloud',
                'created_at': DateTime.now().toIso8601String(),
              },
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
          }

          if (existing.isNotEmpty && held.contains('businesses:${b['id']}')) continue;
          await db.insert(
            'businesses',
            {
              'id': b['id'],
              'user_id': targetUserId,
              'name': b['name'],
              'currency': b['currency'] ?? 'COP',
              'country': b['country'] ?? 'CO',
              'time_zone': b['time_zone'],
              'icon': b['icon'],
              'color': b['color'],
              'logo_url': b['logo_url'],
              'cash_register_enabled': b['cash_register_enabled'] == true ? 1 : 0,
              'services_enabled': b['services_enabled'] == true ? 1 : 0,
              'service_type': b['service_type'],
              'service_messages': b['service_messages'] == null
                  ? null
                  : (b['service_messages'] is String ? b['service_messages'] : jsonEncode(b['service_messages'])),
              'services_schedule': b['services_schedule'],
              'services_multi': b['services_multi'] == true ? 1 : 0,
              'ticket_info': b['ticket_info'],
              'cash_close_days': (b['cash_close_days'] as num?)?.toInt() ?? 1,
              // «Avisos de stock» (0.18.37); si la nube no lo tiene, lo del equipo
              'stock_alerts': b.containsKey('stock_alerts') && !lateBusinesses.contains(b['id'])
                  ? (b['stock_alerts'] == false ? 0 : 1)
                  : (existing.isEmpty ? 1 : existing.first['stock_alerts'] ?? 1),
              'is_deleted': (b['is_deleted'] as int?) ?? 0,
              'deleted_at': b['deleted_at'],
              'created_at': b['created_at'] ?? DateTime.now().toIso8601String(),
              'is_synced': 1,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          businessesCount++;
          if (b.containsKey('stock_alerts') && lateBusinesses.contains(b['id'])) resend.add(b['id'] as String);
        }
        await _resendLate('businesses', resend, upsertBusinessToCloud);
      } catch (e) {
        debugPrint('Error descargando empresas de Supabase: $e');
      }

      // 1.0.1 Papelera en todos los equipos (0.18.9): los negocios borrados en los
      // últimos 7 días bajan marcados como borrados. Así desaparecen también de los
      // otros equipos, y la papelera del DUEÑO los muestra en cualquier equipo. A los
      // demás miembros no les salen en su papelera (no pueden recuperarlos).
      try {
        await _downloadTrashedBusinesses(db, userId, userEmail);
      } catch (e) {
        debugPrint('Error bajando la papelera de negocios: $e');
      }

      // 1.1 Descargar Categorías
      try {
        final List<dynamic> cloudCategories = await CloudPages.all(client!, 'categories');
        // «Avisar cuando quede poco» (0.18.12): si la nube no tiene la columna, lo del celular
        final localAlerts = {
          for (final r in await db.query('categories', columns: ['id', 'stock_alert'])) r['id'] as String: r['stock_alert'],
        };
        for (final c in cloudCategories) {
          if (held.contains('categories:${c['id']}')) continue;
          await db.insert(
            'categories',
            {
              'id': c['id'],
              'business_id': c['business_id'],
              'name': c['name'],
              'color_hex': c['color_hex'] ?? '0xFF059669',
              'icon': c['icon'],
              'stock_alert': (c as Map).containsKey('stock_alert') ? (c['stock_alert'] == false ? 0 : 1) : (localAlerts[c['id']] ?? 1),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      } catch (e) {
        debugPrint('Error descargando categorías de Supabase: $e');
      }

      // 1.2 Descargar Miembros de equipo
      int membersCount = 0;
      try {
        // Roles del negocio (0.15.0): antes que los miembros, que pueden tener uno propio
        try {
          // Solo se agregan o actualizan: un rol creado sin conexión que aún no sube no se pierde
          final List<dynamic> cloudRoles = await CloudPages.all(client!, 'business_roles');
          for (final r in cloudRoles) {
            final row = Map<String, dynamic>.from(r as Map);
            if (held.contains('business_roles:${row['id']}')) continue;
            await db.insert(
              'business_roles',
              {
                'id': row['id'],
                'business_id': row['business_id'],
                'name': row['name'],
                'base_role': row['base_role'] ?? 'CASHIER',
                'builtin': row['builtin'],
                'perms': jsonEncode(row['perms'] ?? const []),
                'limits': jsonEncode(row['limits'] ?? const {}),
                'template_id': row['template_id'],
                'created_at': row['created_at'] ?? DateTime.now().toIso8601String(),
                'updated_at': row['updated_at'] ?? DateTime.now().toIso8601String(),
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        } catch (e) {
          debugPrint('No se pudieron bajar los roles del negocio: $e');
        }
        // Lotes con vencimiento y cambios con el proveedor (0.16.0, fase 2b)
        for (final (table, cols) in const [
          ('product_lots', ['id', 'business_id', 'product_id', 'code', 'expires_on', 'quantity', 'initial_quantity', 'cost', 'source', 'purchase_id', 'status', 'created_at', 'updated_at', 'branch_id']),
          ('lot_exchanges', ['id', 'business_id', 'product_id', 'product_name', 'lot_id', 'supplier_id', 'supplier_name', 'quantity', 'status', 'new_lot_id', 'created_at', 'closed_at']),
        ]) {
          try {
            final List<dynamic> rows = await CloudPages.all(client!, table);
            for (final r in rows) {
              final row = Map<String, dynamic>.from(r as Map);
              if (held.contains('$table:${row['id']}')) continue;
              await db.insert(table, {for (final k in cols) k: row[k] is bool ? (row[k] == true ? 1 : 0) : row[k]},
                  conflictAlgorithm: ConflictAlgorithm.replace);
            }
          } catch (e) {
            debugPrint('No se pudo bajar $table: $e');
          }
        }
        // Metas de ventas (0.16.0): cada persona baja las del negocio y las suyas
        try {
          final List<dynamic> cloudGoals = await CloudPages.all(client!, 'sales_goals');
          for (final g in cloudGoals) {
            final row = Map<String, dynamic>.from(g as Map);
            if (held.contains('sales_goals:${row['id']}')) continue;
            await db.insert(
              'sales_goals',
              {
                for (final k in const ['id', 'business_id', 'period', 'member_user_id', 'member_name', 'starts_on', 'created_at', 'updated_at'])
                  k: row[k] == null ? null : '${row[k]}',
                'amount': (row['amount'] as num?)?.toDouble() ?? 0,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        } catch (e) {
          debugPrint('No se pudieron bajar las metas de ventas: $e');
        }
        final List<dynamic> cloudMembers = await CloudPages.all(client!, 'business_members');
        for (final m in cloudMembers) {
          if (held.contains('business_members:${m['id']}')) continue;
          final rawUserId = m['user_id'] as String?;
          final memberEmail = (m['user_email'] ?? m['email'] ?? '').toString().trim().toLowerCase();
          String? resolvedUserId = (rawUserId != null && rawUserId.trim().isNotEmpty) ? rawUserId.trim() : null;
          if (resolvedUserId == null && userEmail != null && memberEmail == userEmail.trim().toLowerCase()) {
            resolvedUserId = userId;
          }
          final memberRole = (m['role'] ?? 'CASHIER').toString().toUpperCase();
          var memberName = (m['user_name'] ?? m['name']) as String?;

          // Si el nombre descargado está vacío o es solo el prefijo del correo, buscar el nombre real en users
          if (memberName == null || memberName.trim().isEmpty || memberName.trim().toLowerCase() == memberEmail.split('@').first.toLowerCase()) {
            final uRows = await db.query('users', columns: ['name'], where: 'LOWER(email) = ? OR id = ?', whereArgs: [memberEmail, resolvedUserId ?? ''], limit: 1);
            if (uRows.isNotEmpty && uRows.first['name'] != null && (uRows.first['name'] as String).trim().isNotEmpty) {
              memberName = (uRows.first['name'] as String).trim();
            }
          }
          if (memberName == null || memberName.trim().isEmpty) {
            memberName = memberEmail.split('@').first;
          }

          // Si el miembro es el usuario autenticado y su nombre en el perfil es real, sincronizarlo a Supabase
          if (userEmail != null && memberEmail == userEmail.trim().toLowerCase() && memberName != memberEmail.split('@').first) {
            try {
              await client!.rpc('link_my_memberships', params: {'p_name': memberName});
            } catch (e) {
              debugPrint('No se pudo vincular la membresía en Supabase: $e');
            }
          }
          await db.insert(
            'business_members',
            {
              'id': m['id'],
              'business_id': m['business_id'],
              'user_id': resolvedUserId,
              'email': memberEmail,
              'name': memberName,
              'role': memberRole,
              'role_id': m['role_id'],
              'access_schedule': m['access_schedule'],
              // Sede donde trabaja (0.18.0); vacía = Principal
              'branch_id': m['branch_id'],
              'status': 'ACTIVE',
              'created_at': m['created_at'] ?? DateTime.now().toIso8601String(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );

          // Si el miembro descargado es OWNER, asegurar que el negocio local reconozca a este dueño auténtico
          if (memberRole == 'OWNER') {
            final ownerIdToSet = resolvedUserId ?? rawUserId;
            if (ownerIdToSet != null && ownerIdToSet.trim().isNotEmpty) {
              final ownerUserCheck = await db.query('users', where: 'id = ?', whereArgs: [ownerIdToSet.trim()], limit: 1);
              if (ownerUserCheck.isEmpty) {
                await db.insert(
                  'users',
                  {
                    'id': ownerIdToSet.trim(),
                    'email': memberEmail.isNotEmpty ? memberEmail : '${ownerIdToSet.trim()}@stockealo.remote',
                    'password': 'EXTERNAL_OR_REMOTE_USER',
                    'name': memberName,
                    'created_at': DateTime.now().toIso8601String(),
                  },
                  conflictAlgorithm: ConflictAlgorithm.ignore,
                );
              }
              await db.update(
                'businesses',
                {'user_id': ownerIdToSet.trim()},
                where: 'id = ?',
                whereArgs: [m['business_id']],
              );
            }
          }
          membersCount++;
        }
      } catch (e) {
        debugPrint('Error descargando miembros de Supabase: $e');
      }

      // 2. Descargar Productos
      try {
        final List<dynamic> cloudProducts = await CloudPages.all(client!, 'products');
        // Lo que la nube no guardaba antes (variantes, descripción) no se pierde al reescribir
        final localExtras = <String, Map<String, Object?>>{
          for (final r in await db.query('products', columns: ['id', 'stock', 'has_variants', 'description', 'supplier_id', 'compare_price', 'brand', 'tracks_expiry', 'price_tiers', 'stock_alert', ...LateColumns.product]))
            r['id'] as String: r,
        };
        final lateProducts = await LateColumns.waiting('products');
        final resend = <String>[];
        await db.transaction((txn) async {
          for (final p in cloudProducts) {
            if (held.contains('products:${p['id']}')) continue;
            final local = localExtras[p['id']];
            final localHasVariants = (local?['has_variants'] as int? ?? 0) == 1;
            await txn.insert(
              'products',
              {
                'id': p['id'],
                'business_id': p['business_id'],
                'code': p['sku'] ?? '',
                'name': p['name'],
                'description': p['description'] ?? local?['description'],
                'has_variants': (p['has_variants'] == true || localHasVariants) ? 1 : 0,
                'supplier_id': p.containsKey('supplier_id') ? p['supplier_id'] : local?['supplier_id'],
                'compare_price': p.containsKey('compare_price') ? p['compare_price'] : local?['compare_price'],
                'brand': p.containsKey('brand') ? p['brand'] : local?['brand'],
                'tracks_expiry': p.containsKey('tracks_expiry') ? (p['tracks_expiry'] == true ? 1 : 0) : (local?['tracks_expiry'] ?? 0),
                // Precio por cantidad (0.17.0): la nube guarda la lista; sin la columna, se queda lo del celular
                'price_tiers': p.containsKey('price_tiers') ? PriceTier.encode(PriceTier.parse(p['price_tiers'])) : local?['price_tiers'],
                'category': p['category'] ?? 'General',
                'purchase_price': (p['cost_price'] as num?)?.toDouble() ?? 0.0,
                'sale_price': (p['sale_price'] as num?)?.toDouble() ?? 0.0,
                'stock': held.contains('stock:${p['id']}') && local != null
                    ? local['stock']
                    : (p['current_stock'] as num?)?.toInt() ?? 0,
                'min_stock': (p['min_stock_alert'] as num?)?.toInt() ?? 0,
                // «Avisar cuando quede poco» (0.18.12); sin la columna, lo del celular
                'stock_alert': p.containsKey('stock_alert') ? (p['stock_alert'] == false ? 0 : 1) : (local?['stock_alert'] ?? 1),
                // Paquetes e insumos (0.18.37)
                ...LateColumns.productToLocal(Map<String, dynamic>.from(p as Map), local, keepLocal: lateProducts.contains(p['id'])),
                'photo_path': p['image_url'],
                'is_active': 1,
                'created_at': p['created_at'] ?? DateTime.now().toIso8601String(),
                'updated_at': p['created_at'] ?? DateTime.now().toIso8601String(),
                'is_synced': 1,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
            productsCount++;
            if (p.containsKey('pack_units') && lateProducts.contains(p['id'])) resend.add(p['id'] as String);
          }
        });
        await _resendLate('products', resend, upsertProductToCloud);
      } catch (e) {
        debugPrint('Error descargando productos de Supabase: $e');
      }

      // 2.1 Descargar variantes (tallas, colores…)
      try {
        final List<dynamic> cloudVariants = await CloudPages.all(client!, 'product_variants');
        final idsByProduct = <String, Set<String>>{};
        await db.transaction((txn) async {
          for (final v in cloudVariants) {
            final row = Map<String, dynamic>.from(v as Map);
            if (held.contains('products:${row['product_id']}')) continue;
            idsByProduct.putIfAbsent(row['product_id'] as String, () => {}).add(row['id'] as String);
            if (held.contains('product_variants:${row['id']}')) continue;
            await txn.insert(
              'product_variants',
              {
                'id': row['id'],
                'business_id': row['business_id'],
                'product_id': row['product_id'],
                'attribute_name': row['attribute_name'] ?? 'Talla',
                'attribute_value': row['attribute_value'] ?? '',
                'attribute2_name': row['attribute2_name'],
                'attribute2_value': row['attribute2_value'],
                'color_hex': row['color_hex'],
                'color_hex2': row['color_hex2'],
                'image_url': row['image_url'],
                'sku_or_barcode': row['sku_or_barcode'],
                'stock': (row['stock'] as num?)?.toInt() ?? 0,
                'additional_price': (row['additional_price'] as num?)?.toDouble() ?? 0.0,
                'sort_order': (row['sort_order'] as num?)?.toInt(),
                'created_at': row['created_at'] ?? DateTime.now().toIso8601String(),
                'updated_at': row['updated_at'] ?? DateTime.now().toIso8601String(),
                'is_synced': 1,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
          // Se sube antes de bajar, así que lo que falta en la nube se borró en otro equipo
          for (final entry in idsByProduct.entries) {
            final keep = entry.value.toList();
            final marks = List.filled(keep.length, '?').join(', ');
            await txn.delete(
              'product_variants',
              where: 'product_id = ? AND id NOT IN ($marks)',
              whereArgs: [entry.key, ...keep],
            );
          }
        });
        await AppDatabase.repairVariantFlags(db);
      } catch (e) {
        debugPrint('Error descargando variantes de Supabase: $e');
      }

      // 3. Descargar Clientes
      try {
        final List<dynamic> cloudCustomers = await CloudPages.all(client!, 'customers');
        final localDebts = {
          for (final r in await db.query('customers', columns: ['id', 'debt_balance'])) r['id'] as String: r['debt_balance'],
        };
        await db.transaction((txn) async {
          for (final c in cloudCustomers) {
            if (held.contains('customers:${c['id']}')) continue;
            await txn.insert(
              'customers',
              {
                'id': c['id'],
                'business_id': c['business_id'],
                'name': c['name'],
                'phone': c['phone'],
                'address': c['address'],
                'debt_balance': (held.contains('debts:${c['id']}') ? localDebts[c['id']] : null) ??
                    (c['debt_balance'] as num?)?.toDouble() ??
                    0.0,
                'created_at': c['created_at'] ?? DateTime.now().toIso8601String(),
                'is_synced': 1,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
            customersCount++;
          }
        });
      } catch (e) {
        debugPrint('Error descargando clientes de Supabase: $e');
      }

      // 3.1 Fiados por sede (0.18.12): lo que se debe en cada sede extra. Si la nube
      // todavía no tiene la tabla, se queda lo del celular
      try {
        final List<dynamic> cloudDebts = await CloudPages.all(client!, 'customer_branch_debts', key: ['customer_id', 'branch_id']);
        await db.transaction((txn) async {
          bool keep(Object? customerId) => held.contains('debts:$customerId') || held.contains('customers:$customerId');
          for (final r in await txn.query('customer_branch_debts', distinct: true, columns: ['customer_id'])) {
            if (keep(r['customer_id'])) continue;
            await txn.delete('customer_branch_debts', where: 'customer_id = ?', whereArgs: [r['customer_id']]);
          }
          for (final d in cloudDebts) {
            if (keep(d['customer_id'])) continue;
            await txn.insert('customer_branch_debts', {
              'customer_id': d['customer_id'],
              'branch_id': d['branch_id'],
              'business_id': d['business_id'],
              'balance': (d['balance'] as num?)?.toDouble() ?? 0.0,
              'updated_at': d['updated_at'],
            });
          }
        });
      } catch (e) {
        debugPrint('Fiados por sede sin bajar: $e');
      }

      // 4. Descargar Ventas
      try {
        final List<dynamic> cloudSales = await CloudPages.all(client!, 'sales');
        // La foto vive solo en el equipo; comprobante, vendedor y descuento llegan de la
        // nube desde la 0.16.6 y, si la nube no los tiene, se conservan los del equipo
        final localSales = <String, Map<String, Object?>>{
          for (final r in await db.query('sales', columns: [
            'id', 'variant_id', 'variant_name', 'seller_name', 'invoice_number', 'product_photo_path', 'discount_amount',
            'service_id', 'work_order_id', 'staff_ids', 'voided_at', 'void_reason', 'voided_by', 'payment_split',
            'promotion_id', 'promotion_name', 'promotion_discount', 'delivery_status', 'delivery_note', 'delivered_at',
            'return_of', 'line_discount', 'pack_units', 'transfer_bank', 'transfer_ref', 'payment_method', 'delivery_fee', 'paid_at', 'notes',
          ]))
            r['id'] as String: r,
        };
        await db.transaction((txn) async {
          for (final s in cloudSales) {
            if (held.contains('sales:${s['id']}')) continue;
            final local = localSales[s['id']];
            final qty = (s['quantity'] as num?)?.toInt() ?? 1;
            final unitCost = (s['unit_cost'] as num?)?.toDouble() ?? 0.0;
            final unitPrice = (s['unit_price'] as num?)?.toDouble() ?? 0.0;
            var totalAmount = (s['total_amount'] as num?)?.toDouble() ?? (s['total'] as num?)?.toDouble() ?? 0.0;
            if (totalAmount <= 0.0 && unitPrice > 0.0) {
              totalAmount = unitPrice * qty;
            }

            // Resolver nombre del producto y precios de respaldo desde SQLite si faltan
            String prodName = (s['product_name'] as String?)?.trim() ?? '';
            final prodId = s['product_id'] as String?;
            var calcTotalCost = unitCost * qty;

            if (prodId != null) {
              final prodRows = await txn.query(
                'products',
                columns: ['name', 'sale_price', 'purchase_price'],
                where: 'id = ?',
                whereArgs: [prodId],
                limit: 1,
              );
              if (prodRows.isNotEmpty) {
                if (prodName.isEmpty || prodName.toLowerCase() == 'producto') {
                  final foundName = prodRows.first['name'] as String?;
                  if (foundName != null && foundName.trim().isNotEmpty) {
                    prodName = foundName.trim();
                  }
                }
                if (totalAmount <= 0.0) {
                  final fallbackSalePrice = (prodRows.first['sale_price'] as num?)?.toDouble() ?? 0.0;
                  totalAmount = fallbackSalePrice * qty;
                }
                if (calcTotalCost <= 0.0) {
                  final fallbackCostPrice = (prodRows.first['purchase_price'] as num?)?.toDouble() ?? 0.0;
                  calcTotalCost = fallbackCostPrice * qty;
                }
              }
            }
            if (prodName.isEmpty) prodName = 'Producto';

            // Resolver nombre del cliente si está referenciado
            String? custName = (s['customer_name'] as String?)?.trim();
            final custId = s['customer_id'] as String?;
            if ((custName == null || custName.isEmpty) && custId != null) {
              final custRows = await txn.query('customers', columns: ['name'], where: 'id = ?', whereArgs: [custId], limit: 1);
              if (custRows.isNotEmpty) {
                custName = custRows.first['name'] as String?;
              }
            }

            // Comprobar existencia de claves foráneas antes de insertar venta
            String? validProdId = prodId;
            if (validProdId != null) {
              final pExists = await txn.query('products', columns: ['id'], where: 'id = ?', whereArgs: [validProdId], limit: 1);
              if (pExists.isEmpty) validProdId = null;
            }
            String? validCustId = custId;
            if (validCustId != null) {
              final cExists = await txn.query('customers', columns: ['id'], where: 'id = ?', whereArgs: [validCustId], limit: 1);
              if (cExists.isEmpty) validCustId = null;
            }

            await txn.insert(
              'sales',
              {
                'id': s['id'],
                'business_id': s['business_id'],
                'product_id': validProdId,
                'product_name': prodName,
                'quantity': qty,
                'customer_id': validCustId,
                'customer_name': custName,
                'date': s['sale_date'] ?? DateTime.now().toIso8601String(),
                'total': totalAmount,
                'total_cost': calcTotalCost,
                'net_profit': totalAmount - calcTotalCost,
                // Cobrado al entregar en este equipo y todavía sin subir (0.18.22): no vuelve atrás
                'payment_method':
                    (s['paid_at'] == null && local?['paid_at'] != null ? local!['payment_method'] : s['payment_method']) ?? 'Efectivo',
                'paid_at': s['paid_at'] ?? local?['paid_at'],
                'delivery_fee': s['delivery_fee'] ?? local?['delivery_fee'] ?? 0.0,
                'payment_status': 'PAGADO',
                // De qué pedido de la tienda salió (0.18.27); las demás notas viven solo en el equipo
                'notes': s['notes'] ?? local?['notes'],
                'created_at': s['sale_date'] ?? DateTime.now().toIso8601String(),
                'variant_id': s['variant_id'] ?? local?['variant_id'],
                'variant_name': s['variant_name'] ?? local?['variant_name'],
                // Se vendió por paquete (0.18.37)
                'pack_units': s['pack_units'] ?? local?['pack_units'],
                'service_id': s['service_id'] ?? local?['service_id'],
                'work_order_id': s['work_order_id'] ?? local?['work_order_id'],
                'staff_ids': s['staff_ids'] ?? local?['staff_ids'],
                // Anulada en este equipo o en otro: no se pierde al descargar
                'voided_at': s['voided_at'] ?? local?['voided_at'],
                'void_reason': s['void_reason'] ?? local?['void_reason'],
                'voided_by': s['voided_by'] ?? local?['voided_by'],
                'payment_split': s['payment_split'] ?? local?['payment_split'],
                'promotion_id': s['promotion_id'] ?? local?['promotion_id'],
                'promotion_name': s['promotion_name'] ?? local?['promotion_name'],
                'promotion_discount': s['promotion_discount'] ?? local?['promotion_discount'] ?? 0.0,
                'delivery_status': s['delivery_status'] ?? local?['delivery_status'],
                'delivery_note': s['delivery_note'] ?? local?['delivery_note'],
                'delivered_at': s['delivered_at'] ?? local?['delivered_at'],
                // De qué venta es una devolución (0.16.5): sin esto, al recargar la
                // devolución se mezclaba con su venta y se podía devolver de más
                'return_of': s['return_of'] ?? local?['return_of'],
                // Desde la 0.16.6 la nube también los guarda: llegan a los otros equipos
                'seller_name': s['seller_name'] ?? local?['seller_name'],
                'invoice_number': s['invoice_number'] ?? local?['invoice_number'],
                'product_photo_path': local?['product_photo_path'],
                // Sede (0.18.0); vacía = Principal
                'branch_id': s['branch_id'] ?? local?['branch_id'],
                'discount_amount': (((s['discount_amount'] as num?) ?? 0) > 0 ? s['discount_amount'] : null) ??
                    local?['discount_amount'] ??
                    0.0,
                // 0.18.11: lo bajado a mano en la línea; si la nube no lo tiene, el del equipo
                'line_discount': (((s['line_discount'] as num?) ?? 0) > 0 ? s['line_discount'] : null) ??
                    local?['line_discount'] ??
                    0.0,
                // 0.18.12: banco y referencia de la transferencia
                'transfer_bank': s['transfer_bank'] ?? local?['transfer_bank'],
                'transfer_ref': s['transfer_ref'] ?? local?['transfer_ref'],
                'is_synced': 1,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
            salesCount++;
          }
        });
      } catch (e) {
        debugPrint('Error descargando ventas de Supabase: $e');
      }

      // 5. Descargar proveedores y entradas de mercancía
      try {
        final List<dynamic> cloudSuppliers = await CloudPages.all(client!, 'suppliers');
        for (final row in cloudSuppliers) {
          if (held.contains('suppliers:${(row as Map)['id']}')) continue;
          await db.insert('suppliers', supplierLocalRow(Map<String, dynamic>.from(row)),
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
        final List<dynamic> cloudPurchases = await CloudPages.all(client!, 'purchases');
        await db.transaction((txn) async {
          for (final row in cloudPurchases) {
            if (held.contains('purchases:${(row as Map)['id']}')) continue;
            await txn.insert('purchases', purchaseLocalRow(Map<String, dynamic>.from(row)),
                conflictAlgorithm: ConflictAlgorithm.replace);
          }
        });
      } catch (e) {
        debugPrint('Error descargando proveedores de Supabase: $e');
      }
      try {
        final List<dynamic> cloudOrders = await CloudPages.all(client!, 'supplier_orders');
        for (final row in cloudOrders) {
          if (held.contains('supplier_orders:${(row as Map)['id']}')) continue;
          await db.insert('supplier_orders', orderLocalRow(Map<String, dynamic>.from(row)),
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
      } catch (e) {
        debugPrint('Error descargando pedidos a proveedores: $e');
      }

      // 6. Negocios de servicios: catálogo, empleados y tablero
      for (final (table, bools) in const [
        ('services', ['is_active']),
        ('staff', ['is_active']),
        ('work_orders', <String>[]),
        ('staff_attendance', <String>[]),
        ('commissions', <String>[]),
        ('staff_payouts', <String>[]),
        ('cash_sessions', <String>[]),
        ('cash_movements', <String>[]),
        ('promotions', ['is_active']),
        ('appointments', <String>[]),
      ]) {
        try {
          final List<dynamic> rows = await CloudPages.all(client!, table);
          await db.transaction((txn) async {
            for (final row in rows) {
              final map = Map<String, dynamic>.from(row as Map);
              if (held.contains('$table:${map['id']}')) continue;
              await insertKnownColumns(
                txn,
                table,
                switch (table) {
                  'work_orders' => workOrderLocalRow(map),
                  'services' => serviceLocalRow(map),
                  'staff_attendance' => attendanceLocalRow(map),
                  'cash_sessions' => cashSessionLocalRow(map),
                  'cash_movements' => cashMovementLocalRow(map),
                  _ => intRow(map, bools),
                },
              );
            }
          });
        } catch (e) {
          debugPrint('Error descargando $table: $e');
        }
      }

      return SyncResult(
        success: true,
        businessesCount: businessesCount,
        productsCount: productsCount,
        customersCount: customersCount,
        salesCount: salesCount,
        membersCount: membersCount,
      );
    } catch (e) {
      return SyncResult(
        success: false,
        errorMessage: 'Error al descargar datos: $e',
      );
    } finally {
      try {
        final db = await AppDatabase.instance.database;
        await db.execute('PRAGMA foreign_keys = ON');
      } catch (_) {}
    }
  }

  // ---------------------------------------------------------------------------
  // Escrituras a la nube
  //
  // Cada método público guarda el cambio en la cola local (SyncQueue) y luego
  // intenta enviarla. Si no hay conexión el cambio queda pendiente y se reintenta
  // en la próxima escritura, al iniciar sesión o al volver a la app. Lo que la nube
  // rechaza se aparta y no frena a los demás (0.18.24).
  // ---------------------------------------------------------------------------

  /// Una sola vez por cuenta (0.16.6, decisión N1): sube el comprobante, el vendedor y
  /// el descuento de las ventas que ya estaban en este equipo, porque antes la nube no
  /// los guardaba. Solo llena las ventas que en la nube no tienen comprobante: nunca
  /// reescribe la venta entera, así no pisa una anulación hecha en otro equipo.
  Future<void> _backfillReceiptsOnce() async {
    const key = 'receipts_backfill_0166';
    try {
      if (!(await isCloudSyncEnabled())) return;
      final db = client;
      if (db == null || db.auth.currentSession == null) return;
      final local = AppDatabase.instance;
      if (await local.getSetting(key) != null) return;
      final rows = await (await local.database).query(
        'sales',
        columns: ['id', 'invoice_number', 'seller_name', 'discount_amount'],
        where: "is_synced = 1 AND ((invoice_number IS NOT NULL AND invoice_number <> '') OR "
            "(seller_name IS NOT NULL AND seller_name <> '') OR discount_amount > 0)",
      );
      var ok = true;
      for (final r in rows) {
        try {
          final fields = receiptCloudFields(r);
          if (fields.isEmpty) continue;
          await db.from('sales').update(fields).eq('id', r['id'] as String).isFilter('invoice_number', null);
        } catch (e) {
          // La nube todavía no tiene las columnas (migración sin aplicar): se intenta otro día
          if (e.toString().contains('42703') || e.toString().contains('invoice_number')) return;
          ok = false;
        }
      }
      if (ok) await local.setSetting(key, '1');
    } catch (e) {
      debugPrint('No se pudieron subir los comprobantes guardados: $e');
    }
  }

  /// Comprobante, vendedor y descuento de una venta, solo los que tienen algo (0.16.6)
  static Map<String, dynamic> receiptCloudFields(Map<String, Object?> s) => {
        if ((s['invoice_number'] as String?)?.trim().isNotEmpty == true) 'invoice_number': s['invoice_number'],
        if ((s['seller_name'] as String?)?.trim().isNotEmpty == true) 'seller_name': s['seller_name'],
        if (((s['discount_amount'] as num?) ?? 0) > 0) 'discount_amount': s['discount_amount'],
      };

  /// Una sola vez por cuenta: sube todo lo local. Cubre los datos creados antes de
  /// que existiera la cola; desde entonces solo se envían los cambios.
  Future<void> _initialUploadOnce() async {
    const key = 'initial_upload_done';
    try {
      if (!(await isCloudSyncEnabled())) return;
      if (await AppDatabase.instance.getSetting(key) != null) return;
      final result = await syncToCloud();
      if (result.success) await AppDatabase.instance.setSetting(key, '1');
    } catch (e) {
      debugPrint('Error en la subida inicial: $e');
    }
  }

  /// Escrituras en curso; varias pantallas las lanzan sin esperarlas
  final Set<Future<void>> _pendingWrites = {};

  /// Espera a que terminen las escrituras lanzadas sin esperar. Las pruebas lo usan
  /// antes de cerrar o borrar la base local, que esas escrituras todavía leen, y el
  /// estado Pro, para no preguntar por un negocio que todavía no llega a la nube.
  /// La app misma cerró la sesión (borrar la cuenta): no es la nube la que la cerró.
  /// Se vuelve a false al entrar (0.18.6)
  static bool intentionalSignOut = false;

  // Con async el tipo real es Future<void>: así `.timeout(onTimeout: () {})` no falla
  // en la web (antes era Future<List<void>> y la espera de Pro se caía, 0.18.13)
  Future<void> waitForPendingWrites() async {
    // Una escritura puede empezar otra (el registro de actividad sube al terminar)
    while (_pendingWrites.isNotEmpty) {
      final batch = _pendingWrites.toList();
      await Future.wait(batch);
      _pendingWrites.removeAll(batch);
    }
  }

  /// Suma a [waitForPendingWrites] un trabajo que nadie espera (0.18.22)
  Future<void> track(Future<void> work) {
    _pendingWrites.add(work);
    return work.whenComplete(() => _pendingWrites.remove(work));
  }

  Future<void> _write(String operation, Map<String, dynamic> payload) {
    return track(_enqueueAndFlush(operation, payload));
  }

  Future<void> _enqueueAndFlush(String operation, Map<String, dynamic> payload) async {
    if (!(await isCloudSyncEnabled())) return;
    try {
      // Hora de la edición: la nube descarta ediciones más viejas que la guardada
      final stamped = {...payload, _editedAtKey: DateTime.now().toUtc().toIso8601String()};
      await SyncQueue.instance.enqueue(operation, stamped);
    } catch (e) {
      debugPrint('No se pudo encolar "$operation": $e');
      return;
    }
    await flushPendingSync();
  }

  /// Renueva la sesión si ya venció o está por vencer. En la web, con la pestaña en
  /// segundo plano, el navegador frena la renovación automática y las consultas
  /// salían con 401 (sesión vencida) hasta que se renovaba sola minutos después.
  Future<void> ensureFreshSession() async {
    final auth = client?.auth;
    final expiresAt = auth?.currentSession?.expiresAt;
    if (auth == null || expiresAt == null) return;
    final expiry = DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000);
    if (expiry.difference(DateTime.now()) > const Duration(minutes: 1)) return;
    try {
      await auth.refreshSession();
    } catch (e) {
      debugPrint('No se pudo renovar la sesión: $e');
    }
  }

  /// Solo pruebas: reemplaza el envío, para probar con una nube que no responde
  @visibleForTesting
  Future<int> Function()? flushForTest;

  /// Envía los cambios pendientes. Devuelve cuántos siguen sin enviarse (-1 si falló).
  Future<int> flushPendingSync() async {
    if (flushForTest case final f?) return f();
    try {
      if (!(await isCloudSyncEnabled())) return 0;
      // En mantenimiento los cambios quedan en la cola y salen al terminar
      if (MaintenanceService.instance.cloudPaused) return await SyncQueue.instance.pendingCount();
      if (!_isInitialized) await initialize();
      // Sin sesión, RLS rechazaría todo: se espera al próximo inicio de sesión
      if (client?.auth.currentSession == null) return await SyncQueue.instance.pendingCount();
      await ensureFreshSession();
      final left = await SyncQueue.instance.flush(_send, exists: _existsInCloud);
      // Lo apartado también se reintenta solo, cada vez más espaciado (0.18.24)
      _scheduleRetry(left > 0 || SyncQueue.instance.status.value.failed > 0);
      return left;
    } catch (e) {
      debugPrint('Error enviando cambios pendientes: $e');
      if (SyncQueue.isNetworkError(e)) await SyncQueue.instance.refreshStatus(offline: true);
      _scheduleRetry(true);
      return -1;
    }
  }

  Future<bool> _existsInCloud(String table, String id) async =>
      (await client!.from(table).select('id').eq('id', id).limit(1)).isNotEmpty;

  /// Mientras quede algo sin subir, se reintenta solo cada 30 s: así lo hecho sin
  /// conexión sube cuando vuelve, sin tocar nada (0.13.4)
  Timer? _retryTimer;
  static const retryEvery = Duration(seconds: 30);

  void _scheduleRetry(bool pending) {
    if (!pending) {
      _retryTimer?.cancel();
      _retryTimer = null;
      return;
    }
    _retryTimer ??= Timer.periodic(retryEvery, (_) => flushPendingSync());
  }

  static const String _editedAtKey = '_edited_at';

  /// Actualiza una fila existente sin tocar [keepColumns] (valores que se ajustan
  /// por diferencia, como stock o deuda) y, si la fila no existe, la crea completa.
  /// Si la nube descartó la edición por ser más vieja, el insert no hace nada.
  Future<void> _updateOrInsert(
    SupabaseClient db,
    String table,
    Map<String, dynamic> row, {
    required List<String> keepColumns,
  }) async {
    final changes = Map<String, dynamic>.from(row)..removeWhere((k, _) => keepColumns.contains(k) || k == 'id');
    final updated = await db.from(table).update(changes).eq('id', row['id'] as String).select('id');
    if (updated.isNotEmpty) return;
    await db.from(table).upsert(row, onConflict: 'id', ignoreDuplicates: true);
  }

  /// La función de la nube que suma o resta, con sus datos. El número del movimiento
  /// (0.18.25) hace que un reintento no se cuente dos veces.
  @visibleForTesting
  static (String function, Map<String, dynamic> params) movementCall(String operation, Map<String, dynamic> p) {
    final (function, params) = switch (operation) {
      'adjust_stock' => ('adjust_product_stock', {'p_product_id': p['id']}),
      'adjust_variant_stock' => ('adjust_variant_stock', {'p_variant_id': p['id']}),
      'adjust_branch_stock' => (
          'adjust_branch_stock',
          {'p_branch_id': p['branch_id'], 'p_product_id': p['product_id'], 'p_variant_key': p['variant_key'] ?? ''},
        ),
      'adjust_debt' => (
          'adjust_customer_debt',
          {
            'p_customer_id': p['id'],
            if (p['auth_request_id'] != null) 'p_auth_request_id': p['auth_request_id'],
            // Fiados por sede (0.18.12)
            if (p['branch_id'] != null) 'p_branch_id': p['branch_id'],
          },
        ),
      _ => throw ArgumentError('No es un movimiento: $operation'),
    };
    return (function, {...params, 'p_delta': p['delta'], 'p_move_id': p[SyncQueue.moveIdKey]});
  }

  Future<void> _sendMovement(SupabaseClient db, String operation, Map<String, dynamic> p) async {
    final (function, params) = movementCall(operation, p);
    await db.rpc(function, params: params);
  }

  Future<void> _send(String operation, Map<String, dynamic> p) async {
    final db = client;
    if (db == null) throw StateError('Supabase no está inicializado');
    final editedAt = p[_editedAtKey] as String?;
    switch (operation) {
      case 'upsert_product':
        await _sendProduct(db, p);
      case 'delete_product':
        await db.from('products').delete().eq('id', p['id'] as String);
        final bizId = p['business_id'] as String?;
        if (bizId != null) await removeStorageFiles('product-images', bizId, prefix: p['id'] as String);
      case 'update_stock':
        // Ajuste manual o importación: el usuario fija el valor exacto
        await db.from('products').update({'current_stock': p['stock']}).eq('id', p['id'] as String);
      case 'adjust_stock':
        await _sendMovement(db, operation, p);
      case 'replace_variants':
        // Edición del producto: las variantes quedan exactamente como en el formulario
        final productId = p['product_id'] as String;
        final rows = [
          for (final v in (p['variants'] as List? ?? const []))
            ProductVariant.cloudRow(Map<String, dynamic>.from(v as Map)),
        ];
        if (rows.isNotEmpty) await db.from('product_variants').upsert(rows, onConflict: 'id');
        final keep = rows.map((r) => r['id'] as String).toList();
        var delete = db.from('product_variants').delete().eq('product_id', productId);
        if (keep.isNotEmpty) delete = delete.not('id', 'in', '(${keep.join(',')})');
        await delete;
      case 'upsert_supplier':
        await db.from('suppliers').upsert(supplierCloudRow(p), onConflict: 'id');
      case 'delete_supplier':
        await db.from('suppliers').delete().eq('id', p['id'] as String);
      case 'upsert_purchase':
        await db.from('purchases').upsert(purchaseCloudRow(p), onConflict: 'id');
      case 'upsert_service':
        await db.from('services').upsert(serviceCloudRow(p), onConflict: 'id');
      case 'upsert_attendance':
        await db.from('staff_attendance').upsert(attendanceCloudRow(p), onConflict: 'id');
      case 'upsert_commission':
        await db.from('commissions').upsert(mainBranchless(boolRow(p, const [])), onConflict: 'id');
      case 'delete_commission':
        await db.from('commissions').delete().eq('id', p['id'] as String);
      case 'upsert_payout':
        await db.from('staff_payouts').upsert(
            // Con qué se pagó (0.18.35) viaja solo si se dijo
            mainBranchless(boolRow(p, const []))..removeWhere((k, v) => v == null && (k == 'payment_method' || k == 'paid_amount')),
            onConflict: 'id');
      case 'upsert_cash_session':
        await db.from('cash_sessions').upsert(cashSessionCloudRow(p), onConflict: 'id');
      case 'upsert_cash_movement':
        await db.from('cash_movements').upsert(
            boolRow(Map<String, dynamic>.from(p)..removeWhere((k, v) => k == 'branch_id' && (v as String?)?.isEmpty != false), const []),
            onConflict: 'id');
      case 'update_store_order':
        if (p['status'] == StoreOrderClaims.sold) return StoreOrderClaims.confirm(db, p['id'] as String);
        final order = db.from('store_orders').update({'status': p['status']}).eq('id', p['id'] as String);
        // Eliminar uno que otro equipo ya vendió no tapa esa venta (0.18.24)
        await (p['status'] == StoreOrderClaims.rejected ? order.eq('status', StoreOrderClaims.pending) : order);
      case 'release_store_order':
        await StoreOrderClaims.release(db, p['id'] as String, [for (final m in p['marks'] as List) m as String]);
      case 'upsert_appointment':
        await db.from('appointments').upsert(mainBranchless(boolRow(p, const [])), onConflict: 'id');
      case 'delete_appointment':
        await db.from('appointments').delete().eq('id', p['id'] as String);
      case 'upsert_promotion':
        await db.from('promotions').upsert(boolRow(p, const ['is_active']), onConflict: 'id');
      case 'delete_promotion':
        await db.from('promotions').delete().eq('id', p['id'] as String);
      case 'upsert_staff':
        final staffRow = boolRow(p, const ['is_active']);
        try {
          await db.from('staff').upsert(staffRow, onConflict: 'id');
        } catch (e) {
          // La nube todavía no tiene las columnas nuevas: se guarda lo demás
          if (!e.toString().contains('schedule') && !e.toString().contains('chair_rent') &&
              !e.toString().contains('rent_period') && !e.toString().contains('42703')) {
            rethrow;
          }
          staffRow
            ..remove('schedule')
            ..remove('chair_rent')
            ..remove('rent_period');
          await db.from('staff').upsert(staffRow, onConflict: 'id');
        }
      case 'upsert_work_order':
        await db.from('work_orders').upsert(mainBranchless(workOrderCloudRow(p)), onConflict: 'id');
      case 'upsert_supplier_order':
        await db.from('supplier_orders').upsert(orderCloudRow(p), onConflict: 'id');
      // Sedes (0.18.0): stock de una sede extra (la Principal sigue con adjust_stock)
      case 'adjust_branch_stock':
        await _sendMovement(db, operation, p);
      case 'set_branch_stock':
        await db.rpc('set_branch_stock', params: {
          'p_branch_id': p['branch_id'],
          'p_product_id': p['product_id'],
          'p_variant_key': p['variant_key'] ?? '',
          'p_stock': p['stock'],
          if (p['min_stock'] != null) 'p_min_stock': p['min_stock'],
        });
      // Precios por sede (0.18.12)
      case 'set_branch_price':
        if (p['price'] == null) {
          await db.from('branch_prices').delete().eq('branch_id', p['branch_id'] as String).eq('item_id', p['item_id'] as String);
        } else {
          await db.from('branch_prices').upsert({
            'branch_id': p['branch_id'],
            'business_id': p['business_id'],
            'item_id': p['item_id'],
            'price': p['price'],
            // Servicios por sede (0.18.13): solo viajan si es un servicio
            if (p.containsKey('is_offered')) ...{'prices': p['prices'], 'is_offered': p['is_offered']},
          }, onConflict: 'branch_id,item_id');
        }
      case 'adjust_variant_stock':
        await _sendMovement(db, operation, p);
      case 'adjust_debt':
        await _sendMovement(db, operation, p);
      case 'upsert_sale':
        await _sendSale(db, p);
      case 'update_sale_delivery':
        // Entregado o cobrado al entregar (0.18.22): solo esos campos, sin reescribir la venta
        final deliveryFields = {...p}
          ..remove('id')
          ..remove(_editedAtKey);
        final delivery = db.from('sales').update(deliveryFields).eq('id', p['id'] as String);
        // Si otro equipo ya lo cobró, vale el primero
        await (p.containsKey('paid_at') ? delivery.isFilter('paid_at', null) : delivery);
      case 'delete_sale':
        await db.from('sales').delete().eq('id', p['id'] as String);
      case 'upsert_business':
        Future<List<dynamic>> update({bool stamp = true}) async {
          final fields = {..._businessCloudFields(p), if (stamp && editedAt != null) 'updated_at': editedAt};
          Future<List<dynamic>> send() => db.from('businesses').update(fields).eq('id', p['id'] as String).select('id');
          try {
            final rows = await send();
            if (fields.containsKey('stock_alerts')) await LateColumns.done('businesses', [p['id'] as String]);
            return rows;
          } catch (e) {
            // La nube sin el interruptor de avisos (0.18.37): se guarda el resto
            if (!LateColumns.missing(e, LateColumns.business)) rethrow;
            LateColumns.business.forEach(fields.remove);
            await LateColumns.add('businesses', [p['id'] as String]);
            return send();
          }
        }
        if ((await update()).isEmpty) {
          // Es nuevo: se crea con su dueño y luego se completan país, ícono, color...
          await _createBusinessWithOwner(db, p);
          // Sin la hora del equipo (0.18.14): la nube acaba de poner la suya al crearlo y,
          // con el reloj del celular unos segundos atrás, descartaba este cambio por
          // «viejo». Así se perdían el ícono y el color del negocio nuevo.
          await update(stamp: false);
        }
      case 'update_business_deleted':
        await db.from('businesses').update({
          'is_deleted': p['is_deleted'],
          'deleted_at': p['deleted_at'],
        }).eq('id', p['id'] as String);
      case 'upsert_customer':
        // La deuda solo se fija al crear al cliente; luego cambia con adjust_debt
        await _updateOrInsert(db, 'customers', {
          'id': p['id'],
          'business_id': p['business_id'],
          'name': p['name'],
          'phone': p['phone'],
          'address': p['address'],
          'debt_balance': (p['debt_balance'] as num?)?.toDouble() ?? 0.0,
          'created_at': p['created_at'],
          if (editedAt != null) 'updated_at': editedAt,
        }, keepColumns: ['debt_balance', 'created_at']);
      case 'update_user':
        // La fila se crea al registrarse; aquí nunca se envían credenciales
        await db.from('users').update({
          'name': p['name'],
          'phone': p['phone'],
          'avatar_path': p['avatar_path'],
        }).eq('id', p['id'] as String);
      case 'upsert_category':
        final cat = {
          'id': p['id'],
          'business_id': p['business_id'],
          'name': p['name'],
          'color_hex': p['color_hex'] ?? '0xFF059669',
          if (p.containsKey('icon')) 'icon': p['icon'],
          if (editedAt != null) 'updated_at': editedAt,
          // «Avisar cuando quede poco» (0.18.12)
          if (p.containsKey('stock_alert')) 'stock_alert': p['stock_alert'] != 0 && p['stock_alert'] != false,
        };
        try {
          await db.from('categories').upsert(cat, onConflict: 'id');
        } catch (e) {
          // La nube sin la columna todavía: se guarda el resto
          if (!e.toString().contains('stock_alert')) rethrow;
          cat.remove('stock_alert');
          await db.from('categories').upsert(cat, onConflict: 'id');
        }
      case 'delete_category':
        await db.from('categories').delete().eq('id', p['id'] as String);
      case 'upsert_member':
        final userEmail = (p['email'] ?? p['user_email'] ?? '').toString();
        final rawUserId = p['user_id'] as String?;
        final row = {
          'id': p['id'],
          'business_id': p['business_id'],
          'user_id': (rawUserId != null && rawUserId.trim().isNotEmpty) ? rawUserId.trim() : '',
          'user_email': userEmail,
          'user_name': (p['name'] ?? p['user_name'] ??
                  (userEmail.isNotEmpty ? userEmail.split('@').first : 'Colaborador'))
              .toString(),
          'role': p['role'] ?? 'CASHIER',
          // Rol propio (0.15.0); null = su rol por defecto
          'role_id': p['role_id'],
          // Horario de acceso (0.15.0); null = sin horario
          'access_schedule': p['access_schedule'],
          'created_at': p['created_at'] ?? DateTime.now().toIso8601String(),
        };
        try {
          try {
            await db.from('business_members').upsert(row, onConflict: 'id');
          } on PostgrestException catch (e) {
            // La nube todavía no tiene la columna del rol propio: se guarda lo demás
            if (!e.message.contains('role_id') && !e.message.contains('access_schedule') &&
                e.code != '42703' && e.code != 'PGRST204') {
              rethrow;
            }
            row
              ..remove('role_id')
              ..remove('access_schedule');
            await db.from('business_members').upsert(row, onConflict: 'id');
          }
        } on PostgrestException catch (e) {
          // El dueño de un negocio que aún no existe en la nube (creado sin conexión o
          // cuya creación se perdió): crearlo con su dueño en el servidor y reintentar
          final isOwnBusinessOwner = row['role'] == 'OWNER' &&
              userEmail.toLowerCase() == db.auth.currentUser?.email?.toLowerCase();
          if (e.code != '42501' || !isOwnBusinessOwner) rethrow;
          final local = await AppDatabase.instance.database;
          final business = await local.query('businesses', where: 'id = ?', whereArgs: [p['business_id']], limit: 1);
          if (business.isEmpty) rethrow;
          await _createBusinessWithOwner(db, business.first);
          await db.from('business_members').upsert(row, onConflict: 'id');
        }
      // Sedes (0.18.0): en qué sede trabaja una persona (null = Principal)
      case 'set_member_branch':
        await db.from('business_members').update({'branch_id': p['branch_id']}).eq('id', p['id'] as String);
      case 'delete_member':
        await db.from('business_members').delete().eq('id', p['id'] as String);
      case 'upsert_business_role':
        // La marca interna _edited_at no es una columna de la nube (0.15.1)
        await db.from('business_roles').upsert(Map<String, dynamic>.from(p)..remove(_editedAtKey), onConflict: 'id');
      case 'upsert_product_lot':
        await db.from('product_lots').upsert({
          for (final k in const ['id', 'business_id', 'product_id', 'code', 'expires_on', 'quantity', 'initial_quantity', 'cost', 'source',
            'purchase_id', 'status', 'created_at', 'updated_at'])
            k: p[k],
          if ((p['branch_id'] as String?)?.isNotEmpty == true) 'branch_id': p['branch_id'],
        }, onConflict: 'id');
      case 'upsert_lot_exchange':
        await db.from('lot_exchanges').upsert({
          for (final k in const ['id', 'business_id', 'product_id', 'product_name', 'lot_id', 'supplier_id', 'supplier_name', 'quantity',
            'status', 'new_lot_id', 'created_at', 'closed_at'])
            k: p[k],
        }, onConflict: 'id');
      case 'upsert_sales_goal':
        await db.from('sales_goals').upsert({
          for (final k in const ['id', 'business_id', 'period', 'member_user_id', 'member_name', 'amount', 'starts_on', 'created_at', 'updated_at'])
            k: p[k],
        }, onConflict: 'id');
      case 'delete_business_role':
        await db.from('business_roles').delete().eq('id', p['id'] as String);
      case 'insert_activity':
        // Quién la hizo lo pone el servidor con la sesión (actor_email por defecto)
        try {
          await db.from('business_activity').upsert({
            'id': p['id'],
            'business_id': p['business_id'],
            'actor_name': p['actor_name'],
            'action': p['action'],
            'summary': p['summary'],
            'data': p['data'],
            'created_at': p['created_at'],
          }, onConflict: 'id', ignoreDuplicates: true);
        } on PostgrestException catch (e) {
          // Ya no es miembro o el negocio no existe: la anotación no se puede subir
          // y no debe frenar el resto de la cola
          if (e.code != '42501' && e.code != '23503') rethrow;
          debugPrint('Actividad descartada (${e.code}): ${p['action']}');
        }
      default:
        throw ArgumentError('Operación de sincronización desconocida: $operation');
    }
  }

  /// Filas en tandas con las mismas columnas (24 nov). En una subida de varias filas,
  /// Supabase manda vacío (null) lo que a una fila le falta y otra sí trae: un negocio
  /// sin servicios mandaba `services_enabled` vacío y la nube lo rechazaba («Sincronizar
  /// ahora»). Agrupadas así, a ninguna fila le falta nada y lo que no se manda queda
  /// como estaba en la nube.
  @visibleForTesting
  static List<List<Map<String, dynamic>>> groupByColumns(List<Map<String, dynamic>> rows) {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final r in rows) {
      final key = (r.keys.toList()..sort()).join(',');
      groups.putIfAbsent(key, () => []).add(r);
    }
    return groups.values.toList();
  }

  /// Días que un negocio borrado queda en la papelera (la nube lo borra después)
  static const trashDays = 7;

  /// Ver «Papelera en todos los equipos» en [_syncFromCloud]
  Future<void> _downloadTrashedBusinesses(Database db, String userId, String? userEmail) async {
    final since = DateTime.now().toUtc().subtract(const Duration(days: trashDays)).toIso8601String();
    final List<dynamic> trashed =
        await CloudPages.all(client!, 'businesses', eq: {'is_deleted': 1}, since: since);
    if (trashed.isEmpty) return;
    final email = (userEmail ?? '').trim().toLowerCase();
    final ids = [for (final b in trashed) b['id'] as String];
    final owned = <String>{};
    if (email.isNotEmpty) {
      // ilike sin comodines: el «_» de un correo no debe coincidir con otro carácter
      final pattern = email.replaceAllMapped(RegExp(r'[\\%_]'), (m) => '\\${m[0]}');
      final List<dynamic> owners = await client!
          .from('business_members')
          .select('business_id')
          .inFilter('business_id', ids)
          .eq('role', 'OWNER')
          .ilike('user_email', pattern);
      for (final o in owners) {
        owned.add(o['business_id'] as String);
      }
    }
    // Recuperado (o borrado) en este equipo y todavía sin subir: manda lo de aquí
    final pendingHere = await SyncQueue.instance.pendingIds('update_business_deleted');
    for (final b in trashed) {
      final id = b['id'] as String;
      if (pendingHere.contains(id)) continue;
      final existing = await db.query('businesses', columns: ['id'], where: 'id = ?', whereArgs: [id], limit: 1);
      final mine = owned.contains(id) && userId.trim().isNotEmpty;
      if (existing.isNotEmpty) {
        await db.update(
          'businesses',
          {
            'is_deleted': 1,
            'deleted_at': b['deleted_at'],
            // La papelera muestra los de user_id = esta cuenta: solo si es el dueño
            'user_id': mine ? userId.trim() : 'remote_owner',
          },
          where: 'id = ?',
          whereArgs: [id],
        );
      } else if (mine) {
        await db.insert(
          'businesses',
          {
            'id': id,
            'user_id': userId.trim(),
            'name': b['name'],
            'currency': b['currency'] ?? 'COP',
            'country': b['country'] ?? 'CO',
            'icon': b['icon'],
            'color': b['color'],
            'logo_url': b['logo_url'],
            'is_deleted': 1,
            'deleted_at': b['deleted_at'],
            'created_at': b['created_at'] ?? DateTime.now().toIso8601String(),
            'is_synced': 1,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
  }

  /// Cuáles de [ids] ya existen en [table] en la nube (0.18.8: la subida completa no
  /// pisa lo que ya está). En tandas, para no pasar del largo de la dirección.
  static Future<Set<String>> _existingIds(SupabaseClient db, String table, List<String> ids) async {
    final found = <String>{};
    for (var i = 0; i < ids.length; i += 100) {
      final batch = ids.sublist(i, (i + 100).clamp(0, ids.length));
      final rows = await db.from(table).select('id').inFilter('id', batch);
      for (final r in rows) {
        found.add(r['id'] as String);
      }
    }
    return found;
  }

  static Future<void> _upsertGrouped(SupabaseClient db, String table, List<Map<String, dynamic>> rows,
      {bool ignoreDuplicates = false}) async {
    for (final group in groupByColumns(rows)) {
      await db.from(table).upsert(group, onConflict: 'id', ignoreDuplicates: ignoreDuplicates);
    }
  }

  /// Campos del negocio que se guardan en la nube (fila local → columnas de Supabase)
  static Map<String, dynamic> _businessCloudFields(Map<String, dynamic> b) => {
        'name': b['name'],
        'type': (b['type'] ?? 'Comercio General').toString(),
        'currency': b['currency'] ?? 'COP',
        'country': b['country'] ?? 'CO',
        // Zona horaria (0.16.6): null = la del país (así se borra al cambiar de país)
        'time_zone': (b['time_zone'] as String?)?.isNotEmpty == true ? b['time_zone'] : null,
        'icon': b['icon'],
        'color': b['color'],
        'logo_url': b['logo_url'],
        'cash_register_enabled': b['cash_register_enabled'] == 1 || b['cash_register_enabled'] == true,
        // Solo los negocios que usan servicios mandan estas columnas (más nuevas)
        if (b['service_type'] != null || b['services_enabled'] == 1 || b['services_enabled'] == true) ...{
          'services_enabled': b['services_enabled'] == 1 || b['services_enabled'] == true,
          'service_type': b['service_type'],
          if (b['service_messages'] != null)
            'service_messages': b['service_messages'] is String ? jsonDecode(b['service_messages'] as String) : b['service_messages'],
          if (b['services_schedule'] != null) 'services_schedule': b['services_schedule'],
          if (b['services_multi'] != null) 'services_multi': b['services_multi'] == 1 || b['services_multi'] == true,
        },
        // Datos del tiquete (0.15.0): solo si el negocio los puso
        if (b['ticket_info'] != null) 'ticket_info': b['ticket_info'],
        // Caja diaria o semanal (0.18.16)
        'cash_close_days': (b['cash_close_days'] as num?)?.toInt() ?? 1,
        // «Avisos de stock» en todo el negocio (0.18.37)
        if (b.containsKey('stock_alerts')) 'stock_alerts': b['stock_alerts'] != 0 && b['stock_alerts'] != false,
        'is_deleted': (b['is_deleted'] as int?) ?? 0,
      };

  /// Crea el negocio y registra a esta cuenta como dueña en un solo paso del
  /// servidor. Usa el id de membresía que ya existe en el teléfono para que la
  /// membresía encolada después no quede duplicada.
  Future<void> _createBusinessWithOwner(SupabaseClient db, Map<String, dynamic> business) async {
    final email = db.auth.currentUser?.email?.toLowerCase();
    final local = await AppDatabase.instance.database;
    final owner = email == null
        ? <Map<String, dynamic>>[]
        : await local.query(
            'business_members',
            where: "business_id = ? AND LOWER(email) = ? AND role = 'OWNER'",
            whereArgs: [business['id'], email],
            limit: 1,
          );
    await db.rpc('create_business_with_owner', params: {
      'p_id': business['id'],
      'p_name': business['name'],
      'p_type': business['type'],
      'p_currency': business['currency'],
      'p_created_at': business['created_at'],
      'p_member_id': owner.isNotEmpty ? owner.first['id'] : null,
      'p_user_id': owner.isNotEmpty ? owner.first['user_id'] : null,
      'p_user_name': owner.isNotEmpty ? owner.first['name'] : null,
    });
  }

  /// Lo que subió sin las columnas de la 0.18.37 vuelve a subir, ya con ellas. Deja de
  /// estar anotado cuando el envío llega bien, no antes
  Future<void> _resendLate(String table, List<String> ids, Future<void> Function(Map<String, dynamic>) send) async {
    if (ids.isEmpty) return;
    final db = await AppDatabase.instance.database;
    for (final id in ids) {
      final rows = await db.query(table, where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isNotEmpty) unawaited(send(Map<String, dynamic>.from(rows.first)));
    }
  }

  @visibleForTesting
  Future<void> sendProductForTest(SupabaseClient db, Map<String, dynamic> p) => _sendProduct(db, p);

  Future<void> _sendProduct(SupabaseClient db, Map<String, dynamic> p) async {
    String? imageUrl = p['photo_path'] as String?;

    // Si tiene una imagen guardada en el dispositivo, subirla primero a Storage
    if (imageUrl != null && imageUrl.isNotEmpty && !imageUrl.startsWith('http')) {
      final uploadedUrl = await uploadProductImage(
        businessId: p['business_id'] as String,
        productId: p['id'] as String,
        localFilePath: imageUrl,
      );
      if (uploadedUrl != null) {
        imageUrl = uploadedUrl;
        final local = await AppDatabase.instance.database;
        await local.update(
          'products',
          {'photo_path': uploadedUrl},
          where: 'id = ?',
          whereArgs: [p['id']],
        );
      } else {
        // Una ruta local no sirve en otros dispositivos
        imageUrl = null;
      }
    }

    // El stock solo se fija al crear el producto; luego cambia con adjust_stock o update_stock
    final editedAt = p[_editedAtKey] as String?;
    final row = <String, dynamic>{
      'id': p['id'],
      'business_id': p['business_id'],
      'name': p['name'],
      'sku': p['code'] ?? '',
      'category': p['category'] ?? 'General',
      'cost_price': (p['purchase_price'] as num?)?.toDouble() ?? 0.0,
      'sale_price': (p['sale_price'] as num?)?.toDouble() ?? 0.0,
      'current_stock': (p['stock'] as num?)?.toInt() ?? 0,
      'min_stock_alert': (p['min_stock'] as num?)?.toInt() ?? 0,
      'image_url': imageUrl,
      'has_variants': (p['has_variants'] as int? ?? 0) == 1,
      'description': p['description'],
      'created_at': p['created_at'],
      if (editedAt != null) 'updated_at': editedAt,
      'supplier_id': p['supplier_id'],
      // Precio de antes (oferta en la tienda en línea)
      'compare_price': (p['compare_price'] as num?)?.toDouble(),
      // Marca (0.16.0)
      'brand': (p['brand'] as String?)?.trim().isEmpty == true ? null : (p['brand'] as String?)?.trim(),
      // Controla vencimiento por lote (0.16.0, fase 2b)
      'tracks_expiry': p['tracks_expiry'] == 1 || p['tracks_expiry'] == true,
      // Precio por cantidad (0.17.0): una lista (vacía = sin escalones). Un celular viejo
      // no manda la columna y la nube conserva lo que tenía.
      if (p.containsKey('price_tiers')) 'price_tiers': [for (final t in PriceTier.parse(p['price_tiers'])) t.toJson()],
      // «Avisar cuando quede poco» (0.18.12). Un celular viejo no lo manda y la nube lo conserva
      if (p.containsKey('stock_alert')) 'stock_alert': p['stock_alert'] != 0 && p['stock_alert'] != false,
      ...LateColumns.productToCloud(p),
    };
    // La nube sin las columnas de la 0.18.37: se quitan SOLO esas y el resto viaja completo
    if (LateColumns.product.any(row.containsKey)) {
      try {
        await _updateOrInsert(db, 'products', row, keepColumns: ['current_stock', 'created_at']);
        await LateColumns.done('products', [p['id'] as String]);
        return;
      } catch (e) {
        if (!LateColumns.missing(e, LateColumns.product)) {
          // Otro error: lo resuelve (o lo informa) el intento de abajo, como antes
        } else {
          if (row['pack_units'] != null || row['is_supply'] == true) {
            await LateColumns.add('products', [p['id'] as String]);
          }
          LateColumns.product.forEach(row.remove);
        }
      }
    }
    try {
      await _updateOrInsert(db, 'products', row, keepColumns: ['current_stock', 'created_at']);
    } catch (e) {
      // Nube sin la columna del proveedor o del precio de antes todavía: se guarda el resto
      if (!e.toString().contains('supplier_id') && !e.toString().contains('compare_price') && !e.toString().contains('brand') &&
          !e.toString().contains('tracks_expiry') && !e.toString().contains('price_tiers') && !e.toString().contains('stock_alert') &&
          !e.toString().contains('42703') && !e.toString().contains('PGRST204')) {
        rethrow;
      }
      row.remove('supplier_id');
      row.remove('compare_price');
      row.remove('brand');
      row.remove('tracks_expiry');
      row.remove('price_tiers');
      row.remove('stock_alert');
      LateColumns.product.forEach(row.remove);
      await _updateOrInsert(db, 'products', row, keepColumns: ['current_stock', 'created_at']);
    }
  }

  /// Talla o color vendido, solo si la venta lo tiene
  static Map<String, dynamic> _saleVariantFields(Map<String, dynamic> s) => {
        if ((s['variant_id'] as String?)?.isNotEmpty == true) 'variant_id': s['variant_id'],
        if ((s['variant_name'] as String?)?.isNotEmpty == true) 'variant_name': s['variant_name'],
        // Por paquete (0.18.37)
        if (((s['pack_units'] as num?) ?? 0) > 0) 'pack_units': s['pack_units'],
        // Línea de servicio (lavado, corte...): solo la mandan los negocios de servicios
        if ((s['service_id'] as String?)?.isNotEmpty == true) 'service_id': s['service_id'],
        if ((s['work_order_id'] as String?)?.isNotEmpty == true) 'work_order_id': s['work_order_id'],
        if ((s['staff_ids'] as String?)?.isNotEmpty == true) 'staff_ids': s['staff_ids'],
        // Re-diseño 0.13.0: venta anulada (queda en el historial) y pago mixto
        ..._saleV13Fields(s),
      };

  static const _saleV13Columns = [
    'voided_at', 'void_reason', 'voided_by', 'payment_split', 'promotion_id', 'promotion_name',
    'delivery_status', 'delivery_note', 'delivered_at', 'auth_request_id', 'void_auth_request_id', 'return_of',
  ];

  /// Columnas de la 0.16.6: comprobante, vendedor y descuento
  static const _sale0166Columns = ['invoice_number', 'seller_name', 'discount_amount'];

  static Map<String, dynamic> _saleV13Fields(Map<String, dynamic> s) => {
        // Domicilio y cobro al entregar (0.18.22): solo viajan si tienen valor
        if (((s['delivery_fee'] as num?) ?? 0) > 0) 'delivery_fee': s['delivery_fee'],
        if ((s['paid_at'] as String?)?.isNotEmpty == true) 'paid_at': s['paid_at'],
        for (final c in _saleV13Columns)
          if ((s[c] as String?)?.isNotEmpty == true) c: s[c],
        // Promoción (0.13.4): cuánto se descontó en la línea
        if (((s['promotion_discount'] as num?) ?? 0) > 0) 'promotion_discount': s['promotion_discount'],
      };

  /// Columnas de la venta que la nube puede no tener todavía (0.18.11, 0.18.12 y 0.18.27)
  static const _saleNewColumns = ['line_discount', 'transfer_bank', 'transfer_ref', 'notes', 'pack_units'];

  /// Las únicas notas de la venta que suben, porque las usan los demás equipos: «Pedido
  /// T-0008 de la tienda» (saber si un pedido se vendió dos veces, 0.18.27) y «Cambio de la
  /// venta #INV-1» (0.18.29). Son textos fijos: lo que escribe la persona no sube.
  static final _sharedNotes = RegExp(r'^(Pedido \S+ de la tienda|Cambio de la venta \S+)$');

  /// La nota que sube con la venta, o null si es solo de este equipo
  static String? cloudSaleNote(String? note) => note != null && _sharedNotes.hasMatch(note) ? note : null;

  @visibleForTesting
  Future<void> sendSaleForTest(SupabaseClient db, Map<String, dynamic> s) => _sendSale(db, s);

  Future<void> _sendSale(SupabaseClient db, Map<String, dynamic> s) async {
    final total = (s['total_amount'] as num?)?.toDouble() ?? (s['total'] as num?)?.toDouble() ?? 0.0;
    final qty = (s['quantity'] as num?)?.toInt() ?? 1;
    final unitPrice = (s['unit_price'] as num?)?.toDouble() ?? (qty > 0 ? total / qty : 0.0);
    final totalCost = (s['total_cost'] as num?)?.toDouble() ?? 0.0;
    final unitCost = (s['unit_cost'] as num?)?.toDouble() ?? (qty > 0 ? totalCost / qty : 0.0);

    final payload = {
      'id': s['id'],
      'business_id': s['business_id'],
      // Una línea de servicio no tiene producto
      'product_id': (s['product_id'] as String?)?.isEmpty == true ? null : s['product_id'],
      'product_name': s['product_name'],
      'quantity': qty,
      'unit_price': unitPrice,
      'unit_cost': unitCost,
      'total_amount': total,
      'payment_method': s['payment_method'] ?? 'Efectivo',
      'customer_id': s['customer_id'],
      'customer_name': s['customer_name'],
      'sale_date': s['date'] ?? s['created_at'] ?? DateTime.now().toIso8601String(),
      ..._saleVariantFields(s),
      // Autorización usada (0.15.0): la nube la exige si pasa el límite del rol
      if (s['auth_request_id'] != null) 'auth_request_id': s['auth_request_id'],
      if (s['void_auth_request_id'] != null) 'void_auth_request_id': s['void_auth_request_id'],
      // Sede (0.18.0): solo si es de una sede extra
      if ((s['branch_id'] as String?)?.isNotEmpty == true) 'branch_id': s['branch_id'],
    };
    // Comprobante, vendedor y descuento (0.16.6). El descuento no viaja en la venta:
    // se toma del equipo (también para lo que ya estaba en la cola)
    var receipt = Map<String, Object?>.from(s);
    if (receipt['discount_amount'] == null && s['id'] != null) {
      final local = await (await AppDatabase.instance.database)
          .query('sales', columns: ['discount_amount'], where: 'id = ?', whereArgs: [s['id']], limit: 1);
      if (local.isNotEmpty) receipt['discount_amount'] = local.first['discount_amount'];
    }
    payload.addAll(receiptCloudFields(receipt));
    // «Precio en esta venta» (0.18.11): lo bajado a mano en la línea, para el recibo
    final lineDiscount = (s['line_discount'] as num?)?.toDouble() ?? 0;
    if (lineDiscount > 0) payload['line_discount'] = lineDiscount;
    // Banco y referencia de la transferencia (0.18.12)
    for (final k in const ['transfer_bank', 'transfer_ref']) {
      if ((s[k] as String?)?.trim().isNotEmpty == true) payload[k] = s[k];
    }
    final note = cloudSaleNote(s['notes'] as String?);
    if (note != null) payload['notes'] = note;
    if (_saleNewColumns.any(payload.containsKey)) {
      try {
        await db.from('sales').upsert(payload, onConflict: 'id');
        return;
      } catch (e) {
        // La nube sin la columna (migración sin aplicar): se sube sin ella, como antes.
        // Otro error: lo resuelven los intentos de abajo
        final msg = e.toString();
        if (msg.contains('line_discount')) payload.remove('line_discount');
        if (msg.contains('notes')) payload.remove('notes');
        if (msg.contains('pack_units')) payload.remove('pack_units');
        if (msg.contains('transfer_')) {
          payload.remove('transfer_bank');
          payload.remove('transfer_ref');
        }
      }
    }

    // La nube sin las columnas de la 0.16.6 (migración sin aplicar o esquema sin
    // recargar): se reintenta quitando SOLO esas tres. El camino viejo de abajo quita
    // también anulación y devolución, y una venta anulada subiría como vigente.
    if (_sale0166Columns.any(payload.containsKey)) {
      try {
        await db.from('sales').upsert(payload, onConflict: 'id');
        return;
      } catch (e) {
        // Otro error: lo resuelve (o lo informa) el intento de abajo, como antes
        if (_sale0166Columns.any(e.toString().contains)) _sale0166Columns.forEach(payload.remove);
      }
    }

    // upsert: si un reintento llega después de que la venta ya se guardó, no se duplica
    try {
      await db.from('sales').upsert(payload, onConflict: 'id');
    } catch (e) {
      if (e.toString().contains('product_name') ||
          e.toString().contains('customer_name') ||
          e.toString().contains('variant_') ||
          e.toString().contains('service_id') ||
          _saleV13Columns.any(e.toString().contains) ||
          e.toString().contains('42703')) {
        // La nube todavía no tiene esas columnas: la venta sube sin ellas
        _saleV13Columns.forEach(payload.remove);
        payload.remove('product_name');
        payload.remove('customer_name');
        payload.remove('variant_id');
        payload.remove('variant_name');
        payload.remove('service_id');
        payload.remove('work_order_id');
        payload.remove('staff_ids');
        payload.remove('line_discount');
        payload.remove('pack_units');
        payload.remove('transfer_bank');
        payload.remove('transfer_ref');
        payload.remove('notes');
        await db.from('sales').upsert(payload, onConflict: 'id');
      } else {
        rethrow;
      }
    }
  }

  /// Elimina un producto de Supabase
  /// Borra el producto de la nube y también su foto (decisión del dueño, 14 nov 2026:
  /// no se guarda la foto de un producto eliminado)
  Future<void> deleteProductFromCloud(String productId, {String? businessId}) =>
      _write('delete_product', {'id': productId, if (businessId != null) 'business_id': businessId});

  /// Carpetas de la nube con archivos de un negocio (todas van como `<negocio>/<archivo>`)
  static const storageBuckets = ['product-images', 'purchase-invoices'];

  /// Borra archivos de la carpeta [folder] de [bucket]: los que se llaman `<prefix>.<algo>`
  /// (una foto en cualquier formato) o, sin [prefix], todos. [keep] se deja.
  /// Recorre por páginas, sin límite de cantidad. Nunca lanza error: un archivo que no se
  /// pudo borrar no debe trabar lo demás. Devuelve cuántos borró.
  Future<int> removeStorageFiles(String bucket, String folder, {String? prefix, String? keep}) async {
    try {
      if (!_isInitialized) await initialize();
      final store = client?.storage.from(bucket);
      if (store == null) return 0;
      final paths = <String>[];
      for (var offset = 0;; offset += 1000) {
        final page = await store.list(
          path: folder,
          searchOptions: SearchOptions(limit: 1000, offset: offset, search: prefix),
        );
        for (final f in page) {
          if (f.name == keep) continue;
          if (prefix != null && !f.name.startsWith('$prefix.')) continue;
          paths.add('$folder/${f.name}');
        }
        if (page.length < 1000) break;
      }
      for (var i = 0; i < paths.length; i += 1000) {
        await store.remove(paths.sublist(i, i + 1000 > paths.length ? paths.length : i + 1000));
      }
      return paths.length;
    } catch (e) {
      debugPrint('No se pudieron borrar archivos de $bucket/$folder: $e');
      return 0;
    }
  }

  /// Crea o actualiza un producto en Supabase (incluida su foto)
  Future<void> upsertProductToCloud(Map<String, dynamic> p) => _write('upsert_product', p);

  /// Deja las variantes del producto en la nube igual que en el dispositivo
  Future<void> replaceVariantsInCloud(String productId, String businessId, List<Map<String, dynamic>> variants) =>
      _write('replace_variants', {'id': productId, 'product_id': productId, 'business_id': businessId, 'variants': variants});

  /// Crea o actualiza un proveedor
  Future<void> upsertSupplierToCloud(Map<String, dynamic> row) => _write('upsert_supplier', row);

  /// Borra un proveedor
  Future<void> deleteSupplierFromCloud(String id) => _write('delete_supplier', {'id': id});

  /// Guarda una entrada de mercancía (con sus renglones)
  Future<void> upsertPurchaseToCloud(Map<String, dynamic> row) => _write('upsert_purchase', row);

  /// Fila local de proveedor -> fila de la nube
  static Map<String, dynamic> supplierCloudRow(Map<String, dynamic> r) => {
        'id': r['id'],
        'business_id': r['business_id'],
        'name': r['name'],
        'contact_name': r['contact_name'],
        'phone': r['phone'],
        'email': r['email'],
        'tax_id': r['tax_id'],
        'visit_day': r['visit_day'],
        'delivery_days': r['delivery_days'],
        'min_order': r['min_order'],
        'payment_terms': r['payment_terms'] ?? 'CONTADO',
        'credit_days': r['credit_days'],
        'notes': r['notes'],
        'is_active': (r['is_active'] as int? ?? 1) == 1,
        'created_at': r['created_at'],
        'updated_at': r['updated_at'],
      };

  /// Fila de la nube -> fila local de proveedor
  static Map<String, dynamic> supplierLocalRow(Map<String, dynamic> r) => {
        'id': r['id'],
        'business_id': r['business_id'],
        'name': r['name'],
        'contact_name': r['contact_name'],
        'phone': r['phone'],
        'email': r['email'],
        'tax_id': r['tax_id'],
        'visit_day': r['visit_day'],
        'delivery_days': (r['delivery_days'] as num?)?.toInt(),
        'min_order': (r['min_order'] as num?)?.toDouble(),
        'payment_terms': r['payment_terms'] ?? 'CONTADO',
        'credit_days': (r['credit_days'] as num?)?.toInt(),
        'notes': r['notes'],
        'is_active': r['is_active'] == false ? 0 : 1,
        'created_at': r['created_at'] ?? DateTime.now().toIso8601String(),
        'updated_at': r['updated_at'] ?? DateTime.now().toIso8601String(),
      };

  /// Fila local de entrada de mercancía -> fila de la nube (renglones como JSON)
  static Map<String, dynamic> purchaseCloudRow(Map<String, dynamic> r) {
    final items = r['items'];
    return {
      'id': r['id'],
      'business_id': r['business_id'],
      'supplier_id': r['supplier_id'],
      'supplier_name': r['supplier_name'],
      'invoice_number': r['invoice_number'],
      'purchase_date': r['date'],
      'items': items is String ? jsonDecode(items) : (items ?? const []),
      'total': (r['total'] as num?)?.toDouble() ?? 0.0,
      'payment_terms': r['payment_terms'] ?? 'CONTADO',
      'due_date': r['due_date'],
      'is_paid': (r['is_paid'] as int? ?? 1) == 1,
      'payments': r['payments'] is String ? jsonDecode(r['payments'] as String) : (r['payments'] ?? const []),
      'photo_path': r['photo_path'],
      'order_id': r['order_id'],
      'notes': r['notes'],
      'created_by': r['created_by'],
      'created_at': r['created_at'],
      // Sede (0.18.0): solo si es de una sede extra
      if ((r['branch_id'] as String?)?.isNotEmpty == true) 'branch_id': r['branch_id'],
    };
  }

  /// Fila de la nube -> fila local de entrada de mercancía
  static Map<String, dynamic> purchaseLocalRow(Map<String, dynamic> r) {
    final items = r['items'];
    return {
      'id': r['id'],
      'business_id': r['business_id'],
      'supplier_id': r['supplier_id'],
      'supplier_name': r['supplier_name'],
      'invoice_number': r['invoice_number'],
      'date': r['purchase_date'] ?? r['created_at'] ?? DateTime.now().toIso8601String(),
      'items': items is String ? items : jsonEncode(items ?? const []),
      'total': (r['total'] as num?)?.toDouble() ?? 0.0,
      'payment_terms': r['payment_terms'] ?? 'CONTADO',
      'due_date': r['due_date'],
      'is_paid': r['is_paid'] == false ? 0 : 1,
      'payments': r['payments'] is String ? r['payments'] : jsonEncode(r['payments'] ?? const []),
      'photo_path': r['photo_path'],
      'order_id': r['order_id'],
      'notes': r['notes'],
      'created_by': r['created_by'],
      'created_at': r['created_at'] ?? DateTime.now().toIso8601String(),
      'branch_id': r['branch_id'],
    };
  }

  /// Pedido a proveedor: fila local -> nube (renglones como JSON)
  static Map<String, dynamic> orderCloudRow(Map<String, dynamic> r) {
    final items = r['items'];
    return {
      'id': r['id'],
      'business_id': r['business_id'],
      'supplier_id': r['supplier_id'],
      'supplier_name': r['supplier_name'],
      'items': items is String ? jsonDecode(items) : (items ?? const []),
      'status': r['status'] ?? 'ENVIADO',
      'created_by': r['created_by'],
      'created_at': r['created_at'],
      'received_at': r['received_at'],
      if (r[_editedAtKey] != null) 'updated_at': r[_editedAtKey],
    };
  }

  /// Pedido a proveedor: nube -> fila local
  static Map<String, dynamic> orderLocalRow(Map<String, dynamic> r) {
    final items = r['items'];
    return {
      'id': r['id'],
      'business_id': r['business_id'],
      'supplier_id': r['supplier_id'],
      'supplier_name': r['supplier_name'],
      'items': items is String ? items : jsonEncode(items ?? const []),
      'status': r['status'] ?? 'ENVIADO',
      'created_by': r['created_by'],
      'created_at': r['created_at'] ?? DateTime.now().toIso8601String(),
      'received_at': r['received_at'],
    };
  }

  /// Servicio del catálogo, empleado u orden del tablero
  Future<void> upsertServiceToCloud(Map<String, dynamic> row) => _write('upsert_service', row);
  Future<void> upsertStaffToCloud(Map<String, dynamic> row) => _write('upsert_staff', row);

  /// Pedido de la tienda confirmado (pasó a venta) o rechazado (0.13.4)
  Future<void> updateStoreOrderInCloud(String id, String status) => _write('update_store_order', {'id': id, 'status': status});

  /// El pedido apartado no se vendió: vuelve a quedar por vender si sigue con esas marcas (0.18.25)
  Future<void> releaseStoreOrderInCloud(String id, List<String> marks) => _write('release_store_order', {'id': id, 'marks': marks});

  /// Agenda de citas (0.14.0)
  Future<void> upsertAppointmentToCloud(Map<String, dynamic> row) => _write('upsert_appointment', row);
  Future<void> deleteAppointmentFromCloud(String id) => _write('delete_appointment', {'id': id});

  /// Promociones (0.13.4)
  Future<void> upsertPromotionToCloud(Map<String, dynamic> row) => _write('upsert_promotion', row);
  Future<void> deletePromotionFromCloud(String id) => _write('delete_promotion', {'id': id});
  Future<void> upsertWorkOrderToCloud(Map<String, dynamic> row) => _write('upsert_work_order', row);
  Future<void> upsertAttendanceToCloud(Map<String, dynamic> row) => _write('upsert_attendance', row);
  Future<void> upsertCommissionToCloud(Map<String, dynamic> row) => _write('upsert_commission', row);
  Future<void> deleteCommissionFromCloud(String id) => _write('delete_commission', {'id': id});
  Future<void> upsertPayoutToCloud(Map<String, dynamic> row) => _write('upsert_payout', row);
  Future<void> upsertCashSessionToCloud(Map<String, dynamic> row) => _write('upsert_cash_session', row);
  Future<void> upsertCashMovementToCloud(Map<String, dynamic> row) => _write('upsert_cash_movement', row);

  /// Fila local -> nube: quita lo interno de la cola y pasa 0/1 a booleano en [boolColumns]
  static Map<String, dynamic> boolRow(Map<String, dynamic> r, List<String> boolColumns) => {
        for (final e in r.entries)
          if (!e.key.startsWith('_') && e.key != 'is_synced')
            e.key: boolColumns.contains(e.key) ? (e.value == 1 || e.value == true) : e.value,
      };

  /// Fila de la nube -> local: booleanos a 0/1
  /// Guarda una fila que bajó de la nube. Si la nube ya tiene una columna que este
  /// celular todavía no (una versión más nueva la agregó), se guarda lo demás en vez de
  /// perder toda la tabla (0.18.13).
  static Future<void> insertKnownColumns(DatabaseExecutor db, String table, Map<String, dynamic> row) async {
    try {
      await db.insert(table, row, conflictAlgorithm: ConflictAlgorithm.replace);
    } on DatabaseException catch (e) {
      if (!e.toString().contains('no column named')) rethrow;
      final known = {for (final c in await db.rawQuery('PRAGMA table_info($table)')) c['name'] as String};
      await db.insert(table, {for (final e in row.entries) if (known.contains(e.key)) e.key: e.value},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  static Map<String, dynamic> intRow(Map<String, dynamic> r, List<String> boolColumns) => {
        for (final e in r.entries) e.key: boolColumns.contains(e.key) ? (e.value == true || e.value == 1 ? 1 : 0) : e.value,
      };

  /// Servicios por sede (0.18.13): lo de la Principal sube sin branch_id, así sigue
  /// subiendo aunque la nube todavía no tenga la columna. Solo en tablas donde la sede
  /// no cambia después (trabajos, comisiones, liquidaciones, citas): en personas y
  /// asistencia, volver a la Principal tiene que mandar branch_id vacío.
  static Map<String, dynamic> mainBranchless(Map<String, dynamic> row) =>
      row..removeWhere((k, v) => k == 'branch_id' && (v as String?)?.isEmpty != false);

  /// Orden del tablero: los JSON locales (texto) pasan como JSON a la nube
  static Map<String, dynamic> workOrderCloudRow(Map<String, dynamic> r) {
    dynamic json(Object? v, Object fallback) => v is String ? jsonDecode(v) : (v ?? fallback);
    final row = boolRow(r, const []);
    row['lines'] = json(r['lines'], const []);
    row['status_times'] = json(r['status_times'], const {});
    row['sale_ids'] = json(r['sale_ids'], const []);
    // Datos extra (0.14.0): solo viajan si hay algo, así la nube vieja no falla
    if (r['extra'] == null) {
      row.remove('extra');
    } else {
      row['extra'] = json(r['extra'], const {});
    }
    return row;
  }

  /// Servicio del catálogo: precios por vehículo y empleados como JSON en la nube
  static Map<String, dynamic> serviceCloudRow(Map<String, dynamic> r) {
    dynamic json(Object? v, Object fallback) => v is String ? (v.isEmpty ? fallback : jsonDecode(v)) : (v ?? fallback);
    final row = boolRow(r, const ['is_active']);
    row['prices'] = json(r['prices'], const {});
    row['staff_ids'] = json(r['staff_ids'], const []);
    return row;
  }

  /// Servicio del catálogo: nube -> local (JSON como texto, booleanos a 0/1)
  static Map<String, dynamic> serviceLocalRow(Map<String, dynamic> r) {
    String text(Object? v, Object fallback) => v is String ? v : jsonEncode(v ?? fallback);
    return {
      ...intRow(r, const ['is_active']),
      'prices': text(r['prices'], const {}),
      'staff_ids': text(r['staff_ids'], const []),
    };
  }

  /// Turno de caja: el resumen del cierre como JSON en la nube
  static Map<String, dynamic> cashSessionCloudRow(Map<String, dynamic> r) {
    final row = boolRow(r, const []);
    final summary = r['summary'];
    row['summary'] = summary is String ? (summary.isEmpty ? const {} : jsonDecode(summary)) : (summary ?? const {});
    return row;
  }

  /// Turno de caja: nube -> local (resumen como texto)
  static Map<String, dynamic> cashSessionLocalRow(Map<String, dynamic> r) => {
        ...r,
        // Apertura y cierre: la hora del reloj, como se subió (0.16.4)
        for (final k in const ['opened_at', 'closed_at']) k: wallClockIso(r[k]),
        'updated_at': localIso(r['updated_at']),
        'summary': r['summary'] is String ? r['summary'] : jsonEncode(r['summary'] ?? const {}),
      };

  /// Movimiento de caja: nube -> local con la hora del equipo (se compara como texto)
  static Map<String, dynamic> cashMovementLocalRow(Map<String, dynamic> r) => {...r, 'date': wallClockIso(r['date'])};

  /// Hora del reloj tal como la subió la app (0.16.4).
  ///
  /// La app sube la hora del equipo sin zona («17:04») y la nube la guarda como
  /// si fuera UTC («17:04+00»). Las ventas se bajan tal cual; la caja usaba
  /// [localIso], que le restaba la diferencia del país: la caja abierta a las
  /// 5:04 p. m. salía «desde las 12:04 p. m.» en Colombia. Aquí se conserva la
  /// hora del reloj, igual que en las ventas, y así quedan bien también las
  /// cajas ya guardadas.
  static String? wallClockIso(Object? v) {
    if (v == null) return null;
    return BusinessClock.parseWall(v)?.toIso8601String() ?? '$v';
  }

  /// Fecha de la nube (UTC) en la hora del equipo, como la guarda la app
  static String? localIso(Object? v) {
    if (v == null) return null;
    final d = DateTime.tryParse('$v');
    return d == null ? '$v' : d.toLocal().toIso8601String();
  }

  /// Asistencia: pausas como JSON en la nube
  static Map<String, dynamic> attendanceCloudRow(Map<String, dynamic> r) {
    final row = boolRow(r, const []);
    final pauses = r['pauses'];
    row['pauses'] = pauses is String ? (pauses.isEmpty ? const [] : jsonDecode(pauses)) : (pauses ?? const []);
    return row;
  }

  /// Asistencia: nube -> local (día como texto AAAA-MM-DD y pausas como texto)
  static Map<String, dynamic> attendanceLocalRow(Map<String, dynamic> r) => {
        ...r,
        'day': '${r['day']}'.split('T').first,
        'pauses': r['pauses'] is String ? r['pauses'] : jsonEncode(r['pauses'] ?? const []),
      };

  /// Orden del tablero: nube -> local (JSON como texto)
  static Map<String, dynamic> workOrderLocalRow(Map<String, dynamic> r) {
    String text(Object? v, Object fallback) => v is String ? v : jsonEncode(v ?? fallback);
    return {
      ...r,
      'lines': text(r['lines'], const []),
      'status_times': text(r['status_times'], const {}),
      'sale_ids': text(r['sale_ids'], const []),
      'extra': r['extra'] == null ? null : text(r['extra'], const {}),
    };
  }

  /// Guarda o actualiza un pedido a proveedor
  Future<void> upsertSupplierOrderToCloud(Map<String, dynamic> row) => _write('upsert_supplier_order', row);

  /// Stock de una sede extra (0.18.0): por diferencia (ventas, anulaciones, entradas)
  Future<void> adjustBranchStockInCloud(String branchId, String productId, String? variantId, int delta) =>
      _write('adjust_branch_stock', {'branch_id': branchId, 'product_id': productId, 'variant_key': variantId ?? '', 'delta': delta});

  /// Stock exacto de una sede extra (ajuste, conteo, importar)
  Future<void> setBranchStockInCloud(String branchId, String productId, String? variantId, int stock, {int? minStock}) => _write(
      'set_branch_stock', {'branch_id': branchId, 'product_id': productId, 'variant_key': variantId ?? '', 'stock': stock, 'min_stock': minStock});

  /// Precio propio de una sede extra (0.18.12); null = vuelve al precio del negocio
  /// [offered] y [prices]: servicios (0.18.13); los productos no los mandan
  Future<void> setBranchPriceInCloud(
          {required String businessId,
          required String branchId,
          required String itemId,
          double? price,
          Map<String, double>? prices,
          bool? offered}) =>
      _write('set_branch_price', {
        'business_id': businessId,
        'branch_id': branchId,
        'item_id': itemId,
        'price': price,
        if (offered != null) ...{'prices': prices, 'is_offered': offered},
      });

  /// En qué sede trabaja una persona del equipo (null = Principal)
  Future<void> setMemberBranchInCloud(String memberId, String? branchId) =>
      _write('set_member_branch', {'id': memberId, 'branch_id': branchId});

  /// Venta o anulación de una variante: ajuste por diferencia
  Future<void> adjustVariantStockInCloud(String variantId, int delta) =>
      _write('adjust_variant_stock', {'id': variantId, 'delta': delta});

  /// Registra una venta en Supabase
  Future<void> insertSaleToCloud(Map<String, dynamic> s) => _write('upsert_sale', s);

  /// «Entregado» y, si era «Paga al recibir», cómo y cuándo se cobró (0.18.22)
  Future<void> updateSaleDeliveryInCloud(String saleId, Map<String, Object?> fields) =>
      _write('update_sale_delivery', {...fields, 'id': saleId});

  /// Elimina una venta anulada de Supabase
  Future<void> deleteSaleFromCloud(String saleId) => _write('delete_sale', {'id': saleId});

  /// Fija el stock exacto de un producto (ajuste manual o importación)
  Future<void> updateProductStockInCloud(String productId, int newStock) =>
      _write('update_stock', {'id': productId, 'stock': newStock});

  /// Suma o resta stock (ventas y anulaciones): no se pisa con otros dispositivos
  Future<void> adjustProductStockInCloud(String productId, int delta) =>
      _write('adjust_stock', {'id': productId, 'delta': delta});

  /// Suma o resta deuda de un cliente (fiados, abonos y anulaciones)
  /// [branchId]: sede extra de la deuda (0.18.12); null = Principal
  Future<void> adjustCustomerDebtInCloud(String customerId, double delta, {String? authRequestId, String? branchId}) =>
      _write('adjust_debt', {
        'id': customerId,
        'delta': delta,
        if (authRequestId != null) 'auth_request_id': authRequestId,
        if (branchId != null) 'branch_id': branchId,
      });

  /// Guarda o actualiza una empresa en Supabase
  Future<void> upsertBusinessToCloud(Map<String, dynamic> b) => _write('upsert_business', b);

  /// Actualiza el estado de eliminación (papelera) de una empresa en Supabase
  Future<void> updateBusinessDeletedStatus(String businessId, bool isDeleted) => _write('update_business_deleted', {
        'id': businessId,
        'is_deleted': isDeleted ? 1 : 0,
        'deleted_at': isDeleted ? DateTime.now().toIso8601String() : null,
      });

  /// Guarda o actualiza un cliente en Supabase
  Future<void> upsertCustomerToCloud(Map<String, dynamic> c) => _write('upsert_customer', c);

  /// Actualiza el perfil (nombre, teléfono, foto) de un usuario en Supabase.
  Future<void> upsertUserToCloud(Map<String, dynamic> u) => _write('update_user', {
        'id': u['id'],
        'name': u['name'],
        'phone': u['phone'],
        'avatar_path': u['avatar_path'],
      });

  /// Guarda o actualiza una categoría en Supabase
  Future<void> upsertCategoryToCloud(Map<String, dynamic> c) => _write('upsert_category', c);

  /// Elimina una categoría de Supabase
  Future<void> deleteCategoryFromCloud(String categoryId) => _write('delete_category', {'id': categoryId});

  /// Guarda o actualiza un miembro de equipo en Supabase
  Future<void> upsertBusinessMemberToCloud(Map<String, dynamic> m) => _write('upsert_member', m);

  /// Elimina un miembro de equipo de Supabase
  Future<void> deleteBusinessMemberFromCloud(String memberId) => _write('delete_member', {'id': memberId});

  /// Roles del negocio (0.15.0): ajustes del Administrador y del Cajero, y roles propios
  Future<void> upsertBusinessRoleToCloud(Map<String, dynamic> row) => _write('upsert_business_role', row);
  Future<void> deleteBusinessRoleFromCloud(String roleId) => _write('delete_business_role', {'id': roleId});

  /// Sube un lote con vencimiento o un cambio con el proveedor (0.16.0, fase 2b)
  Future<void> upsertProductLotToCloud(Map<String, dynamic> row) => _write('upsert_product_lot', row);
  Future<void> upsertLotExchangeToCloud(Map<String, dynamic> row) => _write('upsert_lot_exchange', row);

  /// Sube una meta de ventas (0.16.0)
  Future<void> upsertSalesGoalToCloud(Map<String, dynamic> row) => _write('upsert_sales_goal', row);

  /// Sube una anotación del registro de actividad (ver ActivityRepository)
  Future<void> insertActivityToCloud(Map<String, dynamic> row) => _write('insert_activity', row);

  /// Sube el logo del negocio a la carpeta del negocio (mismo bucket y permisos que las
  /// fotos de productos: lo ven los miembros y lo cambian dueño y admin)
  Future<String?> uploadBusinessLogo({required String businessId, required String localFilePath}) =>
      uploadProductImage(businessId: businessId, productId: 'logo', localFilePath: localFilePath);

  /// Sube la imagen del producto a Supabase Storage (bucket: product-images) y retorna la URL pública
  Future<String?> uploadProductImage({
    required String businessId,
    required String productId,
    required String localFilePath,
  }) async {
    try {
      if (!_isInitialized) await initialize();
      if (client == null) return null;

      if (kIsWeb) {
        return localFilePath.startsWith('http') ? localFilePath : null;
      }

      final file = File(localFilePath);
      if (!await file.exists()) return null;

      final extension = localFilePath.toLowerCase().endsWith('.png') ? 'png' : 'jpg';
      final storagePath = '$businessId/$productId.$extension';

      await client!.storage.from('product-images').upload(
        storagePath,
        file,
        fileOptions: FileOptions(
          upsert: true,
          contentType: extension == 'png' ? 'image/png' : 'image/jpeg',
        ),
      );

      await removeStorageFiles('product-images', businessId, prefix: productId, keep: '$productId.$extension');
      final publicUrl = client!.storage.from('product-images').getPublicUrl(storagePath);
      final urlWithTimestamp = '$publicUrl?t=${DateTime.now().millisecondsSinceEpoch}';
      return urlWithTimestamp;
    } catch (e) {
      debugPrint('Error al subir imagen a Supabase Storage: $e');
      return null;
    }
  }

  /// Elimina una empresa permanentemente de Supabase y todos sus datos relacionados
  Future<void> deleteBusinessPermanently(String businessId) async {
    try {
      if (!(await isCloudSyncEnabled())) return;
      if (!_isInitialized) await initialize();
      if (client == null) return;

      // 1. Archivos primero (fotos, logo y facturas de compra), todos: al borrar el negocio
      //    se pierde el permiso sobre sus carpetas. Según los términos no se queda nada.
      for (final bucket in storageBuckets) {
        await removeStorageFiles(bucket, businessId);
      }

      // 2. Borrar el negocio: ventas, clientes, productos, categorías y miembros caen
      //    en cascada. Con RLS un borrado sin permiso no da error, solo 0 filas.
      if (!await _deleteBusinessRow(businessId)) {
        debugPrint('No se pudo eliminar el negocio $businessId en Supabase (sin permiso o inexistente).');
        return;
      }
      debugPrint('Empresa $businessId destruida permanentemente de Supabase.');
    } catch (e) {
      debugPrint('Error al eliminar negocio permanentemente en Supabase: $e');
    }
  }

  /// Opción A: Purgar únicamente los datos en la Nube (mantiene la base local SQLite intacta)
  Future<bool> purgeCloudDataForUser(String userId, [String? userEmail]) async {
    try {
      if (!_isInitialized) await initialize();
      if (client == null) return false;

      final db = await AppDatabase.instance.database;
      final localBusinesses = await db.query('businesses', where: 'user_id = ?', whereArgs: [userId]);
      final bizIds = localBusinesses.map((b) => b['id'] as String).toList();

      // Cada negocio arrastra en cascada sus ventas, productos, clientes, categorías y miembros
      var allDeleted = true;
      for (final bizId in bizIds) {
        if (!await _deleteBusinessRow(bizId)) {
          debugPrint('No se pudo purgar el negocio $bizId en Supabase.');
          allDeleted = false;
        }
      }
      if (!allDeleted) return false;

      // Desactivar el flag de sincronización en la nube (volver a Modo Local Privado)
      await setCloudSyncEnabled(false);
      return true;
    } catch (e) {
      debugPrint('Error purgando datos de Supabase: $e');
      return false;
    }
  }

  /// Borra un negocio en la nube y confirma que se borró de verdad
  Future<bool> _deleteBusinessRow(String businessId) async {
    try {
      final deleted = await client!.from('businesses').delete().eq('id', businessId).select('id');
      return deleted.isNotEmpty;
    } catch (e) {
      debugPrint('Error eliminando el negocio $businessId en Supabase: $e');
      return false;
    }
  }

  /// Opción B: Eliminación Total y Definitiva de la Cuenta (Nube + Teléfono)
  ///
  /// La Edge Function `delete-account` borra en el servidor los negocios donde la
  /// cuenta es dueña única, sus membresías, su perfil y su usuario de Supabase Auth.
  /// Solo si eso funciona se limpia el teléfono, para no dejar una cuenta a medias.
  Future<void> deleteAccountCompletely() async {
    if (!_isInitialized) await initialize();
    if (client?.auth.currentSession == null) {
      throw Exception('Necesitas conexión a internet y una sesión activa para eliminar tu cuenta.');
    }

    try {
      final res = await client!.functions.invoke('delete-account');
      final data = res.data;
      if (data is! Map || data['deleted'] != true) throw Exception('respuesta inesperada: $data');
    } catch (e) {
      debugPrint('Error eliminando la cuenta en Supabase: $e');
      throw Exception('No se pudo eliminar la cuenta en la nube. Revisa tu conexión e inténtalo de nuevo.');
    }

    // Limpiar todas las tablas locales del archivo de esta cuenta
    final db = await AppDatabase.instance.database;
    for (final table in ['quotation_items', 'quotations', 'product_variants', 'customer_branch_debts', 'branch_prices']) {
      try { await db.delete(table); } catch (_) {}
    }
    await db.delete('stock_movements');
    await db.delete('customer_payments');
    await db.delete('sale_items');
    await db.delete('sales');
    await db.delete('products');
    await db.delete('customers');
    await db.delete('categories');
    await db.delete('business_members');
    await db.delete('businesses');
    await db.delete('users');
    await db.delete('app_settings');

    // Cerrar la sesión local (el usuario de Auth ya no existe en el servidor). Es a
    // propósito: el aviso «Tu sesión se cerró» no debe salir (Codex, 25 nov)
    intentionalSignOut = true;
    try {
      await client?.auth.signOut();
    } catch (_) {}
  }

  /// Script SQL listo para crear las tablas
  static const String sqlSetupScript = '''
-- 0. Tabla de Usuarios / Cuentas
CREATE TABLE IF NOT EXISTS users (
    id TEXT PRIMARY KEY,
    email TEXT UNIQUE NOT NULL,
    password TEXT NOT NULL,
    name TEXT,
    phone TEXT,
    avatar_path TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- 1. Tabla de Empresas
CREATE TABLE IF NOT EXISTS businesses (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    type TEXT NOT NULL DEFAULT 'Comercio General',
    currency TEXT NOT NULL DEFAULT 'COP',
    is_deleted INTEGER NOT NULL DEFAULT 0,
    deleted_at TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- 1.1 Tabla de Categorías
CREATE TABLE IF NOT EXISTS categories (
    id TEXT PRIMARY KEY,
    business_id TEXT REFERENCES businesses(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    color_hex TEXT DEFAULT '0xFF059669',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- 2. Tabla de Miembros del Negocio / Equipo
CREATE TABLE IF NOT EXISTS business_members (
    id TEXT PRIMARY KEY,
    business_id TEXT REFERENCES businesses(id) ON DELETE CASCADE,
    user_id TEXT NOT NULL,
    user_email TEXT NOT NULL,
    user_name TEXT NOT NULL,
    role TEXT NOT NULL DEFAULT 'CASHIER',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- 3. Tabla de Productos
CREATE TABLE IF NOT EXISTS products (
    id TEXT PRIMARY KEY,
    business_id TEXT REFERENCES businesses(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    sku TEXT NOT NULL,
    category TEXT NOT NULL DEFAULT 'General',
    cost_price NUMERIC(12, 2) NOT NULL DEFAULT 0,
    sale_price NUMERIC(12, 2) NOT NULL,
    current_stock INTEGER NOT NULL DEFAULT 0,
    min_stock_alert INTEGER NOT NULL DEFAULT 5,
    image_url TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- 4. Tabla de Clientes y Fiados
CREATE TABLE IF NOT EXISTS customers (
    id TEXT PRIMARY KEY,
    business_id TEXT REFERENCES businesses(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    phone TEXT,
    address TEXT,
    debt_balance NUMERIC(12, 2) NOT NULL DEFAULT 0,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- 5. Tabla de Ventas
CREATE TABLE IF NOT EXISTS sales (
    id TEXT PRIMARY KEY,
    business_id TEXT REFERENCES businesses(id) ON DELETE CASCADE,
    product_id TEXT REFERENCES products(id) ON DELETE SET NULL,
    product_name TEXT,
    quantity INTEGER NOT NULL,
    unit_price NUMERIC(12, 2) NOT NULL,
    unit_cost NUMERIC(12, 2) NOT NULL DEFAULT 0,
    total_amount NUMERIC(12, 2) NOT NULL,
    payment_method TEXT NOT NULL DEFAULT 'Efectivo',
    customer_id TEXT REFERENCES customers(id) ON DELETE SET NULL,
    customer_name TEXT,
    sale_date TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Asegurar columnas nuevas en caso de que la tabla ya existiera previamente
ALTER TABLE sales ADD COLUMN IF NOT EXISTS product_name TEXT;
ALTER TABLE sales ADD COLUMN IF NOT EXISTS customer_name TEXT;

-- Desactivar RLS temporalmente para acceso directo de prueba
ALTER TABLE users DISABLE ROW LEVEL SECURITY;
ALTER TABLE businesses DISABLE ROW LEVEL SECURITY;
ALTER TABLE categories DISABLE ROW LEVEL SECURITY;
ALTER TABLE business_members DISABLE ROW LEVEL SECURITY;
ALTER TABLE products DISABLE ROW LEVEL SECURITY;
ALTER TABLE customers DISABLE ROW LEVEL SECURITY;
ALTER TABLE sales DISABLE ROW LEVEL SECURITY;
''';
}
