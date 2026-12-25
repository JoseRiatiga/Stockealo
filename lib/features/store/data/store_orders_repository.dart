import 'dart:async';

import '../../business/data/branch_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;
import 'package:uuid/uuid.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/supabase_service.dart';
import '../../sales/models/quotation.dart';
import '../../../core/utils/business_clock.dart';
import 'store_order_claims.dart';

/// Un pedido que acaba de llegar
typedef NewStoreOrder = ({String id, String code, String? name, double total});

/// Lo que responde la nube al apartar un pedido para venderlo (0.18.23)
enum OrderClaim {
  /// Lo apartó este equipo: se puede vender
  mine,

  /// Otro equipo ya lo vendió
  sold,

  /// Otro equipo ya lo eliminó
  rejected,

  /// Sin conexión: no se sabe, y no se frena la venta
  unknown,

  /// Hay internet pero la nube no respondió a tiempo: se le pregunta a quien vende (0.18.25)
  slow,
}

/// Quién avisa de los pedidos (la campana y el celular). Lo conecta la navegación
/// de la app; así este repositorio no depende de las pantallas ni de los avisos.
abstract final class OrderAlerts {
  static void Function(NewStoreOrder order)? onNewOrder;
  static void Function(({String id, String code, String? name}) order)? onReminder;
}

/// Pedidos de la tienda en línea (0.13.4): el comprador los crea en la nube con su
/// código (T-0001) y aquí se bajan como cotizaciones «Tienda» para pasarlos a venta.
/// Vencen a los 7 días sin borrarse.
class StoreOrdersRepository {
  StoreOrdersRepository._();
  static final StoreOrdersRepository instance = StoreOrdersRepository._();

  static const validDays = 7;

  /// Estados del pedido en la nube
  static const cloudPending = StoreOrderClaims.pending;
  static const cloudSold = StoreOrderClaims.sold;
  static const cloudRejected = StoreOrderClaims.rejected;

  /// Pedidos sin ver: el número de «Pedidos de la tienda» en el menú. Se pone en 0 al abrirlo.
  final ValueNotifier<int> unseen = ValueNotifier(0);

  /// Si un pedido lleva este tiempo sin abrir, se recuerda una vez
  static const remindAfter = Duration(hours: 2);

  static String _seenKey(String businessId) => 'orders_seen_at_$businessId';
  static const _remindedKey = 'orders_reminded';

  /// Recalcula cuántos pedidos llegaron después de la última vez que se abrieron los pedidos
  Future<int> refreshUnseen(String businessId) async {
    final db = await AppDatabase.instance.database;
    final seen = await AppDatabase.instance.getSetting(_seenKey(businessId)) ?? '';
    final now = appNow().toIso8601String();
    final n = Sqflite.firstIntValue(await db.rawQuery(
          "SELECT COUNT(*) FROM quotations WHERE business_id = ? AND source = ? AND status = 'PENDIENTE' "
          'AND created_at > ? AND (valid_until IS NULL OR valid_until > ?)',
          [businessId, Quotation.sourceStore, seen, now],
        )) ??
        0;
    unseen.value = n;
    return n;
  }

  /// Se abrió «Pedidos de la tienda»: el número se quita (los pedidos siguen «Por confirmar»)
  Future<void> markAllSeen(String businessId) async {
    await AppDatabase.instance.setSetting(_seenKey(businessId), appNow().toIso8601String());
    unseen.value = 0;
  }

  /// Se abrió un pedido: se quita su marca «Nuevo»
  Future<void> markOpened(String quotationId) async {
    final db = await AppDatabase.instance.database;
    await db.update('quotations', {'opened_at': appNow().toIso8601String()},
        where: 'id = ? AND opened_at IS NULL', whereArgs: [quotationId]);
  }

  /// Pedidos que llevan más de [remindAfter] sin abrir y todavía no se recordaron.
  /// Se marcan como recordados (una sola vez cada uno).
  Future<List<({String id, String code, String? name})>> dueReminders(String businessId, {DateTime? now}) async {
    final db = await AppDatabase.instance.database;
    final at = now ?? appNow();
    final rows = await db.rawQuery(
      "SELECT id, quotation_number, customer_name FROM quotations WHERE business_id = ? AND source = ? AND status = 'PENDIENTE' "
      'AND opened_at IS NULL AND created_at <= ? AND (valid_until IS NULL OR valid_until > ?)',
      [businessId, Quotation.sourceStore, at.subtract(remindAfter).toIso8601String(), at.toIso8601String()],
    );
    final reminded = {...?(await AppDatabase.instance.getSetting(_remindedKey))?.split(',')};
    final due = [
      for (final r in rows)
        if (!reminded.contains(r['id']))
          (id: r['id'] as String, code: r['quotation_number'] as String, name: r['customer_name'] as String?),
    ];
    if (due.isNotEmpty) {
      reminded.addAll(due.map((d) => d.id));
      // Solo se guardan los últimos 200
      final keep = reminded.where((e) => e.isNotEmpty).toList();
      await AppDatabase.instance.setSetting(_remindedKey, keep.skip(keep.length > 200 ? keep.length - 200 : 0).join(','));
    }
    return due;
  }

  /// Trae los pedidos nuevos de la nube y avisa: cada pedido nuevo, y una vez los que
  /// llevan 2 horas sin abrir. Devuelve cuántos llegaron. Sin conexión no hace nada.
  Future<int> pull(String businessId) async {
    final arrived = await _download(businessId);
    for (final o in arrived) {
      OrderAlerts.onNewOrder?.call(o);
    }
    for (final r in await dueReminders(businessId)) {
      OrderAlerts.onReminder?.call(r);
    }
    await refreshUnseen(businessId);
    return arrived.length;
  }

  Future<List<NewStoreOrder>> _download(String businessId) async {
    final client = SupabaseService.instance.client;
    if (client == null || client.auth.currentSession == null) return const [];
    try {
      final rows = await client.from('store_orders').select().eq('business_id', businessId).eq('status', cloudPending);
      final added = await saveOrders(businessId, rows);
      await _catchUp(client, businessId, {for (final r in rows) r['id'] as String});
      return added;
    } catch (e) {
      debugPrint('Pedidos de la tienda: $e');
      return const [];
    }
  }

  /// Los que apartó este equipo: que la nube los dé por vendidos no quiere decir que los
  /// vendió otro, y si la venta falla tienen que seguir sin vender
  final Set<String> _claimedHere = {};

  /// Los intentos de apartar cada pedido que aún no terminan en venta ni se soltaron:
  /// su marca y, si la nube no respondió a tiempo, la petición que sigue en camino
  final Map<String, Map<String, Future<void>?>> _attempts = {};

  /// Cuánto se espera a la nube antes de preguntarle a quien vende
  static const claimTimeout = Duration(seconds: 6);

  static const _deviceKey = 'order_claim_device';

  /// La marca de este equipo. Se guarda, para reconocer lo que apartó antes de cerrar la app
  Future<String> _device() async {
    final saved = await AppDatabase.instance.getSetting(_deviceKey);
    if (saved != null) return saved;
    final id = const Uuid().v4();
    await AppDatabase.instance.setSetting(_deviceKey, id);
    return id;
  }

  /// Pone al día los pedidos de este equipo con lo que hicieron los demás (0.18.23)
  @visibleForTesting
  Future<void> applyCloudStatuses(String businessId, Map<String, String> statuses) async {
    final db = await AppDatabase.instance.database;
    // Solo los que aquí siguen sin vender: lo que ya es venta en este equipo no se toca
    const mine = 'id = ? AND business_id = ? AND source = ? AND status = ?';
    await db.transaction((txn) async {
      for (final e in statuses.entries) {
        final args = [e.key, businessId, Quotation.sourceStore, 'PENDIENTE'];
        if (e.value == cloudSold) {
          if (_claimedHere.contains(e.key)) continue;
          await txn.update('quotations', {'status': 'FACTURADA'}, where: mine, whereArgs: args);
        } else if (e.value == cloudRejected) {
          if (await txn.delete('quotations', where: mine, whereArgs: args) > 0) {
            await txn.delete('quotation_items', where: 'quotation_id = ?', whereArgs: [e.key]);
          }
        }
      }
    });
  }

  /// Los pedidos que aquí siguen sin vender pero la nube ya no tiene como pendientes:
  /// los vendió o los eliminó otro equipo
  Future<void> _catchUp(SupabaseClient client, String businessId, Set<String> stillPending) async {
    final db = await AppDatabase.instance.database;
    final local = await db.query('quotations',
        columns: ['id'],
        where: "business_id = ? AND source = ? AND status = 'PENDIENTE'",
        whereArgs: [businessId, Quotation.sourceStore],
        orderBy: 'created_at DESC');
    // De a 100: los que queden se ponen al día en la próxima descarga
    final ids = [for (final r in local) r['id'] as String].where((id) => !stillPending.contains(id)).take(100).toList();
    if (ids.isEmpty) return;
    final rows = await client.from('store_orders').select('id, status, claimed_by').eq('business_id', businessId).inFilter('id', ids);
    final device = await _device();
    await applyCloudStatuses(businessId, {
      for (final r in rows)
        // Lo apartó este equipo y aquí no es venta: sigue por vender
        if (r['status'] != cloudSold || !StoreOrderClaims.isFrom(r['claimed_by'], device)) r['id'] as String: r['status'] as String,
    });
  }

  /// Aparta el pedido en la nube antes de venderlo: si dos equipos lo intentan a la vez,
  /// solo uno puede. Si otro ya lo vendió o lo eliminó, aquí también queda así.
  Future<OrderClaim> claim(Quotation q) async {
    final String? status;
    _claimedHere.add(q.id);
    final mark = '${await _device()}:${const Uuid().v4()}';
    var abandoned = false;
    final request = debugClaim?.call(q.id) ?? _claimInCloud(q.id, mark, () => abandoned);
    final attempts = _attempts[q.id] ??= {};
    attempts[mark] = null;
    try {
      status = await request.timeout(claimTimeout);
    } on TimeoutException {
      abandoned = true;
      attempts[mark] = request.then((_) {}, onError: (_) {});
      return OrderClaim.slow;
    } catch (e) {
      debugPrint('No se pudo apartar el pedido: $e');
      return OrderClaim.unknown;
    }
    if (status == null) return OrderClaim.unknown;
    if (status != cloudSold && status != cloudRejected) return OrderClaim.mine;
    _forget(q.id);
    await applyCloudStatuses(q.businessId, {q.id: status});
    return status == cloudSold ? OrderClaim.sold : OrderClaim.rejected;
  }

  static Future<String?> _claimInCloud(String id, String mark, bool Function() abandoned) async {
    final client = SupabaseService.instance.client;
    if (client == null || client.auth.currentSession == null) return null;
    return StoreOrderClaims.claim(client, id, mark, abandoned: abandoned);
  }

  Map<String, Future<void>?> _forget(String id) {
    _claimedHere.remove(id);
    return _attempts.remove(id) ?? const {};
  }

  /// Lo elimina en la nube si nadie lo ha vendido (0.18.24). Devuelve false si otro
  /// equipo ya lo vendió: aquí también queda vendido. Sin conexión queda en la cola,
  /// que tampoco tapa una venta.
  Future<bool> reject(String id, String businessId) async {
    String? status;
    try {
      status = await (debugReject ?? _rejectInCloud)(id).timeout(const Duration(seconds: 6));
    } catch (e) {
      debugPrint('No se pudo eliminar el pedido en la nube: $e');
    }
    // Si lo apartó este equipo y la venta falló, no lo vendió otro
    final mine = _claimedHere.contains(id);
    if (status == cloudSold && !mine) {
      await applyCloudStatuses(businessId, {id: cloudSold});
      return false;
    }
    if (status == null || status == cloudSold) await SupabaseService.instance.updateStoreOrderInCloud(id, cloudRejected);
    return true;
  }

  /// Cómo quedó el pedido: [cloudRejected] si se eliminó; null si no se sabe
  static Future<String?> _rejectInCloud(String id) async {
    final client = SupabaseService.instance.client;
    if (client == null || client.auth.currentSession == null) return null;
    return StoreOrderClaims.reject(client, id, await instance._device());
  }

  /// Lo devuelve si al final no se vendió. Solo suelta lo que apartó este equipo, y nunca
  /// lo que ya es venta aquí (se vendió desde otra pestaña).
  Future<void> release(Quotation q) async {
    final attempts = _forget(q.id);
    if (attempts.isEmpty) return;
    final db = await AppDatabase.instance.database;
    final open = await db.query('quotations', columns: ['id'], where: "id = ? AND status <> 'FACTURADA'", whereArgs: [q.id], limit: 1);
    if (open.isEmpty) return;
    await _releaseInCloud(q.id, attempts.keys.toList());
    // Un intento que no había respondido puede llegar a la nube después: se suelta otra vez
    for (final MapEntry(key: mark, value: late) in attempts.entries) {
      if (late != null) unawaited(late.then((_) => _releaseInCloud(q.id, [mark])));
    }
  }

  static Future<void> _releaseInCloud(String id, List<String> marks) async {
    if (debugRelease != null) return debugRelease!(id);
    await SupabaseService.instance.releaseStoreOrderInCloud(id, marks);
  }

  /// Ya es una venta: no queda nada por soltar
  void claimSold(String id) => _forget(id);

  /// Solo para pruebas: responde en lugar de la nube el estado que tenía el pedido
  @visibleForTesting
  static Future<String?> Function(String id)? debugClaim;
  @visibleForTesting
  static Future<String?> Function(String id)? debugReject;
  @visibleForTesting
  static void Function(String id)? debugRelease;

  /// Guarda en el equipo los pedidos bajados de la nube y devuelve solo los nuevos
  @visibleForTesting
  Future<List<NewStoreOrder>> saveOrders(String businessId, List<dynamic> rows) async {
    final db = await AppDatabase.instance.database;
    final added = <NewStoreOrder>[];
    for (final raw in rows) {
      final o = Map<String, dynamic>.from(raw as Map);
      final id = o['id'] as String;
      final lines = o['lines'] as List? ?? const [];
      final created = (DateTime.tryParse('${o['created_at']}') ?? appNow()).toLocal();
      // Se mira si ya está DENTRO de la transacción (0.18.22): Inicio y el menú bajan los
      // pedidos a la vez, y los dos guardaban los productos del mismo pedido
      final isNew = await db.transaction((txn) async {
        final exists = await txn.query('quotations', columns: ['id'], where: 'id = ?', whereArgs: [id], limit: 1);
        if (exists.isEmpty) {
          await txn.insert(
            'quotations',
            {
              'id': id,
              'business_id': businessId,
              'quotation_number': o['code'] as String,
              'customer_name': o['customer_name'],
              'customer_phone': o['customer_phone'],
              'total_amount': (o['total'] as num?)?.toDouble() ?? 0,
              // Cupón de la tienda (0.16.0): el descuento pasa a la venta al facturarlo
              'discount_amount': (o['discount'] as num?)?.toDouble() ?? 0.0,
              'notes': _notes(o),
              'status': 'PENDIENTE',
              'valid_until': created.add(const Duration(days: validDays)).toIso8601String(),
              'created_at': created.toIso8601String(),
              'source': Quotation.sourceStore,
              // Sede donde se pidió (0.18.3): el pedido sale en esa sede
              if ((o['branch_id'] as String?)?.isNotEmpty == true) 'branch_id': o['branch_id'],
              // Cómo lo quiere el cliente (0.18.22); vacío en los pedidos de antes
              'delivery_method': o['delivery_method'],
              'delivery_address': o['delivery_address'],
              'delivery_fee': (o['delivery_fee'] as num?)?.toDouble(),
            },
          );
        } else {
          final saved = Sqflite.firstIntValue(
                  await txn.rawQuery('SELECT COUNT(*) FROM quotation_items WHERE quotation_id = ?', [id])) ??
              0;
          if (saved <= lines.length) return false;
          // Quedó con los productos repetidos en una versión anterior: se escriben de nuevo
          await txn.delete('quotation_items', where: 'quotation_id = ?', whereArgs: [id]);
        }
        for (final l in lines) {
          final line = Map<String, dynamic>.from(l as Map);
          final qty = (line['quantity'] as num?)?.toInt() ?? 1;
          final price = (line['unit_price'] as num?)?.toDouble() ?? 0;
          await txn.insert('quotation_items', {
            'id': const Uuid().v4(),
            'quotation_id': id,
            'product_id': line['product_id'] ?? '',
            'product_name': line['name'] ?? 'Producto',
            'quantity': qty,
            'unit_price': price,
            'subtotal': (line['subtotal'] as num?)?.toDouble() ?? price * qty,
            'variant_id': line['variant_id'],
            'variant_name': line['variant_name'],
          });
        }
        return exists.isEmpty;
      });
      if (!isNew) continue;
      added.add((
        id: id,
        code: o['code'] as String,
        name: o['customer_name'] as String?,
        total: (o['total'] as num?)?.toDouble() ?? 0,
      ));
    }
    return added;
  }

  /// La nota del pedido y, si trae cupón, cuál fue
  static String? _notes(Map<String, dynamic> o) {
    var note = (o['note'] as String?)?.trim() ?? '';
    // La nube repite la dirección al principio de la nota para las versiones viejas de la
    // app; aquí ya se muestra aparte (0.18.22)
    final shipping = 'Envío: ${o['delivery_address']}';
    if (o['delivery_method'] == Quotation.shipping && note.startsWith(shipping)) {
      note = note.substring(shipping.length).replaceFirst(RegExp(r'^ · '), '');
    }
    final coupon = o['coupon_code'] as String?;
    final branch = (o['branch_id'] as String?)?.isNotEmpty == true ? BranchRepository.instance.nameOf(o['branch_id'] as String) : null;
    final parts = [
      if (branch != null) 'Pedido en $branch',
      if (coupon != null && coupon.isNotEmpty) 'Cupón $coupon',
      if (note.isNotEmpty) note,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// Cuántos pedidos de la tienda esperan confirmación (sin vencer)
  Future<int> pendingCount(String businessId) async {
    final db = await AppDatabase.instance.database;
    final now = appNow().toIso8601String();
    return Sqflite.firstIntValue(await db.rawQuery(
          "SELECT COUNT(*) FROM quotations WHERE business_id = ? AND source = ? AND status = 'PENDIENTE' "
          'AND (valid_until IS NULL OR valid_until > ?)',
          [businessId, Quotation.sourceStore, now],
        )) ??
        0;
  }
}
