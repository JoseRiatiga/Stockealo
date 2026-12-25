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
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/core/utils/clock_text.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/business_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/sales/models/sale.dart';
import 'package:stockealo/features/sales/presentation/screens/sales_history_screen.dart';
import 'package:stockealo/features/sales/presentation/widgets/sale_card.dart';

/// 0.18.26, Fase 4: Ventas se lee por días, de la más nueva a la más vieja
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'sales-days-test';
  const businessId = 'biz-days';
  final appDb = AppDatabase.instance;
  final business = Business(id: businessId, userId: 'u1', name: 'Prueba Ropa', createdAt: DateTime(2026, 11));
  final shot = GlobalKey();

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
    dbDir = await Directory.systemTemp.createTemp('stockealo_days_');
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
    BusinessRepository.instance.activeBusinessNotifier.value = business;
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: DateTime(2026, 11));
  });

  tearDown(() {
    AuthRepository.debugCurrentUser = null;
    BusinessRepository.instance.activeBusinessNotifier.value = null;
  });

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  final now = appNow();
  DateTime day(int back, int hour, int minute) => DateTime(now.year, now.month, now.day - back, hour, minute);

  Future<void> insert(String id, DateTime at, {String name = 'Camiseta básica', double total = 35000, int qty = 1, String method = 'EFECTIVO', String? customer, String? returnOf}) async {
    await (await appDb.database).insert('sales', {
      'id': id, 'business_id': businessId, 'product_name': name, 'quantity': qty, 'date': at.toIso8601String(), 'total': total,
      'total_cost': 0, 'net_profit': total, 'payment_method': method, 'invoice_number': 'V-$id', 'customer_name': customer,
      'return_of': returnOf, 'created_at': at.toIso8601String(), 'is_synced': 0,
    });
  }

  Future<void> seed() async {
    await insert('a', day(0, 0, 2));
    await insert('b', day(0, 0, 1), name: 'Jean clásico azul oscuro', total: 95000, method: 'FIADO', customer: 'Ana Prueba');
    await insert('r', day(1, 16, 30), total: -35000, qty: -1, returnOf: 'c');
    await insert('c', day(1, 14, 10));
    await insert('d', day(2, 9, 0), name: 'Gorra', total: 25000);
  }

  Future<void> open(WidgetTester tester, {double width = 1200, double scale = 1}) async {
    tester.view.physicalSize = Size(width, 1500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RepaintBoundary(
      key: shot,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.build(Brightness.light),
        builder: (context, child) =>
            MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
        home: const SalesHistoryScreen(businessId: businessId, userRole: 'OWNER'),
      ),
    ));
    for (var i = 0; i < 40 && find.byType(SaleCard).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> snapshot(WidgetTester tester, String name) async {
    final out = Platform.environment['PREVIEW_OUT'];
    if (out == null) return;
    await tester.runAsync(() async {
      final image = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  testWidgets('en el computador: títulos de día, una venta por fila y la hora primero', (tester) async {
    await tester.runAsync(seed);
    await open(tester);
    await snapshot(tester, 'ventas_1200');
    expect(tester.takeException(), isNull);
    final headings = [for (final t in tester.widgetList<SaleDaySection>(find.byType(SaleDaySection))) dayTitle(t.day, now: now)];
    expect(headings, ['Hoy', 'Ayer', dayText(day(2, 9, 0), now: now)]);
    // Todas en la misma columna, de arriba abajo
    final cards = [for (final e in find.byType(SaleCard).evaluate()) tester.getTopLeft(find.byWidget(e.widget))];
    expect(cards.map((o) => o.dx).toSet(), hasLength(1));
    expect(cards.map((o) => o.dy).toSet(), hasLength(5));
    final at = tester.getTopLeft(find.text(clockText(day(1, 14, 10)))).dx;
    expect(at, lessThan(tester.getTopLeft(find.text('Gorra')).dx));
    expect(find.text('Fiado'), findsWidgets);
    expect(find.textContaining('de la venta de las 2:10'), findsOneWidget);
  });

  testWidgets('en el celular: los días y de qué venta es la devolución, sin repetir el día en la fila', (tester) async {
    await tester.runAsync(seed);
    await open(tester, width: 390);
    await snapshot(tester, 'ventas_390');
    expect(tester.takeException(), isNull);
    expect(find.byType(SaleDaySection), findsNWidgets(3));
    expect(find.textContaining('de la venta de las 2:10'), findsOneWidget);
    expect(find.textContaining('hoy 12:'), findsNothing);
  });

  for (final width in [360.0, 1200.0]) {
    testWidgets('letra «Muy grande» en ${width.toInt()}: nada se sale', (tester) async {
      await tester.runAsync(seed);
      await open(tester, width: width, scale: 1.3);
      await snapshot(tester, 'ventas_${width.toInt()}_grande');
      expect(tester.takeException(), isNull);
      expect(find.byType(SaleCard), findsNWidgets(5));
    });
  }

  for (final (width, scale) in [(1000.0, 1.0), (1000.0, 1.3), (358.0, 1.0), (328.0, 1.3)]) {
    testWidgets('filas cargadas (varios productos, anulada, por entregar, sin subir) en ${width.toInt()} con letra $scale', (tester) async {
      Sale line(String id, {bool voided = false, bool pending = false, double total = 1250000}) => Sale(
            id: id, productId: 'p', productName: 'Chaqueta impermeable con capota para niño', quantity: 2, unitPrice: total / 2, unitCost: 1,
            totalAmount: total, netProfit: 0, paymentMethod: 'TRANSFERENCIA', date: day(0, 12, 45), invoiceNumber: '#A', customerName: 'Ana Prueba',
            deliveryStatus: pending ? Sale.toDeliver : null, voidedAt: voided ? day(0, 13, 0) : null,
          );
      SaleCard card(Sale s) => SaleCard(sale: s, showProfit: true, pendingUpload: true);
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(RepaintBoundary(
        key: shot,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.build(Brightness.light),
          builder: (context, child) =>
              MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: SaleDaySection(day: day(0, 12, 45), rows: [
                  SaleGroupCard(
                    lines: [line('a', pending: true), line('b', total: 98765432)],
                    showProfit: true,
                    lineCard: card,
                    pendingUpload: true,
                  ),
                  SaleGroupCard(lines: [line('c', voided: true), line('d', voided: true)], showProfit: true, lineCard: card, pendingUpload: true),
                  card(line('e', pending: true)),
                ]),
              ),
            ),
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 100));
      await snapshot(tester, 'ventas_cargadas_${width.toInt()}_$scale');
      expect(tester.takeException(), isNull);
      expect(find.text('Anulada'), findsOneWidget);
      expect(find.text('Por entregar'), findsNWidgets(2));
      expect(find.text('Pendiente de subir'), findsNWidgets(3));
    });
  }

  testWidgets('con el equipo en otra zona, «Hoy» es el día del negocio', (tester) async {
    // Una zona donde ahora mismo es otro día que en el equipo
    final device = DateTime.now();
    final zone = ['Pacific/Kiritimati', 'Pacific/Pago_Pago'].firstWhere((z) {
      final there = BusinessClock.wallAt(device, BusinessClock.locationOf(z)!);
      return there.day != device.day;
    });
    BusinessClock.use(zone);
    addTearDown(() => BusinessClock.use(null));
    final there = appNow();
    await tester.runAsync(() => insert('z', DateTime(there.year, there.month, there.day, there.hour, there.minute)));
    await open(tester);
    expect(find.descendant(of: find.byType(SaleDaySection), matching: find.text('Hoy')), findsOneWidget);
    await tester.tap(find.text('Todas las fechas'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Hoy'));
    await tester.pumpAndSettle();
    expect(find.byType(SaleCard), findsOneWidget, reason: 'el filtro «Hoy» también usa la hora del negocio');
  });

  test('la devolución dice la hora, y el día si fue otro; sin la venta original no dice nada', () {
    Sale at(DateTime d) => Sale(
          id: 'x', productId: 'p', productName: 'Camiseta', quantity: 1, unitPrice: 1, unitCost: 1, totalAmount: 1, netProfit: 0,
          paymentMethod: 'EFECTIVO', date: d,
        );
    final today = DateTime(2026, 12, 24, 18);
    String text(DateTime back, DateTime origin) => returnOriginText(at(back), at(origin), now: today).replaceAll(RegExp('[\u00a0\u202f]'), ' ');
    expect(text(DateTime(2026, 12, 23, 16), DateTime(2026, 12, 23, 14, 10)), 'de la venta de las 2:10 p. m.');
    expect(text(DateTime(2026, 12, 23, 16), DateTime(2026, 12, 23, 13, 5)), 'de la venta de la 1:05 p. m.');
    expect(text(DateTime(2026, 12, 24, 9), DateTime(2026, 12, 23, 14, 10)), 'de la venta de ayer, 2:10 p. m.');
    expect(text(DateTime(2026, 12, 24, 9), DateTime(2026, 12, 10, 14, 10)), 'de la venta del 10 dic, 2:10 p. m.');
  });

  test('dayTitle: hoy, ayer, el día, y el año si es otro', () {
    final today = DateTime(2026, 1, 1, 0, 5);
    expect(dayTitle(DateTime(2026, 1, 1), now: today), 'Hoy');
    expect(dayTitle(DateTime(2025, 12, 31, 23, 59), now: today), 'Ayer');
    expect(dayTitle(DateTime(2025, 12, 22), now: today), '22 dic 2025');
    expect(dayTitle(DateTime(2026, 12, 22), now: DateTime(2026, 12, 24)), '22 dic');
  });
}
