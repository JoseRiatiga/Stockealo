import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/utils/business_clock.dart';
import '../../services/models/service_models.dart' show BranchServicePrice;

/// Precios por sede (0.18.12, docs/plan-0.18.12.md parte 3B).
///
/// Por defecto cada sede cobra el precio del negocio (`products.sale_price`). El dueño
/// o un administrador le puede poner a una sede EXTRA un precio propio; la Principal
/// usa siempre el del negocio. Cambiar el precio del negocio no toca los precios
/// propios. Al leer productos de una sede, [BranchRepository.withBranchStock] pone el
/// precio de esa sede en `salePrice` y deja el del negocio en `businessPrice`.
abstract final class BranchPrices {
  /// Precios propios de una sede: producto -> precio
  static Future<Map<String, double>> inBranch(String branchId) async {
    final db = await AppDatabase.instance.database;
    final rows = await db.query('branch_prices', where: 'branch_id = ?', whereArgs: [branchId]);
    return {for (final r in rows) r['item_id'] as String: (r['price'] as num).toDouble()};
  }

  /// Precios propios de un producto: sede -> precio
  static Future<Map<String, double>> ofItem(String itemId) async {
    final db = await AppDatabase.instance.database;
    final rows = await db.query('branch_prices', where: 'item_id = ?', whereArgs: [itemId]);
    return {for (final r in rows) r['branch_id'] as String: (r['price'] as num).toDouble()};
  }

  /// Pone el precio propio de una sede; null = vuelve al precio del negocio
  static Future<void> set({
    required String businessId,
    required String branchId,
    required String itemId,
    required double? price,
  }) async {
    final db = await AppDatabase.instance.database;
    if (price == null) {
      await db.delete('branch_prices', where: 'branch_id = ? AND item_id = ?', whereArgs: [branchId, itemId]);
    } else {
      if (price <= 0) throw Exception('El precio debe ser mayor a cero.');
      await db.insert(
        'branch_prices',
        {
          'branch_id': branchId,
          'business_id': businessId,
          'item_id': itemId,
          'price': price,
          'updated_at': appNow().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await SupabaseService.instance.setBranchPriceInCloud(
        businessId: businessId, branchId: branchId, itemId: itemId, price: price);
  }

  /// Servicios (0.18.13): precio propio y disponibilidad de cada servicio en una sede
  static Future<Map<String, BranchServicePrice>> servicesIn(String branchId) async {
    final db = await AppDatabase.instance.database;
    final rows = await db.query('branch_prices', where: 'branch_id = ?', whereArgs: [branchId]);
    return {for (final r in rows) r['item_id'] as String: BranchServicePrice.fromMap(r)};
  }

  /// Servicios: lo de un servicio en cada sede extra (sede -> precio y disponibilidad)
  static Future<Map<String, BranchServicePrice>> ofService(String serviceId) async {
    final db = await AppDatabase.instance.database;
    final rows = await db.query('branch_prices', where: 'item_id = ?', whereArgs: [serviceId]);
    return {for (final r in rows) r['branch_id'] as String: BranchServicePrice.fromMap(r)};
  }

  /// Servicios: guarda lo de una sede. null = como el negocio (precio del negocio y se
  /// ofrece). Un servicio apagado sin precio propio guarda el del negocio en `price`.
  static Future<void> setService({
    required String businessId,
    required String branchId,
    required String serviceId,
    required BranchServicePrice? own,
  }) async {
    final db = await AppDatabase.instance.database;
    if (own == null) {
      await db.delete('branch_prices', where: 'branch_id = ? AND item_id = ?', whereArgs: [branchId, serviceId]);
    } else {
      if (own.price <= 0 || own.prices.values.any((p) => p <= 0)) throw Exception('El precio debe ser mayor a cero.');
      await db.insert(
        'branch_prices',
        {
          'branch_id': branchId,
          'business_id': businessId,
          'item_id': serviceId,
          'price': own.price,
          'prices': own.prices.isEmpty ? null : jsonEncode(own.prices),
          'is_offered': own.offered ? 1 : 0,
          'updated_at': appNow().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await SupabaseService.instance.setBranchPriceInCloud(
      businessId: businessId,
      branchId: branchId,
      itemId: serviceId,
      price: own?.price,
      prices: own == null || own.prices.isEmpty ? null : own.prices,
      offered: own?.offered,
    );
  }

  /// Lo que manda la nube (al bajar las sedes)
  static Future<void> replaceAll(DatabaseExecutor txn, String businessId, List<dynamic> rows) async {
    await txn.delete('branch_prices', where: 'business_id = ?', whereArgs: [businessId]);
    for (final r in rows) {
      final m = Map<String, dynamic>.from(r as Map);
      await txn.insert(
        'branch_prices',
        {
          'branch_id': m['branch_id'],
          'business_id': businessId,
          'item_id': m['item_id'],
          'price': (m['price'] as num).toDouble(),
          // Servicios por sede (0.18.13)
          'prices': m['prices'] == null ? null : (m['prices'] is String ? m['prices'] : jsonEncode(m['prices'])),
          'is_offered': m['is_offered'] == false ? 0 : 1,
          'updated_at': m['updated_at'],
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }
}
