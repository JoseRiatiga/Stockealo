import 'package:flutter/foundation.dart';

import '../../../core/database/app_database.dart';
import '../../sales/models/quotation.dart';

/// ¿El negocio usa la tienda en línea? De eso depende que se vea «Pedidos de la tienda»
/// (0.18.27): con la tienda activa, o con pedidos guardados aunque esté apagada, para no
/// esconder uno sin atender. Mientras no se sepa, se ve.
abstract final class StoreInUse {
  static final ValueNotifier<bool> value = ValueNotifier(true);

  static String? _businessId;

  static String _key(String businessId) => 'store_enabled_$businessId';

  /// Se abrió este negocio: usa lo último que se supo, sin esperar la nube
  static Future<void> open(String businessId) {
    _businessId = businessId;
    return refresh(businessId);
  }

  /// Lo que dijo la nube: se guarda para cuando no haya internet
  static Future<void> remember(String businessId, {required bool enabled}) async {
    try {
      await AppDatabase.instance.setSetting(_key(businessId), enabled ? '1' : '0');
      await refresh(businessId);
    } catch (e) {
      debugPrint('No se pudo anotar si la tienda está activa: $e');
    }
  }

  static Future<void> refresh(String businessId) async {
    if (businessId != _businessId) return;
    final off = await AppDatabase.instance.getSetting(_key(businessId)) == '0';
    final inUse = !off || await _hasOrders(businessId);
    // Mientras se leía pudieron cambiar de negocio
    if (businessId == _businessId) value.value = inUse;
  }

  static Future<bool> _hasOrders(String businessId) async {
    final db = await AppDatabase.instance.database;
    final rows = await db.query('quotations',
        columns: ['id'], where: 'business_id = ? AND source = ?', whereArgs: [businessId, Quotation.sourceStore], limit: 1);
    return rows.isNotEmpty;
  }

  @visibleForTesting
  static void reset() {
    _businessId = null;
    value.value = true;
  }
}
