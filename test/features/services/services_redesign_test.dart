import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/branch_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/services/data/appointments_repository.dart';
import 'package:stockealo/features/services/data/service_board.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/models/appointment.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/services/models/work_schedule.dart';
import 'package:stockealo/features/services/presentation/screens/services_tab.dart';
import 'package:stockealo/features/services/presentation/widgets/agenda_view.dart';

/// 0.18.15 (Fase 4): rediseño de Servicios según el boceto aprobado
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'services-redesign-test';
  const businessId = 'biz-barber';
  final appDb = AppDatabase.instance;
  final repo = ServicesRepository.instance;
  final agenda = AppointmentsRepository.instance;
  final now = appNow();
  final today = DateTime(now.year, now.month, now.day);
  final business = Business(
    id: businessId,
    userId: 'u1',
    name: 'Barbería',
    servicesEnabled: true,
    serviceType: ServiceTemplate.barberia.code,
    cashRegisterEnabled: true,
    createdAt: now,
  );

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_redesign_');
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

  /// CARLOS y ANDRÉS (los dos vinieron) y un Corte que hacen los dos
  Future<(StaffMember, StaffMember, ShopService)> team() async {
    final carlos = repo.newStaff(businessId, 'Carlos Pérez');
    final andres = repo.newStaff(businessId, 'Andrés Gil');
    await repo.saveStaff(carlos);
    await repo.saveStaff(andres);
    final corte = repo.newService(businessId, name: 'Corte', price: 15000)
        .copyWith(durationMin: 30, staffIds: [carlos.id, andres.id]);
    await repo.saveService(corte);
    await repo.markArrived(businessId, carlos.id);
    await repo.markArrived(businessId, andres.id);
    return (carlos, andres, corte);
  }

  /// Para mañana: las horas de hoy que ya pasaron no se ofrecen (0.18.22) y la prueba
  /// corre a cualquier hora
  Appointment cita(String name, int hour, {String? staffId, ShopService? service}) {
    final base = agenda.newAppointment(businessId, startsAt: DateTime(today.year, today.month, today.day + 1, hour));
    return Appointment(
      id: base.id, businessId: businessId, customerName: name, staffId: staffId,
      serviceIds: [if (service != null) service.id], serviceNames: service?.name ?? '',
      startsAt: base.startsAt, durationMin: 30, createdAt: base.createdAt, updatedAt: base.updatedAt,
    );
  }

  Future<void> waitFor(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 40 && f.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  Future<void> drain(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  void size(WidgetTester tester, double width) {
    tester.view.physicalSize = Size(width, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  test('cuánto lleva esperando: minutos, horas o días', () {
    expect(ServiceBoard.waited(0), 'ahora');
    expect(ServiceBoard.waited(40), 'hace 40 min');
    expect(ServiceBoard.waited(60), 'hace 1 h');
    expect(ServiceBoard.waited(1513), 'hace 1 día');
    expect(ServiceBoard.waited(3 * 24 * 60), 'hace 3 días');
  });

  group('horas de la Agenda', () {
    final monday = DateTime(2026, 12, 7);

    test('sin horario: de 8 a. m. a 6 p. m.', () {
      expect(AgendaView.hourRange(const [], monday, const []), (8, 18));
    });

    test('del más temprano al más tarde de los horarios', () {
      const early = WorkSchedule({1: ShiftTime(7 * 60, 15 * 60)});
      const late = WorkSchedule({1: ShiftTime(10 * 60, 19 * 60 + 30)});
      expect(AgendaView.hourRange([early, null, late], monday, const []), (7, 20));
    });

    test('siempre caben las citas del día', () {
      final base = cita('Luis', 20);
      expect(AgendaView.hourRange(const [], monday, [base]), (8, 21));
    });
  });

  testWidgets('celular: Agenda por horas, filtro por barbero y botones abajo', (tester) async {
    size(tester, 390);
    await tester.runAsync(() async {
      final (carlos, _, corte) = await team();
      await agenda.save(cita('Pedro', 9, staffId: carlos.id, service: corte));
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: ServicesTab(business: business, userRole: 'OWNER'),
    ));
    await waitFor(tester, find.text('BARBERÍA · Caja cerrada'));
    expect(find.text('BARBERÍA · Caja cerrada'), findsOneWidget);
    expect(find.text('Tablero'), findsOneWidget);
    expect(find.text('Equipo'), findsOneWidget);
    expect(find.text('Más'), findsOneWidget);
    expect(find.text('Historial'), findsNothing, reason: 'va en «Más»');
    expect(find.text('+ Recibir cliente'), findsOneWidget);

    // La pestaña no se cierra (IndexedStack): abrir la caja en otra parte cambia la línea
    await tester.runAsync(() => CashRegisterRepository.instance.openSession(businessId: businessId, openingAmount: 0, openedBy: 'u1'));
    await waitFor(tester, find.text('BARBERÍA · Caja abierta'));
    expect(find.text('BARBERÍA · Caja abierta'), findsOneWidget);

    await tester.tap(find.text('Agenda'));
    await waitFor(tester, find.byTooltip('Día siguiente'));
    await tester.tap(find.byTooltip('Día siguiente'));
    await waitFor(tester, find.textContaining('Pedro'));
    expect(find.text('9:00 a.\u202Fm.'), findsWidgets, reason: 'dice si es mañana o tarde');
    expect(find.text('1:00 p.\u202Fm.'), findsOneWidget);
    expect(find.text('Llegó sin cita'), findsOneWidget);
    expect(find.text('+ Nueva cita'), findsOneWidget);
    expect(find.text('Libre · tocar para agendar'), findsWidgets);
    expect(find.text('Todos'), findsOneWidget);
    expect(find.text('1 cita · 2 barberos'), findsOneWidget);
    await tester.tap(find.text('Andrés'));
    await tester.pump();
    expect(find.textContaining('Pedro'), findsNothing, reason: 'la cita es con Carlos');
    expect(tester.takeException(), isNull);

    // Llegó sin cita: pasa al tablero y abre «Recibir»
    await tester.tap(find.text('Llegó sin cita'));
    await waitFor(tester, find.text('Recibir'));
    expect(find.text('Recibir'), findsOneWidget, reason: 'la hoja de recibir quedó abierta');
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse, reason: 'sin un ciclo de reconstrucción');
    expect(find.text('+ Recibir cliente'), findsOneWidget, reason: 'quedó en el tablero');
    expect(tester.takeException(), isNull);
    await tester.tapAt(const Offset(5, 5));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Recibir'), findsNothing, reason: 'la hoja se cerró');
    await drain(tester);
  });

  testWidgets('computador: una columna por barbero y botones arriba', (tester) async {
    size(tester, 1280);
    await tester.runAsync(() async {
      final (carlos, _, corte) = await team();
      await agenda.save(cita('Pedro', 9, staffId: carlos.id, service: corte));
      await agenda.save(cita('Luis', 12));
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.dark),
      home: ServicesTab(business: business, userRole: 'OWNER'),
    ));
    await waitFor(tester, find.text('Agenda'));
    await tester.tap(find.text('Agenda'));
    await waitFor(tester, find.byTooltip('Día siguiente'));
    await tester.tap(find.byTooltip('Día siguiente'));
    await waitFor(tester, find.text('Pedro · Corte'));
    expect(find.text('Carlos Pérez'), findsWidgets, reason: 'nombre completo, sin mayúsculas de más');
    expect(find.text('Andrés Gil'), findsWidgets);
    expect(find.text('Cualquiera'), findsOneWidget, reason: 'Luis no tiene barbero');
    expect(find.text('Pedro · Corte'), findsOneWidget);
    expect(find.text('Libre · agendar'), findsWidgets);
    // Las columnas llenan el ancho (antes cada una medía 220 px y sobraba media pantalla)
    final free = find.ancestor(of: find.text('Libre · agendar').first, matching: find.byType(TextButton));
    expect(tester.getSize(free).width, greaterThan(300));
    expect(find.text('+ Nueva cita'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Ayer ya pasó: no ofrece agendar
    await tester.tap(find.byTooltip('Día anterior'));
    await tester.tap(find.byTooltip('Día anterior'));
    await waitFor(tester, find.text('Ya pasó'));
    expect(find.text('Ya pasó'), findsWidgets);
    expect(find.text('Libre · agendar'), findsNothing);
    await drain(tester);
  });

  testWidgets('computador: al tocar «Llegó» en el panel de la cita, el panel se cierra', (tester) async {
    size(tester, 1280);
    await tester.runAsync(() async {
      final (carlos, _, corte) = await team();
      await agenda.save(cita('Pedro', 9, staffId: carlos.id, service: corte));
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.dark),
      home: ServicesTab(business: business, userRole: 'OWNER'),
    ));
    await waitFor(tester, find.text('Agenda'));
    await tester.tap(find.text('Agenda'));
    await waitFor(tester, find.byTooltip('Día siguiente'));
    await tester.tap(find.byTooltip('Día siguiente'));
    await waitFor(tester, find.text('Pedro · Corte'));
    await tester.tap(find.text('Pedro · Corte'));
    await waitFor(tester, find.text('Llegó'));
    await tester.pump(const Duration(seconds: 1)); // el panel termina de entrar
    await tester.tap(find.text('Llegó'));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1)); // el panel termina de salir
    // Si el panel siguiera abierto con la cita vieja, otro «Llegó» crearía una segunda orden
    expect(find.text('Llegó'), findsNothing, reason: 'el panel se cerró');
    final orders = await tester.runAsync(() => ServicesRepository.instance.getBoard(businessId));
    expect(orders, hasLength(1));
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('tablero: En espera, En proceso y Por cobrar; «Empezar con» quien está libre', (tester) async {
    size(tester, 390);
    await tester.runAsync(() async {
      final (_, _, corte) = await team();
      await repo.createOrder(
          businessId: businessId, customerName: 'Mario', lines: [WorkOrderLine(serviceId: corte.id, name: corte.name, price: 15000)]);
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: ServicesTab(business: business, userRole: 'OWNER'),
    ));
    await waitFor(tester, find.textContaining('Empezar con'));
    expect(find.text('POR COBRAR · 0'), findsOneWidget);
    expect(find.textContaining('EN ESPERA'), findsOneWidget);
    expect(find.text('Otro'), findsOneWidget, reason: 'los dos lo hacen');
    await tester.tap(find.textContaining('Empezar con'));
    await waitFor(tester, find.text('Terminar'));
    expect(find.text('Terminar'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('sin caja no dice «Caja cerrada», y dos servicios del mismo cliente dicen su nombre una vez (0.18.30)', (tester) async {
    size(tester, 390);
    await tester.runAsync(() async {
      final (carlos, _, corte) = await team();
      final cejas = repo.newService(businessId, name: 'Cejas', price: 5000).copyWith(staffIds: [carlos.id]);
      await repo.saveService(cejas);
      final order = await repo.createOrder(businessId: businessId, customerName: 'Mario', lines: [
        WorkOrderLine(serviceId: corte.id, name: corte.name, price: 15000),
        WorkOrderLine(serviceId: cejas.id, name: cejas.name, price: 5000),
      ]);
      final started = await repo.startLine(order, 0, [carlos.id], board: await repo.loadBoard(businessId));
      await repo.startLine(started, 1, [carlos.id], board: await repo.loadBoard(businessId));
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: ServicesTab(business: business.copyWith(cashRegisterEnabled: false), userRole: 'OWNER'),
    ));
    await waitFor(tester, find.textContaining('Carlos · Ocupado'));
    expect(find.text('Carlos · Ocupado (Mario)'), findsOneWidget);
    expect(find.text('BARBERÍA'), findsOneWidget);
    expect(find.textContaining('Caja'), findsNothing);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('«Todas las sedes»: se mira, no se atiende ni se agenda', (tester) async {
    size(tester, 390);
    final branches = BranchRepository.instance;
    await tester.runAsync(() async {
      await team();
      final db = await appDb.database;
      await db.insert('branches', {
        'id': 'br-norte', 'business_id': businessId, 'name': 'Norte', 'status': 'ACTIVE', 'usable': 1,
        'created_at': now.toIso8601String(),
      });
      await branches.use(businessId, role: 'OWNER');
      branches.setViewAll(true);
    });
    addTearDown(() async {
      branches.setViewAll(false);
      await tester.runAsync(() async {
        await branches.choose(null);
        await (await appDb.database).delete('branches');
        await branches.use(businessId, role: 'OWNER');
      });
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: ServicesTab(business: business, userRole: 'OWNER'),
    ));
    await waitFor(tester, find.textContaining('Todas las sedes'));
    expect(find.textContaining('BARBERÍA · Todas las sedes'), findsOneWidget);
    for (final section in ['Tablero', 'Agenda', 'Equipo']) {
      await tester.tap(find.text(section));
      await tester.pump();
      expect(find.textContaining('Estás viendo todas las sedes'), findsOneWidget, reason: section);
      expect(find.textContaining('+ Recibir'), findsNothing);
      expect(find.text('+ Nueva cita'), findsNothing);
      expect(find.text('Llegó sin cita'), findsNothing);
      expect(find.textContaining('Libre'), findsNothing);
      expect(find.textContaining('Empezar'), findsNothing);
    }
    expect(tester.takeException(), isNull);
    await drain(tester);
  });
}
