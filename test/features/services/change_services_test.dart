import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/services/data/appointments_repository.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/models/appointment.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/services/presentation/widgets/agenda_view.dart';

/// 0.18.15 (Fase 3): cambiar los servicios de una cita y de un trabajo del tablero,
/// citas «Sin definir» y el largo del salón al llegar
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'change-services-test';
  const businessId = 'biz-salon';
  final appDb = AppDatabase.instance;
  final repo = ServicesRepository.instance;
  final agenda = AppointmentsRepository.instance;
  final now = DateTime(2026, 12, 10, 9);
  final business = Business(
    id: businessId,
    userId: 'u1',
    name: 'Salón Bella',
    servicesEnabled: true,
    serviceType: ServiceTemplate.salon.code,
    createdAt: now,
  );

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_change_services_');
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

  /// Corte (por largo, 40 min), Cepillado (40 min) y Manicure (precio único, 60 min)
  Future<(ShopService, ShopService, ShopService)> catalog() async {
    final corte = repo.newService(businessId, name: 'Corte', price: 20000)
        .copyWith(durationMin: 40, prices: {'CORTO': 20000, 'MEDIO': 25000, 'LARGO': 30000});
    final cepillado = repo.newService(businessId, name: 'Cepillado', price: 20000)
        .copyWith(durationMin: 40, prices: {'CORTO': 20000, 'MEDIO': 25000, 'LARGO': 35000});
    final manicure = repo.newService(businessId, name: 'Manicure', price: 18000).copyWith(durationMin: 60);
    for (final s in [corte, cepillado, manicure]) {
      await repo.saveService(s);
    }
    return (corte, cepillado, manicure);
  }

  WorkOrderLine lineOf(ShopService s, String? kind) =>
      WorkOrderLine(serviceId: s.id, name: s.name, price: ServicesRepository.linePrice(s, kind));

  Appointment booking({List<String> ids = const [], String names = '', String status = Appointment.pending, int minutes = 30}) {
    final base = agenda.newAppointment(businessId, startsAt: DateTime(now.year, now.month, now.day, 15));
    return Appointment(
      id: base.id, businessId: businessId, customerName: 'Laura', customerPhone: '3001112233',
      serviceIds: ids, serviceNames: names, startsAt: base.startsAt, durationMin: minutes,
      status: status, source: Appointment.sourceOnline, createdAt: base.createdAt, updatedAt: base.updatedAt,
    );
  }

  group('trabajo del tablero', () {
    test('agregar un servicio a uno «Listo» lo devuelve a «En espera» y suma el total', () async {
      final (corte, _, manicure) = await catalog();
      var o = await repo.createOrder(businessId: businessId, customerName: 'Laura', vehicleKind: 'CORTO',
          lines: [lineOf(corte, 'CORTO').copyWith(status: WorkOrderLine.done)], now: now);
      o = await repo.updateOrder(o, now: now);
      expect(o.status, WorkOrder.ready);

      final changed = await repo.changeServices(o, [corte, manicure], now: now);
      expect(changed.lines.map((l) => l.name), ['Corte', 'Manicure']);
      expect(changed.lines.first.isDone, isTrue, reason: 'lo ya hecho no se toca');
      expect(changed.lines.last.isPending, isTrue);
      expect(changed.total, 38000);
      expect(changed.status, WorkOrder.waiting);
      expect((await repo.getOrder(o.id))!.total, 38000, reason: 'quedó guardado');
    });

    test('quitar el último servicio pendiente deja el trabajo «Listo»', () async {
      final (corte, cepillado, _) = await catalog();
      final o = await repo.createOrder(businessId: businessId, customerName: 'Laura', vehicleKind: 'CORTO',
          lines: [lineOf(corte, 'CORTO').copyWith(status: WorkOrderLine.done), lineOf(cepillado, 'CORTO')], now: now);
      final changed = await repo.changeServices(o, [corte], now: now);
      expect(changed.lines, hasLength(1));
      expect(changed.total, 20000);
      expect(changed.status, WorkOrder.ready);
    });

    test('no deja quitar un servicio que ya empezó ni dejar el trabajo sin servicios', () async {
      final (corte, cepillado, _) = await catalog();
      final o = await repo.createOrder(businessId: businessId, customerName: 'Laura',
          lines: [lineOf(corte, null).copyWith(status: WorkOrderLine.inProgress), lineOf(cepillado, null)], now: now);
      expect(() => repo.changeServices(o, [cepillado], now: now), throwsStateError);
      final pending = await repo.createOrder(businessId: businessId, customerName: 'Luis', lines: [lineOf(cepillado, null)], now: now);
      expect(() => repo.changeServices(pending, const [], now: now), throwsStateError);
    });

    test('un servicio que ya no está en el catálogo se queda en el trabajo', () async {
      final (corte, cepillado, manicure) = await catalog();
      final o = await repo.createOrder(businessId: businessId, customerName: 'Laura',
          lines: [lineOf(corte, null).copyWith(status: WorkOrderLine.done), lineOf(cepillado, null)], now: now);
      await repo.saveService(corte.copyWith(isActive: false));
      await repo.saveService(cepillado.copyWith(isActive: false));
      // La hoja ya no muestra Corte ni Cepillado: solo se elige Manicure
      final changed = await repo.changeServices(o, [manicure], now: now);
      expect(changed.lines.map((l) => l.name), ['Corte', 'Cepillado', 'Manicure']);
      expect(changed.total, 58000);
    });

    test('elegir el largo en el salón cambia los precios', () async {
      final (corte, cepillado, manicure) = await catalog();
      final o = await repo.createOrder(businessId: businessId, customerName: 'Laura',
          lines: [lineOf(corte, null), lineOf(manicure, null)], now: now);
      expect(o.total, 38000);
      final changed = await repo.changeServices(o, [corte, cepillado, manicure], kind: 'LARGO', now: now);
      expect(changed.vehicleKind, 'LARGO');
      expect(changed.lines.map((l) => l.price), [30000, 18000, 35000]);
      expect(changed.total, 83000);
    });
  });

  group('cita', () {
    test('cambiar servicios recalcula nombres y duración; sin servicios queda «Sin definir»', () async {
      final (corte, _, manicure) = await catalog();
      final open = booking();
      expect(open.servicesLabel, 'Sin definir');
      final withServices = AppointmentsRepository.withServices(open, [corte, manicure]);
      expect(withServices.serviceIds, [corte.id, manicure.id]);
      expect(withServices.serviceNames, 'Corte, Manicure');
      expect(withServices.durationMin, 100);
      expect(withServices.servicesLabel, 'Corte, Manicure');
      expect(withServices.status, open.status, reason: 'cambiar servicios no confirma ni cancela');
      final back = AppointmentsRepository.withServices(withServices, const []);
      expect(back.servicesLabel, 'Sin definir');
      expect(back.durationMin, 100, reason: 'sin servicios conserva el tiempo apartado');
    });

    test('«Llegó» con los servicios y el largo elegidos en el local', () async {
      final (corte, _, manicure) = await catalog();
      final a = booking();
      await agenda.save(a);
      expect(() => agenda.arrive(a, now: now), throwsStateError, reason: 'sin servicios hay que elegirlos');
      final order = await agenda.arrive(a, services: [corte, manicure], kind: 'MEDIO', now: now);
      expect(order.vehicleKind, 'MEDIO');
      expect(order.lines.map((l) => l.price), [25000, 18000]);
      final saved = (await agenda.forDay(businessId, now)).single;
      expect(saved.status, Appointment.arrived);
      expect(saved.serviceNames, 'Corte, Manicure', reason: 'la cita guarda lo que se hizo');
    });
  });

  group('reservas que bajan de la tienda', () {
    test('avisa las por confirmar y las confirmadas que todavía no pasan', () {
      final at = DateTime(now.year, now.month, now.day, 12);
      expect(AppointmentsRepository.alertsFor(booking(), now: at), isTrue);
      expect(AppointmentsRepository.alertsFor(booking(status: Appointment.confirmed), now: at), isTrue);
      final late = DateTime(now.year, now.month, now.day, 16);
      expect(AppointmentsRepository.alertsFor(booking(status: Appointment.confirmed), now: late), isFalse);
      expect(AppointmentsRepository.onlineStatuses, containsAll([Appointment.pending, Appointment.confirmed]));
    });

    test('el aviso dice si ya quedó confirmada o hay que confirmarla', () {
      expect(booking().bookingAlert, 'Sin definir. Confírmala en Servicios › Agenda.');
      expect(booking(names: 'Corte', ids: ['x'], status: Appointment.confirmed).bookingAlert,
          'Corte. Ya quedó confirmada: mírala en Servicios › Agenda.');
    });
  });

  testWidgets('la Agenda muestra «Sin definir» y deja cambiar servicios', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final day = DateTime(now.year, now.month, now.day);
    await tester.runAsync(() async {
      await catalog();
      await agenda.save(booking());
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Scaffold(body: AgendaView(business: business, initialDay: day)),
    ));
    for (var i = 0; i < 40 && find.textContaining('Sin definir').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.textContaining('Sin definir'), findsWidgets);
    // 0.18.26: la lista solo trae el botón principal; lo demás va en el panel
    expect(find.text('Confirmar'), findsOneWidget);
    expect(find.text('Cambiar servicios'), findsNothing);
    await tester.tap(find.text('Laura'));
    await tester.pumpAndSettle();
    expect(find.text('Cambiar servicios'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Future<void> waitFor(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 40 && f.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  Future<void> openAgenda(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await catalog();
      await agenda.save(booking());
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Scaffold(body: AgendaView(business: business, initialDay: DateTime(now.year, now.month, now.day))),
    ));
    await waitFor(tester, find.text('Laura'));
    await tester.tap(find.text('Laura'));
    await tester.pumpAndSettle();
  }

  testWidgets('«Cambiar servicios» en la cita: se elige uno y la cita lo muestra', (tester) async {
    await openAgenda(tester);
    await tester.tap(find.text('Cambiar servicios'));
    await waitFor(tester, find.textContaining('Manicure ·'));
    await tester.pumpAndSettle();
    expect(find.text('Largo del cabello'), findsNothing, reason: 'en la cita el largo no se guarda');
    await tester.tap(find.textContaining('Manicure ·'));
    await tester.pumpAndSettle();
    expect(find.textContaining('unos 60 min'), findsOneWidget);
    await tester.tap(find.text('Guardar servicios'));
    await waitFor(tester, find.text('Manicure · en línea'));
    expect(find.text('Manicure · en línea'), findsOneWidget);
    expect(find.text('Cambiar servicios'), findsNothing, reason: 'el panel se cerró');
    final saved = (await tester.runAsync(() => agenda.forDay(businessId, now)))!.single;
    expect(saved.serviceNames, 'Manicure');
    expect(saved.durationMin, 60);
    expect(tester.takeException(), isNull);
  });

  testWidgets('«Llegó» en una cita «Sin definir»: se eligen servicios y largo y pasa al tablero', (tester) async {
    await openAgenda(tester);
    await tester.tap(find.text('Llegó'));
    await waitFor(tester, find.text('Pasar a Hoy'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Largo'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Corte ·'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pasar a Hoy'));
    await waitFor(tester, find.text('Llegó').hitTestable());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    final board = (await tester.runAsync(() => repo.getBoard(businessId)))!;
    expect(board, hasLength(1));
    expect(board.single.vehicleKind, 'LARGO');
    expect(board.single.lines.single.price, 30000);
    expect(board.single.customerName, 'Laura');
    expect(tester.takeException(), isNull);
    // El aviso «pasó a Hoy» se cierra solo
    await tester.pump(const Duration(seconds: 10));
    // Que termine lo que la Agenda dejó cargando antes de cerrar la base
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  });
}
