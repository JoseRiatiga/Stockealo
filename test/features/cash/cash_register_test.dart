import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/phone_alerts_service.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/cash/models/cash_session.dart';
import 'package:stockealo/features/cash/presentation/widgets/close_cash.dart';
import 'package:stockealo/features/cash/presentation/screens/cash_register_screen.dart';
import 'package:stockealo/features/reports/data/profit_report_repository.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/suppliers/data/supplier_repository.dart';
import 'package:stockealo/features/suppliers/models/purchase.dart';

/// Arqueo de caja mejorado (0.12.0): movimientos, propinas, mercancía de contado,
/// cierre por forma de pago, nota obligatoria si no cuadra y comprobante
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'cash-test';
  const businessId = 'biz-cash';
  final appDb = AppDatabase.instance;
  final repo = CashRegisterRepository.instance;
  final opened = DateTime(2026, 11, 10, 8);
  final business = Business(id: businessId, userId: 'u1', name: 'Tienda Ana', cashRegisterEnabled: true, createdAt: opened);

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    dbDir = await Directory.systemTemp.createTemp('stockealo_cash_');
    await databaseFactory.setDatabasesPath(dbDir.path);
  });

  setUp(() async {
    // El registro de actividad se guarda sin esperar: se deja terminar antes de cerrar la base
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    await appDb.useAccount(account);
    final db = await appDb.database;
    await db.insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await db.insert('businesses', business.toMap());
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: opened);
  });

  tearDown(() => AuthRepository.debugCurrentUser = null);

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  Future<void> sale(String id, double total, String method, DateTime at) async {
    final db = await appDb.database;
    await db.insert('sales', {
      'id': id, 'business_id': businessId, 'product_name': 'Arroz', 'quantity': 1, 'date': at.toIso8601String(),
      'total': total, 'total_cost': 0, 'net_profit': total, 'payment_method': method,
      'created_at': at.toIso8601String(), 'is_synced': 0,
    });
  }

  test('lo esperado suma ventas y abonos en efectivo, propinas y entradas, y resta salidas y mercancía de contado', () async {
    final session = await repo.openSession(businessId: businessId, openingAmount: 50000, openedBy: 'Ana', now: opened);
    final at = opened.add(const Duration(hours: 1));
    await sale('s1', 30000, 'EFECTIVO', at);
    await sale('s2', 20000, 'TRANSFERENCIA', at);
    await sale('s3', 10000, 'FIADO', at);
    final db = await appDb.database;
    await db.insert('customers', {
      'id': 'c1', 'business_id': businessId, 'name': 'Carlos', 'debt_balance': 0, 'created_at': at.toIso8601String(),
    });
    await db.insert('customer_payments', {
      'id': 'a1', 'business_id': businessId, 'customer_id': 'c1', 'amount': 5000, 'payment_method': 'EFECTIVO',
      'date': at.toIso8601String(),
    });
    // Propina en efectivo de un lavado entregado en el turno
    await db.insert('work_orders', {
      'id': 'o1', 'business_id': businessId, 'number': '1', 'status': 'ENTREGADA', 'lines': '[]', 'tip': 3000,
      'payment_method': 'EFECTIVO', 'created_at': at.toIso8601String(), 'updated_at': at.toIso8601String(),
    });
    // Mercancía que llegó pagada de contado
    await db.insert('purchases', {
      'id': 'p1', 'business_id': businessId, 'date': at.toIso8601String(), 'items': '[]', 'total': 12000,
      'payment_terms': 'CONTADO', 'created_at': at.toIso8601String(),
    });
    await repo.addMovement(session: session, kind: CashMovement.exit, reason: 'GASTO', amount: 4000, note: 'almuerzo', now: at);
    await repo.addMovement(session: session, kind: CashMovement.exit, reason: 'PROPINA', amount: 1000, note: 'a Juan', now: at);
    await repo.addMovement(session: session, kind: CashMovement.entry, reason: 'BASE', amount: 10000, now: at);

    final s = await repo.summarize(session, until: opened.add(const Duration(hours: 2)));
    expect(s.cashSales, 30000);
    expect(s.cashPayments, 5000);
    expect(s.tipsIn, 3000);
    expect(s.tipsOut, 1000);
    expect(s.tipsToDeliver, 2000);
    expect(s.cashPurchases, 12000);
    expect(s.expected, 50000 + 30000 + 5000 + 3000 - 1000 + 10000 - 4000 - 12000);
    expect(s.byMethod['TRANSFERENCIA'], 20000);
    expect(s.byMethod['FIADO'], 10000);
    expect(s.byMethod['ABONO_EFECTIVO'], 5000);
  });

  test('si no cuadra, la nota es obligatoria; el cierre guarda el resumen y el conteo por billetes', () async {
    final session = await repo.openSession(businessId: businessId, openingAmount: 20000, openedBy: 'Ana', now: opened);
    await sale('s1', 30000, 'EFECTIVO', opened.add(const Duration(hours: 1)));
    final closeAt = opened.add(const Duration(hours: 3));

    await expectLater(repo.closeSession(session: session, countedAmount: 45000, now: closeAt), throwsStateError);
    final closed = await repo.closeSession(
      session: session,
      countedAmount: 45000,
      notes: 'Di mal un vuelto',
      denominations: {20000: 2, 5000: 1},
      now: closeAt,
    );
    expect(closed.difference, -5000);
    // El nombre, no el correo (0.18.1)
    expect(closed.closedBy, 'Ana');
    expect(closed.summary['denominations'], {'20000': 2, '5000': 1});
    expect(await repo.getOpenSession(businessId), isNull);

    final text = CashRegisterRepository.receipt(
      businessName: 'Tienda Ana',
      session: closed,
      summary: await repo.summarize(closed),
      servicesLines: const ['Servicios: 3 trabajos entregados'],
    );
    expect(text, contains('Cierre de caja · Tienda Ana'));
    expect(text, contains('Efectivo: \$30.000'));
    expect(text, contains('Faltan \$5.000'));
    expect(text, contains('Nota: Di mal un vuelto'));
    expect(text, contains('Servicios: 3 trabajos entregados'));
  });

  test('cuadra exacto sin nota y no se registran movimientos en una caja cerrada', () async {
    final session = await repo.openSession(businessId: businessId, openingAmount: 10000, openedBy: 'Ana', now: opened);
    final closed = await repo.closeSession(session: session, countedAmount: 10000, now: opened.add(const Duration(hours: 1)));
    expect(closed.difference, 0);
    await expectLater(
      repo.addMovement(session: closed, kind: CashMovement.exit, reason: 'GASTO', amount: 1000),
      throwsStateError,
    );
  });

  // 0.15.0: arqueo ciego
  test('en el arqueo ciego no se pide nota: quien cuenta no sabe cuánto debía haber', () async {
    final session = await repo.openSession(businessId: businessId, openingAmount: 10000, openedBy: 'Luis', now: opened);
    final closed = await repo.closeSession(
      session: session,
      countedAmount: 8000,
      blind: true,
      now: opened.add(const Duration(hours: 1)),
    );
    // El dueño igual ve la diferencia en el cierre
    expect(closed.difference, -2000);
    expect(closed.expectedAmount, 10000);
    await initializeDateFormatting('es_CO');
    final doc = blindCashTicket(closed);
    expect(doc.before.map((r) => r.label), isNot(contains('Esperado')));
    expect(doc.stamp?.label, 'ENTREGADA');
  });

  // 0.18.19: el total de todo lo vendido, sin lo fiado ni los abonos
  test('el total vendido suma efectivo y transferencia, sin fiado ni abonos', () {
    const s = CashSummary(
      openingAmount: 50000,
      cashSales: 30000,
      cashSalesCount: 1,
      cashPayments: 5000,
      byMethod: {'EFECTIVO': 30000, 'TRANSFERENCIA': 95000, 'FIADO': 10000, 'ABONO_EFECTIVO': 5000},
    );
    expect(s.soldTotal, 125000);
    final closed = CashSession(
        id: 'x', businessId: businessId, openedBy: 'Ana', openedAt: opened, openingAmount: 50000,
        closedAt: opened.add(const Duration(hours: 1)), countedAmount: 85000, expectedAmount: 85000);
    final doc = cashTicket(closed, s);
    final rows = {for (final r in doc.before) r.label: r.value};
    expect(rows['Total vendido'], '\$125.000');
    expect(rows['Esperado en efectivo'], '\$85.000');
    expect(rows.containsKey('Esperado'), isFalse);
    final text = CashRegisterRepository.receipt(businessName: 'Tienda', session: closed, summary: s);
    expect(text, contains('Total vendido: \$125.000'));
  });

  test('una caja abierta desde ayer se marca para cerrarla', () {
    final s = CashSession(id: 'x', businessId: businessId, openedBy: 'Ana', openedAt: opened, openingAmount: 0);
    expect(s.isStale(DateTime(2026, 11, 10, 20)), isFalse);
    expect(s.isStale(DateTime(2026, 11, 11, 7)), isTrue);
  });

  test('caja semanal: solo se marca para cerrarla al séptimo día', () {
    final s = CashSession(id: 'x', businessId: businessId, openedBy: 'Ana', openedAt: opened, openingAmount: 0);
    expect(s.daysOpen(DateTime(2026, 11, 16, 23)), 6);
    expect(s.isStale(DateTime(2026, 11, 16, 23), 7), isFalse);
    expect(s.isStale(DateTime(2026, 11, 17, 7), 7), isTrue);
    // La diaria sigue igual
    expect(s.isStale(DateTime(2026, 11, 11, 7), 1), isTrue);
  });

  test('recordatorio de cierre: diario a la hora elegida, semanal al séptimo día', () {
    final s = CashSession(id: 'x', businessId: businessId, openedBy: 'Ana', openedAt: opened, openingAmount: 0);
    // Diaria: hoy a las 20 si no ha pasado, si no mañana
    expect(PhoneAlertsService.cashReminderAt(s, DateTime(2026, 11, 10, 9), 20), DateTime(2026, 11, 10, 20));
    expect(PhoneAlertsService.cashReminderAt(s, DateTime(2026, 11, 10, 21), 20), DateTime(2026, 11, 11, 20));
    // Semanal: no antes del 17 (abrió el 10) a las 20
    expect(PhoneAlertsService.cashReminderAt(s, DateTime(2026, 11, 10, 9), 20, closeDays: 7), DateTime(2026, 11, 17, 20));
    // Ya pasado el séptimo día: cada día a la hora elegida
    expect(PhoneAlertsService.cashReminderAt(s, DateTime(2026, 11, 18, 21), 20, closeDays: 7), DateTime(2026, 11, 19, 20));
  });

  test('el ajuste de caja semanal se guarda en el negocio', () async {
    final weekly = business.copyWith(cashCloseDays: 7);
    expect(Business.fromMap(weekly.toMap()).cashCloseDays, 7);
    // Valores raros o viejos quedan en diaria
    expect(Business.fromMap({...business.toMap(), 'cash_close_days': 3}).cashCloseDays, 1);
    final row = Map<String, Object?>.of(business.toMap())..remove('cash_close_days');
    expect(Business.fromMap(row).cashCloseDays, 1);
    final db = await appDb.database;
    await db.update('businesses', {'cash_close_days': 7}, where: 'id = ?', whereArgs: [businessId]);
    final saved = (await db.query('businesses', where: 'id = ?', whereArgs: [businessId])).single;
    expect(Business.fromMap(saved).cashCloseDays, 7);
  });

  test('caja obligatoria: con la caja cerrada no se puede vender, por ningún medio', () async {
    expect(await isCashClosedFor(business), isTrue);
    expect(await isCashClosedFor(business.copyWith(cashRegisterEnabled: false)), isFalse);
    await expectLater(repo.requireOpen(businessId), throwsA(isA<CashClosedException>()));
    await repo.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
    expect(await isCashClosedFor(business), isFalse);
    await repo.requireOpen(businessId);
  });

  // 0.18.15: un cliente preguntó por el arqueo; dos casos dejaban plata «sobrando»
  test('abono a un proveedor con plata de la caja: sale de la caja como «Proveedor»', () async {
    final session = await repo.openSession(businessId: businessId, openingAmount: 100000, openedBy: 'Ana', now: opened);
    final at = opened.add(const Duration(hours: 1));
    final credit = Purchase(
      id: 'p-credit', businessId: businessId, supplierName: 'Distribuidora', date: opened.subtract(const Duration(days: 3)),
      items: const [PurchaseItem(productId: 'x', productName: 'Arroz', quantity: 10, unitCost: 6000)],
      paymentTerms: 'CREDITO', isPaid: false, createdAt: opened.subtract(const Duration(days: 3)),
    );
    final db = await appDb.database;
    await db.insert('purchases', credit.toMap());
    final suppliers = SupplierRepository.instance;

    final paid = await suppliers.addPayment(credit, 40000, date: at, fromCash: session);
    expect(paid.balance, 20000);
    final s = await repo.summarize(session, until: opened.add(const Duration(hours: 2)));
    expect(s.exits, 40000);
    expect(s.expected, 60000, reason: 'el abono salió de la caja');
    final moves = await repo.movements(session);
    expect(moves.single.reason, 'PROVEEDOR');
    expect(moves.single.note, 'Abono a Distribuidora');

    // Más de lo que hay en la caja: no se guarda el abono ni la salida
    await repo.addMovement(session: session, kind: CashMovement.exit, reason: 'RETIRO', amount: 50000, now: at);
    await expectLater(suppliers.addPayment(paid, 20000, date: at, fromCash: session), throwsStateError);
    expect((await suppliers.getPurchase('p-credit'))!.balance, 20000);

    // Sin caja (Nequi, banco): no toca la caja
    await suppliers.addPayment(paid, 20000, date: at);
    expect((await repo.summarize(session, until: opened.add(const Duration(hours: 2)))).expected, 10000);
  });

  test('una venta en efectivo de un turno ya cerrado: anularla no saca la plata de la caja de hoy', () async {
    final yesterday = opened.subtract(const Duration(days: 1));
    await sale('old', 30000, 'EFECTIVO', yesterday);
    await sale('old-card', 30000, 'TRANSFERENCIA', yesterday);
    await repo.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana', now: opened);
    await sale('new', 20000, 'EFECTIVO', opened.add(const Duration(hours: 1)));
    final sales = SalesRepository.instance;
    expect(await repo.cashFromAnotherShift((await sales.getSaleById('old'))!), isTrue);
    expect(await repo.cashFromAnotherShift((await sales.getSaleById('old-card'))!), isFalse, reason: 'no fue en efectivo');
    expect(await repo.cashFromAnotherShift((await sales.getSaleById('new'))!), isFalse, reason: 'es de este turno');
    final db = await appDb.database;
    await db.update('businesses', {'cash_register_enabled': 0}, where: 'id = ?', whereArgs: [businessId]);
    expect(await repo.cashFromAnotherShift((await sales.getSaleById('old'))!), isFalse, reason: 'el negocio no usa caja');
  });

  test('contando por billetes no dice «Faltan» antes de contar (0.16.3)', () {
    expect(countDiff(counted: 0, expected: 50000, byDenomination: true, blind: false), isNull);
    expect(countDiff(counted: 20000, expected: 50000, byDenomination: true, blind: false), -30000);
    expect(countDiff(counted: 0, expected: 50000, byDenomination: false, blind: false), -50000);
    expect(countDiff(counted: null, expected: 50000, byDenomination: false, blind: false), isNull);
    expect(countDiff(counted: 50000, expected: 50000, byDenomination: true, blind: true), isNull);
  });

  // 0.18.20: las ventas del turno en Movimientos, una fila por venta
  test('la lista del turno agrupa cada venta, separa devoluciones y abonos, y cuadra con el resumen', () async {
    final session = await repo.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana', now: opened);
    final db = await appDb.database;
    Future<void> line(String id, String invoice, String product, double total, String method,
        {String? split, String? returnOf, int minutes = 10, DateTime? at}) async {
      final when = at ?? opened.add(Duration(minutes: minutes));
      await db.insert('sales', {
        'id': id, 'business_id': businessId, 'product_name': product, 'quantity': total < 0 ? -1 : 1,
        'date': when.toIso8601String(), 'total': total, 'total_cost': 0, 'net_profit': total, 'payment_method': method,
        'payment_split': split, 'invoice_number': invoice, 'return_of': returnOf, 'seller_name': 'ana@x.com',
        'created_at': when.toIso8601String(), 'is_synced': 0,
      });
    }

    // Venta de dos productos, pago mixto repartido por línea
    await line('l1', 'F-1', 'Arroz', 6000, 'MIXTO', split: '{"EFECTIVO":4000,"TRANSFERENCIA":2000}', minutes: 10);
    await line('l2', 'F-1', 'Panela', 3000, 'MIXTO', split: '{"EFECTIVO":2000,"TRANSFERENCIA":1000}', minutes: 10);
    await line('l3', 'F-2', 'Aceite', 32000, 'TRANSFERENCIA', minutes: 20);
    await line('l4', 'F-3', 'Café', 5000, 'FIADO', minutes: 30);
    // Devolución de la panela: mismo número de venta, pero va en su propia fila
    await line('l5', 'F-1', 'Panela', -3000, 'EFECTIVO', returnOf: 'l2', minutes: 40);
    // Venta del turno anterior: no entra
    await line('l0', 'F-0', 'Sal', 1000, 'EFECTIVO', at: opened.subtract(const Duration(hours: 1)));
    await db.insert('customers', {
      'id': 'c1', 'business_id': businessId, 'name': 'Carlos', 'debt_balance': 0, 'created_at': opened.toIso8601String(),
    });
    await db.insert('customer_payments', {
      'id': 'a1', 'business_id': businessId, 'customer_id': 'c1', 'amount': 2500, 'payment_method': 'EFECTIVO',
      'date': opened.add(const Duration(minutes: 50)).toIso8601String(),
    });

    final until = opened.add(const Duration(hours: 2));
    final list = await repo.shiftSales(session, until: until);
    expect(list.map((s) => s.title), ['Carlos', 'Panela', 'Café', 'Aceite', '2 productos']);
    final mixed = list.last;
    expect(mixed.total, 9000);
    expect(mixed.byMethod, {'EFECTIVO': 6000, 'TRANSFERENCIA': 3000});
    expect(mixed.methodLabel, 'Efectivo + Transferencia');
    expect(mixed.seller, 'ana@x.com');
    expect(list[1].isReturn, isTrue);
    expect(list[1].total, -3000);
    expect(list[2].isCredit, isTrue);
    expect(list.first.isPayment, isTrue);
    expect(list.first.byMethod, {'EFECTIVO': 2500});

    // Cuadra con el resumen del turno: mismas filas, mismos medios
    final sum = await repo.summarize(session, until: until);
    final bySale = <String, double>{};
    for (final s in list.where((s) => !s.isPayment)) {
      for (final e in s.byMethod.entries) {
        bySale[e.key] = (bySale[e.key] ?? 0) + e.value;
      }
    }
    for (final e in bySale.entries) {
      expect(sum.byMethod[e.key], e.value, reason: e.key);
    }
    expect(sum.byMethod['ABONO_EFECTIVO'], 2500);
  });

  // 0.18.21 (20, 22, 23, 28, 35, 74): el caso del recorrido da los mismos números en
  // Caja › Turno, el recibo del cierre, «Ventas de hoy» y Reportes
  test('venta, devolución, fiado, abono y propina por Nequi cuadran en los 4 lugares', () async {
    final session = await repo.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana', now: opened);
    final db = await appDb.database;
    Future<void> line(String id, String invoice, double total, String method, {String? returnOf, required int minutes}) async {
      final when = opened.add(Duration(minutes: minutes));
      await db.insert('sales', {
        'id': id, 'business_id': businessId, 'product_name': 'Camiseta básica (M · Negro)', 'variant_name': 'M · Negro',
        'quantity': total < 0 ? -1 : 1, 'date': when.toIso8601String(), 'total': total,
        'total_cost': total < 0 ? -15000 : 15000, 'net_profit': total < 0 ? -20000 : 20000, 'payment_method': method,
        'invoice_number': invoice, 'return_of': returnOf, 'created_at': when.toIso8601String(), 'is_synced': 0,
      });
    }

    await line('v1', 'F-1', 35000, 'EFECTIVO', minutes: 10);
    await line('d1', 'F-1', -35000, 'EFECTIVO', returnOf: 'v1', minutes: 20);
    await line('f1', 'F-2', 35000, 'FIADO', minutes: 30);
    await line('v2', 'F-3', 35000, 'NEQUI', minutes: 35);
    await db.insert('customers', {
      'id': 'c1', 'business_id': businessId, 'name': 'Ana Prueba', 'debt_balance': 15000, 'created_at': opened.toIso8601String(),
    });
    await db.insert('customer_payments', {
      'id': 'a1', 'business_id': businessId, 'customer_id': 'c1', 'amount': 20000, 'payment_method': 'NEQUI',
      'date': opened.add(const Duration(minutes: 40)).toIso8601String(),
    });
    final served = opened.add(const Duration(minutes: 45)).toIso8601String();
    await db.insert('work_orders', {
      'id': 'o1', 'business_id': businessId, 'number': '1', 'status': 'ENTREGADA', 'lines': '[]', 'tip': 2000,
      'payment_method': 'NEQUI', 'created_at': served, 'updated_at': served,
    });
    final until = opened.add(const Duration(hours: 2));

    // Movimientos: el nombre ya trae la talla, no se repite (20)
    final list = await repo.shiftSales(session, until: until);
    expect(list.where((s) => !s.isPayment).map((s) => s.title).toSet(), {'Camiseta básica (M · Negro)'});

    // Caja › Turno y recibo del cierre (22, 28): vendido, devuelto y total
    final sum = await repo.summarize(session, until: until);
    expect(sum.soldGross, 70000);
    expect(sum.returns, 35000);
    expect(sum.soldTotal, 35000, reason: 'la propina, el fiado y el abono no suman');
    expect(sum.cashReturns, 35000);
    expect(sum.cashSales, 0);
    expect(sum.tipsByMethod, {'NEQUI': 2000}, reason: 'propina por Nequi (35)');
    expect(sum.expected, 0, reason: 'el efectivo esperado no cambia');
    final text = CashRegisterRepository.receipt(businessName: 'Prueba Ropa', session: session, summary: sum);
    expect(text, contains('Ventas: \$70.000'));
    expect(text, contains('Devoluciones: -\$35.000'));
    expect(text, contains('Total vendido: \$35.000'));
    expect(text, contains('Propinas (Nequi): \$2.000'));
    final ticket = cashTicket(session, sum);
    expect(ticket.before.map((r) => '${r.label}=${r.value}'), containsAll(['Devoluciones=-\$35.000', 'Propinas (Nequi)=\$2.000']));

    // «Ventas de hoy» (22, 23, 35): mismos números, abonos y propinas aparte
    final day = DateTime(opened.year, opened.month, opened.day);
    final today = await SalesRepository.instance.getSalesSummary(businessId, from: day, to: day.add(const Duration(days: 1)));
    expect(today['sold'], 105000);
    expect(today['returned'], 35000);
    expect(today['totalAmount'], 70000, reason: 'incluye el fiado, como antes');
    expect(today['tipsByMethod'], {'NEQUI': 2000});
    expect(today['paymentsByMethod'], {'NEQUI': 20000});

    // Reportes (74): la devolución se ve
    final report = await ProfitReportRepository.instance.buildRange(businessId, day, day.add(const Duration(days: 1)),
        prevFrom: day.subtract(const Duration(days: 1)), prevTo: day);
    expect(report.returns, 35000);
    expect(report.revenue, 70000);
  });
}
