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
import 'package:stockealo/features/home/navigation/app_pane.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/services/presentation/screens/services_tab.dart';

/// 0.18.31: Hoy con lista y detalle, Recibir con placa exacta y Cobrar con vuelto y tope
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  TestWidgetsFlutterBinding.ensureInitialized();
  const account = 'services-today-test';
  const biz = 'biz-1';
  final now = appNow();
  final repo = ServicesRepository.instance;
  final business = Business(
      id: biz, userId: 'u1', name: 'Prueba Lavadero', servicesEnabled: true, serviceType: ServiceTemplate.lavadero.code, createdAt: now);
  late Directory dbDir;
  late StaffMember carlos, luis;
  late Map<String, ShopService> services;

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
    dbDir = await Directory.systemTemp.createTemp('stockealo_today_');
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
    await SalesRepository.instance.recordServiceSale(order: o, paymentMethod: 'EFECTIVO');
    return o;
  }

  setUp(() async {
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

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Espera algo que sale después de guardar: con el equipo ocupado tarda más
  Future<void> waitFor(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 20 && f.evaluate().isEmpty; i++) {
      await settle(tester);
    }
    expect(f, findsOneWidget);
  }

  Future<void> open(WidgetTester tester, double width, {Brightness brightness = Brightness.light, double height = 1100, bool pane = false}) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RepaintBoundary(
      key: shot,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.build(brightness),
        home: pane
            ? Scaffold(body: AppPaneHost(home: ServicesTab(business: business, userRole: 'OWNER')))
            : ServicesTab(business: business, userRole: 'OWNER'),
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

  Finder field(String label) => find.widgetWithText(TextField, label);
  String textOf(WidgetTester tester, String label) => tester.widget<TextField>(field(label)).controller!.text;
  final plate = find.byKey(const ValueKey('receive-plate'));

  Future<void> type(WidgetTester tester, Finder f, String text) async {
    await tester.enterText(f, text);
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);
  }

  test('lo que puede empezar ya: una cosa por persona libre, en orden de llegada', () async {
    final first = await receive('AAA11A', ['Lavado sencillo'], ago: 30);
    final second = await receive('BBB22B', ['Lavado sencillo'], ago: 20);
    await receive('CCC33C', ['Lavado sencillo'], ago: 10);
    final board = await repo.loadBoard(biz);
    expect([for (final s in board.nextStarts) s.ref.order.id], [first.id, second.id]);
    expect({for (final s in board.nextStarts) s.staff.id}, {carlos.id, luis.id});
    expect(board.nextTurn, 4);
    expect(board.waitForNext(), greaterThan(0));
  });

  for (final (width, brightness) in [(390.0, Brightness.light), (390.0, Brightness.dark), (1240.0, Brightness.light), (1240.0, Brightness.dark)]) {
    testWidgets('Hoy: tres grupos y el detalle (${width.toInt()}, ${brightness.name})', (tester) async {
      await tester.runAsync(() async {
        await finish(await receive('HTR914', ['Lavado completo'], who: 'Señor Pérez', ago: 60));
        var o = await receive('MNB307', ['Lavado completo', 'Lavado sencillo'], kind: 'CARRO', who: 'Marta', ago: 40);
        o = await repo.startLine(o, 0, [carlos.id], board: await repo.loadBoard(biz));
        await receive('FGT26E', ['Lavado completo'], who: 'Yuli', ago: 20);
        await receive('VBN71G', ['Lavado sencillo'], ago: 5);
      });
      await open(tester, width, brightness: brightness);
      expect(find.text('Listos para cobrar'), findsOneWidget);
      expect(find.text('Lavando'), findsOneWidget);
      expect(find.text('En espera'), findsOneWidget);
      expect(find.text('Sin nombre'), findsOneWidget);
      await tester.tap(find.text('Marta'));
      await settle(tester);
      expect(find.text('Terminar'), findsOneWidget);
      expect(find.text('0 de 2 servicios listos'), findsOneWidget);
      expect(find.text('Lavado completo y lavado sencillo'), findsOneWidget);
      expect(find.text('Empezar con Luis'), findsOneWidget, reason: 'Carlos ya está lavando; Luis está libre');
      expect(find.textContaining('Queda listo'), findsNothing, reason: 'la hora de terminar no se promete');
      await preview(tester, 'hoy_${width.toInt()}_${brightness.name}');
      // Todo lo que se podía hacer antes sigue ahí
      expect(find.text('Cambiar servicios'), findsOneWidget);
      expect(find.text('WhatsApp'), findsOneWidget);
      await tester.tap(find.byTooltip('Más opciones'));
      await settle(tester);
      expect(find.text('Retroceder un servicio'), findsOneWidget);
      expect(find.text('Cancelar MNB307'), findsOneWidget);
      await tester.tapAt(const Offset(2, 2));
      await settle(tester);
      await done(tester);
    });

    testWidgets('Recibir: solo la placa completa trae los datos (${width.toInt()}, ${brightness.name})', (tester) async {
      await tester.runAsync(() async {
        await deliver(await receive('JKL23H', ['Lavado completo', 'Lavado de casco'], who: 'Diego Ruiz', phone: '3005550142', ago: 90));
      });
      await open(tester, width, brightness: brightness);
      await tester.tap(find.text('+ Recibir vehículo'));
      await settle(tester);
      await type(tester, plate, 'jkl23');
      expect(textOf(tester, 'Nombre (opcional)'), isEmpty, reason: 'JKL23 no es JKL23H');
      await type(tester, plate, 'jkl23h');
      expect(textOf(tester, 'Nombre (opcional)'), 'Diego Ruiz');
      expect(textOf(tester, 'WhatsApp (opcional)'), '3005550142');
      expect(find.text('Diego ya vino una vez'), findsOneWidget);
      await tester.tap(find.text('Lo mismo'));
      await settle(tester);
      expect(find.text('\$20.000'), findsOneWidget, reason: 'completo 15.000 y casco 5.000');
      expect(find.text('Turno 1, puede empezar ya'), findsOneWidget);
      await preview(tester, 'recibir_${width.toInt()}_${brightness.name}');
      // La persona corrige el nombre: eso se respeta; lo demás era de la otra placa
      await tester.enterText(field('Nombre (opcional)'), 'Pedro');
      await type(tester, plate, 'JKL23X');
      expect(textOf(tester, 'Nombre (opcional)'), 'Pedro');
      expect(textOf(tester, 'WhatsApp (opcional)'), isEmpty);
      expect(find.text('Diego ya vino una vez'), findsNothing);
      expect(find.text('Elige el tipo de vehículo para ver los servicios y sus precios.'), findsOneWidget);
      await done(tester);
    });

    testWidgets('Cobrar: vuelto, y si falta plata no cobra (${width.toInt()}, ${brightness.name})', (tester) async {
      await tester.runAsync(() async => finish(await receive('HTR914', ['Lavado completo'], who: 'Señor Pérez')));
      await open(tester, width, brightness: brightness);
      await tester.tap(find.text('Señor Pérez').first);
      await settle(tester);
      if (width < 860) {
        await tester.tap(find.text('Cobrar \$15.000'));
        await settle(tester);
      }
      await tester.tap(find.text('\$20.000'));
      await settle(tester);
      expect(find.text('\$5.000'), findsOneWidget, reason: 'el vuelto');
      await preview(tester, 'cobrar_${width.toInt()}_${brightness.name}');
      await tester.enterText(field('Otro valor'), '10000');
      await settle(tester);
      expect(find.text('Faltan \$5.000'), findsOneWidget);
      await tester.tap(find.text('Cobrar \$15.000'));
      await settle(tester);
      expect(await tester.runAsync(() => SalesRepository.instance.getSales(businessId: biz)), isEmpty);
      await tester.pump(const Duration(seconds: 6));
      await tester.tap(find.text('Exacto'));
      await settle(tester);
      await tester.tap(find.text('Cobrar \$15.000'));
      await settle(tester);
      expect(await tester.runAsync(() => SalesRepository.instance.getSales(businessId: biz)), hasLength(1));
      // El recibo sale después de guardar todo: con el equipo ocupado tarda más
      await waitFor(tester, find.text('Servicio cobrado'));
      await done(tester);
    });
  }

  for (final width in [390.0, 1240.0]) {
    testWidgets('placa repetida: avisa, lleva al trabajo y no bloquea (${width.toInt()})', (tester) async {
      await tester.runAsync(() => receive('MNB307', ['Lavado completo'], who: 'Marta'));
      await open(tester, width);
      await tester.tap(find.text('+ Recibir vehículo'));
      await settle(tester);
      // Toca «Recibir» sin esperar a que la app mire la placa: el primer toque avisa
      await tester.enterText(plate, 'MNB307');
      await tester.tap(find.text('Moto'));
      await tester.pump();
      await tester.tap(find.text('Lavado sencillo').last);
      await tester.pump();
      await tester.tap(find.text('Recibir'));
      await settle(tester);
      expect(find.text('Esta placa ya está en Hoy'), findsOneWidget);
      expect((await tester.runAsync(() => repo.getBoard(biz)))!, hasLength(1));
      await tester.pump(const Duration(seconds: 6));
      await tester.tap(find.text('Ver ese trabajo'));
      await settle(tester);
      expect(find.text('Recibir'), findsNothing);
      expect(find.textContaining('Turno 1'), findsOneWidget, reason: 'quedó abierto ese trabajo');

      await tester.tap(find.text('+ Recibir vehículo'));
      await settle(tester);
      await type(tester, plate, 'MNB307');
      await tester.tap(find.text('Lavado sencillo').last);
      await tester.pump();
      await tester.tap(find.text('Recibir'));
      await settle(tester);
      expect((await tester.runAsync(() => repo.getBoard(biz)))!, hasLength(2), reason: 'avisa pero deja');
      await done(tester);
    });
  }

  // Dentro de la app las pantallas se abren en el panel del contenido, no en la raíz
  for (final width in [390.0, 800.0]) {
    testWidgets('en el panel de la app: recibir, ver el repetido y cobrar (${width.toInt()})', (tester) async {
      await tester.runAsync(() async => finish(await receive('HTR914', ['Lavado completo'], who: 'Señor Pérez')));
      await open(tester, width, pane: true);
      await tester.tap(find.text('+ Recibir vehículo'));
      await settle(tester);
      expect(AppPane.isOpen, isTrue);
      await type(tester, plate, 'HTR914');
      await tester.tap(find.text('Ver ese trabajo'));
      await settle(tester);
      expect(AppPane.isOpen, isFalse);
      await tester.tap(find.text('Cobrar \$15.000'));
      await settle(tester);
      expect(AppPane.isOpen, isTrue);
      await tester.tap(find.text('Cobrar \$15.000').last);
      await settle(tester);
      await waitFor(tester, find.text('Servicio cobrado'));
      expect(AppPane.isOpen, isFalse);
      await done(tester);
    });
  }

  testWidgets('con algo escrito en Recibir, tocar otro trabajo pregunta antes', (tester) async {
    await tester.runAsync(() => receive('MNB307', ['Lavado completo'], who: 'Marta'));
    await open(tester, 1240);
    await tester.tap(find.text('+ Recibir vehículo'));
    await settle(tester);
    await type(tester, plate, 'ZZZ99Z');
    await tester.tap(find.text('Marta'));
    await settle(tester);
    expect(find.text('¿Dejar de recibir?'), findsOneWidget);
    await tester.tap(find.text('Sí, dejarlo'));
    await settle(tester);
    expect(find.text('Recibir'), findsNothing);
    await done(tester);
  });

  testWidgets('al cambiar de sede con Recibir abierto, vuelve el botón principal', (tester) async {
    final branches = BranchRepository.instance;
    await tester.runAsync(() async {
      await (await AppDatabase.instance.database).insert('branches',
          {'id': 'br-norte', 'business_id': biz, 'name': 'Norte', 'status': 'ACTIVE', 'usable': 1, 'created_at': now.toIso8601String()});
      await branches.use(biz, role: 'OWNER');
    });
    addTearDown(() async => tester.runAsync(() async {
          await branches.choose(null);
          await (await AppDatabase.instance.database).delete('branches');
          await branches.use(biz, role: 'OWNER');
        }));
    await open(tester, 1240);
    await tester.tap(find.text('+ Recibir vehículo'));
    await settle(tester);
    expect(find.text('+ Recibir vehículo'), findsNothing);
    await tester.runAsync(() => branches.choose('br-norte'));
    await settle(tester);
    expect(find.text('Recibir'), findsNothing);
    expect(find.text('+ Recibir vehículo'), findsOneWidget);
    await done(tester);
  });

  testWidgets('Cobrar: el descuento respeta el tope del rol, como en Vender', (tester) async {
    await tester.runAsync(() async => finish(await receive('HTR914', ['Lavado completo'], who: 'Señor Pérez')));
    await open(tester, 1240);
    await tester.tap(find.text('Señor Pérez').first);
    await settle(tester);
    Permissions.applyBusiness(limits: {Permissions.cashier: {RoleLimit.discountPct: 10}});
    Permissions.current = Permissions.cashier;
    addTearDown(Permissions.applyBusiness);
    await tester.tap(find.text('Descuento'));
    await tester.pump();
    await tester.enterText(field('Descuento'), '3000');
    await tester.pump();
    await tester.tap(find.text('Cobrar \$12.000'));
    await settle(tester);
    expect(find.text('Necesitas autorización'), findsOneWidget);
    expect(find.textContaining('El descuento es de 20 % y tu límite es 10 %.'), findsOneWidget);
    expect(await tester.runAsync(() => SalesRepository.instance.getSales(businessId: biz)), isEmpty);
    await done(tester);
  });

  for (final width in [390.0, 1240.0]) {
    testWidgets('menú del trabajo: corregir datos, a la espera y cancelar con motivo (${width.toInt()})', (tester) async {
      late WorkOrder o;
      await tester.runAsync(() async => o = await finish(await receive('HTR914', ['Lavado completo'], who: 'Pérez')));
      Future<WorkOrder> saved() async => (await tester.runAsync(() => repo.getOrder(o.id)))!;
      Future<void> menu(String option) async {
        await tester.tap(find.byTooltip('Más opciones'));
        await settle(tester);
        await tester.tap(find.text(option));
        await settle(tester);
      }

      await open(tester, width);
      // En el computador ya sale elegido, y tocarlo abre Cobrar
      if (width < 860) await tester.tap(find.text('Pérez').first);
      await settle(tester);
      await menu('Corregir datos');
      await tester.tap(find.text('Carro').last);
      await tester.pump();
      expect(find.byKey(const ValueKey('correct-price')), findsOneWidget);
      await preview(tester, 'corregir_${width.toInt()}');
      await type(tester, find.byKey(const ValueKey('correct-plate')), 'HTR915');
      await tester.ensureVisible(find.text('Guardar'));
      await tester.tap(find.text('Guardar'));
      for (var i = 0; i < 20 && (await saved()).plate != 'HTR915'; i++) {
        await settle(tester);
      }
      expect((await saved()).vehicleKind, 'CARRO');
      await tester.pump(const Duration(seconds: 10)); // se va el aviso
      await settle(tester);

      // Ya está hecho: pide el motivo
      await menu('Cancelar HTR915');
      await preview(tester, 'cancelar_${width.toInt()}');
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Cancelar trabajo')).onPressed, isNull);
      await tester.tap(find.text('Volver').last);
      await settle(tester);

      await menu('Retroceder un servicio');
      await tester.tap(find.text('A la espera'));
      await tester.pump();
      await preview(tester, 'retroceder_${width.toInt()}');
      await tester.enterText(find.byType(TextField).last, 'Quedó sucio');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Retroceder'));
      for (var i = 0; i < 20 && (await saved()).status != WorkOrder.waiting; i++) {
        await settle(tester);
      }
      expect((await saved()).lines.single.isPending, isTrue);
      await done(tester);
    });
  }
}
