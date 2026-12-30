import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/branch_prices.dart';
import 'package:stockealo/features/business/data/branch_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/customers/data/branch_debts.dart';
import 'package:stockealo/features/customers/data/customer_repository.dart';
import 'package:stockealo/features/dashboard/data/home_data.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/services/data/appointments_repository.dart';
import 'package:stockealo/features/services/data/commissions_repository.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/models/appointment.dart';
import 'package:stockealo/features/services/models/commission_models.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/team/data/team_repository.dart';
import 'package:stockealo/features/team/models/business_member.dart';

/// 0.18.13 (docs/plan-0.18.13.md): Servicios por sede
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'release-01813-test';
  const businessId = 'biz-01813';
  const norte = 'sede-norte';
  final appDb = AppDatabase.instance;
  final repo = ServicesRepository.instance;
  final now = DateTime(2026, 12, 1, 9);
  final business = Business(
    id: businessId,
    userId: 'u1',
    name: 'Lavadero El Sol',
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
    dbDir = await Directory.systemTemp.createTemp('stockealo_01813_');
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
    await db.insert('branches',
        {'id': norte, 'business_id': businessId, 'name': 'Norte', 'status': 'ACTIVE', 'usable': 1, 'created_at': now.toIso8601String()});
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
    await BranchRepository.instance.use(businessId, role: 'OWNER');
  });

  tearDown(() async {
    BranchRepository.instance.setViewAll(false);
    await BranchRepository.instance.choose(null);
    AuthRepository.debugCurrentUser = null;
  });

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  Future<StaffMember> person(String name, {String? email, double? rent}) async {
    final s = repo.newStaff(businessId, name);
    final withRent = rent == null
        ? s
        : StaffMember(
            id: s.id,
            businessId: businessId,
            name: s.name,
            branchId: s.branchId,
            memberEmail: email,
            chairRent: rent,
            rentPeriod: 'SEMANA',
            createdAt: now,
            updatedAt: now);
    final saved = email != null && rent == null
        ? StaffMember(id: s.id, businessId: businessId, name: s.name, branchId: s.branchId, memberEmail: email, createdAt: now, updatedAt: now)
        : withRent;
    await repo.saveStaff(saved);
    return saved;
  }

  WorkOrderLine lavado(String staffId, {double price = 20000}) =>
      WorkOrderLine(serviceId: 's1', name: 'Lavado', price: price, commissionPct: 40, staffIds: [staffId]);

  group('Tablero, cola y asistencia', () {
    test('cada sede ve su tablero y numera sus trabajos del día', () async {
      final p1 = await repo.createOrder(businessId: businessId, lines: [lavado('x')], plate: 'AAA111', now: now);
      await repo.createOrder(businessId: businessId, lines: [lavado('x')], plate: 'AAA222', now: now);
      await BranchRepository.instance.choose(norte);
      final n1 = await repo.createOrder(businessId: businessId, lines: [lavado('x')], plate: 'BBB111', now: now);
      expect(p1.branchId, isNull);
      expect(n1.branchId, norte);
      expect(n1.number, '1', reason: 'Norte empieza en 1 aunque la Principal vaya en 2');
      expect((await repo.getBoard(businessId, now: now)).map((o) => o.plate), ['BBB111']);
      await BranchRepository.instance.choose(null);
      expect((await repo.getBoard(businessId, now: now)).map((o) => o.plate), ['AAA111', 'AAA222']);
      // «Todas las sedes» es para mirar: el tablero sigue siendo de la sede elegida
      BranchRepository.instance.setViewAll(true);
      expect((await repo.getBoard(businessId, now: now)).length, 2);
      // El historial de una placa es del negocio
      expect((await repo.searchHistory(businessId, '')).length, 3);
    });

    test('la asistencia queda en la sede donde se marca, una por persona y día', () async {
      final juan = await person('Juan');
      await BranchRepository.instance.choose(norte);
      await repo.markArrived(businessId, juan.id, now: now);
      expect((await repo.getAttendance(businessId, day: now)).single.branchId, norte);
      await BranchRepository.instance.choose(null);
      expect(await repo.getAttendance(businessId, day: now), isEmpty);
    });

    test('las personas y los servicios de la sede: precio propio por tipo y servicio apagado', () async {
      await repo.saveService(repo.newService(businessId, name: 'Lavado', price: 15000).copyWith(prices: {'MOTO': 15000, 'CARRO': 20000}));
      await repo.saveService(repo.newService(businessId, name: 'Polichado', price: 50000));
      final all = await repo.getServices(businessId);
      final lavadoId = all.firstWhere((s) => s.name == 'Lavado').id;
      final poliId = all.firstWhere((s) => s.name == 'Polichado').id;
      await BranchPrices.setService(
          businessId: businessId, branchId: norte, serviceId: lavadoId, own: const BranchServicePrice(price: 15000, prices: {'CARRO': 25000}));
      await BranchPrices.setService(
          businessId: businessId, branchId: norte, serviceId: poliId, own: const BranchServicePrice(price: 50000, offered: false));
      await person('Ana Principal');
      await BranchRepository.instance.choose(norte);
      await person('Beto Norte');

      final here = await repo.servicesHere(businessId);
      expect(here.map((s) => s.name), ['Lavado'], reason: 'Norte no ofrece Polichado');
      expect(here.single.priceFor('CARRO'), 25000);
      expect(here.single.priceFor('MOTO'), 15000, reason: 'el tipo sin precio propio sigue con el del negocio');
      expect((await repo.getStaff(businessId)).map((s) => s.name), ['Beto Norte']);
      expect((await repo.getStaff(businessId, where: StaffWhere.all)).length, 2);

      await BranchRepository.instance.choose(null);
      final main = await repo.servicesHere(businessId);
      expect(main.length, 2, reason: 'la Principal usa el catálogo tal cual');
      expect(main.firstWhere((s) => s.name == 'Lavado').priceFor('CARRO'), 20000);

      // Volver «como el negocio»
      await BranchPrices.setService(businessId: businessId, branchId: norte, serviceId: poliId, own: null);
      await BranchRepository.instance.choose(norte);
      expect((await repo.servicesHere(businessId)).length, 2);
    });
  });

  group('Cobrar en la sede', () {
    test('venta, fiado, abono, propina y comisiones quedan en Norte', () async {
      await BranchRepository.instance.choose(norte);
      final juan = await person('Juan');
      // La caja se abre antes del cobro (0.18.14): sin «now» se abría con la hora real y la
      // prueba caducó el 1 dic a las 9 a. m.
      final session = await CashRegisterRepository.instance
          .openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana', now: now.subtract(const Duration(hours: 1)));
      final order = await repo.createOrder(businessId: businessId, lines: [lavado(juan.id)], customerName: 'Carlos', now: now);
      final sales = await SalesRepository.instance.recordServiceSale(
          order: order, paymentMethod: 'FIADO', customerName: 'Carlos', tipAmount: 2000, now: now);
      expect(sales.single.branchId, norte);
      final db = await appDb.database;
      expect((await db.query('sales')).single['branch_id'], norte);
      var carlos = (await CustomerRepository.instance.findByName(businessId, 'Carlos'))!;
      expect(await BranchDebts.ofCustomer(carlos.id, carlos.debtBalance), {norte: 20000});

      // Abono en Norte: baja la deuda de Norte
      await CustomerRepository.instance.recordPayment(
          customerId: carlos.id, businessId: businessId, amount: 5000, paymentMethod: 'EFECTIVO', debtBranchId: order.branchId);
      carlos = (await CustomerRepository.instance.findByName(businessId, 'Carlos'))!;
      expect(await BranchDebts.ofCustomer(carlos.id, carlos.debtBalance), {norte: 15000});

      // Comisiones en Norte
      final commissions = await db.query('commissions');
      expect(commissions.every((c) => c['branch_id'] == norte), isTrue);

      // Propina en efectivo: cuenta en la caja de Norte
      await repo.markPaid(order, saleIds: [sales.single.id], paymentMethod: 'EFECTIVO', total: 20000, tip: 2000, now: now);
      final sum = await CashRegisterRepository.instance.summarize(session, until: DateTime(2100));
      expect(sum.tipsIn, 2000);
    });

    test('la propina de un trabajo de Norte no entra a la caja de la Principal', () async {
      final session = await CashRegisterRepository.instance.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
      await BranchRepository.instance.choose(norte);
      final order = await repo.createOrder(businessId: businessId, lines: [lavado('x')], now: now);
      await repo.markPaid(order, saleIds: const ['v1'], paymentMethod: 'EFECTIVO', total: 20000, tip: 3000, now: DateTime.now());
      final sum = await CashRegisterRepository.instance.summarize(session, until: DateTime(2100));
      expect(sum.tipsIn, 0);
    });

    test('Inicio: «Fiados por cobrar» de la sede elegida; con «Todas las sedes», todo', () async {
      final db = await appDb.database;
      await db.insert('customers', {'id': 'c1', 'business_id': businessId, 'name': 'Carlos', 'debt_balance': 50000, 'created_at': '2026-11-01'});
      await BranchDebts.add(db, businessId: businessId, customerId: 'c1', branchId: norte, delta: 20000);
      var home = await HomeRepository.instance.load(businessId, now: now);
      expect(home.debtTotal, 30000, reason: 'la Principal = total − Norte');
      await BranchRepository.instance.choose(norte);
      home = await HomeRepository.instance.load(businessId, now: now);
      expect(home.debtTotal, 20000);
      BranchRepository.instance.setViewAll(true);
      home = await HomeRepository.instance.load(businessId, now: now);
      expect(home.debtTotal, 50000);
      expect(home.debtCustomers, 1);
    });
  });

  group('Comisiones y liquidaciones', () {
    test('cada sede paga lo suyo; el alquiler de silla, una sola vez donde trabaja', () async {
      final juan = await person('Juan', rent: 10000);
      final cms = CommissionsRepository.instance;
      // Trabajo en la Principal
      final o1 = await repo.createOrder(businessId: businessId, lines: [lavado(juan.id)], now: now);
      await SalesRepository.instance.recordServiceSale(order: o1, paymentMethod: 'EFECTIVO', now: now);
      // Lo trasladan a Norte y trabaja allá
      final moved = await repo.transferStaff(juan, norte, now: now);
      await BranchRepository.instance.choose(norte);
      final o2 = await repo.createOrder(businessId: businessId, lines: [lavado(juan.id)], now: now);
      await SalesRepository.instance.recordServiceSale(order: o2, paymentMethod: 'EFECTIVO', now: now);

      final inNorte = (await cms.pending(businessId)).single;
      expect(inNorte.items.every((c) => c.branchId == norte), isTrue);
      final withRent = await cms.withChairRent(businessId, inNorte, moved, now: now);
      expect(withRent.items.where((c) => c.kind == Commission.kindAdjustment).length, 1);
      final payout = await cms.pay(businessId, withRent, now: now);
      expect(payout.branchId, norte);

      // En la Principal queda lo de la Principal, sin descontar otra vez el alquiler
      await BranchRepository.instance.choose(null);
      final inMain = (await cms.pending(businessId)).single;
      expect(inMain.items.every((c) => c.branchId == null), isTrue);
      final noRent = await cms.withChairRent(businessId, inMain, moved, now: now);
      expect(noRent.items.length, inMain.items.length, reason: 'el alquiler ya se descontó en Norte');
      await cms.pay(businessId, noRent, now: now);

      // Con «Todas las sedes» se mira, no se paga
      BranchRepository.instance.setViewAll(true);
      expect(await cms.pending(businessId), isEmpty);
      final o3 = await repo.createOrder(businessId: businessId, lines: [lavado(juan.id)], now: now);
      await SalesRepository.instance.recordServiceSale(order: o3, paymentMethod: 'EFECTIVO', now: now);
      final all = (await cms.pending(businessId)).single;
      await expectLater(cms.pay(businessId, all, now: now), throwsStateError);
    });
  });

  group('Trasladar a una persona', () {
    test('no se traslada si está haciendo un servicio', () async {
      final juan = await person('Juan');
      await repo.markArrived(businessId, juan.id, now: DateTime.now());
      final order = await repo.createOrder(businessId: businessId, lines: [lavado(juan.id)], now: now);
      final board = await repo.loadBoard(businessId);
      await repo.startLine(order, 0, [juan.id], board: board);
      expect((await repo.checkTransfer(juan)).working, isTrue);
      await expectLater(repo.transferStaff(juan, norte), throwsStateError);
    });

    test('la asistencia de hoy y la cuenta se van con ella; sus citas futuras quedan para «cualquiera»', () async {
      final db = await appDb.database;
      await db.insert('business_members',
          {'id': 'm1', 'business_id': businessId, 'email': 'juan@x.com', 'role': 'CASHIER', 'created_at': '2026-11-01'});
      final juan = await person('Juan', email: 'juan@x.com');
      final at = DateTime.now();
      await repo.markArrived(businessId, juan.id, now: at);
      final citas = AppointmentsRepository.instance;
      final cita = citas.newAppointment(businessId, startsAt: at.add(const Duration(days: 2)));
      await citas.save(Appointment(
          id: cita.id,
          businessId: businessId,
          customerName: 'Laura',
          staffId: juan.id,
          startsAt: cita.startsAt,
          createdAt: at,
          updatedAt: at));

      final check = await repo.checkTransfer(juan, now: at);
      expect(check.appointments, 1);
      await repo.transferStaff(juan, norte, now: at);

      final staffRow = (await db.query('staff')).single;
      expect(staffRow['branch_id'], norte);
      expect((await db.query('business_members')).single['branch_id'], norte, reason: 'un solo traslado');
      expect((await db.query('staff_attendance')).single['branch_id'], norte);
      expect((await db.query('appointments')).single['staff_id'], isNull);
      await BranchRepository.instance.choose(norte);
      expect((await repo.getAttendance(businessId, day: at)).single.staffId, juan.id);
    });

    test('desde Equipo: trasladar la cuenta también traslada a la persona de Servicios', () async {
      final db = await appDb.database;
      await db.insert('business_members',
          {'id': 'm1', 'business_id': businessId, 'email': 'juan@x.com', 'role': 'CASHIER', 'created_at': '2026-11-01'});
      await person('Juan', email: 'juan@x.com');
      final member = BusinessMember.fromMap((await db.query('business_members')).single);
      await TeamRepository.instance.setMemberBranch(member, norte);
      expect((await db.query('staff')).single['branch_id'], norte);
    });

    test('cerrar una sede no se puede con trabajos sin entregar', () async {
      await BranchRepository.instance.choose(norte);
      await repo.createOrder(businessId: businessId, lines: [lavado('x')], now: now);
      final branch = BranchRepository.instance.byId(norte)!;
      await expectLater(BranchRepository.instance.close(branch),
          throwsA(isA<Exception>().having((e) => '$e', 'mensaje', contains('trabajos de Servicios'))));
    });
  });

  group('Datos', () {
    test('la sede viaja en cada tabla y lo de la Principal sube sin branch_id', () {
      final order = WorkOrder.fromMap({
        'id': 'o1', 'business_id': businessId, 'number': '1', 'lines': '[]', 'status_times': '{}', 'sale_ids': '[]',
        'branch_id': norte, 'created_at': now.toIso8601String(), 'updated_at': now.toIso8601String(),
      });
      expect(order.toMap()['branch_id'], norte);
      expect(order.copyWith(notes: 'x').branchId, norte);
      expect(SupabaseService.mainBranchless({'id': 'a', 'branch_id': null}).containsKey('branch_id'), isFalse);
      expect(SupabaseService.mainBranchless({'id': 'a', 'branch_id': norte})['branch_id'], norte);
      final own = BranchServicePrice.fromMap({'price': 1000, 'prices': '{"CARRO": 2000}', 'is_offered': 0});
      expect(own.offered, isFalse);
      expect(own.prices['CARRO'], 2000);
    });

    test('una columna nueva de la nube no impide bajar la tabla', () async {
      final db = await appDb.database;
      await SupabaseService.insertKnownColumns(db, 'staff', {
        'id': 's9', 'business_id': businessId, 'name': 'Rosa', 'is_active': 1,
        'created_at': now.toIso8601String(), 'updated_at': now.toIso8601String(), 'columna_del_futuro': 'x',
      });
      expect((await db.query('staff')).single['name'], 'Rosa');
    });

    test('candado: las tablas de Servicios solo se leen en los lugares revisados para sedes', () {
      // Si un archivo nuevo lee estas tablas, hay que decidir si va por sede y agregarlo aquí
      const allowed = {
        'lib/core/database/app_database.dart',
        'lib/core/services/supabase_service.dart',
        // Solo nombra las tablas para ordenar la cola de subida; no lee sus datos
        'lib/core/services/sync_queue.dart',
        'lib/core/services/notification_service.dart',
        'lib/core/permissions/permissions.dart',
        'lib/features/business/data/branch_repository.dart',
        'lib/features/cash/data/cash_register_repository.dart',
        'lib/features/cash/presentation/screens/cash_register_screen.dart',
        // Lo de Servicios que va en el cierre, de la sede de esa caja (0.18.28: salió de la pantalla)
        'lib/features/cash/presentation/widgets/close_cash.dart',
        'lib/features/dashboard/data/home_data.dart',
        'lib/features/home/presentation/screens/main_navigation_screen.dart',
        'lib/features/profile/data/personal_data_export.dart',
        'lib/features/reports/data/report_export_service.dart',
        'lib/features/sales/data/sales_repository.dart',
        'lib/features/services/data/appointments_repository.dart',
        'lib/features/services/data/commissions_repository.dart',
        'lib/features/services/data/services_repository.dart',
        // Baja lo de las sedes que esa cuenta puede ver, cada fila con su sede (0.18.33)
        'lib/features/services/data/services_sync.dart',
        'lib/features/services/models/commission_models.dart',
        'lib/features/services/presentation/screens/services_tab.dart',
        'lib/features/services/presentation/widgets/agenda_view.dart',
        'lib/features/services/presentation/widgets/commissions_view.dart',
        'lib/features/services/presentation/widgets/employees_view.dart',
        'lib/features/store/data/booking_service.dart',
      };
      final pattern = RegExp(r"'(work_orders|staff_attendance|commissions|staff_payouts|appointments|staff)'");
      final found = <String>{};
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        if (pattern.hasMatch(f.readAsStringSync())) found.add(f.path.replaceAll(r'\', '/'));
      }
      expect(found.difference(allowed), isEmpty);
    });
  });
}
