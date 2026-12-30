import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/cash/models/cash_session.dart';
import 'package:stockealo/features/reports/data/report_export_service.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/services/data/commissions_repository.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/models/commission_models.dart';
import 'package:stockealo/features/services/models/service_models.dart';

/// Comisiones y liquidaciones (0.12.0)
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'commissions-test';
  const businessId = 'biz-com';
  final appDb = AppDatabase.instance;
  final services = ServicesRepository.instance;
  final commissions = CommissionsRepository.instance;
  final now = DateTime(2026, 11, 10, 9);
  final business = Business(
    id: businessId,
    userId: 'u1',
    name: 'Lavadero Brillo',
    servicesEnabled: true,
    serviceType: ServiceTemplate.lavadero.code,
    createdAt: now,
  );

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    dbDir = await Directory.systemTemp.createTemp('stockealo_commissions_');
    await databaseFactory.setDatabasesPath(dbDir.path);
  });

  setUp(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    await appDb.useAccount(account);
    final db = await appDb.database;
    await db.insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await db.insert('businesses', business.toMap());
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
  });

  tearDown(() => AuthRepository.debugCurrentUser = null);

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  /// Lavado de carro $20.000 al 40 % por Juan; polichado $10.000 al 50 % entre Juan y Pedro
  Future<(StaffMember, StaffMember, WorkOrder)> chargedOrder({double discount = 0, double tip = 0}) async {
    final juan = services.newStaff(businessId, 'Juan');
    final pedro = services.newStaff(businessId, 'Pedro');
    await services.saveStaff(juan);
    await services.saveStaff(pedro);
    var order = await services.createOrder(
      businessId: businessId,
      plate: 'ABC12D',
      vehicleKind: 'CARRO',
      lines: [
        WorkOrderLine(serviceId: 's1', name: 'Lavado', price: 20000, commissionPct: 40,
            staffIds: [juan.id], status: WorkOrderLine.done),
        WorkOrderLine(serviceId: 's2', name: 'Polichado', price: 10000, commissionPct: 50,
            staffIds: [juan.id, pedro.id], status: WorkOrderLine.done),
      ],
      now: now,
    );
    final sales = await SalesRepository.instance.recordServiceSale(
      order: order,
      paymentMethod: 'EFECTIVO',
      discountAmount: discount,
      tipAmount: tip,
      now: now,
    );
    order = await services.markPaid(order,
        saleIds: [for (final s in sales) s.id], paymentMethod: 'EFECTIVO', total: 30000 - discount, discount: discount, tip: tip, now: now);
    return (juan, pedro, order);
  }

  test('la comisión se reparte entre quienes hicieron el servicio', () {
    final parts = CommissionsRepository.split(10000, 50, ['a', 'b']);
    expect(parts.map((p) => p.amount), [2500, 2500]);
    expect(parts.map((p) => p.base), [5000, 5000]);
    expect(CommissionsRepository.split(10000, 50, const []), isEmpty);
  });

  test('cobrar deja la comisión sobre lo cobrado, la propina repartida y la ganancia neta', () async {
    // Descuento de $3.000: se reparte 2/3 al lavado y 1/3 al polichado
    final (juan, pedro, _) = await chargedOrder(discount: 3000, tip: 4000);
    final pending = await commissions.pending(businessId);
    final ofJuan = pending.firstWhere((e) => e.staffId == juan.id);
    final ofPedro = pending.firstWhere((e) => e.staffId == pedro.id);
    // Juan: 40 % de 18.000 + 50 % de la mitad de 9.000 + mitad de la propina
    expect(ofJuan.commissions, 7200 + 2250);
    expect(ofJuan.tips, 2000);
    expect(ofJuan.services, 2);
    expect(ofPedro.commissions, 2250);
    expect(ofPedro.tips, 2000);

    final db = await appDb.database;
    final rows = await db.query('sales', orderBy: 'total DESC');
    expect(rows.first['total'], 18000);
    expect(rows.first['total_cost'], 7200);
    expect(rows.first['net_profit'], 10800);
    expect(rows.last['total_cost'], 4500);
  });

  test('pagar marca todo como pagado y queda la liquidación', () async {
    final (juan, _, _) = await chargedOrder(tip: 2000);
    final ofJuan = (await commissions.pending(businessId)).firstWhere((e) => e.staffId == juan.id);
    final payout = await commissions.pay(businessId, ofJuan, staffName: 'Juan', now: now);
    expect(payout.total, 8000 + 2500 + 1000);
    expect((await commissions.pending(businessId)).any((e) => e.staffId == juan.id), isFalse);
    expect((await commissions.payouts(businessId)).single.staffId, juan.id);
    // Lo ganado del día sigue contando para el cierre aunque esté pagado
    final day = await commissions.earnedBetween(businessId, DateTime(2026, 11, 10), DateTime(2026, 11, 11));
    expect(day.firstWhere((e) => e.staffId == juan.id).total, payout.total);
    expect(() => commissions.pay(businessId, const StaffEarnings('x', [])), throwsStateError);
  });

  group('la comisión sale de la caja (0.18.32)', () {
    final cash = CashRegisterRepository.instance;
    Future<CashSession> openCash(double amount) =>
        cash.openSession(businessId: businessId, openingAmount: amount, openedBy: 'Ana', now: now);
    Future<List<Map<String, Object?>>> moves() async => (await appDb.database).query('cash_movements');
    Future<StaffEarnings> dueTo(StaffMember s) async =>
        (await commissions.pending(businessId)).firstWhere((e) => e.staffId == s.id);

    test('queda una sola salida por lo que se pagó', () async {
      final session = await openCash(50000);
      final (juan, _, _) = await chargedOrder(tip: 2000);
      final payout = await commissions.pay(businessId, await dueTo(juan), staffName: 'Juan', fromCash: session, now: now);
      final row = (await moves()).single;
      expect([row['kind'], row['reason'], row['amount'], row['note']], ['SALIDA', CashMovement.staffPayReason, payout.total, 'Juan']);
      expect(CashMovement.exitReasons, isNot(contains(CashMovement.staffPayReason)), reason: 'a mano no se ofrece');
    });

    test('la propina que ya se le dio no sale otra vez', () async {
      final session = await openCash(50000);
      final (juan, _, _) = await chargedOrder(tip: 2000);
      final due = await dueTo(juan);
      await commissions.pay(businessId, due, fromCash: session, cashAmount: due.total - due.tips, now: now);
      expect((await moves()).single['amount'], 10500);
      expect((await commissions.payouts(businessId)).single.total, 11500);
    });

    test('a quien alquila la silla le sale de la caja lo que de verdad recibe', () async {
      final session = await openCash(50000);
      final (juan, _, _) = await chargedOrder();
      final renter = StaffMember(
          id: juan.id, businessId: businessId, name: 'Juan', chairRent: 3000, rentPeriod: 'SEMANA', createdAt: now, updatedAt: now);
      final due = await dueTo(juan);
      final net = CommissionsRepository.balanceFor(renter, due).balance;
      expect(net, lessThan(due.total));
      final withRent = await commissions.withChairRent(businessId, due, renter, now: now);
      final payout = await commissions.pay(businessId, withRent, fromCash: session, cashAmount: net, now: now);
      expect((await moves()).single['amount'], payout.total);
      expect(await (await appDb.database).query('commissions', where: 'label LIKE ?', whereArgs: ['Alquiler%']), hasLength(1));
    });

    // 0.18.35: pagando a diario, el alquiler de la semana se descontaba completo cada vez
    for (final (period, other) in [
      ('DIA', DateTime(2026, 11, 11, 9)),
      ('SEMANA', DateTime(2026, 11, 16, 9)),
      ('MES', DateTime(2026, 12, 1, 9)),
    ]) {
      test('el alquiler de silla se descuenta una sola vez por periodo: $period (0.18.35)', () async {
        final juan = StaffMember(
            id: 'juan', businessId: businessId, name: 'Juan', chairRent: 3000, rentPeriod: period, createdAt: now, updatedAt: now);
        await services.saveStaff(juan);
        Future<double> earnAndPay(String id, DateTime at) async {
          await (await appDb.database).insert('commissions', Commission(
            id: id, businessId: businessId, staffId: juan.id, label: 'Corte', base: 10000, pct: 100, amount: 10000, date: at, updatedAt: at,
          ).toMap());
          final due = await dueTo(juan);
          final balance = CommissionsRepository.balanceFor(juan, due).balance;
          final payout = await commissions.pay(businessId, await commissions.withChairRent(businessId, due, juan, now: at), now: at);
          expect(payout.total, balance, reason: 'lo que se muestra es lo que se paga');
          return payout.total;
        }

        expect(await earnAndPay('c1', now), 7000);
        expect(await earnAndPay('c2', now.add(const Duration(hours: 3))), 10000, reason: 'ese periodo ya se descontó');
        expect(await earnAndPay('c3', other), 7000, reason: 'periodo nuevo');
      });
    }

    test('pagar a todos: un pago y una salida por persona, o nada (0.18.35)', () async {
      final session = await openCash(50000);
      final (juan, pedro, _) = await chargedOrder(tip: 2000);
      List<StaffPayment> people(List<StaffEarnings> due) =>
          [for (final e in due) (earnings: e, staffName: e.staffId == juan.id ? 'Juan' : 'Pedro', amount: null, authRequestId: null)];
      final due = await commissions.pending(businessId);
      // Lo de uno cambió mientras tanto: no queda ni el pago del otro ni su salida
      final stale = [due.first, StaffEarnings(pedro.id, [for (final c in due.last.items) c.copyWith()])];
      await (await appDb.database).update('commissions', {'payout_id': 'otro'}, where: 'staff_id = ?', whereArgs: [due.last.staffId]);
      await expectLater(commissions.payAll(businessId, people([due.first, StaffEarnings(due.last.staffId, stale.last.items)]), fromCash: session, now: now),
          throwsStateError);
      expect(await commissions.payouts(businessId), isEmpty);
      expect(await moves(), isEmpty);
      await (await appDb.database).update('commissions', {'payout_id': null});

      final done = await commissions.payAll(businessId, people(due), fromCash: session, now: now);
      expect(done.map((p) => p.staffId).toSet(), {juan.id, pedro.id});
      expect({for (final m in await moves()) m['note']: m['amount']}, {'Juan': 11500, 'Pedro': 3500});
      expect(await commissions.pending(businessId), isEmpty);
      expect((await commissions.payouts(businessId)).map((p) => (p.paymentMethod, p.paidAmount)).toSet(), {('EFECTIVO', 11500.0), ('EFECTIVO', 3500.0)});
      expect((await cash.summarize(session, until: now)).staffPaid, isEmpty, reason: 'lo de efectivo ya va en las salidas');
    });

    test('pagar a todos: si no alcanza para todos, no se paga a ninguno (0.18.35)', () async {
      final session = await openCash(0);
      await chargedOrder();
      await cash.addMovement(session: session, kind: CashMovement.exit, reason: 'RETIRO', amount: 19000, now: now);
      final due = await commissions.pending(businessId);
      // Quedan $11.000: alcanza para Juan ($10.500), no para los dos ($13.000)
      await expectLater(
          commissions.payAll(businessId, [for (final e in due) (earnings: e, staffName: null, amount: null, authRequestId: null)],
              fromCash: session, now: now),
          throwsStateError);
      expect(await commissions.payouts(businessId), isEmpty);
      expect(await moves(), hasLength(1));
    });

    test('pagar por Nequi se descuenta de Nequi: ni del efectivo ni de lo vendido (0.18.35)', () async {
      final session = await openCash(50000);
      final (juan, _, _) = await chargedOrder(tip: 2000);
      final before = await cash.summarize(session, until: now);
      await commissions.pay(businessId, await dueTo(juan), method: 'NEQUI', cashAmount: 10500, now: now);
      expect(await moves(), isEmpty);
      final after = await cash.summarize(session, until: now);
      expect(after.expected, before.expected);
      expect(after.soldTotal, before.soldTotal);
      expect(after.staffPaid, {'NEQUI': 10500});
      expect(after.inMethod('NEQUI'), before.inMethod('NEQUI') - 10500);
      expect(CashSummary.fromJson(after.toJson()).staffPaid, {'NEQUI': 10500}, reason: 'queda en el cierre');
      expect(CashRegisterRepository.receipt(businessName: 'X', session: session, summary: after), contains('Pagado a empleados (Nequi)'));
    });

    test('cómo va cada uno hoy: ganó, pagado y falta; lo de ayer va aparte (0.18.35)', () async {
      final session = await openCash(50000);
      final (juan, pedro, _) = await chargedOrder();
      Future<void> earn(String id, String staff, double amount, DateTime at) async => (await appDb.database).insert('commissions',
          Commission(id: id, businessId: businessId, staffId: staff, label: 'Lavado', amount: amount, date: at, updatedAt: at).toMap());
      await earn('ayer', juan.id, 5000, now.subtract(const Duration(days: 1)));
      Future<Map<String, StaffDay>> today() async => commissions.summaryBetween(businessId, DateTime(2026, 11, 10), DateTime(2026, 11, 11),
          staff: {juan.id: juan, pedro.id: pedro}, pending: await commissions.pending(businessId));

      expect((await today())[juan.id], (services: 2, earned: 10500.0, paid: 0.0, missing: 10500.0));
      await commissions.pay(businessId, (await dueTo(juan)).only((c) => c.id != 'ayer'), fromCash: session, now: now);
      expect((await today())[juan.id], (services: 2, earned: 10500.0, paid: 10500.0, missing: 0.0));
      await earn('nuevo', juan.id, 2000, now.add(const Duration(hours: 1)));
      expect((await today())[juan.id], (services: 3, earned: 12500.0, paid: 10500.0, missing: 2000.0));
      await commissions.pay(businessId, (await dueTo(juan)).only((c) => c.id == 'ayer'), fromCash: session, now: now);
      expect((await today())[juan.id]!.paid, 10500, reason: 'pagar lo de ayer no cambia lo de hoy');
    });

    test('si la caja se cerró mientras tanto, no queda ni el pago ni la salida', () async {
      final session = await openCash(50000);
      final (juan, _, _) = await chargedOrder();
      final renter = StaffMember(
          id: juan.id, businessId: businessId, name: 'Juan', chairRent: 3000, rentPeriod: 'SEMANA', createdAt: now, updatedAt: now);
      final due = await dueTo(juan);
      // La pantalla todavía tiene la caja como abierta
      await (await appDb.database).update('cash_sessions', {'closed_at': now.toIso8601String()});
      final withRent = await commissions.withChairRent(businessId, due, renter, now: now);
      await expectLater(commissions.pay(businessId, withRent, fromCash: session, now: now), throwsStateError);
      expect(await commissions.payouts(businessId), isEmpty);
      expect(await moves(), isEmpty);
      expect((await dueTo(juan)).total, due.total, reason: 'el alquiler tampoco se descuenta');
    });

    test('lo mismo no se paga dos veces', () async {
      final session = await openCash(50000);
      final (juan, _, _) = await chargedOrder();
      final due = await dueTo(juan);
      await commissions.pay(businessId, due, fromCash: session, now: now);
      await expectLater(commissions.pay(businessId, due, fromCash: session, now: now), throwsStateError);
      expect(await moves(), hasLength(1));
      expect(await commissions.payouts(businessId), hasLength(1));
    });

    test('si no alcanza no se paga nada; con otro medio no toca la caja', () async {
      final session = await openCash(1000);
      final (juan, _, _) = await chargedOrder();
      // Lo cobrado en efectivo también está en la caja: se saca para que no alcance
      await cash.addMovement(session: session, kind: CashMovement.exit, reason: 'RETIRO', amount: 30000, now: now);
      final due = await dueTo(juan);
      await expectLater(commissions.pay(businessId, due, fromCash: session, now: now), throwsStateError);
      expect(await commissions.payouts(businessId), isEmpty);
      expect((await dueTo(juan)).total, due.total);
      await commissions.pay(businessId, due, now: now);
      expect(await moves(), hasLength(1), reason: 'solo el retiro');
    });
  });

  test('anular un cobro quita lo pendiente y deja ajuste negativo de lo ya pagado', () async {
    final (juan, pedro, order) = await chargedOrder(tip: 2000);
    final ofJuan = (await commissions.pending(businessId)).firstWhere((e) => e.staffId == juan.id);
    await commissions.pay(businessId, ofJuan, now: now);

    await services.reopenPaid(order, note: 'Cobré mal', now: now);
    final pending = await commissions.pending(businessId);
    // Pedro no había cobrado: no le queda nada
    expect(pending.any((e) => e.staffId == pedro.id), isFalse);
    // Juan ya había cobrado: le queda un ajuste que descuenta lo pagado
    final juanNow = pending.firstWhere((e) => e.staffId == juan.id);
    expect(juanNow.total, -(8000 + 2500 + 1000));
    expect(juanNow.items.every((c) => c.kind == Commission.kindAdjustment), isTrue);
  });

  test('el detalle para WhatsApp lleva cada servicio y el total', () {
    final e = StaffEarnings('j', [
      Commission(id: '1', businessId: businessId, staffId: 'j', label: 'Lavado', amount: 8000, date: now, updatedAt: now),
      Commission(id: '2', businessId: businessId, staffId: 'j', label: 'Propina', kind: Commission.kindTip,
          amount: 1000, date: now, updatedAt: now),
    ]);
    final text = CommissionsRepository.detailMessage(staffName: 'Juan Gómez', businessName: 'Brillo', earnings: e, paid: true);
    expect(text, contains('Hola Juan'));
    expect(text, contains('10/11 Lavado: \$8.000'));
    expect(text, contains('Propinas: \$1.000'));
    expect(text, contains('Pagado: \$9.000'));
  });

  test('las hojas de Servicios y Comisiones solo están con Pro Servicios', () {
    expect(ReportSection.available(services: false), isNot(contains(ReportSection.commissions)));
    expect(ReportSection.available(services: true), containsAll([ReportSection.services, ReportSection.commissions]));
  });
}
