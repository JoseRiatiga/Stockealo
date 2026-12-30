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
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/dashboard/data/home_data.dart';
import 'package:stockealo/features/pro/data/pro_service.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/services/data/order_whatsapp.dart';
import 'package:stockealo/features/services/data/service_cloud.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/data/services_sync.dart';
import 'package:stockealo/features/services/models/phase_messages.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/services/presentation/widgets/messages_view.dart';
import 'package:stockealo/features/store/presentation/widgets/twice_sold.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;

/// 0.18.34: el enlace del cliente, el televisor y un solo cobro entre equipos
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  TestWidgetsFlutterBinding.ensureInitialized();
  BusinessClock.use('America/Bogota');
  const account = 'service-customers-test', biz = 'biz-1';
  const pro = ProStatus(active: true, kind: 'services', services: true);
  final now = appNow();
  final repo = ServicesRepository.instance;
  final sales = SalesRepository.instance;
  final business = Business(
      id: biz, userId: 'u1', name: 'Prueba Lavadero', servicesEnabled: true, serviceType: ServiceTemplate.lavadero.code, createdAt: now);
  late Directory dbDir;
  late StaffMember carlos;
  late ShopService wash;

  /// Lo que se le pidió a la nube, y lo que contesta
  late List<({String name, Map<String, dynamic> body})> asked;
  late Object? Function(String name, Map<String, dynamic> body) answer;

  Future<Database> db() => AppDatabase.instance.database;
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
    dbDir = await Directory.systemTemp.createTemp('stockealo_customers_');
    await databaseFactory.setDatabasesPath(dbDir.path);
    final font = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
    }
    await font.load();
  });

  setUp(() async {
    BusinessClock.use('America/Bogota');
    await close();
    await AppDatabase.instance.useAccount(account);
    await (await db()).insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await (await db()).insert('businesses', business.toMap());
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
    await repo.seedTemplate(biz, ServiceTemplate.lavadero);
    wash = (await repo.getServices(biz)).firstWhere((s) => s.name == 'Lavado sencillo');
    carlos = repo.newStaff(biz, 'Carlos Pérez');
    await repo.saveStaff(carlos);
    await repo.markArrived(biz, carlos.id);
    ProService.instance.status.value = pro;
    ServiceCloud.instance.resetForTest();
    asked = [];
    answer = (name, body) => null;
    ServicesSync.debugClient = SupabaseClient('https://nube.test', 'llave', httpClient: MockClient((r) async {
      final name = r.url.pathSegments.last;
      if (r.url.path.contains('/rpc/')) {
        final body = Map<String, dynamic>.from(jsonDecode(r.body) as Map);
        asked.add((name: name, body: body));
        final reply = answer(name, body);
        if (reply is http.Response) return http.Response(reply.body, reply.statusCode, request: r, headers: {'content-type': 'application/json'});
        return http.Response(jsonEncode(reply), 200, request: r, headers: {'content-type': 'application/json; charset=utf-8'});
      }
      return http.Response('[]', 200, request: r, headers: {'content-type': 'application/json; charset=utf-8'});
    }));
  });

  tearDown(() {
    ServicesSync.debugClient = null;
    AuthRepository.debugCurrentUser = null;
    ProService.instance.status.value = ProStatus.none;
  });
  tearDownAll(() async {
    await close();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  Future<WorkOrder> receive(String plate, {int ago = 10}) => repo.createOrder(
      businessId: biz,
      plate: plate,
      vehicleKind: 'MOTO',
      customerName: 'Marta Gómez',
      customerPhone: '3001112233',
      lines: [WorkOrderLine(serviceId: wash.id, name: wash.name, price: 20000, commissionPct: 40, staffIds: [carlos.id])],
      now: now.subtract(Duration(minutes: ago)));

  Future<void> charge(WorkOrder o, {double tip = 0, DateTime? at}) => sales.recordServiceSale(
      order: o, paymentMethod: 'EFECTIVO', customerName: null, discountAmount: 0, staffNames: {carlos.id: 'Carlos'}, tipAmount: tip, now: at ?? now);

  group('enlace del cliente', () {
    test('va al final de «Recibido», también en un mensaje cambiado, y solo en el lavadero con Pro Servicios', () async {
      final o = await receive('AAA11A');
      String? text(MessagePhase phase, Business b) => OrderWhatsApp.phaseText(phase, o, b, turn: 1, waitMinutes: 20);
      final link = 'https://stockealo.online/v/#${o.id}';
      expect(text(MessagePhase.received, business), endsWith('\n\nMira cómo va aquí:\n$link'));
      expect(text(MessagePhase.ready, business), isNot(contains('stockealo.online')));

      final messages = PhaseMessages.defaults(ServiceTemplate.lavadero)
          .copyWith(MessagePhase.received, const PhaseMessage(enabled: true, text: 'Ya llegó {placa}'));
      Business having(PhaseMessages m) => Business.fromMap({...business.toMap(), 'service_messages': m.encode()});
      expect(text(MessagePhase.received, having(messages)), 'Ya llegó AAA11A\n\nMira cómo va aquí:\n$link');
      expect(text(MessagePhase.received, having(messages.withLink(false))), 'Ya llegó AAA11A');
      expect(messages.withLink(false).copyWith(MessagePhase.ready, const PhaseMessage(enabled: false, text: 'x')).link, isFalse);

      expect(text(MessagePhase.received, Business.fromMap({...business.toMap(), 'service_type': 'BARBERIA'})), isNot(contains('stockealo.online')));
      ProService.instance.status.value = const ProStatus(active: true, kind: 'business');
      expect(text(MessagePhase.received, business), isNot(contains('stockealo.online')));
    });

    test('las horas son las de Hoy, sin nombres ni valores, y solo suben si cambian', () async {
      final first = await receive('AAA11A', ago: 20), second = await receive('BBB22B');
      await repo.startLine(first, 0, [carlos.id], board: await repo.loadBoard(biz), now: now);
      final board = await repo.loadBoard(biz);
      await ServiceCloud.instance.publishTimes(business, board, branchId: null, now: now);
      await ServiceCloud.instance.publishTimes(business, board, branchId: null, now: now);
      final sent = asked.where((a) => a.name == 'publish_service_times').toList();
      expect(sent, hasLength(1));
      final times = sent.single.body['p_times'] as Map<String, dynamic>;
      final range = board.finishRange((await repo.getOrder(first.id))!, now: now)!;
      expect(times[first.id], {'f': range.from.toIso8601String().substring(0, 19), 't': range.to.toIso8601String().substring(0, 19)});
      expect((times[second.id] as Map).keys, ['s', 'f', 't']);
      expect(jsonEncode(times), isNot(anyOf(contains('Marta'), contains('300111'), contains('20000'))));

      // Se demoró: ni una hora vencida ni una inventada
      final later = ServiceCloud.timesOf(board, now.add(const Duration(hours: 1)));
      expect(later[first.id], {'l': 1});
    });

    test('sin Pro Servicios no sube nada, y si falla se intenta otra vez', () async {
      await receive('AAA11A');
      final board = await repo.loadBoard(biz);
      ProService.instance.status.value = ProStatus.none;
      await ServiceCloud.instance.publishTimes(business, board, branchId: null, now: now);
      expect(asked, isEmpty);
      ProService.instance.status.value = pro;
      answer = (name, body) => http.Response('{"message":"x"}', 500);
      await ServiceCloud.instance.publishTimes(business, board, branchId: null, now: now);
      final tries = asked.length;
      expect(tries, greaterThan(0));
      answer = (name, body) => null;
      await ServiceCloud.instance.publishTimes(business, board, branchId: null, now: now);
      expect(asked.length, tries + 1);
    });
  });

  group('un solo cobro entre equipos', () {
    test('si otro equipo ya lo cobró o lo está cobrando, aquí no se cobra', () async {
      final o = await receive('AAA11A');
      answer = (name, _) => name == 'claim_service_charge' ? {'state': 'busy'} : null;
      await expectLater(charge(o), throwsA(predicate((e) => '$e'.contains('Otro equipo está cobrando'))));
      answer = (name, _) => name == 'claim_service_charge' ? {'state': 'charged', 'sales': ['otra']} : null;
      await expectLater(charge(o), throwsA(predicate((e) => '$e'.contains('ya se cobró en otro equipo'))));
      expect(await sales.serviceSalesOf(o.id), isEmpty);
      expect(await (await db()).query('commissions'), isEmpty);
      answer = (name, _) => name == 'claim_service_charge' ? {'state': 'ok'} : null;
      await charge(o);
      expect(await sales.serviceSalesOf(o.id), hasLength(1));
      expect((await repo.getOrder(o.id))!.isPaid, isTrue);
    });

    test('dos intentos a la vez aquí: el que falla no suelta el que sí cobró', () async {
      final o = await receive('AAA11A');
      answer = (name, body) => name == 'claim_service_charge' ? {'state': 'ok'} : null;
      final results = await Future.wait([
        for (var i = 0; i < 2; i++) charge(o).then((_) => true, onError: (_) => false),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(results.where((ok) => ok), hasLength(1));
      expect(await sales.serviceSalesOf(o.id), hasLength(1));
      expect(asked.where((a) => a.name == 'release_service_charge'), isEmpty);
    });

    test('sin internet se cobra igual, y lo anulado aquí se puede volver a cobrar', () async {
      final o = await receive('AAA11A');
      answer = (name, body) => http.Response('{"message":"sin nube"}', 503);
      await charge(o);
      final sold = (await sales.serviceSalesOf(o.id)).single.id;
      final open = await repo.reopenPaid((await repo.getOrder(o.id))!);
      // La nube todavía no sabe que se anuló
      answer = (name, _) => name == 'claim_service_charge' ? {'state': 'charged', 'sales': [sold]} : null;
      await charge(open);
      expect(await sales.serviceSalesOf(o.id), hasLength(1));
    });

    /// Como queda cuando dos equipos lo cobraron sin conexión y los dos subieron
    Future<WorkOrder> twice() async {
      final o = await receive('AAA11A');
      await charge(o, tip: 4000, at: now.subtract(const Duration(minutes: 5)));
      final base = await db();
      for (final s in await base.query('sales')) {
        await base.insert('sales', {...s, 'id': 'doble', 'invoice_number': '#INV-2', 'date': now.toIso8601String()});
      }
      for (final (i, c) in (await base.query('commissions')).indexed) {
        await base.insert('commissions', {...c, 'id': 'c$i', if (c['sale_id'] != null) 'sale_id': 'doble', 'date': now.toIso8601String()});
      }
      return (await repo.getOrder(o.id))!;
    }

    test('si quedó con dos cobros, Inicio avisa y al anular uno queda bien', () async {
      final o = await twice();
      final found = (await HomeRepository.instance.load(biz, now: now)).attention.where((a) => a.kind == AttentionKind.chargedTwice).single;
      expect((found.refId, found.name, found.amount), (o.id, 'AAA11A', 20000.0));
      await repo.reopenPaid(o);
      expect(await sales.serviceSalesOf(o.id), isEmpty, reason: '«Anular cobro» no deja vivo el segundo');
      expect(await (await db()).query('commissions'), isEmpty);
      expect(await sales.servicesChargedTwice(biz), isEmpty);
    });

    testWidgets('el panel muestra los dos y anula el que sobra con su propina', (tester) async {
      tester.view.physicalSize = const Size(1300, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late WorkOrder o;
      await tester.runAsync(() async => o = await twice());
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => TwiceSoldSheet.showCharges(context, businessId: biz, code: 'AAA11A', workOrderId: o.id),
              child: const Text('abrir'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('abrir'));
      await _settle(tester);
      expect(find.text('Dos cobros de AAA11A'), findsOneWidget);
      expect(find.text('Anular este cobro'), findsNWidgets(2));
      await tester.tap(find.text('Anular este cobro').last);
      await _settle(tester);
      await tester.tap(find.text('Cobro repetido'));
      await tester.pump();
      await tester.tap(find.text('Anular venta').last);
      await _settle(tester);
      late List<Map<String, Object?>> left;
      await tester.runAsync(() async {
        expect((await sales.serviceSalesOf(o.id)).single.id, isNot('doble'));
        left = await (await db()).query('commissions');
      });
      expect(left, hasLength(2), reason: 'la comisión y la propina del cobro que quedó');
      expect(left.every((c) => c['date'] != now.toIso8601String()), isTrue);
      expect(find.text('Dos cobros de AAA11A'), findsNothing);
    });
  });

  group('Mensajes', () {
    Future<void> open(WidgetTester tester, {double width = 1300}) async {
      tester.view.physicalSize = Size(width, 1500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(RepaintBoundary(
        key: const ValueKey('foto'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.build(Brightness.light),
          home: Scaffold(body: MessagesView(business: business, template: ServiceTemplate.lavadero)),
        ),
      ));
      await _settle(tester);
    }

    testWidgets('conectar un televisor con su código y desconectarlo', (tester) async {
      var screens = <Map<String, dynamic>>[];
      answer = (name, body) {
        switch (name) {
          case 'list_service_screens':
            return screens;
          case 'link_service_screen' when body['p_code'] != '482913':
            return http.Response('{"message":"code_not_found","code":"P0001"}', 400);
          case 'link_service_screen':
            screens = [{'id': 's1', 'branch_id': null, 'on': true}];
          case 'unlink_service_screen':
            screens = [];
        }
        return null;
      };
      await open(tester);
      await tester.tap(find.text('Conectar televisor'));
      await _settle(tester);
      expect(find.text('stockealo.online/tv'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '111111');
      await tester.pump();
      await tester.tap(find.text('Conectar'));
      await _settle(tester);
      expect(find.text('Ese código no es o ya cambió. Mira el que muestra el televisor.'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '482913');
      await tester.pump();
      await _photo(tester, 'conectar');
      await tester.tap(find.text('Conectar'));
      await _settle(tester);
      expect(find.text('Televisor 1 · encendido'), findsOneWidget);
      await _photo(tester, 'mensajes');
      await tester.tap(find.text('Desconectar'));
      await _settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Desconectar'));
      await _settle(tester);
      expect(find.text('Televisor 1 · encendido'), findsNothing);
    });

    testWidgets('el enlace se apaga y queda guardado; en celular cabe', (tester) async {
      answer = (name, _) => name == 'list_service_screens' ? [] : null;
      await open(tester, width: 390);
      expect(find.textContaining('Mira cómo va aquí'), findsOneWidget);
      await _photo(tester, 'mensajes-celular');
      await tester.tap(find.byType(SwitchListTile));
      await _settle(tester);
      expect(find.textContaining('Mira cómo va aquí'), findsNothing);
      late String saved;
      await tester.runAsync(() async => saved = (await (await db()).query('businesses')).single['service_messages'] as String);
      expect(PhaseMessages.of(saved, ServiceTemplate.lavadero).link, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('sin Pro Servicios no se ofrecen', (tester) async {
      ProService.instance.status.value = ProStatus.none;
      await open(tester);
      expect(find.text('Televisor del local'), findsNothing);
      expect(find.byType(SwitchListTile), findsNothing);
    });
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump(const Duration(milliseconds: 80));
  }
}

/// Con PREVIEW_OUT guarda una foto de la pantalla
Future<void> _photo(WidgetTester tester, String name) async {
  final out = Platform.environment['PREVIEW_OUT'];
  if (out == null) return;
  await tester.runAsync(() async {
    final image = await (tester.renderObject(find.byKey(const ValueKey('foto'))) as RenderRepaintBoundary).toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File(p.join(out, '$name.png')).writeAsBytes(bytes!.buffer.asUint8List());
  });
}
