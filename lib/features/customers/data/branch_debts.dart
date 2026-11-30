import 'package:sqflite/sqflite.dart';

import '../../../core/database/app_database.dart';
import '../../../core/utils/business_clock.dart';

/// Fiados por sede (0.18.12, docs/plan-0.18.12.md parte 3A).
///
/// `customers.debt_balance` sigue siendo el TOTAL de todas las sedes (Inicio, tablero
/// y Excel no cambian). `customer_branch_debts` guarda lo que se debe en cada sede
/// EXTRA. Lo de la Principal es el total menos lo de las sedes extra. Así un negocio
/// sin sedes funciona igual y una app vieja, que solo toca el total, cobra y fía en la
/// Principal. Lo que ya se debía antes de la 0.18.12 queda en la Principal.
abstract final class BranchDebts {
  /// Suma (o resta) a la deuda de un cliente en una sede extra. [branchId] null =
  /// Principal: no hay fila que tocar (sale sola del total).
  static Future<void> add(
    DatabaseExecutor db, {
    required String businessId,
    required String customerId,
    required String? branchId,
    required double delta,
  }) async {
    if (branchId == null || delta == 0) return;
    final rows = await db.query('customer_branch_debts',
        columns: ['balance'], where: 'customer_id = ? AND branch_id = ?', whereArgs: [customerId, branchId], limit: 1);
    final current = rows.isEmpty ? 0.0 : (rows.first['balance'] as num).toDouble();
    final next = current + delta;
    await db.insert(
      'customer_branch_debts',
      {
        'customer_id': customerId,
        'branch_id': branchId,
        'business_id': businessId,
        'balance': next < 0 ? 0.0 : next,
        'updated_at': appNow().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Reparte el total: lo de cada sede extra (sin pasar del total) y el resto en la
  /// Principal (clave null). Solo aparecen las sedes con deuda.
  static Map<String?, double> split(double total, Map<String, double> extras) {
    final out = <String?, double>{};
    var left = total < 0 ? 0.0 : total;
    for (final e in extras.entries) {
      if (e.value <= 0.5 || left <= 0.5) continue;
      final v = e.value > left ? left : e.value;
      out[e.key] = v;
      left -= v;
    }
    if (left > 0.5) out[null] = left;
    return {
      if (out.containsKey(null)) null: out[null]!,
      for (final e in out.entries) if (e.key != null) e.key: e.value,
    };
  }

  /// Lo de las sedes extra de todos los clientes del negocio: cliente -> sede -> saldo
  static Future<Map<String, Map<String, double>>> extrasOf(String businessId) async {
    final db = await AppDatabase.instance.database;
    final rows = await db.query('customer_branch_debts',
        where: 'business_id = ? AND balance > 0', whereArgs: [businessId]);
    final out = <String, Map<String, double>>{};
    for (final r in rows) {
      (out[r['customer_id'] as String] ??= {})[r['branch_id'] as String] = (r['balance'] as num).toDouble();
    }
    return out;
  }

  /// Lo que debe un cliente en cada sede (null = Principal)
  static Future<Map<String?, double>> ofCustomer(String customerId, double total) async {
    final db = await AppDatabase.instance.database;
    final rows = await db.query('customer_branch_debts', where: 'customer_id = ? AND balance > 0', whereArgs: [customerId]);
    return split(total, {for (final r in rows) r['branch_id'] as String: (r['balance'] as num).toDouble()});
  }

  /// Lo que debe en una sede (null = Principal)
  static double inBranch(Map<String?, double> byBranch, String? branchId) => byBranch[branchId] ?? 0;

  /// Lo que debe en las otras sedes, sin contar [branchId]
  static double elsewhere(Map<String?, double> byBranch, String? branchId) =>
      byBranch.entries.where((e) => e.key != branchId).fold(0.0, (a, e) => a + e.value);
}
