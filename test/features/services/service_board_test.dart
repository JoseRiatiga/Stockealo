import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/services/presentation/widgets/commissions_view.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/models/payment_method.dart';
import 'package:stockealo/features/services/data/service_board.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/services/data/appointments_repository.dart';
import 'package:stockealo/features/services/data/commissions_repository.dart';
import 'package:stockealo/features/services/models/commission_models.dart';
import 'package:stockealo/features/services/models/appointment.dart';
import 'package:stockealo/features/services/models/order_extra.dart';
import 'package:stockealo/features/services/models/work_schedule.dart';

/// Reglas del módulo Servicios de la 0.12.0: plantillas, precio por vehículo,
/// asistencia, un servicio activo por empleado, cola, retroceder y anular cobro
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'service-board-test';
  const businessId = 'biz-board';
  final appDb = AppDatabase.instance;
  final repo = ServicesRepository.instance;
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
    dbDir = await Directory.systemTemp.createTemp('stockealo_board_');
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

  /// Lavado (lo hacen Juan y Pedro) y Polichado (solo Juan); Juan y Pedro llegaron
  Future<(StaffMember, StaffMember, ShopService, ShopService)> setUpTeam() async {
    final juan = repo.newStaff(businessId, 'Juan');
    final pedro = repo.newStaff(businessId, 'Pedro');
    await repo.saveStaff(juan);
    await repo.saveStaff(pedro);
    final lavado = repo.newService(businessId, name: 'Lavado', price: 10000)
        .copyWith(prices: {'MOTO': 10000, 'CARRO': 20000}, staffIds: [juan.id, pedro.id]);
    final polichado = repo.newService(businessId, name: 'Polichado', price: 25000)
        .copyWith(prices: {'MOTO': 25000}, staffIds: [juan.id]);
    await repo.saveService(lavado);
    await repo.saveService(polichado);
    await repo.markArrived(businessId, juan.id, now: now);
    await repo.markArrived(businessId, pedro.id, now: now);
    return (juan, pedro, lavado, polichado);
  }

  WorkOrderLine lineOf(ShopService s, String kind) =>
      WorkOrderLine(serviceId: s.id, name: s.name, price: s.priceFor(kind)!, commissionPct: s.commissionPct);

  group('plantillas', () {
    test('cada tipo de negocio trae sus palabras y ninguno fuera del lavadero o taller habla de placa', () {
      expect(ServiceTemplate.lavadero.unit, 'Vehículo');
      expect(ServiceTemplate.lavadero.identifierLabel, 'Placa');
      expect(ServiceTemplate.lavadero.inProgress, 'Lavando');
      expect(ServiceTemplate.barberia.unit, 'Cliente');
      expect(ServiceTemplate.barberia.identifierLabel, isNull);
      expect(ServiceTemplate.tecnico.identifierLabel, 'Serial');
      for (final t in ServiceTemplate.all) {
        final words = '${t.unit} ${t.inProgress} ${t.readyLabel}'.toLowerCase();
        if (t != ServiceTemplate.lavadero) expect(words, isNot(contains('lavando')), reason: t.label);
        expect(words, isNot(contains('moto')), reason: t.label);
      }
    });

    test('los códigos de la 0.11.0 siguen funcionando', () {
      expect(ServiceTemplate.of('LAVADERO_MOTOS'), ServiceTemplate.lavadero);
      expect(ServiceTemplate.of('BARBERIA'), ServiceTemplate.barberia);
      expect(ServiceTemplate.of('cualquier cosa'), ServiceTemplate.otro);
    });

    test('el lavadero se configura con precios por vehículo y el casco solo es para motos', () async {
      final seeded = await repo.setupTemplate(businessId, ServiceTemplate.lavadero);
      expect(seeded, ServiceTemplate.lavadero.examples.length);
      final services = await repo.getServices(businessId);
      final casco = services.firstWhere((s) => s.name == 'Lavado de casco');
      final completo = services.firstWhere((s) => s.name == 'Lavado completo');
      expect(completo.priceFor('MOTO'), 15000);
      expect(completo.priceFor('CARRO'), 30000);
      expect(casco.offeredFor('MOTO'), isTrue);
      expect(casco.offeredFor('CARRO'), isFalse);
      // Una segunda vez no repite los servicios
      expect(await repo.setupTemplate(businessId, ServiceTemplate.lavadero), 0);
    });

    test('un lavadero de la 0.11.0 conserva sus precios como precio de moto', () async {
      await repo.saveService(repo.newService(businessId, name: 'Lavado viejo', price: 12000));
      await repo.migrateLegacyLavadero(businessId, 'LAVADERO_MOTOS');
      final s = (await repo.getServices(businessId)).single;
      expect(s.priceFor('MOTO'), 12000);
      expect(s.offeredFor('CARRO'), isFalse);
    });

    // 0.18.14: el precio por largo pasó de la barbería al salón de belleza
    test('salón de belleza: precio según el largo del cabello, opcional al recibir (0.14.0)', () {
      const t = ServiceTemplate.salon;
      expect(t.usesVehicleKinds, isTrue);
      expect(t.kindsRequired, isFalse);
      expect(t.kindsTitle, 'Largo del cabello');
      final corte = ShopService(
        id: 'c', businessId: businessId, name: 'Corte', price: 15000, prices: const {'LARGO': 20000},
        createdAt: now, updatedAt: now,
      );
      expect(corte.priceFor('LARGO'), 20000);
      expect(corte.priceFor('CORTO') ?? corte.price, 15000, reason: 'sin precio propio cobra el general');
      expect(corte.priceFor(null) ?? corte.price, 15000);
      expect(ServiceTemplate.lavadero.kindsRequired, isTrue);
    });

    test('un servicio sin precios por vehículo cobra lo mismo para todos', () {
      final s = repo.newService(businessId, name: 'Corte', price: 15000);
      expect(s.priceFor(null), 15000);
      expect(s.priceFor('CARRO'), 15000);
    });
  });

  group('reglas del tablero', () {
    test('nadie empieza sin haber llegado, sin estar libre o sin hacer ese servicio', () async {
      final (juan, pedro, lavado, polichado) = await setUpTeam();
      final ana = repo.newStaff(businessId, 'Ana');
      await repo.saveStaff(ana);
      // Ana también lava
      await repo.saveService(lavado.copyWith(staffIds: [juan.id, pedro.id, ana.id]));
      final o1 = await repo.createOrder(
          businessId: businessId, plate: 'ABC12D', vehicleKind: 'MOTO', lines: [lineOf(lavado, 'MOTO'), lineOf(polichado, 'MOTO')], now: now);
      var board = await repo.loadBoard(businessId, now: now);

      // Ana no ha marcado llegada; Pedro no hace polichado
      expect(board.whyNotStart(o1, 0, ana.id), contains('marca la llegada'));
      expect(board.whyNotStart(o1, 1, pedro.id), contains('no hace Polichado'));
      expect(board.eligibleFor(o1, 1).map((s) => s.name), ['Juan']);

      final started = await repo.startLine(o1, 0, [juan.id], board: board, now: now);
      expect(started.status, WorkOrder.inProgress);
      board = await repo.loadBoard(businessId, now: now);
      // Con un servicio todavía le cabe otro (hasta 2 a la vez)
      expect(board.stateOf(juan.id), StaffState.available);
      expect(board.whyNotStart(started, 1, juan.id), isNull);
      final both = await repo.startLine(started, 1, [juan.id], board: board, now: now);
      board = await repo.loadBoard(businessId, now: now);
      expect(board.activeLinesOf(juan.id), hasLength(2));
      expect(board.stateOf(juan.id), StaffState.busy);

      // Con 2 ya no recibe un tercero, salvo con «Habilitar múltiples servicios»
      final o2 = await repo.createOrder(
          businessId: businessId, plate: 'XYZ98Z', vehicleKind: 'MOTO', lines: [lineOf(lavado, 'MOTO')], now: now);
      expect(board.whyNotStart(o2, 0, juan.id), contains('ya tiene 2 servicios'));
      expect(() => repo.startLine(o2, 0, [juan.id], board: board, now: now), throwsStateError);
      await repo.setMultipleServices(businessId, true);
      board = await repo.loadBoard(businessId, now: now);
      expect(board.maxPerStaff, isNull);
      expect(board.whyNotStart(o2, 0, juan.id), isNull);
      await repo.setMultipleServices(businessId, false);
      board = await repo.loadBoard(businessId, now: now);
      expect(both.status, WorkOrder.inProgress);

      // Ana no vino: no recibe trabajo
      await repo.markAbsent(businessId, ana.id, now: now);
      board = await repo.loadBoard(businessId, now: now);
      expect(board.stateOf(ana.id), StaffState.absent);
      expect(board.whyNotStart(started, 0, ana.id), isNotNull);
    });

    test('cola por orden de llegada y sugerencia cuando alguien se libera', () async {
      final (juan, pedro, lavado, polichado) = await setUpTeam();
      final first = await repo.createOrder(
          businessId: businessId, plate: 'AAA11A', vehicleKind: 'MOTO', lines: [lineOf(lavado, 'MOTO'), lineOf(polichado, 'MOTO')], now: now);
      final second = await repo.createOrder(
          businessId: businessId, plate: 'BBB22B', vehicleKind: 'CARRO', lines: [lineOf(lavado, 'CARRO')],
          now: now.add(const Duration(minutes: 5)));
      var board = await repo.loadBoard(businessId, now: now);
      expect(board.queue.length, 3);
      expect(board.turnOf(first), 1);
      expect(board.turnOf(second), 2);

      var o = await repo.startLine(first, 0, [juan.id], board: board, now: now);
      board = await repo.loadBoard(businessId, now: now);
      // Pedro está libre: lo siguiente que puede hacer es el lavado del segundo (no hace polichado)
      final forPedro = board.suggestionFor(pedro.id)!;
      expect(forPedro.order.id, second.id);

      // Juan termina: queda libre en ese momento y se le sugiere el polichado del primero
      o = await repo.finishLine(o, 0, now: now.add(const Duration(minutes: 20)));
      expect(o.isPartial, isTrue);
      expect(o.statusLabelFor(ServiceTemplate.lavadero), 'A medias');
      board = await repo.loadBoard(businessId, now: now);
      expect(board.stateOf(juan.id), StaffState.available);
      final forJuan = board.suggestionFor(juan.id)!;
      expect(forJuan.order.id, first.id);
      expect(forJuan.index, 1);

      o = await repo.startLine(o, 1, [juan.id], board: board, now: now);
      o = await repo.finishLine(o, 1, now: now);
      expect(o.status, WorkOrder.ready);
      expect(o.statusLabelFor(ServiceTemplate.lavadero), 'Listo');
    });

    test('pausa y salida: no recibe trabajo, y no se puede pausar con un servicio en curso', () async {
      final (juan, pedro, lavado, _) = await setUpTeam();
      final o = await repo.createOrder(
          businessId: businessId, vehicleKind: 'MOTO', lines: [lineOf(lavado, 'MOTO')], now: now);
      await repo.togglePause(businessId, pedro.id, now: now);
      var board = await repo.loadBoard(businessId, now: now);
      expect(board.stateOf(pedro.id), StaffState.paused);
      expect(board.whyNotStart(o, 0, pedro.id), contains('pausa'));

      await repo.startLine(o, 0, [juan.id], board: board, now: now);
      board = await repo.loadBoard(businessId, now: now);
      expect(() => repo.togglePause(businessId, juan.id, board: board, now: now), throwsStateError);
      expect(() => repo.markLeft(businessId, juan.id, board: board, now: now), throwsStateError);

      await repo.togglePause(businessId, pedro.id, now: now);
      await repo.markLeft(businessId, pedro.id, now: now);
      board = await repo.loadBoard(businessId, now: now);
      expect(board.stateOf(pedro.id), StaffState.left);
      expect(board.queueBlocked, isFalse);
    });
  });

  group('retroceder y anular el cobro', () {
    test('retrocede un paso a la vez y deja nota y registro', () async {
      final (juan, _, lavado, _) = await setUpTeam();
      var o = await repo.createOrder(businessId: businessId, vehicleKind: 'MOTO', lines: [lineOf(lavado, 'MOTO')], now: now);
      var board = await repo.loadBoard(businessId, now: now);
      o = await repo.startLine(o, 0, [juan.id], board: board, now: now);
      o = await repo.finishLine(o, 0, now: now);
      expect(o.status, WorkOrder.ready);

      board = await repo.loadBoard(businessId, now: now);
      o = await repo.revertLine(o, 0, board: board, note: 'Quedó sucio el rin', now: now);
      expect(o.status, WorkOrder.inProgress);
      expect(o.lines.single.staffIds, [juan.id]);
      expect(o.notes, contains('Quedó sucio el rin'));

      board = await repo.loadBoard(businessId, now: now);
      o = await repo.revertLine(o, 0, board: board, now: now);
      expect(o.status, WorkOrder.waiting);
      expect(o.lines.single.staffIds, isEmpty);
      board = await repo.loadBoard(businessId, now: now);
      expect(board.stateOf(juan.id), StaffState.available);
    });

    test('un trabajo cobrado no se retrocede: se anula el cobro y vuelve a Listo', () async {
      final (juan, _, lavado, _) = await setUpTeam();
      var o = await repo.createOrder(businessId: businessId, vehicleKind: 'CARRO', lines: [lineOf(lavado, 'CARRO')], now: now);
      var board = await repo.loadBoard(businessId, now: now);
      o = await repo.startLine(o, 0, [juan.id], board: board, now: now);
      o = await repo.finishLine(o, 0, now: now);
      final sales = await SalesRepository.instance.recordServiceSale(order: o, paymentMethod: 'EFECTIVO', now: now);
      o = await repo.markPaid(o, saleIds: [for (final s in sales) s.id], paymentMethod: 'EFECTIVO', total: 20000, now: now);
      expect(o.status, WorkOrder.delivered);

      board = await repo.loadBoard(businessId, now: now);
      expect(() => repo.revertLine(o, 0, board: board, now: now), throwsStateError);

      o = await repo.reopenPaid(o, note: 'Cobré mal', now: now);
      expect(o.status, WorkOrder.ready);
      expect(o.isPaid, isFalse);
      expect(o.notes, contains('Se anuló el cobro'));
      final db = await appDb.database;
      // El cobro queda en Ventas como anulado y deja de contar
      expect((await db.query('sales', where: 'id = ?', whereArgs: [sales.single.id])).single['voided_at'], isNotNull);
      expect(await db.query('sales_ok'), isEmpty);
    });
  });

  test('anular solo un servicio deja cobrado lo demás de la orden (0.14.0)', () async {
    final (juan, _, lavado, polichado) = await setUpTeam();
    var o = await repo.createOrder(
        businessId: businessId, vehicleKind: 'MOTO', lines: [lineOf(lavado, 'MOTO'), lineOf(polichado, 'MOTO')], now: now);
    var board = await repo.loadBoard(businessId, now: now);
    o = await repo.startLine(o, 0, [juan.id], board: board, now: now);
    o = await repo.finishLine(o, 0, now: now);
    board = await repo.loadBoard(businessId, now: now);
    o = await repo.startLine(o, 1, [juan.id], board: board, now: now);
    o = await repo.finishLine(o, 1, now: now);
    final sales = await SalesRepository.instance.recordServiceSale(order: o, paymentMethod: 'EFECTIVO', now: now);
    final polish = sales.firstWhere((s) => s.productName.contains('Polichado'));
    await SalesRepository.instance.voidSale(polish, reason: 'No se hizo', onlyThisLine: true);
    final db = await appDb.database;
    final ok = await db.query('sales_ok');
    expect(ok.map((r) => r['product_name']), isNot(contains(polish.productName)));
    expect(ok, hasLength(sales.length - 1), reason: 'el lavado sigue cobrado');
  });

  test('historial del cliente: visitas, gasto, cada cuánto viene y qué pide (0.14.0)', () async {
    final (_, _, lavado, polichado) = await setUpTeam();
    WorkOrder? last;
    for (final days in [20, 10, 0]) {
      last = await repo.createOrder(
          businessId: businessId, plate: 'QWE12R', vehicleKind: 'MOTO',
          lines: [lineOf(lavado, 'MOTO'), if (days == 0) lineOf(polichado, 'MOTO')], now: now.subtract(Duration(days: days)));
    }
    final p = await repo.customerProfile(businessId, last!);
    expect(p.visits, hasLength(3));
    expect(p.everyDays, 10);
    expect(p.topServices.first, 'Lavado');
  });

  test('agenda: avisa si se cruza con otra cita y al llegar pasa al tablero (0.14.0)', () async {
    final (juan, _, lavado, polichado) = await setUpTeam();
    final agenda = AppointmentsRepository.instance;
    Appointment cita(String name, int hour) {
      final base = agenda.newAppointment(businessId, startsAt: DateTime(now.year, now.month, now.day, hour));
      return Appointment(
        id: base.id, businessId: businessId, customerName: name, customerPhone: '3001112233',
        serviceIds: [lavado.id, polichado.id], serviceNames: 'Lavado, Polichado', staffId: juan.id,
        startsAt: base.startsAt, durationMin: 60, createdAt: base.createdAt, updatedAt: base.updatedAt,
      );
    }
    await agenda.save(cita('Ana', 10));
    expect(await agenda.conflictWith(cita('Luis', 10)), isNotNull, reason: 'Juan ya tiene cita a las 10');
    expect(await agenda.conflictWith(cita('Luis', 11)), isNull);
    final day = await agenda.forDay(businessId, now);
    expect(day.single.customerName, 'Ana');

    final order = await agenda.arrive(day.single, now: now);
    expect(order.lines.map((l) => l.name), ['Lavado', 'Polichado']);
    expect(order.customerName, 'Ana');
    final after = await agenda.forDay(businessId, now);
    expect(after.single.status, Appointment.arrived);
    expect(after.single.workOrderId, order.id);
  });

  test('taller: el presupuesto se aprueba antes de empezar; entrega, garantía y kilos se guardan (0.14.0)', () async {
    final (juan, _, lavado, _) = await setUpTeam();
    var o = await repo.createOrder(businessId: businessId, plate: 'TLL123', vehicleKind: 'CARRO', lines: [lineOf(lavado, 'CARRO')], now: now);
    o = await repo.setExtra(o, OrderExtra(
      quoteStatus: OrderExtra.quotePending,
      stage: 'ESPERANDO_APROBACION',
      dueAt: DateTime(2026, 11, 12, 17),
      accessories: 'Llaves y tapete',
      warrantyDays: 30,
      photos: const ['https://x/foto1.jpg'],
    ));
    var board = await repo.loadBoard(businessId, now: now);
    expect(board.whyNotStart(o, 0, juan.id), contains('apruebe el presupuesto'));
    o = await repo.setExtra(o, o.extra.copyWith(quoteStatus: OrderExtra.quoteApproved, quoteNote: 'Aprobado por WhatsApp', clearStage: true),
        note: 'Aprobado por WhatsApp');
    board = await repo.loadBoard(businessId, now: now);
    expect(board.whyNotStart(o, 0, juan.id), isNull);

    // Se guarda y se lee igual (columna extra)
    final again = (await repo.searchHistory(businessId, 'TLL123')).single;
    expect(again.extra.accessories, 'Llaves y tapete');
    expect(again.extra.warrantyDays, 30);
    expect(again.extra.photos, ['https://x/foto1.jpg']);
    expect(again.extra.stage, isNull);
    expect(again.extra.isLate(DateTime(2026, 11, 13)), isTrue);
    expect(again.notes, contains('Aprobado por WhatsApp'));

    // Lavandería: la línea por kilos
    const kilos = WorkOrderLine(serviceId: 's', name: 'Lavado por kilo', price: 17500, quantity: 3.5, unit: 'kg');
    expect(WorkOrderLine.fromJson(kilos.toJson()).quantityLabel, '3,5 kg');
    expect(ServiceTemplate.lavanderia.byWeight, isTrue);
    expect(ServiceTemplate.taller.usesQuote, isTrue);
    expect(ServiceTemplate.barberia.usesQuote, isFalse);
  });

  test('pago mixto al cobrar servicios: cada línea guarda su parte de cada medio (0.14.0)', () async {
    final (juan, _, lavado, polichado) = await setUpTeam();
    var o = await repo.createOrder(
        businessId: businessId, vehicleKind: 'MOTO', lines: [lineOf(lavado, 'MOTO'), lineOf(polichado, 'MOTO')], now: now);
    var board = await repo.loadBoard(businessId, now: now);
    for (final i in [0, 1]) {
      board = await repo.loadBoard(businessId, now: now);
      o = await repo.startLine(o, i, [juan.id], board: board, now: now);
      o = await repo.finishLine(o, i, now: now);
    }
    final total = o.subtotal; // 10.000 + 25.000
    final sales = await SalesRepository.instance.recordServiceSale(
        order: o, paymentMethod: 'MIXTO', paymentSplit: {'EFECTIVO': 15000, 'NEQUI': total - 15000}, now: now);
    final cash = sales.fold(0.0, (t, s) => t + (PaymentMethod.decodeSplit(s.paymentSplit)['EFECTIVO'] ?? 0));
    expect(cash, closeTo(15000, 0.01));
    // Las comisiones se guardan sin esperar: se deja terminar antes de cerrar la base
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });

  test('alquiler de silla: se queda con todo y al pagarle se descuenta por semana (0.14.0)', () async {
    final (juan, _, lavado, _) = await setUpTeam();
    await repo.saveStaff(juan.copyWith().copyWithRent(50000, 'SEMANA'));
    var o = await repo.createOrder(businessId: businessId, vehicleKind: 'MOTO', lines: [lineOf(lavado, 'MOTO')], now: now);
    final board = await repo.loadBoard(businessId, now: now);
    o = await repo.startLine(o, 0, [juan.id], board: board, now: now);
    o = await repo.finishLine(o, 0, now: now);
    final sales = await SalesRepository.instance.recordServiceSale(order: o, paymentMethod: 'EFECTIVO', now: now);
    await repo.markPaid(o, saleIds: [for (final s in sales) s.id], paymentMethod: 'EFECTIVO', total: 10000, now: now);
    final comm = CommissionsRepository.instance;
    final pending = (await comm.pending(businessId)).firstWhere((e) => e.staffId == juan.id);
    expect(pending.commissions, 10000, reason: 'el 100 % del lavado');
    final staff = (await repo.getStaff(businessId)).firstWhere((s) => s.id == juan.id);
    expect(CommissionsRepository.chairRentFor(staff, pending).periods, 1);
    final net = await comm.withChairRent(businessId, pending, staff);
    expect(net.total, 10000 - 50000, reason: 'esa semana trabajó poco: queda debiendo el resto del alquiler');
  });

  // 0.18.21 (43, 50): quien alquila la silla ve su saldo con el alquiler, y la venta
  // no inventa ganancia: el corte es todo suyo
  test('alquiler de silla: saldo con el alquiler de la semana y costo del 100 % (0.18.21)', () async {
    final (juan, _, lavado, _) = await setUpTeam();
    await repo.saveStaff(juan.copyWith().copyWithRent(100000, 'SEMANA'));
    var o = await repo.createOrder(businessId: businessId, vehicleKind: 'MOTO', lines: [lineOf(lavado, 'MOTO')], now: now);
    final board = await repo.loadBoard(businessId, now: now);
    o = await repo.startLine(o, 0, [juan.id], board: board, now: now);
    o = await repo.finishLine(o, 0, now: now);
    final sales = await SalesRepository.instance.recordServiceSale(order: o, paymentMethod: 'EFECTIVO', now: now);
    expect(sales.single.netProfit, 0, reason: 'el servicio es todo de quien alquila');
    expect(sales.single.unitCost, sales.single.totalAmount);
    await repo.markPaid(o, saleIds: [for (final s in sales) s.id], paymentMethod: 'EFECTIVO', total: 10000, now: now);
    final pending = (await CommissionsRepository.instance.pending(businessId)).firstWhere((e) => e.staffId == juan.id);
    final staff = (await repo.getStaff(businessId)).firstWhere((s) => s.id == juan.id);
    // Vendió menos que el alquiler: te debe
    final low = CommissionsRepository.balanceFor(staff, pending);
    expect(low.earned, 10000);
    expect(low.rent, 100000);
    expect(low.balance, -90000);
    expect(low.owes, isTrue);
    expect(CommissionsRepository.rentLabel(staff, low.periods), 'Alquiler de la semana');
    // Vendió más que el alquiler: le toca el saldo
    final big = StaffEarnings(juan.id, [
      ...pending.items,
      Commission(id: 'x', businessId: businessId, staffId: juan.id, label: 'Corte', base: 120000, pct: 100, amount: 120000,
          date: now, updatedAt: now),
    ]);
    final high = CommissionsRepository.balanceFor(staff, big);
    expect(high.balance, 30000);
    expect(high.owes, isFalse);
    // Quien no alquila: sin alquiler
    final plain = CommissionsRepository.balanceFor(staff.copyWithRent(0, 'SEMANA'), pending);
    expect(plain.rent, 0);
    expect(plain.balance, 10000);
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });

  testWidgets('Comisiones: quien alquila y vendió menos sale «Te debe» y sin «Pagar» (0.18.21)', (tester) async {
    await tester.runAsync(() async {
      final (juan, _, lavado, _) = await setUpTeam();
      await repo.saveStaff(juan.copyWith().copyWithRent(100000, 'SEMANA'));
      var o = await repo.createOrder(businessId: businessId, vehicleKind: 'MOTO', lines: [lineOf(lavado, 'MOTO')], now: now);
      final board = await repo.loadBoard(businessId, now: now);
      o = await repo.startLine(o, 0, [juan.id], board: board, now: now);
      o = await repo.finishLine(o, 0, now: now);
      final sales = await SalesRepository.instance.recordServiceSale(order: o, paymentMethod: 'EFECTIVO', now: now);
      await repo.markPaid(o, saleIds: [for (final s in sales) s.id], paymentMethod: 'EFECTIVO', total: 10000, now: now);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpWidget(MaterialApp(theme: AppTheme.lightTheme, home: Scaffold(body: CommissionsView(business: business))));
    for (var i = 0; i < 40 && find.text('Todo lo pendiente').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    await tester.tap(find.text('Todo lo pendiente'));
    for (var i = 0; i < 40 && find.textContaining('Te debe').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.textContaining('Te debe'), findsOneWidget, reason: 'en la lista');
    await tester.tap(find.textContaining('Te debe'));
    await tester.pumpAndSettle();
    expect(find.textContaining('le toca'), findsOneWidget);
    expect(find.textContaining('Alquiler de la semana −'), findsOneWidget);
    expect(find.text('Juan te debe'), findsOneWidget);
    expect(find.text('\$90.000'), findsWidgets);
    expect(find.textContaining('Pagar'), findsNothing, reason: 'ni «Pagar a todos»');
  });

  test('historial en vivo por placa, nombre o teléfono', () async {
    final (_, _, lavado, _) = await setUpTeam();
    await repo.createOrder(
        businessId: businessId, plate: 'xyz-98k', customerName: 'Carlos Gómez', customerPhone: '+57 300 111 2233',
        vehicleKind: 'MOTO', lines: [lineOf(lavado, 'MOTO')], now: now);
    expect((await repo.searchHistory(businessId, 'xyz')).single.plate, 'XYZ98K');
    expect((await repo.searchHistory(businessId, 'carl')).length, 1);
    expect((await repo.searchHistory(businessId, '3001112')).length, 1);
    expect(await repo.searchHistory(businessId, 'nadie'), isEmpty);
    // Para llenar los datos solo sirve la placa, el nombre o el teléfono completo (0.18.31)
    expect((await repo.exactVisits(businessId, plate: 'xyz 98k')).single.customerName, 'Carlos Gómez');
    expect(await repo.exactVisits(businessId, plate: 'XYZ98'), isEmpty);
    expect(await repo.exactVisits(businessId, name: 'carlos'), isEmpty);
    expect((await repo.exactVisits(businessId, name: ' carlos  GÓMEZ ')).length, 1);
    expect((await repo.exactVisits(businessId, phone: '300 111 2233')).length, 1);
    expect(await repo.exactVisits(businessId, phone: '3001112'), isEmpty);
  });

  test('horarios: el propio reemplaza al del negocio y fuera de turno solo se avisa', () async {
    final (juan, pedro, _, _) = await setUpTeam();
    final db = await appDb.database;
    await db.update('businesses', {'services_schedule': WorkSchedule.typical.encode()}, where: 'id = ?', whereArgs: [businessId]);
    await repo.saveStaff(juan.copyWith(schedule: const WorkSchedule({2: ShiftTime(600, 840)}).encode()));
    var board = await repo.loadBoard(businessId, now: now);
    expect(board.scheduleOf(pedro.id)?.describe(), 'Lun a sáb · 8:00 a. m. – 6:00 p. m.');
    expect(board.shiftWarning(pedro.id, now), isNull);
    // Juan llegó a las 9 y su turno propio empieza a las 10: avisa, pero puede trabajar
    expect(board.outOfShift(juan.id, now), isTrue);
    expect(board.shiftWarning(juan.id, now), contains('entra a las 10:00 a. m.'));
    expect(board.stateOf(juan.id), StaffState.available);
    final late = DateTime(2026, 11, 10, 18, 30);
    expect(board.shiftWarning(pedro.id, late), 'Terminó su turno a las 6:00 p. m.');
    expect(WorkSchedule.decode(WorkSchedule.typical.encode())?.days, WorkSchedule.typical.days);
    expect(WorkSchedule.decode('no es json'), isNull);
  });
}

extension on StaffMember {
  StaffMember copyWithRent(double rent, String period) => StaffMember(
        id: id, businessId: businessId, name: name, phone: phone, document: document, commissionPct: commissionPct,
        isActive: isActive, memberEmail: memberEmail, schedule: schedule, chairRent: rent, rentPeriod: period,
        createdAt: createdAt, updatedAt: updatedAt,
      );
}
