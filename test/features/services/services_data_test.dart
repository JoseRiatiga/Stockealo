import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/data_events.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/pro/data/pro_service.dart';
import 'package:stockealo/features/services/data/appointments_repository.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/models/appointment.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/services/presentation/widgets/agenda_view.dart';
import 'package:stockealo/features/services/presentation/widgets/correct_data_sheet.dart';
import 'package:stockealo/features/services/presentation/widgets/staff_section.dart';

/// 0.18.32: corregir datos, cancelar con motivo, devolver a la espera y citas con placa
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'services-data-test';
  const businessId = 'biz-lavadero';
  final appDb = AppDatabase.instance;
  final repo = ServicesRepository.instance;
  final now = DateTime(2026, 12, 29, 9);
  const t = ServiceTemplate.lavadero;
  final business =
      Business(id: businessId, userId: 'u1', name: 'Lavadero', servicesEnabled: true, serviceType: t.code, createdAt: now);

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_services_data_');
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

  /// Lavado (moto 15.000, carro 25.000) y Cadena (solo moto)
  Future<(ShopService, ShopService)> catalog() async {
    final wash = repo.newService(businessId, name: 'Lavado', price: 15000).copyWith(prices: {'MOTO': 15000, 'CARRO': 25000});
    final chain = repo.newService(businessId, name: 'Cadena', price: 8000).copyWith(prices: {'MOTO': 8000});
    await repo.saveService(wash);
    await repo.saveService(chain);
    return (wash, chain);
  }

  WorkOrderLine lineOf(ShopService s, {String status = WorkOrderLine.pending, String kind = 'MOTO'}) =>
      WorkOrderLine(serviceId: s.id, name: s.name, price: ServicesRepository.linePrice(s, kind)).copyWith(status: status);

  Future<WorkOrder> received(List<WorkOrderLine> lines) => repo.createOrder(
      businessId: businessId, plate: 'ABC12D', vehicleKind: 'MOTO', customerName: 'Diego', customerPhone: '3001112233', lines: lines, now: now);

  Future<List<Map<String, Object?>>> activity(String action) async =>
      (await appDb.database).query('activity_log', where: 'action = ?', whereArgs: [action]);

  Future<void> settle(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 40 && !ready(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  group('corregir datos', () {
    test('cambia placa y tipo, recalcula el precio y conserva lo ya hecho', () async {
      final (wash, _) = await catalog();
      final o = await repo.updateOrder(await received([lineOf(wash, status: WorkOrderLine.done)]), now: now);
      final before = DataEvents.instance.servicesVersion.value;
      final fixed = await repo.correctData(o, plate: 'xyz-98a', kind: 'CARRO', name: 'Diego Ruiz', phone: '3001112233', template: t);
      final saved = (await repo.getOrder(o.id))!;
      expect(saved.plate, 'XYZ98A');
      expect(saved.vehicleKind, 'CARRO');
      expect(saved.customerName, 'Diego Ruiz');
      expect(saved.lines.single.price, 25000);
      expect(saved.lines.single.isDone, isTrue);
      expect(saved.total, 25000);
      expect(saved.status, WorkOrder.ready);
      expect(fixed.title, 'XYZ98A');
      expect(DataEvents.instance.servicesVersion.value, greaterThan(before), reason: 'Inicio se entera');
      expect('${(await activity('service_edit')).single['summary']}', allOf(contains('ABC12D → XYZ98A'), contains('Moto → Carro')));
    });

    test('deja vacíos la placa, el nombre y el WhatsApp', () async {
      final (wash, _) = await catalog();
      final o = await received([lineOf(wash)]);
      await repo.correctData(o, plate: '', kind: 'MOTO', name: ' ', phone: '', template: t);
      final saved = (await repo.getOrder(o.id))!;
      expect([saved.plate, saved.customerName, saved.customerPhone], [null, null, null]);
      expect(saved.total, 15000);
    });

    test('no deja un tipo en el que ese servicio no se hace, ni corregir uno cancelado', () async {
      final (_, chain) = await catalog();
      final o = await received([lineOf(chain)]);
      await expectLater(repo.correctData(o, plate: 'ABC12D', kind: 'CARRO', name: '', phone: '', template: t), throwsStateError);
      expect((await repo.getOrder(o.id))!.vehicleKind, 'MOTO');
      expect(ServicesRepository.howToChange(o, ['Cadena']), startsWith('Cámbialo'));
      final done = o.copyWith(lines: [lineOf(chain, status: WorkOrderLine.done)]);
      expect(ServicesRepository.howToChange(done, ['Cadena']), contains('a la espera'));
      await repo.cancel(o, now: now);
      await expectLater(repo.correctData(o, plate: 'X', kind: 'MOTO', name: '', phone: '', template: t), throwsStateError);
    });

    test('un servicio que ya no está en Precios sigue con su precio', () async {
      final (wash, chain) = await catalog();
      final o = await received([lineOf(wash), lineOf(chain)]);
      await repo.saveService(chain.copyWith(isActive: false));
      final next = ServicesRepository.linesForKind(o, 'CARRO', await repo.servicesHere(businessId));
      expect(next.kept, ['Cadena']);
      expect([for (final l in next.lines) l.price], [25000, 8000]);
    });

    testWidgets('la hoja muestra el precio nuevo antes de guardar', (tester) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late WorkOrder o;
      await tester.runAsync(() async {
        final (wash, _) = await catalog();
        o = await received([lineOf(wash)]);
      });
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(body: SingleChildScrollView(child: CorrectDataSheet(order: o, template: t))),
      ));
      await settle(tester, () => false);
      expect(find.byKey(const ValueKey('correct-price')), findsNothing);
      await tester.tap(find.text('Carro'));
      await tester.pump();
      expect(find.textContaining('Antes'), findsOneWidget);
      expect(find.textContaining('25.000'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('cancelar', () {
    test('con algo hecho pide el motivo y queda quién canceló', () async {
      final (wash, _) = await catalog();
      final o = await repo.updateOrder(await received([lineOf(wash, status: WorkOrderLine.done)]), now: now);
      await expectLater(repo.cancel(o, reason: '  ', now: now), throwsStateError);
      expect((await repo.getOrder(o.id))!.status, WorkOrder.ready);
      await repo.cancel(o, reason: 'Se fue sin pagar', now: now);
      final saved = (await repo.getOrder(o.id))!;
      expect(saved.status, WorkOrder.cancelled);
      expect(saved.notes, 'Se canceló (Ana): Se fue sin pagar');
      expect('${(await activity('service_cancel')).single['summary']}', contains('Se fue sin pagar'));
    });

    test('sin nada hecho no pide motivo; con uno en proceso no se cancela', () async {
      final (wash, _) = await catalog();
      expect((await repo.cancel(await received([lineOf(wash)]), now: now)).status, WorkOrder.cancelled);
      final busy = await repo.updateOrder(await received([lineOf(wash, status: WorkOrderLine.inProgress)]), now: now);
      await expectLater(repo.cancel(busy, reason: 'x', now: now), throwsStateError);
    });
  });

  group('retroceder', () {
    test('uno terminado vuelve de una vez a la espera, aunque quien lo hizo esté ocupado', () async {
      final (wash, _) = await catalog();
      final juan = repo.newStaff(businessId, 'Juan');
      await repo.saveStaff(juan);
      await repo.markArrived(businessId, juan.id, now: now);
      var o = await received([lineOf(wash)]);
      o = await repo.startLine(o, 0, [juan.id], board: await repo.loadBoard(businessId, now: now), now: now);
      o = await repo.finishLine(o, 0, now: now);
      for (var i = 0; i < 2; i++) {
        await repo.startLine(await received([lineOf(wash)]), 0, [juan.id], board: await repo.loadBoard(businessId, now: now), now: now);
      }
      final board = await repo.loadBoard(businessId, now: now);
      await expectLater(repo.revertLine(o, 0, board: board, now: now), throwsStateError);
      o = await repo.revertLine(o, 0, board: board, toPending: true, now: now);
      expect(o.status, WorkOrder.waiting);
      expect(o.lines.single.isPending, isTrue);
      expect(o.lines.single.staffIds, isEmpty);
      expect(o.lines.single.finishedAt, isNull);
    });

    test('la lavandería no pierde los kilos', () async {
      const line = WorkOrderLine(serviceId: 'x', name: 'Ropa', price: 21000, status: WorkOrderLine.done, quantity: 3.5, unit: 'kg');
      final o = await repo.updateOrder(await received([line]), now: now);
      final back = await repo.revertLine(o, 0, board: await repo.loadBoard(businessId, now: now), now: now);
      expect(back.lines.single.isInProgress, isTrue);
      expect(back.lines.single.quantityLabel, '3,5 kg');
      expect(back.lines.single.finishedAt, isNull);
    });
  });

  group('qué servicios hace cada quien', () {
    late StaffMember juan, ana, pedro;
    setUp(() async {
      juan = repo.newStaff(businessId, 'Juan');
      ana = repo.newStaff(businessId, 'Ana');
      pedro = repo.newStaff(businessId, 'Pedro');
      for (final s in [juan, ana, pedro]) {
        await repo.saveStaff(s);
      }
    });
    Future<ShopService> named(String n) async => (await repo.getServices(businessId)).firstWhere((s) => s.name == n);

    test('quitarle a uno lo que hace cualquiera lo deja para los demás', () async {
      final (wash, _) = await catalog();
      await repo.setStaffServices(businessId, juan.id, {wash.id: false});
      expect((await named('Lavado')).staffIds, unorderedEquals([ana.id, pedro.id]));
      expect((await named('Cadena')).staffIds, isEmpty, reason: 'lo que no se tocó no cambia');
      await repo.setStaffServices(businessId, juan.id, {wash.id: true});
      expect((await named('Lavado')).doneBy(juan.id), isTrue);
    });

    test('al único que lo hace no se le quita', () async {
      final (wash, _) = await catalog();
      await repo.saveService(wash.copyWith(staffIds: [juan.id]));
      await expectLater(repo.setStaffServices(businessId, juan.id, {wash.id: false}), throwsStateError);
      expect((await named('Lavado')).staffIds, [juan.id]);
    });

    testWidgets('se escogen en la ficha al agregarlo', (tester) async {
      ProService.instance.status.value = const ProStatus(active: true, kind: 'services', services: true);
      addTearDown(() => ProService.instance.status.value = ProStatus.none);
      tester.view.physicalSize = const Size(400, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        final (_, chain) = await catalog();
        await repo.saveService(chain.copyWith(staffIds: [juan.id]));
      });
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(
          body: Builder(builder: (c) => TextButton(onPressed: () => StaffEditor.show(c, business: business), child: const Text('abrir'))),
        ),
      ));
      await tester.tap(find.text('abrir'));
      await settle(tester, () => find.text('¿Qué servicios hace?').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(find.widgetWithText(FilterChip, 'Lavado')).selected, isTrue);
      expect(tester.widget<FilterChip>(find.widgetWithText(FilterChip, 'Cadena')).selected, isFalse);
      await tester.enterText(find.byType(TextField).first, 'Mario');
      await tester.tap(find.widgetWithText(FilterChip, 'Cadena'));
      await tester.pump();
      await tester.ensureVisible(find.textContaining('Guardar'));
      await tester.tap(find.textContaining('Guardar'));
      ShopService? chain;
      for (var i = 0; i < 40 && (chain?.staffIds.length ?? 0) < 2; i++) {
        await settle(tester, () => false).timeout(const Duration(seconds: 20));
        chain = await tester.runAsync(() => named('Cadena'));
      }
      final mario = (await tester.runAsync(() => repo.getStaff(businessId)))!.firstWhere((s) => s.name == 'Mario');
      expect(chain!.staffIds, [juan.id, mario.id]);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpWidget(const SizedBox());
      await settle(tester, () => false);
    });
  });

  testWidgets('al llegar una cita pide placa y tipo y cobra el precio de ese tipo', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final agenda = AppointmentsRepository.instance;
    final today = DateTime.now();
    await tester.runAsync(() async {
      final (wash, _) = await catalog();
      // Ya vino una vez en moto: se propone esa placa
      await received([lineOf(wash)]);
      final a = agenda.newAppointment(businessId, startsAt: today);
      await agenda.save(Appointment(
        id: a.id, businessId: businessId, customerName: 'Diego', customerPhone: '3001112233',
        serviceIds: [wash.id], serviceNames: 'Lavado', startsAt: a.startsAt, durationMin: 30,
        createdAt: a.createdAt, updatedAt: a.updatedAt,
      ));
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Scaffold(body: AgendaView(business: business, initialDay: today)),
    ));
    await settle(tester, () => find.text('Llegó').evaluate().isNotEmpty);
    await tester.tap(find.text('Llegó'));
    await settle(tester, () => find.text('Pasar a Hoy').evaluate().isNotEmpty && find.text('Carro').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const ValueKey('arrive-plate'))).controller!.text, 'ABC12D');
    await tester.enterText(find.byKey(const ValueKey('arrive-plate')), 'car777');
    await tester.tap(find.text('Carro'));
    await tester.pump();
    await tester.tap(find.text('Pasar a Hoy'));
    var board = const <WorkOrder>[];
    for (var i = 0; i < 40 && board.length < 2; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
      board = (await tester.runAsync(() => repo.getBoard(businessId)))!;
    }
    final o = board.firstWhere((o) => o.plate == 'CAR777');
    expect(o.vehicleKind, 'CARRO');
    expect(o.total, 25000);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
    await settle(tester, () => false);
  });
}
