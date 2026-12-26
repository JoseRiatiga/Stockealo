import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/features/business/data/branch_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/customers/data/account_statement.dart';
import 'package:stockealo/features/goals/data/goals_repository.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/services/models/commission_models.dart';
import 'package:stockealo/features/suppliers/models/purchase.dart';

/// La nube devuelve la hora del reloj con «+00:00». Una venta bajada de la nube tiene que
/// contar igual que una hecha en este equipo, también la de la madrugada (0.18.29).
/// En un equipo en UTC estas pruebas no ven la diferencia; en el del negocio sí.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  setUpAll(() async {
    dbDir = await Directory.systemTemp.createTemp('stockealo_wall_');
    await databaseFactory.setDatabasesPath(dbDir.path);
  });
  tearDownAll(() async {
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  const account = 'wall-test';
  const biz = 'biz-1';
  Future<Database> db() => AppDatabase.instance.database;
  Future<void> reset() async {
    await SupabaseService.instance.waitForPendingWrites();
    await AppDatabase.instance.useAccount(null);
    await AppDatabase.instance.close();
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  String two(int n) => '$n'.padLeft(2, '0');
  String cloud(DateTime d, String time) => '${d.year}-${two(d.month)}-${two(d.day)}T$time+00:00';

  Future<void> sale(String id, String date, {double total = 35000}) async => (await db()).insert('sales', {
        'id': id, 'business_id': biz, 'product_id': 'p1', 'product_name': 'Camiseta', 'quantity': 1, 'total': total, 'total_cost': 18000.0,
        'net_profit': 17000.0, 'payment_method': 'EFECTIVO', 'date': date, 'created_at': date, 'invoice_number': '#$id', 'is_synced': 1,
      });

  setUp(() async {
    await reset();
    await AppDatabase.instance.useAccount(account);
    final now = appNow();
    await (await db()).insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await (await db()).insert('businesses', {...Business(id: biz, userId: 'u1', name: 'Tienda', createdAt: now).toMap(), 'cash_register_enabled': 1});
    await (await db()).insert('products', {
      'id': 'p1', 'business_id': biz, 'code': 'C', 'name': 'Camiseta', 'category': 'General', 'purchase_price': 18000, 'sale_price': 35000,
      'stock': 5, 'created_at': now.toIso8601String(), 'updated_at': now.toIso8601String(),
    });
    await BranchRepository.instance.use(biz, role: 'OWNER');
  });
  tearDown(reset);

  test('parseWall conserva la hora del reloj', () {
    expect(BusinessClock.parseWall('2026-12-26T02:15:00+00:00'), DateTime(2026, 12, 26, 2, 15));
    expect(BusinessClock.parseWall('2026-12-26T02:15:00.000Z'), DateTime(2026, 12, 26, 2, 15));
    expect(BusinessClock.parseWall('2026-12-26T02:15:00.000'), DateTime(2026, 12, 26, 2, 15));
    expect(BusinessClock.parseWall(null), isNull);
    expect(BusinessClock.parseWall('nada'), isNull);
  });

  test('«Ventas de hoy» cuenta la venta de la madrugada y no la de mañana', () async {
    final today = appNow();
    await sale('A', cloud(today, '02:15:00'));
    await sale('B', cloud(today, '23:30:00'));
    await sale('C', cloud(today.add(const Duration(days: 1)), '02:15:00'), total: 1000);
    final summary = await SalesRepository.instance.getTodaySummary(biz);
    expect(summary['count'], 2);
    expect(summary['totalAmount'], 70000);
  });

  test('la comisión bajada de la nube conserva su hora', () {
    final c = Commission.fromMap({'id': 'c', 'business_id': biz, 'staff_id': 's', 'date': '2026-12-26T02:15:00+00:00'});
    expect(c.date, DateTime(2026, 12, 26, 2, 15));
  });

  test('la compra bajada de la nube conserva su hora y su vencimiento', () {
    final purchase = Purchase.fromMap({
      'id': 'c1', 'business_id': biz, 'date': '2026-12-26T02:15:00+00:00', 'due_date': '2027-01-10T00:00:00+00:00', 'items': '[]',
    });
    expect(purchase.date, DateTime(2026, 12, 26, 2, 15));
    expect(purchase.dueDate, DateTime(2027, 1, 10));
  });

  test('las metas la ponen en su día', () async {
    await sale('A', '2026-12-26T02:15:00+00:00');
    final days = await GoalsRepository.instance.dailySales(biz, DateTime(2026, 12, 25), DateTime(2026, 12, 27));
    expect(days, [0, 35000]);
  });

  test('una venta de la caja abierta no pasa por ser de otro turno', () async {
    final now = appNow();
    await sale('A', cloud(now, '13:42:24'));
    await (await db()).insert('cash_sessions', {
      'id': 's1', 'business_id': biz, 'opened_at': DateTime(now.year, now.month, now.day, 13, 42).toIso8601String(),
      'opening_amount': 0, 'opened_by': 'Ana',
    });
    final s = (await SalesRepository.instance.getSales(businessId: biz)).single;
    expect(await CashRegisterRepository.instance.cashFromAnotherShift(s), isFalse);
  });

  test('el estado de cuenta ordena juntas las de la nube y las de este equipo', () {
    final statement = AccountStatement.fromRows(
      fiadoSales: [
        {'date': '2026-12-26T10:00:00+00:00', 'total': 100.0, 'product_name': 'Nube'},
        {'date': '2026-12-26T08:00:00.000', 'total': 50.0, 'product_name': 'Equipo'},
      ],
      payments: const [],
      currentBalance: 150,
    );
    final dates = [for (final e in statement.entries) e.date];
    expect(dates.toSet(), {DateTime(2026, 12, 26, 8), DateTime(2026, 12, 26, 10)});
  });
}
