import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/design/danger_button.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/theme/app_tokens.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/services/data/appointments_repository.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/models/appointment.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/services/presentation/widgets/agenda_view.dart';
import 'package:stockealo/features/services/presentation/widgets/split_view.dart';

/// 0.18.26, Fase 2: la cita con un solo botón principal; lo que no se deshace, pregunta
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'appointment-panel-test';
  const businessId = 'biz-barber';
  final appDb = AppDatabase.instance;
  final agenda = AppointmentsRepository.instance;
  var day = DateTime(2026, 12, 10);
  final business = Business(
    id: businessId,
    userId: 'u1',
    name: 'Prueba Barbería',
    servicesEnabled: true,
    serviceType: 'BARBERIA',
    createdAt: day,
  );

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    final loader = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
    }
    await loader.load();
    await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    dbDir = await Directory.systemTemp.createTemp('stockealo_panel_');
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
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: day);
  });

  tearDown(() => AuthRepository.debugCurrentUser = null);

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  final shot = GlobalKey();

  /// Guarda la pantalla solo si se pasa PREVIEW_OUT (revisión visual)
  Future<void> snapshot(WidgetTester tester, String name) async {
    final out = Platform.environment['PREVIEW_OUT'];
    if (out == null) return;
    await tester.runAsync(() async {
      final image = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> open(WidgetTester tester, {required String status, double width = 390, double scale = 1, Brightness brightness = Brightness.light}) async {
    tester.view.physicalSize = Size(width, 1500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final services = ServicesRepository.instance;
      final corte = services.newService(businessId, name: 'Corte clásico y barba', price: 20000).copyWith(durationMin: 30);
      await services.saveService(corte);
      final luis = StaffMember(id: 'luis', businessId: businessId, name: 'Luis', createdAt: day, updatedAt: day);
      await services.saveStaff(luis);
      final base = agenda.newAppointment(businessId, startsAt: DateTime(day.year, day.month, day.day, 15));
      await agenda.save(Appointment(
        id: base.id, businessId: businessId, customerName: 'Pedro Prueba', customerPhone: '3005550101',
        serviceIds: [corte.id], serviceNames: corte.name, staffId: luis.id, startsAt: base.startsAt, durationMin: 30,
        status: status, source: Appointment.sourceOnline, createdAt: base.createdAt, updatedAt: base.updatedAt,
      ));
    });
    await tester.pumpWidget(RepaintBoundary(
      key: shot,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.build(brightness, accent: AppPalette.businessColors['rojo']!),
        builder: (context, child) =>
            MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
        home: Scaffold(body: AgendaView(business: business, initialDay: day)),
      ),
    ));
    for (var i = 0; i < 40 && find.textContaining('Pedro Prueba').evaluate().isEmpty; i++) {
      await settle(tester);
    }
  }

  Future<Appointment> saved(WidgetTester tester) async => (await tester.runAsync(() => agenda.forDay(businessId, day)))!.single;

  Future<void> finish(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 10)); // el aviso se cierra solo
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
  }

  testWidgets('celular: la tarjeta trae un solo botón y confirma con un toque', (tester) async {
    await open(tester, status: Appointment.pending);
    await snapshot(tester, 'cita_lista_390');
    expect(find.byType(FilledButton), findsNWidgets(2), reason: '«Agendar cita» y «Confirmar»');
    for (final hidden in ['No vino', 'Cancelar cita', 'Cambiar servicios', 'Recordar']) {
      expect(find.text(hidden), findsNothing);
    }
    await tester.tap(find.text('Confirmar'));
    await settle(tester);
    await settle(tester);
    expect((await saved(tester)).status, Appointment.confirmed);
    expect(find.text('Llegó'), findsOneWidget, reason: 'confirmada, el principal es «Llegó»');
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  for (final (width, brightness) in [(390.0, Brightness.light), (1200.0, Brightness.dark)]) {
    testWidgets('panel (${width.toInt()}): un solo botón relleno y todo a la vista', (tester) async {
      await open(tester, status: Appointment.pending, width: width, brightness: brightness);
      await tester.tap(find.textContaining('Pedro Prueba'));
      await settle(tester);
      await snapshot(tester, 'cita_panel_${width.toInt()}');
      expect(find.widgetWithText(FilledButton, 'Confirmar la cita').evaluate().isNotEmpty || find.text('Confirmar la cita').evaluate().isNotEmpty, isTrue);
      for (final text in ['Llegó', 'Cambiar servicios', 'Recordar', 'No vino', 'Con Luis', '3005550101', 'Corte clásico y barba', 'Reservó en línea']) {
        expect(find.text(text), findsAtLeastNWidgets(1), reason: text);
      }
      expect(find.widgetWithText(DangerButton, 'Cancelar cita'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });
  }

  testWidgets('«Cancelar cita» pregunta: con «Volver» no pasa nada, al confirmar se cancela y cierra', (tester) async {
    await open(tester, status: Appointment.confirmed);
    await tester.tap(find.text('Pedro Prueba'));
    await settle(tester);
    await tester.tap(find.widgetWithText(DangerButton, 'Cancelar cita'));
    await settle(tester);
    expect(find.text('¿Cancelar la cita de Pedro Prueba?'), findsOneWidget);
    await tester.tap(find.text('Volver'));
    await settle(tester);
    expect((await saved(tester)).status, Appointment.confirmed);
    expect(find.text('Cambiar servicios'), findsOneWidget, reason: 'el panel sigue abierto');

    await tester.tap(find.widgetWithText(DangerButton, 'Cancelar cita'));
    await settle(tester);
    await tester.tap(find.widgetWithText(DangerButton, 'Cancelar cita').last);
    await settle(tester);
    expect((await saved(tester)).status, Appointment.cancelled);
    expect(find.text('Cambiar servicios'), findsNothing, reason: 'el panel se cerró');
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  /// Cuántas horas ofrece «Agendar en un espacio libre»
  Future<int> freeHours(WidgetTester tester) async {
    await tester.tap(find.text('Agendar en un espacio libre'));
    await settle(tester);
    final n = tester.widget<ChoicePills<DateTime>>(find.byType(ChoicePills<DateTime>)).options.length;
    Navigator.of(tester.element(find.byType(ChoicePills<DateTime>))).pop();
    await settle(tester);
    return n;
  }

  testWidgets('una hora con la cita cancelada se puede volver a agendar; con la cita viva, no', (tester) async {
    // La prueba del archivo usa un día que ya pasó: aquí hace falta uno por venir
    day = DateTime.now().add(const Duration(days: 2));
    addTearDown(() => day = DateTime(2026, 12, 10));
    await open(tester, status: Appointment.confirmed);
    final free = await freeHours(tester);
    await tester.runAsync(() async {
      final a = (await agenda.forDay(businessId, day)).single;
      await agenda.setStatus(a, Appointment.cancelled);
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Scaffold(body: AgendaView(business: business, initialDay: day)),
    ));
    for (var i = 0; i < 40 && find.textContaining('Pedro Prueba').evaluate().isEmpty; i++) {
      await settle(tester);
    }
    expect(find.text('Cancelada'), findsOneWidget);
    expect(await freeHours(tester), free + 1);
    await finish(tester);
  });

  testWidgets('«No vino» pregunta antes', (tester) async {
    await open(tester, status: Appointment.confirmed, width: 1200);
    await tester.tap(find.textContaining('Pedro Prueba'));
    await settle(tester);
    await tester.tap(find.text('No vino'));
    await settle(tester);
    expect((await saved(tester)).status, Appointment.confirmed);
    await tester.tap(find.text('Sí, no vino'));
    await settle(tester);
    expect((await saved(tester)).status, Appointment.noShow);
    expect(find.text('Cambiar servicios'), findsNothing);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('con la letra «Muy grande» nada se sale, ni en la lista ni en el panel', (tester) async {
    await open(tester, status: Appointment.pending, width: 360, scale: 1.3);
    await snapshot(tester, 'cita_lista_360_grande');
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Pedro Prueba'));
    await settle(tester);
    await snapshot(tester, 'cita_panel_360_grande');
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('«Agendar cita» desde un día que ya pasó propone el que sigue, y la Agenda pasa a ese día (0.18.27)', (tester) async {
    await open(tester, status: Appointment.arrived);
    await tester.tap(find.text('Agendar cita').first);
    for (var i = 0; i < 20 && find.byType(FilterChip).evaluate().isEmpty; i++) {
      await settle(tester);
    }
    await tester.enterText(find.widgetWithText(TextField, 'Cliente').first, 'Marta Nueva');
    await tester.tap(find.byType(FilterChip).first);
    await tester.pump();
    await tester.ensureVisible(find.text('Agendar cita').last);
    await tester.tap(find.text('Agendar cita').last);
    for (var i = 0; i < 20 && (find.byType(FilterChip).evaluate().isNotEmpty || find.textContaining('Marta Nueva').evaluate().isEmpty); i++) {
      await settle(tester);
    }
    expect(find.textContaining('Marta Nueva'), findsOneWidget, reason: 'se ve la cita recién agendada');
    expect(find.textContaining('Pedro Prueba'), findsNothing);
    final row = (await tester.runAsync(() async => (await appDb.database).query('appointments', where: "customer_name = 'Marta Nueva'")))!.single;
    final at = Appointment.fromMap(row).startsAt;
    expect(at.isBefore(DateTime.now()), isFalse);
    expect(at.hour, inInclusiveRange(8, 17));
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
