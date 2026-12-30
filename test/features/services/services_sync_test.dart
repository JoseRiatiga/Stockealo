import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/data/services_sync.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/services/presentation/screens/services_tab.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;

/// 0.18.33: Servicios al día entre equipos, «¿Ya terminaste?» y el promedio en Precios
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  TestWidgetsFlutterBinding.ensureInitialized();
  const account = 'services-sync-test', biz = 'biz-1';
  final now = appNow();
  final repo = ServicesRepository.instance;
  final business = Business(
      id: biz, userId: 'u1', name: 'Prueba Lavadero', servicesEnabled: true, serviceType: ServiceTemplate.lavadero.code, createdAt: now);
  late Directory dbDir;
  late StaffMember carlos;
  late ShopService wash;
  late Map<String, List<Map<String, dynamic>>> cloud;
  late List<Uri> asked;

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
    dbDir = await Directory.systemTemp.createTemp('stockealo_sync_');
    await databaseFactory.setDatabasesPath(dbDir.path);
    final font = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
    }
    await font.load();
  });

  setUp(() async {
    await close();
    await AppDatabase.instance.useAccount(account);
    final db = await AppDatabase.instance.database;
    await db.insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await db.insert('businesses', business.toMap());
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
    await AppDatabase.instance.setSetting('cloud_sync_enabled', 'true');
    await repo.seedTemplate(biz, ServiceTemplate.lavadero);
    wash = (await repo.getServices(biz)).firstWhere((s) => s.name == 'Lavado sencillo');
    carlos = repo.newStaff(biz, 'Carlos Pérez');
    await repo.saveStaff(carlos);
    await repo.markArrived(biz, carlos.id);
    await SupabaseService.instance.waitForPendingWrites();
    await db.delete('pending_sync');
    cloud = {};
    asked = [];
    ServicesSync.debugClient = SupabaseClient('https://nube.test', 'llave', httpClient: MockClient((r) async {
      asked.add(r.url);
      return http.Response(jsonEncode(cloud[r.url.pathSegments.last] ?? []), 200,
          request: r, headers: {'content-type': 'application/json; charset=utf-8'});
    }));
  });

  tearDown(() {
    ServicesSync.debugClient = null;
    AuthRepository.debugCurrentUser = null;
    Permissions.current = Permissions.owner;
  });
  tearDownAll(() async {
    await close();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  WorkOrderLine line() => WorkOrderLine(serviceId: wash.id, name: wash.name, price: 20000);

  Future<WorkOrder> receive(String plate, {int ago = 10}) => repo.createOrder(
      businessId: biz, plate: plate, vehicleKind: 'MOTO', lines: [line()], now: now.subtract(Duration(minutes: ago)));

  Future<void> sent() async {
    await SupabaseService.instance.waitForPendingWrites();
    await (await AppDatabase.instance.database).delete('pending_sync');
  }

  /// Como la manda la nube: los JSON abiertos y la hora con «+00:00»
  Map<String, dynamic> cloudRow(WorkOrder o) => {
        ...SupabaseService.workOrderCloudRow(o.toMap()),
        'updated_at': '${o.updatedAt.toIso8601String()}+00:00',
        'columna_nueva': 1,
      };

  test('lo que otro equipo recibió o terminó se ve aquí', () async {
    final o = await receive('AAA11A');
    await sent();
    final there = o.copyWith(lines: [
      o.lines.first.copyWith(status: WorkOrderLine.done, staffIds: [carlos.id], startedAt: now, finishedAt: now),
    ], status: WorkOrder.ready, updatedAt: now.add(const Duration(minutes: 1)));
    final other = WorkOrder(
        id: 'otro', businessId: biz, number: 'B1', plate: 'BBB22B', vehicleKind: 'MOTO', lines: [line()], createdAt: now, updatedAt: now);
    cloud['work_orders'] = [cloudRow(there), cloudRow(other)];
    cloud['staff'] = [
      {...carlos.toMap(), 'is_active': true, 'name': 'Carlos Ruiz', 'updated_at': '${now.add(const Duration(minutes: 1)).toIso8601String()}+00:00'},
    ];
    expect(await ServicesSync.instance.pull(biz), isTrue);
    final board = await repo.loadBoard(biz);
    expect({for (final x in board.orders) x.title: x.status}, {'AAA11A': WorkOrder.ready, 'BBB22B': WorkOrder.waiting});
    expect(board.staffOf(carlos.id)!.name, 'Carlos Ruiz');
    expect(board.attendance, hasLength(1), reason: 'cambiar a la persona no borra su llegada');
    expect(asked.every((u) => u.queryParameters['business_id'] == 'eq.$biz'), isTrue);
  });

  test('lo de aquí que no ha subido no se pisa', () async {
    final o = await receive('AAA11A');
    await SupabaseService.instance.waitForPendingWrites();
    final db = await AppDatabase.instance.database;
    await db.delete('pending_sync');
    final row = cloudRow(o);
    await repo.startLine(o, 0, [carlos.id], board: await repo.loadBoard(biz));
    await SupabaseService.instance.waitForPendingWrites();
    expect(await db.query('pending_sync'), isNotEmpty);
    cloud['work_orders'] = [row];
    await ServicesSync.instance.pull(biz);
    expect((await repo.getOrder(o.id))!.status, WorkOrder.inProgress);
  });

  test('sin conexión sigue con lo de este equipo', () async {
    await receive('AAA11A');
    ServicesSync.debugClient = SupabaseClient('https://nube.test', 'llave', httpClient: MockClient((r) async => throw const SocketException('x')));
    expect(await ServicesSync.instance.pull(biz), isFalse);
    expect((await repo.loadBoard(biz)).orders, hasLength(1));
  });

  test('un trabajo cobrado en otro equipo no se cobra otra vez', () async {
    final o = await receive('AAA11A');
    await sent();
    cloud['work_orders'] = [
      cloudRow(o.copyWith(status: WorkOrder.delivered, saleIds: ['venta-de-alla'], updatedAt: now.add(const Duration(minutes: 1)))),
    ];
    await ServicesSync.instance.pull(biz);
    await expectLater(SalesRepository.instance.recordServiceSale(order: o, paymentMethod: 'EFECTIVO'),
        throwsA(predicate((e) => '$e'.contains('ya se cobró en otro equipo'))));
  });

  test('no se anula un cobro cuya venta todavía no llega a este equipo', () async {
    final o = await receive('AAA11A');
    await sent();
    cloud['work_orders'] = [
      cloudRow(o.copyWith(status: WorkOrder.delivered, saleIds: ['venta-de-alla'], updatedAt: now.add(const Duration(minutes: 1)))),
    ];
    await ServicesSync.instance.pull(biz);
    await expectLater(repo.reopenPaid((await repo.getOrder(o.id))!), throwsA(predicate((e) => '$e'.contains('todavía no llega a este equipo'))));
    final still = (await repo.getOrder(o.id))!;
    expect((still.status, still.saleIds.join()), (WorkOrder.delivered, 'venta-de-alla'));
  });

  test('a la nube sube el precio antes del descuento', () async {
    final o = await receive('AAA11A');
    await sent();
    await SalesRepository.instance.recordServiceSale(order: o, paymentMethod: 'EFECTIVO', discountAmount: 5000);
    await SupabaseService.instance.waitForPendingWrites();
    final rows = await (await AppDatabase.instance.database).query('pending_sync');
    final sale = [for (final r in rows) jsonDecode(r['payload'] as String) as Map].firstWhere((m) => m['service_id'] == wash.id);
    expect((sale['unit_price'], sale['total_amount'] ?? sale['total']), (20000, 15000));
  });

  final shot = GlobalKey();

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> waitFor(WidgetTester tester, Finder f, {int count = 1}) async {
    for (var i = 0; i < 20 && f.evaluate().length != count; i++) {
      await settle(tester);
    }
    expect(f, findsNWidgets(count));
  }

  Future<void> preview(WidgetTester tester, String name) async {
    final out = Platform.environment['PREVIEW_OUT'];
    if (out == null) return;
    await tester.runAsync(() async {
      final image = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  for (final width in [390.0, 1280.0]) {
    testWidgets('Hoy cambia solo, pregunta si ya terminó y Precios muestra el promedio (${width.toInt()})', (tester) async {
      late WorkOrder o;
      await tester.runAsync(() async {
        for (var i = 0; i < 5; i++) {
          final old = await receive('OLD1${i}A', ago: 3000);
          final at = now.subtract(const Duration(minutes: 2900));
          final started = await repo.startLine(old, 0, [carlos.id], board: await repo.loadBoard(biz), now: at);
          final ready = await repo.finishLine(started, 0, now: at.add(const Duration(minutes: 24)));
          await repo.updateOrder(ready.copyWith(status: WorkOrder.delivered), now: at);
        }
        o = await receive('MNB307', ago: 80);
        o = await repo.startLine(o, 0, [carlos.id], board: await repo.loadBoard(biz), now: now.subtract(const Duration(minutes: 65)));
        await receive('ESP22B');
        await sent();
      });
      tester.view.physicalSize = Size(width, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(RepaintBoundary(
        key: shot,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.build(Brightness.light),
          home: ServicesTab(business: business, userRole: 'OWNER'),
        ),
      ));
      await waitFor(tester, find.text('¿Ya terminaste MNB307?'));
      await tester.tap(find.text('ESP22B').first);
      await waitFor(tester, find.textContaining('Termina entre las'));
      await preview(tester, 'hoy_${width.toInt()}');

      // Otro equipo recibe uno: aparece sin tocar nada
      final other = WorkOrder(
          id: 'otro', businessId: biz, number: 'B1', plate: 'BBB22B', vehicleKind: 'MOTO', lines: [line()], createdAt: now, updatedAt: now);
      cloud['work_orders'] = [cloudRow(other)];
      await tester.runAsync(() => ServicesSync.instance.pull(biz));
      await waitFor(tester, find.text('BBB22B'));

      await tester.tap(find.text('Falta un poco'));
      await waitFor(tester, find.text('¿Ya terminaste MNB307?'), count: 0);
      expect((await tester.runAsync(() => repo.getOrder(o.id)))!.lines.first.isInProgress, isTrue);

      await tester.ensureVisible(find.text('Precios'));
      await settle(tester);
      await tester.tap(find.text('Precios'));
      await waitFor(tester, find.textContaining('en promedio moto 24 min'));
      await preview(tester, 'precios_${width.toInt()}');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    });
  }
}
