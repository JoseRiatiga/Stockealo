import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/permissions/permissions.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/business/data/branch_repository.dart';
import 'package:stockealo/features/business/data/business_repository.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/cash/models/cash_session.dart';
import 'package:stockealo/features/cash/presentation/widgets/close_cash.dart';
import 'package:stockealo/features/customers/data/customer_repository.dart';
import 'package:stockealo/features/pro/data/pro_service.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/models/payment_method.dart';
import 'package:stockealo/features/services/data/appointments_repository.dart';
import 'package:stockealo/features/services/data/commissions_repository.dart';
import 'package:stockealo/features/services/data/service_board.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/models/appointment.dart';
import 'package:stockealo/features/services/models/commission_models.dart';
import 'package:stockealo/features/services/models/phase_messages.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/services/presentation/widgets/catalog_view.dart';
import 'package:stockealo/features/services/presentation/widgets/services_actions.dart';
import 'package:stockealo/features/services/presentation/screens/services_tab.dart';

import '../../support/settle.dart';

/// 0.18.31: Agenda, Historial, Empleados, Comisiones, Precios y Mensajes con lista y detalle
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  TestWidgetsFlutterBinding.ensureInitialized();
  const account = 'services-tabs-test';
  const biz = 'biz-1';
  // La hora del negocio desde el principio: en GitHub el equipo va en UTC y de noche ya es otro día
  BusinessClock.use('America/Bogota');
  final now = appNow();
  final repo = ServicesRepository.instance;
  final business = Business(
      id: biz, userId: 'u1', name: 'Prueba Lavadero', servicesEnabled: true, serviceType: ServiceTemplate.lavadero.code, createdAt: now);
  late Directory dbDir;
  late StaffMember carlos, luis;
  late Map<String, ShopService> services;

  // Otra base, vacía, en la misma fila de trabajo: cuando responde, la de la app ya terminó
  // lo que tenía pedido. No se pregunta a la de la app: en plena transacción se trabaría.

  Future<void> close() async {
    await SupabaseService.instance.waitForPendingWrites();
    await AppDatabase.instance.useAccount(null);
    await AppDatabase.instance.close();
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_tabs_');
    await databaseFactory.setDatabasesPath(dbDir.path);
    final font = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
    }
    await font.load();
  });

  WorkOrderLine line(String name, String kind) {
    final s = services[name]!;
    return WorkOrderLine(serviceId: s.id, name: s.name, price: ServicesRepository.linePrice(s, kind), commissionPct: s.commissionPct);
  }

  Future<WorkOrder> receive(String plate, List<String> names, {String kind = 'MOTO', String? who, String? phone, int ago = 10}) =>
      repo.createOrder(
          businessId: biz, plate: plate, vehicleKind: kind, customerName: who, customerPhone: phone,
          lines: [for (final n in names) line(n, kind)], now: now.subtract(Duration(minutes: ago)));

  Future<WorkOrder> finish(WorkOrder o) async {
    for (var i = 0; i < o.lines.length; i++) {
      o = await repo.startLine(o, i, [carlos.id], board: await repo.loadBoard(biz));
      o = await repo.finishLine(o, i);
    }
    return o;
  }

  Future<WorkOrder> deliver(WorkOrder o) async {
    o = await finish(o);
    final sales = await SalesRepository.instance.recordServiceSale(order: o, paymentMethod: 'EFECTIVO');
    final total = sales.fold(0.0, (s, x) => s + x.totalAmount);
    await repo.markPaid(o, saleIds: [for (final s in sales) s.id], paymentMethod: 'EFECTIVO', total: total);
    return o;
  }

  setUp(() async {
    BusinessClock.use('America/Bogota');
    await close();
    await AppDatabase.instance.useAccount(account);
    final db = await AppDatabase.instance.database;
    await db.insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await db.insert('businesses', business.toMap());
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
    await repo.seedTemplate(biz, ServiceTemplate.lavadero);
    services = {for (final s in await repo.getServices(biz)) s.name: s};
    carlos = repo.newStaff(biz, 'Carlos Pérez');
    luis = repo.newStaff(biz, 'Luis Gil');
    for (final s in [carlos, luis]) {
      await repo.saveStaff(s);
      await repo.markArrived(biz, s.id);
    }
  });

  tearDown(() {
    AuthRepository.debugCurrentUser = null;
    Permissions.current = Permissions.owner;
  });
  tearDownAll(() async {
    await close();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  final shot = GlobalKey();

  Future<void> settle(WidgetTester tester) => settleWork(tester, wait: 6);

  Future<void> open(WidgetTester tester, double width, {Brightness brightness = Brightness.light, double height = 1100, bool barber = false, String? type, String role = 'OWNER', bool cash = false}) async {
    ProService.instance.status.value = const ProStatus(active: true, kind: 'services', services: true);
    addTearDown(() => ProService.instance.status.value = ProStatus.none);
    final b = Business.fromMap({...business.toMap(), 'service_type': type ?? (barber ? 'BARBERIA' : business.serviceType), 'cash_register_enabled': cash ? 1 : 0});
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RepaintBoundary(
      key: shot,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.build(brightness),
        home: ServicesTab(business: b, userRole: role),
      ),
    ));
    await settle(tester);
  }

  /// Con PREVIEW_OUT guarda la imagen, para mirarla
  Future<void> preview(WidgetTester tester, String name) async {
    final out = Platform.environment['PREVIEW_OUT'];
    if (out == null) return;
    await tester.runAsync(() async {
      final image = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  Future<void> done(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
  }

  Future<void> go(WidgetTester tester, String tab) async {
    await tester.ensureVisible(find.text(tab).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(tab).first);
    await settle(tester);
  }

  const views = [(390.0, Brightness.light), (390.0, Brightness.dark), (1240.0, Brightness.light), (1240.0, Brightness.dark)];
  String tag(double width, Brightness b) => '${width.toInt()}_${b.name}';

  Future<Appointment> book(String name, DateTime at, {String? staffId, List<String> names = const ['Lavado sencillo'], int minutes = 30}) async {
    final base = AppointmentsRepository.instance.newAppointment(biz, startsAt: at);
    final a = Appointment(
        id: base.id, businessId: biz, customerName: name, customerPhone: '3005550142', staffId: staffId,
        serviceIds: [for (final n in names) services[n]!.id], serviceNames: names.join(', '),
        startsAt: at, durationMin: minutes, createdAt: base.createdAt, updatedAt: base.updatedAt);
    await AppointmentsRepository.instance.save(a);
    return a;
  }

  Future<void> toTomorrow(WidgetTester tester) async {
    if (now.weekday == 7) await tester.tap(find.byTooltip('Semana siguiente'));
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('agenda-day-${DateTime(now.year, now.month, now.day + 1).day}')));
    await settle(tester);
  }

  for (final (width, brightness) in views) {
    final phone = width < 860;
    final name = tag(width, brightness);

    testWidgets('Historial: por día con su total, el detalle y anular en los tres puntos ($name)', (tester) async {
      await tester.runAsync(() async {
        await deliver(await receive('JKL23H', ['Lavado completo', 'Lavado de casco'], who: 'Diego Ruiz', phone: '3005550142', ago: 90));
        await deliver(await receive('HTR914', ['Lavado sencillo'], who: 'Diego Ruíz Mora', ago: 60));
        await receive('MNB307', ['Lavado completo'], who: 'Marta', ago: 5);
      });
      await open(tester, width, brightness: brightness);
      await go(tester, 'Historial');
      expect(find.textContaining('Hoy, '), findsWidgets);
      expect(find.text('Marta'), findsNothing, reason: 'todavía está en Hoy');
      await preview(tester, 'historial_$name');
      await tester.tap(find.text('Diego Ruiz').first);
      await settle(tester);
      expect(find.text('Lo hizo Carlos Pérez'), findsNWidgets(2));
      expect(find.text('Ver recibo'), findsOneWidget);
      expect(find.text('Enviar por WhatsApp'), findsOneWidget);
      expect(find.text('Es su primera visita'), findsOneWidget, reason: 'Diego Ruíz Mora es otro cliente');
      expect(find.text('Anular cobro'), findsNothing);
      if (phone) await preview(tester, 'historial_detalle_$name');
      await tester.tap(find.byTooltip('Más opciones').hitTestable());
      await settle(tester);
      expect(find.text('Anular cobro'), findsOneWidget);
      await tester.tapAt(const Offset(2, 2));
      await settle(tester);
      await done(tester);
    });

    testWidgets('Anular un cobro fiado con abono dice cuánto entregarle ($name)', (tester) async {
      await tester.runAsync(() async {
        final o = await finish(await receive('JKL23H', ['Lavado completo'], who: 'Diego Ruiz', phone: '3005550142', ago: 90));
        await SalesRepository.instance.recordServiceSale(order: o, paymentMethod: PaymentMethod.credit, customerName: 'Diego Ruiz');
        final diego = (await CustomerRepository.instance.findByName(biz, 'Diego Ruiz'))!;
        await CustomerRepository.instance.recordPayment(customerId: diego.id, businessId: biz, amount: 4000, paymentMethod: 'EFECTIVO');
      });
      await open(tester, width, brightness: brightness);
      await go(tester, 'Historial');
      await tester.tap(find.text('Diego Ruiz').first);
      await settle(tester);
      await tester.tap(find.byTooltip('Más opciones').hitTestable());
      await settle(tester);
      await tester.tap(find.text('Anular cobro'));
      await settle(tester);
      await tester.tap(find.text('Anular cobro').hitTestable().last);
      await settle(tester);
      expect(find.textContaining(RegExp(r'^Entrégale .*4\.000 y anótalo en Caja como salida\.$')), findsOneWidget);
      expect(find.textContaining('Cobro anulado.'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 11));
      await done(tester);
    });

    testWidgets('Agenda del lavadero: el día, y el detalle de la cita ($name)', (tester) async {
      await tester.runAsync(() async {
        await book('Laura', DateTime(now.year, now.month, now.day + 1, 9), staffId: carlos.id);
        await book('Pedro', DateTime(now.year, now.month, now.day + 1, 15));
      });
      await open(tester, width, brightness: brightness);
      await go(tester, 'Agenda');
      await toTomorrow(tester);
      expect(find.text('Mañana'), findsOneWidget);
      expect(find.text('Tarde'), findsOneWidget);
      await preview(tester, 'agenda_$name');
      await tester.tap(find.text('Laura').first);
      await settle(tester);
      expect(find.text('Mover la cita'), findsOneWidget);
      if (phone) await preview(tester, 'agenda_cita_$name');
      await done(tester);
    });

    testWidgets('Agenda de la barbería ($name)', (tester) async {
      await tester.runAsync(() async {
        await book('Laura', DateTime(now.year, now.month, now.day + 1, 9), staffId: carlos.id);
        await book('Pedro', DateTime(now.year, now.month, now.day + 1, 10, 30), staffId: luis.id, minutes: 60);
        await book('Ana', DateTime(now.year, now.month, now.day + 1, 15));
      });
      await open(tester, width, brightness: brightness, barber: true);
      await go(tester, 'Agenda');
      await toTomorrow(tester);
      expect(find.text('Laura'), findsOneWidget);
      expect(find.text('Pedro'), findsOneWidget);
      await preview(tester, 'agenda_barberia_$name');
      if (!phone) {
        // Tocar un espacio libre abre la cita con esa hora y esa persona
        await tester.tap(find.byKey(ValueKey('slot-${luis.id}-540')));
        await settle(tester);
        expect(find.text('9:00 a. m.'.replaceAll('a. m.', 'a.\u202Fm.')), findsWidgets);
        expect(find.text('Agendar cita'), findsWidgets);
        await preview(tester, 'agenda_nueva_$name');
      } else {
        await tester.tap(find.text('Agendar en un espacio libre'));
        await settle(tester);
        expect(find.text('¿A qué hora?'), findsOneWidget);
        await preview(tester, 'agenda_horas_$name');
      }
      await done(tester);
    });

    testWidgets('Empleados: un toque dice quién vino, y su detalle ($name)', (tester) async {
      await tester.runAsync(() async {
        await deliver(await receive('JKL23H', ['Lavado completo'], who: 'Diego', ago: 90));
        final o = await receive('MNB307', ['Lavado completo'], ago: 40);
        await repo.startLine(o, 0, [carlos.id], board: await repo.loadBoard(biz));
        await repo.saveStaff(repo.newStaff(biz, 'Mario López'));
      });
      await open(tester, width, brightness: brightness);
      await go(tester, 'Empleados');
      expect(find.text('2 de 3'), findsOneWidget);
      expect(find.text('Lavando MNB307'), findsWidgets);
      expect(find.text('Libre ahora'), findsOneWidget);
      expect(find.text('No ha llegado'), findsOneWidget);
      expect(find.text('+ Agregar empleado'), findsOneWidget);
      expect(find.text('Horario del negocio'), findsOneWidget);
      await preview(tester, 'empleados_$name');
      // Mario llega con un toque
      await tester.tap(find.byType(Switch).at(2));
      await settle(tester);
      expect(find.text('3 de 3'), findsOneWidget);
      final board = (await tester.runAsync(() => repo.loadBoard(biz)))!;
      expect(board.staff.where((s) => board.stateOf(s.id) == StaffState.available), hasLength(greaterThanOrEqualTo(2)));
      await tester.tap(find.text('Carlos Pérez').first);
      await settle(tester);
      expect(find.text('Comisiones sin pagar'), findsOneWidget);
      expect(find.text('Qué servicios hace'), findsOneWidget);
      expect(find.text('Editar datos'), findsOneWidget);
      if (phone) await preview(tester, 'empleados_detalle_$name');
      await tester.ensureVisible(find.text('Ver comisiones'));
      await tester.tap(find.text('Ver comisiones'));
      await settle(tester);
      expect(find.text('Por pagar'), findsOneWidget, reason: 'llega a Comisiones');
      await done(tester);
    });

    testWidgets('Comisiones: de dónde sale cada peso y pagar ($name)', (tester) async {
      await tester.runAsync(() async {
        await deliver(await receive('JKL23H', ['Lavado completo', 'Lavado de casco'], who: 'Diego', ago: 90));
        await deliver(await receive('HTR914', ['Lavado sencillo'], ago: 60));
      });
      final due = (await tester.runAsync(() => CommissionsRepository.instance.pending(biz)))!.single;
      expect(due.staffId, carlos.id);
      expect(due.total, greaterThan(0));
      await open(tester, width, brightness: brightness);
      await go(tester, 'Comisiones');
      expect(find.text('Por pagar'), findsOneWidget);
      expect(find.text('Al día'), findsOneWidget);
      if (phone) await preview(tester, 'comisiones_$name');
      await tester.tap(find.text('Carlos Pérez').first);
      await settle(tester);
      expect(find.text('Le debes a Carlos'), findsOneWidget);
      expect(find.textContaining(' % de \$'), findsNWidgets(3));
      expect(find.text('Enviar detalle'), findsOneWidget);
      await preview(tester, 'comisiones_detalle_$name');
      await tester.tap(find.textContaining('Pagar \$'));
      await settle(tester);
      expect(find.textContaining('¿Pagar'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Pagar'));
      await settle(tester);
      expect(await tester.runAsync(() => CommissionsRepository.instance.pending(biz)), isEmpty);
      final payouts = (await tester.runAsync(() => CommissionsRepository.instance.payouts(biz)))!;
      expect(payouts.single.total, due.total);
      expect(find.text('Pago registrado'), findsOneWidget);
      await done(tester);
    });

    testWidgets('Precios ($name)', (tester) async {
      await open(tester, width, brightness: brightness);
      await go(tester, 'Precios');
      expect(find.text('Lavado completo'), findsOneWidget);
      expect(find.text('+ Agregar servicio'), findsOneWidget);
      await preview(tester, 'precios_$name');
      await tester.tap(find.text('Lavado completo'));
      await settle(tester);
      expect(find.text('Guardar'), findsWidgets);
      await tester.pageBack().catchError((_) {});
      await done(tester);
    });

    testWidgets('Mensajes: se ve como llega, se edita y se apaga ($name)', (tester) async {
      await open(tester, width, brightness: brightness);
      await go(tester, 'Mensajes');
      expect(find.textContaining('La app los deja escritos'), findsOneWidget);
      await preview(tester, 'mensajes_$name');
      await tester.tap(find.text('Editar').first);
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'Hola {cliente}, ya lo tenemos');
      await tester.pump();
      expect(find.text('Volver al texto de Stockealo'), findsOneWidget);
      await preview(tester, 'mensajes_editar_$name');
      await tester.ensureVisible(find.text('Guardar'));
      await tester.tap(find.text('Guardar'));
      await settle(tester);
      expect(find.textContaining('ya lo tenemos'), findsOneWidget);
      // Dos toques seguidos no se pisan
      await tester.tap(find.byType(Switch).at(0));
      // El segundo es el del enlace (0.18.34)
      await tester.tap(find.byType(Switch).at(2));
      // Los dos guardados van en fila: en un equipo lento el segundo tarda más (0.18.35)
      late PhaseMessages messages;
      for (var i = 0; i < 20; i++) {
        await settle(tester);
        final saved = (await tester.runAsync(() => BusinessRepository.instance.getActiveBusiness('u1')))!;
        messages = PhaseMessages.of(saved.serviceMessages, ServiceTemplate.lavadero);
        // Antes de tocar también había 2 apagados: el primero dice que ya se guardó
        if (!messages.phases.values.first.enabled && messages.phases.values.where((m) => !m.enabled).length == 2) break;
      }
      expect(messages.phases.values.first.enabled, isFalse);
      expect(messages.phases.values.where((m) => !m.enabled), hasLength(2));
      expect(messages.phases.values.first.text, 'Hola {cliente}, ya lo tenemos');
      await done(tester);
    });
  }

  testWidgets('computador: vacío va centrado y las pestañas no saltan al cambiar', (tester) async {
    await open(tester, 1240);
    expect(tester.getCenter(find.text('No hay vehículos por ahora')).dx, closeTo(620, 2));
    final at = tester.getTopLeft(find.text('Mensajes')).dy;
    await go(tester, 'Agenda');
    expect(tester.getCenter(find.text('No hay citas este día')).dx, closeTo(620, 2));
    await go(tester, 'Historial');
    expect(tester.getTopLeft(find.text('Mensajes')).dy, at, reason: 'Historial no tiene botón arriba');
    await done(tester);
  });

  testWidgets('el interruptor de asistencia: se fue, volvió, ocupado y «No vino»', (tester) async {
    late StaffMember mario;
    await tester.runAsync(() async {
      final o = await receive('MNB307', ['Lavado completo'], ago: 40);
      await repo.startLine(o, 0, [carlos.id], board: await repo.loadBoard(biz));
      mario = repo.newStaff(biz, 'Mario López');
      await repo.saveStaff(mario);
      await repo.markAbsent(biz, mario.id);
    });
    Future<ServiceBoard> board() async => (await tester.runAsync(() => repo.loadBoard(biz)))!;
    final arrived = (await board()).attendance[luis.id]!.arrivedAt;
    await open(tester, 1240);
    await go(tester, 'Empleados');
    Finder toggle(String name) => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == '$name vino hoy').first;
    Future<void> tap(String name) async {
      await tester.tap(find.descendant(of: toggle(name), matching: find.byType(Switch)));
      await settle(tester);
    }

    // Luis se va y vuelve: conserva la hora en que llegó
    await tap('Luis Gil');
    expect((await board()).stateOf(luis.id), StaffState.left);
    expect(find.text('Ya se fue'), findsOneWidget);
    await tap('Luis Gil');
    expect((await board()).stateOf(luis.id), StaffState.available);
    expect((await board()).attendance[luis.id]!.arrivedAt, arrived);
    expect((await board()).attendance[luis.id]!.leftAt, isNull);

    // Carlos está lavando: avisa y sigue encendido
    await tap('Carlos Pérez');
    expect(find.textContaining('termínalo antes de marcar la salida'), findsOneWidget);
    expect((await board()).attendance[carlos.id]!.leftAt, isNull);
    expect(tester.widget<Switch>(find.descendant(of: toggle('Carlos Pérez'), matching: find.byType(Switch))).value, isTrue);

    // Mario estaba en «No vino» y al final llegó
    await tap('Mario López');
    expect((await board()).stateOf(mario.id), StaffState.available);
    await done(tester);
  });

  for (final t in ServiceTemplate.all.where((t) => t.code != ServiceTemplate.lavadero.code)) {
    for (final width in [390.0, 1240.0]) {
      testWidgets('${t.code}: las pestañas abren sin errores (${width.toInt()})', (tester) async {
        await tester.runAsync(() async {
          final db = await AppDatabase.instance.database;
          await db.delete('services');
          await repo.seedTemplate(biz, t);
        });
        await open(tester, width, type: t.code);
        for (final tab in ['Agenda', 'Historial', 'Empleados', 'Comisiones', 'Precios', 'Mensajes']) {
          await go(tester, tab);
          expect(tester.takeException(), isNull, reason: tab);
        }
        await done(tester);
      });
    }
  }

  testWidgets('Precios con «Todas las sedes» es solo para mirar', (tester) async {
    BranchRepository.instance.viewAll.value = true;
    addTearDown(() => BranchRepository.instance.viewAll.value = false);
    await open(tester, 1240);
    await go(tester, 'Precios');
    expect(find.text('+ Agregar servicio'), findsNothing);
    await tester.tap(find.text('Lavado completo'));
    await settle(tester);
    expect(find.textContaining('Para cambiar servicios o precios, elige una sede'), findsOneWidget);
    expect(find.text('Editar servicio'), findsNothing);
    await done(tester);
    // Con una sede elegida sí se edita
    BranchRepository.instance.viewAll.value = false;
    await open(tester, 1240);
    await go(tester, 'Precios');
    await tester.tap(find.text('Lavado completo'));
    await settle(tester);
    expect(find.text('Editar servicio'), findsOneWidget);
    await done(tester);
  });

  for (final width in [390.0, 1240.0]) {
    testWidgets('pagar con la plata de la caja: viene marcado el efectivo y se descuenta (${width.toInt()})', (tester) async {
      await tester.runAsync(() async {
        await (await AppDatabase.instance.database).update('businesses', {'cash_register_enabled': 1});
        await CashRegisterRepository.instance.openSession(businessId: biz, openingAmount: 200000, openedBy: 'Ana');
        await deliver(await receive('JKL23H', ['Lavado completo'], ago: 90));
      });
      final due = (await tester.runAsync(() => CommissionsRepository.instance.pending(biz)))!.single;
      await open(tester, width, cash: true);
      await go(tester, 'Comisiones');
      await tester.tap(find.text('Carlos Pérez').first);
      await settle(tester);
      await tester.tap(find.textContaining('Pagar \$'));
      await settle(tester);
      expect(find.textContaining('Hay \$'), findsOneWidget);
      expect(find.textContaining(PaymentMethod.banksHint), findsOneWidget, reason: 'Otro banco dice cuáles');
      await preview(tester, 'pagar_caja_${width.toInt()}');
      await tester.tap(find.widgetWithText(FilledButton, 'Pagar'));
      await settle(tester);
      expect(find.text('Pago registrado'), findsOneWidget);
      final moves = (await tester.runAsync(() async => (await AppDatabase.instance.database).query('cash_movements')))!;
      expect([for (final m in moves) (m['reason'], m['amount'])], [(CashMovement.staffPayReason, due.total)]);
      await done(tester);
    });
  }

  for (final width in [390.0, 1240.0]) {
    testWidgets('pagar a todos de una vez, y lo de ayer aparte (0.18.35) (${width.toInt()})', (tester) async {
      final now = appNow();
      await tester.runAsync(() async {
        await (await AppDatabase.instance.database).update('businesses', {'cash_register_enabled': 1});
        await CashRegisterRepository.instance.openSession(businessId: biz, openingAmount: 200000, openedBy: 'Ana');
        final db = await AppDatabase.instance.database;
        final staff = await ServicesRepository.instance.getStaff(biz);
        for (final (i, s) in staff.take(2).indexed) {
          await db.insert('commissions', Commission(
            id: 'hoy$i', businessId: biz, staffId: s.id, label: 'Lavado', base: 20000, pct: 50, amount: 10000.0 + i * 1000, date: now, updatedAt: now,
          ).toMap());
        }
        final before = DateTime(now.year, now.month, now.day - 40);
        await db.insert('commissions', Commission(
          id: 'antes', businessId: biz, staffId: staff.first.id, label: 'Lavado', amount: 5000, date: before, updatedAt: before,
        ).toMap());
      });
      await open(tester, width, cash: true);
      await go(tester, 'Comisiones');
      expect(find.textContaining('Aparte hay \$5.000 de días anteriores'), findsOneWidget);
      await preview(tester, 'comisiones_hoy_${width.toInt()}');
      await tester.tap(find.text('Pagar a todos \$21.000'));
      await settle(tester);
      expect(find.text('¿Pagar \$21.000 a 2 empleados?'), findsOneWidget);
      await preview(tester, 'pagar_todos_${width.toInt()}');
      await tester.tap(find.widgetWithText(FilledButton, 'Pagar'));
      await settle(tester);
      expect(find.textContaining('Pagaste \$21.000 a 2 empleados en efectivo'), findsOneWidget);
      final moves = (await tester.runAsync(() async => (await AppDatabase.instance.database).query('cash_movements')))!;
      expect([for (final m in moves) m['amount']]..sort((a, b) => (a! as num).compareTo(b! as num)), [10000, 11000]);
      final left = (await tester.runAsync(() => CommissionsRepository.instance.pending(biz)))!;
      expect(left.single.total, 5000, reason: 'lo de antes no se pagó sin decirlo');
      await done(tester);
    });
  }

  // 0.18.35: estos interruptores de los roles existían, pero ninguna pantalla los miraba
  testWidgets('sin «Recibir y mover trabajos» mira el trabajo pero no lo mueve; sin «Ver lo ganado hoy» no ve la plata', (tester) async {
    await tester.runAsync(() => receive('JKL23H', ['Lavado completo'], ago: 5));
    Permissions.current = Permissions.cashier;
    Permissions.applyBusiness(builtins: {
      Permissions.cashier: Permissions.defaultsFor(Permissions.cashier)
          .difference({Perm.servicesWork, Perm.servicesCharge, Perm.appointments, Perm.myCommissions}),
    });
    addTearDown(Permissions.applyBusiness);
    await open(tester, 1240, role: 'CASHIER');
    expect(find.textContaining('+ Recibir'), findsNothing);
    expect(find.text('JKL23H'), findsWidgets);
    await tester.tap(find.textContaining('Empezar con').first);
    await settle(tester);
    expect(find.textContaining('Tu rol no permite «Recibir y mover trabajos»'), findsOneWidget);
    final order = (await tester.runAsync(() => repo.loadBoard(biz)))!.orders.single;
    expect(order.status, WorkOrder.waiting, reason: 'no se empezó');
    await go(tester, 'Agenda');
    expect(find.textContaining('+ Agendar cita'), findsNothing);
    await tester.runAsync(() async => deliver(order));
    await go(tester, 'Empleados');
    await tester.tap(find.text('Carlos Pérez').first);
    await settle(tester);
    expect(find.textContaining('comisión'), findsNothing);
    await done(tester);
  });

  testWidgets('desde Primeros pasos se abre la sección pedida (0.18.35)', (tester) async {
    await open(tester, 390);
    ServicesTab.openRequest.value = ServicesSection.catalog;
    await settle(tester);
    expect(ServicesTab.openRequest.value, isNull);
    expect(find.textContaining('Lavado completo'), findsWidgets);
    expect(await tester.runAsync(() => AppDatabase.instance.getSetting(CatalogView.seenKey(biz))), '1');
    await done(tester);
  });

  testWidgets('al cerrar la caja avisa a quién falta pagarle de este turno (0.18.35)', (tester) async {
    late CashSession session;
    late CashSummary summary;
    await tester.runAsync(() async {
      await (await AppDatabase.instance.database).update('businesses', {'cash_register_enabled': 1});
      session = await CashRegisterRepository.instance.openSession(businessId: biz, openingAmount: 0, openedBy: 'Ana');
      await deliver(await receive('JKL23H', ['Lavado completo'], ago: 90));
      summary = await CashRegisterRepository.instance.summarize(session);
    });
    Future<void> form() async {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            child: CloseCashForm(
                key: UniqueKey(), session: session, summary: summary, servicesLines: const ['Servicios: 1'], servicesExtra: const {}, onClosed: (_) {}),
          ),
        ),
      ));
      await settle(tester);
    }

    await form();
    expect(find.textContaining('Te falta pagarle \$'), findsOneWidget);
    Permissions.current = Permissions.cashier;
    await form();
    expect(find.textContaining('Te falta pagarle'), findsNothing, reason: 'no ve las comisiones de todos');
    await done(tester);
  });

  testWidgets('si en la caja no alcanza avisa y no paga; con otro medio sí se puede', (tester) async {
    await tester.runAsync(() async {
      await (await AppDatabase.instance.database).update('businesses', {'cash_register_enabled': 1});
      final session = await CashRegisterRepository.instance.openSession(businessId: biz, openingAmount: 0, openedBy: 'Ana');
      await deliver(await receive('JKL23H', ['Lavado completo'], ago: 90));
      await CashRegisterRepository.instance.addMovement(session: session, kind: CashMovement.exit, reason: 'RETIRO', amount: 14000);
    });
    Future<int> payouts() async => (await tester.runAsync(() => CommissionsRepository.instance.payouts(biz)))!.length;
    FilledButton pay() => tester.widget(find.widgetWithText(FilledButton, 'Pagar'));
    await open(tester, 1240, cash: true);
    await go(tester, 'Comisiones');
    await tester.tap(find.widgetWithText(OutlinedButton, 'Pagar'));
    await settle(tester);
    expect(find.textContaining('en efectivo.'), findsOneWidget, reason: 'dice cuánto falta');
    expect(pay().onPressed, isNull);
    expect(await payouts(), 0);
    await tester.tap(find.text('Nequi'));
    await tester.pump();
    expect(find.textContaining('saldo de antes'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Pagar'));
    await settle(tester);
    expect(await payouts(), 1);
    await done(tester);
  });

  testWidgets('«Recibir» desde Inicio abre el formulario, aunque esté en otra pestaña', (tester) async {
    ServicesActions.receiveRequest.value = true;
    addTearDown(() => ServicesActions.receiveRequest.value = false);
    await open(tester, 390);
    expect(find.byKey(const ValueKey('receive-plate')), findsOneWidget);
    expect(ServicesActions.receiveRequest.value, isFalse);
    await done(tester);
    await open(tester, 1240);
    await go(tester, 'Empleados');
    ServicesActions.receiveRequest.value = true;
    await settle(tester);
    expect(find.byKey(const ValueKey('receive-plate')), findsOneWidget);
    await done(tester);
  });

  testWidgets('sin permiso para configurar no se agregan empleados ni se cambia el horario', (tester) async {
    await open(tester, 1240, role: 'EMPLOYEE');
    await go(tester, 'Empleados');
    expect(find.text('Quién vino hoy'), findsOneWidget);
    expect(find.text('+ Agregar empleado'), findsNothing);
    expect(find.text('Editar datos'), findsNothing);
    expect(find.text('Más de dos servicios a la vez'), findsNothing);
    await done(tester);
  });
}
