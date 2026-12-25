import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException, PostgrestException, StorageException;
import 'package:uuid/uuid.dart';

import '../database/app_database.dart';

/// Envía una operación pendiente a la nube. Debe lanzar una excepción si falla.
typedef SyncSender = Future<void> Function(String operation, Map<String, dynamic> payload);

/// Cola local de escrituras hacia Supabase.
///
/// Cada cambio se guarda en `pending_sync` antes de intentar enviarlo, así no se
/// pierde si no hay conexión. Se envían en orden de llegada. Si la nube rechaza uno
/// (0.18.24), ese se aparta y los demás siguen; solo esperan detrás los del mismo
/// registro, para no aplicarlos en desorden (por ejemplo, borrar algo antes de crearlo).
///
/// Cómo va la subida a la nube (para el aviso de arriba y Ajustes)
@immutable
class SyncStatus {
  /// Cambios esperando subir
  final int pending;

  /// Cambios que la nube rechazó, y los del mismo registro que esperan detrás: no se
  /// borran y se reintentan solos cada tanto
  final int failed;

  /// El último intento falló por falta de conexión
  final bool offline;

  const SyncStatus({this.pending = 0, this.failed = 0, this.offline = false});

  @override
  bool operator ==(Object other) =>
      other is SyncStatus && other.pending == pending && other.failed == failed && other.offline == offline;

  @override
  int get hashCode => Object.hash(pending, failed, offline);
}

class SyncQueue {
  static final SyncQueue instance = SyncQueue(() => AppDatabase.instance.database);

  SyncQueue(this._database);

  final Future<Database> Function() _database;

  /// Hasta la 0.18.23 un cambio se rendía a los 20 intentos y los siguientes pasaban por
  /// encima. Los que quedaron así están en desorden: solo suben con «Reintentar», y no
  /// frenan nada. Desde la 0.18.24 los intentos no pasan de [_maxCounted].
  static const int legacyAttempts = 20;
  static const int _maxCounted = legacyAttempts - 1;

  /// Veces seguidas que la nube puede responder «error interno» (5xx) a un mismo cambio
  /// antes de apartarlo: puede ser culpa de ese cambio y no de la nube
  static const int maxStalls = 10;

  /// Estado de la subida, para el aviso «Sin conexión» y Ajustes
  final ValueNotifier<SyncStatus> status = ValueNotifier(const SyncStatus());

  /// Cuándo quedó todo arriba por última vez (la nube de la barra, 0.16.0)
  final ValueNotifier<DateTime?> lastUpload = ValueNotifier(null);

  /// El error es por falta de conexión (no un rechazo de la nube)
  static bool isNetworkError(Object e) {
    final text = e.toString();
    return const [
      'SocketException',
      'Failed host lookup',
      'ClientException',
      'XMLHttpRequest',
      'Connection refused',
      'Connection reset',
      'Network is unreachable',
      'TimeoutException',
      'Failed to fetch',
    ].any(text.contains);
  }

  /// La nube no está disponible o la sesión venció: no es un rechazo del cambio, y a
  /// los demás les pasaría lo mismo. Se espera sin contar intentos.
  static bool isTemporaryError(Object e) {
    if (isNetworkError(e)) return true;
    if (e is AuthException) return true;
    final code = switch (e) {
      PostgrestException() => e.code ?? '',
      StorageException() => e.statusCode ?? '',
      _ => '',
    };
    return RegExp(r'^(PGRST00\d|PGRST30\d|08...|53...|57P..|401|408|429|5\d\d)$').hasMatch(code);
  }

  /// Qué guarda cada operación. Casi siempre es una tabla de la nube; «stock» y «debts»
  /// son la parte del producto y del cliente que se mueve por diferencia.
  static const _tables = {
    'upsert_product': 'products',
    'delete_product': 'products',
    'update_stock': 'stock',
    'adjust_stock': 'stock',
    'adjust_variant_stock': 'product_variants',
    'upsert_supplier': 'suppliers',
    'delete_supplier': 'suppliers',
    'upsert_purchase': 'purchases',
    'upsert_service': 'services',
    'upsert_staff': 'staff',
    'upsert_attendance': 'staff_attendance',
    'upsert_commission': 'commissions',
    'delete_commission': 'commissions',
    'upsert_payout': 'staff_payouts',
    'upsert_cash_session': 'cash_sessions',
    'upsert_cash_movement': 'cash_movements',
    'update_store_order': 'store_orders',
    'release_store_order': 'store_orders',
    'upsert_appointment': 'appointments',
    'delete_appointment': 'appointments',
    'upsert_promotion': 'promotions',
    'delete_promotion': 'promotions',
    'upsert_work_order': 'work_orders',
    'upsert_supplier_order': 'supplier_orders',
    'adjust_debt': 'debts',
    'upsert_sale': 'sales',
    'update_sale_delivery': 'sales',
    'delete_sale': 'sales',
    'upsert_business': 'businesses',
    'update_business_deleted': 'businesses',
    'upsert_customer': 'customers',
    'update_user': 'users',
    'upsert_category': 'categories',
    'delete_category': 'categories',
    'upsert_member': 'business_members',
    'set_member_branch': 'business_members',
    'delete_member': 'business_members',
    'upsert_business_role': 'business_roles',
    'delete_business_role': 'business_roles',
    'upsert_product_lot': 'product_lots',
    'upsert_lot_exchange': 'lot_exchanges',
    'upsert_sales_goal': 'sales_goals',
    'insert_activity': 'business_activity',
  };

  /// Cambios que suman o restan en la nube. Llevan un número único (0.18.25): si la nube
  /// los aplicó y la respuesta se perdió, el reintento no se cuenta otra vez.
  static const movements = {'adjust_stock', 'adjust_variant_stock', 'adjust_branch_stock', 'adjust_debt'};
  static const String moveIdKey = '_move_id';

  static Map<String, dynamic> _numbered(String operation, Map<String, dynamic> payload) =>
      movements.contains(operation) && payload[moveIdKey] == null ? {...payload, moveIdKey: const Uuid().v4()} : payload;

  /// Los registros que toca un cambio, como `tabla:id`. El stock y la deuda van aparte
  /// del producto y del cliente: se mueven por diferencia y no dependen de sus datos.
  @visibleForTesting
  static Set<String> recordKeys(String operation, Map<String, dynamic> p) => switch (operation) {
        'replace_variants' => {
            'products:${p['product_id']}',
            for (final v in (p['variants'] as List? ?? const [])) 'product_variants:${(v as Map)['id']}',
          },
        'adjust_branch_stock' || 'set_branch_stock' => {
            branchStockKey(p['branch_id'], p['product_id'], p['variant_key']),
          },
        'set_branch_price' => {'branch_prices:${p['branch_id']}|${p['item_id']}'},
        _ => {'${_tables[operation] ?? operation}:${p['id']}'},
      };

  static String branchStockKey(Object? branchId, Object? productId, Object? variantKey) =>
      'branch_stock:$branchId|$productId|${variantKey ?? ''}';

  /// Lo que tiene que existir en la nube antes: si falta, la nube no avisa y el
  /// movimiento de stock o de deuda se perdería
  static (String table, String id)? _parentOf(String operation, Map<String, dynamic> p) => switch (operation) {
        'update_stock' || 'adjust_stock' => ('products', '${p['id']}'),
        'adjust_debt' => ('customers', '${p['id']}'),
        _ => null,
      };

  static Map<String, dynamic>? _payload(Map<String, Object?> row) {
    try {
      return Map<String, dynamic>.from(jsonDecode(row['payload'] as String) as Map);
    } catch (_) {
      return null;
    }
  }

  /// Los cambios apartados: los que rechazó la nube y los que esperan detrás de ellos
  Future<List<SyncIssue>> issues() async {
    final db = await _database();
    // Lo normal es que no haya ninguno: no se lee la cola entera, que sin internet crece
    if ((await db.query('pending_sync', columns: ['id'], where: 'attempts > 0', limit: 1)).isEmpty) return const [];
    final held = <String>{};
    final out = <SyncIssue>[];
    for (final row in await db.query('pending_sync', orderBy: 'id ASC')) {
      final operation = row['operation'] as String;
      final payload = _payload(row) ?? const {};
      final keys = recordKeys(operation, payload);
      final parent = _parentOf(operation, payload);
      final attempts = row['attempts'] as int;
      final waits = keys.any(held.contains) || (parent != null && held.contains('${parent.$1}:${parent.$2}'));
      if (attempts == 0 && !waits) continue;
      if (attempts < legacyAttempts) held.addAll(keys);
      out.add(SyncIssue(
        operation: operation,
        payload: payload,
        error: attempts == 0 ? null : row['last_error'] as String?,
        keys: keys,
      ));
    }
    return out;
  }

  /// Los registros (`tabla:id`) con cambios de este equipo que la nube todavía no
  /// aceptó: al bajar no se pisan
  Future<Set<String>> heldRecords() async => {for (final i in await issues()) ...i.keys};

  /// Los registros con cambios todavía en la cola, apartados o no
  Future<Set<String>> queuedRecords() async {
    final db = await _database();
    return {
      for (final row in await db.query('pending_sync', columns: ['operation', 'payload']))
        ...recordKeys(row['operation'] as String, _payload(row) ?? const {}),
    };
  }

  /// Desde cuándo se puede volver a intentar cada rechazado. Solo en memoria: al abrir
  /// la app se intentan todos una vez.
  final Map<int, DateTime> _nextTry = {};
  final Map<int, int> _stalls = {};

  /// Cuánto se espera tras cada rechazo: 5, 10, 20, 40 y máximo 60 minutos
  @visibleForTesting
  static Duration retryDelay(int attempts) => Duration(minutes: attempts >= 5 ? 60 : 5 << (attempts - 1));

  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  Future<void>? _running;

  Future<void> enqueue(String operation, Map<String, dynamic> payload) async {
    final db = await _database();
    await db.insert('pending_sync', {
      'operation': operation,
      'payload': jsonEncode(_numbered(operation, payload)),
      'attempts': 0,
      'created_at': DateTime.now().toIso8601String(),
    });
    await refreshStatus();
  }

  Future<int> _total() async {
    final db = await _database();
    return Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM pending_sync')) ?? 0;
  }

  /// Cambios esperando subir (sin contar los apartados)
  Future<int> pendingCount() async => await _total() - (await issues()).length;

  /// Cambios apartados: ver [issues]
  Future<int> failedCount() async => (await issues()).length;

  /// Todo lo que todavía no está en la nube, apartado o no
  Future<int> unsentCount() => _total();

  /// «Reintentar»: los apartados se intentan en el próximo envío, sin esperar su turno
  Future<void> retryFailed() async {
    _nextTry.clear();
    final db = await _database();
    await db.update('pending_sync', {'attempts': 0}, where: 'attempts >= ?', whereArgs: [legacyAttempts]);
    await refreshStatus();
  }

  /// Ids de lo que todavía no sube para una operación (por ejemplo, las ventas pendientes)
  Future<Set<String>> pendingIds(String operation) async {
    final db = await _database();
    final rows = await db.query('pending_sync', columns: ['payload'], where: 'operation = ?', whereArgs: [operation]);
    final ids = <String>{};
    for (final r in rows) {
      try {
        final id = (jsonDecode(r['payload'] as String) as Map)['id'];
        if (id is String) ids.add(id);
      } catch (_) {}
    }
    return ids;
  }

  /// Recalcula el estado; [offline] cambia el aviso de conexión si se indica
  Future<void> refreshStatus({bool? offline}) async {
    final failed = await failedCount();
    status.value = SyncStatus(
      pending: await _total() - failed,
      failed: failed,
      offline: offline ?? status.value.offline,
    );
  }

  /// Envía las operaciones pendientes. Si ya hay un envío en curso, espera a que
  /// termine y no lanza otro en paralelo. Devuelve cuántas quedaron pendientes, sin
  /// contar las apartadas.
  ///
  /// [exists] dice si un registro ya está en la nube: así, si solo se rechazó una
  /// edición del producto, su stock se sigue moviendo.
  Future<int> flush(SyncSender send, {Future<bool> Function(String table, String id)? exists}) async {
    while (_running != null) {
      await _running;
    }
    final run = _flush(send, exists);
    _running = run;
    try {
      await run;
    } finally {
      _running = null;
    }
    return pendingCount();
  }

  Future<void> _flush(SyncSender send, Future<bool> Function(String, String)? exists) async {
    final offline = await _sendAll(send, exists);
    await refreshStatus(offline: offline);
    if (!offline && status.value.pending == 0 && status.value.failed == 0) lastUpload.value = DateTime.now();
  }

  /// Devuelve true si se detuvo por falta de conexión
  Future<bool> _sendAll(SyncSender send, Future<bool> Function(String, String)? exists) async {
    final db = await _database();
    final rows = await db.query('pending_sync', where: 'attempts < ?', whereArgs: [legacyAttempts], orderBy: 'id ASC');
    // Registros con un cambio apartado: lo que venga del mismo registro espera detrás
    final held = <String>{};
    for (final row in rows) {
      final id = row['id'] as int;
      final operation = row['operation'] as String;
      final stored = _payload(row);
      var payload = stored ?? const <String, dynamic>{};
      final keys = recordKeys(operation, payload);
      final notYet = _nextTry[id]?.isAfter(clock()) ?? false;
      if (notYet || keys.any(held.contains)) {
        held.addAll(keys);
        continue;
      }
      try {
        final parent = _parentOf(operation, payload);
        if (parent != null && held.contains('${parent.$1}:${parent.$2}')) {
          if (exists == null || !await exists(parent.$1, parent.$2)) {
            held.addAll(keys);
            continue;
          }
        }
        if (stored != null) {
          // Lo que se encoló antes de la 0.18.25 no trae número: se guarda antes de
          // enviar, para que el reintento lleve el mismo
          payload = _numbered(operation, stored);
          if (!identical(payload, stored)) {
            await db.update('pending_sync', {'payload': jsonEncode(payload)}, where: 'id = ?', whereArgs: [id]);
          }
        }
        await send(operation, payload);
        await db.delete('pending_sync', where: 'id = ?', whereArgs: [id]);
        _stalls.remove(id);
        // Subió algo que estaba apartado: puede ser lo que otros necesitaban
        if (row['attempts'] as int > 0) _nextTry.clear();
      } catch (e) {
        // Sin conexión: no cuenta como intento; todo sigue esperando en orden
        if (isNetworkError(e)) {
          debugPrint('Sincronización: sin conexión, se reintenta luego ("$operation")');
          return true;
        }
        if (isTemporaryError(e)) {
          final server = RegExp(r'^5\d\d$').hasMatch(e is PostgrestException ? e.code ?? '' : e is StorageException ? e.statusCode ?? '' : '');
          final stalls = server ? (_stalls[id] ?? 0) + 1 : 0;
          _stalls[id] = stalls;
          if (stalls < maxStalls) {
            debugPrint('Sincronización: la nube no está disponible, se reintenta luego ("$operation"): $e');
            return false;
          }
        }
        // La nube no lo aceptó: se aparta (no se borra) y los demás siguen
        final attempts = (row['attempts'] as int) + 1;
        await db.update(
          'pending_sync',
          {'attempts': attempts > _maxCounted ? _maxCounted : attempts, 'last_error': e.toString()},
          where: 'id = ?',
          whereArgs: [id],
        );
        _nextTry[id] = clock().add(retryDelay(attempts));
        held.addAll(keys);
        debugPrint('Sincronización: "$operation" quedó apartado (intento $attempts): $e');
      }
    }
    return false;
  }
}

/// Un cambio que la nube no aceptó. [error] es null si solo espera detrás de otro.
@immutable
class SyncIssue {
  final String operation;
  final Map<String, dynamic> payload;
  final String? error;
  final Set<String> keys;

  const SyncIssue({required this.operation, required this.payload, this.error, this.keys = const {}});
}
