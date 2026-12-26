import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/permissions/permissions.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/services/web_update_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/business_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/business/presentation/screens/modules_screen.dart';
import 'package:stockealo/features/cash/data/cash_days.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/cash/data/cash_week.dart';
import 'package:stockealo/features/cash/data/cash_week_pdf.dart';
import 'package:stockealo/features/cash/models/cash_session.dart';
import 'package:stockealo/features/cash/presentation/screens/cash_week_screen.dart';
import 'package:stockealo/features/cash/presentation/widgets/open_cash.dart';
import 'package:stockealo/features/dashboard/data/home_data.dart';
import 'package:stockealo/features/home/presentation/screens/main_navigation_screen.dart';
import 'package:stockealo/features/products/data/product_repository.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/sales/data/sell_cart.dart';
import 'package:stockealo/features/sales/presentation/screens/sell_screen.dart';

/// 0.18.28: la caja diaria se cierra cada día, la semanal es de Pro y su resumen
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'release-0-18-28-test';
  const biz = 'biz-28';
  final appDb = AppDatabase.instance;
  final cash = CashRegisterRepository.instance;
  final business = Business(id: biz, userId: 'u1', name: 'Prueba', cashRegisterEnabled: true, createdAt: DateTime(2026, 11, 1));

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_0_18_28_');
    await databaseFactory.setDatabasesPath(dbDir.path);
  });

  setUp(() async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    await appDb.useAccount(account);
    final db = await appDb.database;
    await db.insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await db.insert('businesses', business.toMap());
    BusinessRepository.instance.activeBusinessNotifier.value = business;
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: DateTime(2026, 11, 1));
  });

  tearDown(() {
    AuthRepository.debugCurrentUser = null;
    BusinessRepository.instance.activeBusinessNotifier.value = null;
    Permissions.current = Permissions.owner;
  });

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  Future<void> weekly() async => (await appDb.database).update('businesses', {'cash_close_days': 7}, where: 'id = ?', whereArgs: [biz]);
  Future<void> pro({required bool active, DateTime? ends, DateTime? ended}) => appDb.setSetting(
      'pro_last_$biz', jsonEncode({'active': active, 'kind': 'business', 'ends_at': ends?.toIso8601String(), 'ended_at': ended?.toIso8601String()}));
  CashSession at(DateTime opened, {String by = 'Ana'}) =>
      CashSession(id: 's', businessId: biz, openedBy: by, openedAt: opened, openingAmount: 0);

  Future<void> waitFor(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> drain(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  group('cada cuántos días se cierra', () {
    final now = DateTime(2026, 12, 26, 10);
    final monday = at(DateTime(2026, 12, 21, 8));

    test('la diaria es de 1 día, tenga o no Pro', () async {
      await pro(active: true);
      expect(await CashDays.of(biz, session: monday, now: now), 1);
    });

    test('la semanal vale con Pro vigente; sin Pro es diaria', () async {
      await weekly();
      await pro(active: true, ends: DateTime(2027, 1, 10));
      expect(await CashDays.of(biz, now: now), 7);
      await pro(active: false);
      expect(await CashDays.of(biz, session: monday, now: now), 1);
    });

    test('se vence el Pro con la caja abierta: termina su semana y la siguiente es diaria', () async {
      await weekly();
      final ended = DateTime(2026, 12, 25, 18, 43);
      // Con conexión (ya se supo) y sin ella (lo guardado se venció solo)
      for (final known in [() => pro(active: false, ended: ended), () => pro(active: true, ends: ended)]) {
        await known();
        expect(await CashDays.of(biz, session: monday, now: now), 7);
        expect(await CashDays.finishingSince(biz, monday, now: now), ended);
        expect(await CashDays.of(biz, session: at(DateTime(2026, 12, 26, 9)), now: now), 1);
        expect(await CashDays.of(biz, now: now), 1);
      }
      // Al renovar vuelve sola
      await pro(active: true, ends: DateTime(2027, 1, 26));
      expect(await CashDays.of(biz, now: now), 7);
      expect(await CashDays.finishingSince(biz, monday, now: now), isNull);
    });

    test('sin internet y sin saber si tiene Pro se respeta lo elegido', () async {
      await weekly();
      expect(await CashDays.of(biz, session: monday, now: now), 7);
    });
  });

  test('qué falta para cobrar: nada, abrir la caja o cerrar la de antes', () {
    CashGateState gate(CashSession? open, int days, DateTime now, {bool uses = true}) =>
        cashGateFor(usesCash: uses, open: open, closeDays: days, now: now);
    final s = at(DateTime(2026, 12, 21, 8));
    expect(gate(null, 1, DateTime(2026, 12, 21, 9), uses: false), CashGateState.ok);
    expect(gate(null, 1, DateTime(2026, 12, 21, 9)), CashGateState.closed);
    expect(gate(s, 1, DateTime(2026, 12, 22, 4, 59)), CashGateState.ok);
    expect(gate(s, 1, DateTime(2026, 12, 22, 5)), CashGateState.overdue);
    expect(gate(s, 7, DateTime(2026, 12, 27, 20)), CashGateState.ok);
    expect(gate(s, 7, DateTime(2026, 12, 28, 8)), CashGateState.overdue);
  });

  test('quién la cierra: la vencida de otro, con el permiso de su propia caja y a ciegas', () {
    final s = at(DateTime(2026, 12, 21), by: 'Rosa');
    final other = cashCloseRule(s, 'Ana', overdue: true, seesExpected: true, closesOthers: false);
    expect((other.perm, other.blind), (Perm.cashOwn, true));
    final today = cashCloseRule(s, 'Ana', overdue: false, seesExpected: true, closesOthers: false);
    expect(today.perm, Perm.cashOthers, reason: 'si no está vencida sigue igual');
    final owner = cashCloseRule(s, 'Ana', overdue: true, seesExpected: true, closesOthers: true);
    expect((owner.perm, owner.blind), (Perm.cashOthers, false));
    final mine = cashCloseRule(s, 'rosa', overdue: true, seesExpected: true, closesOthers: false);
    expect((mine.perm, mine.blind), (Perm.cashOwn, false));
  });

  test('dice «de ayer» solo si es de ayer', () {
    final now = DateTime(2026, 12, 26, 9);
    expect(overdueName(DateTime(2026, 12, 25, 8), now), 'de ayer');
    expect(overdueName(DateTime(2026, 12, 21, 8), now), 'del 21 dic');
    expect(overdueName(DateTime(2026, 12, 26, 2), now), 'de anoche');
    expect(overdueWhen(DateTime(2026, 12, 25, 13, 5), now), startsWith('ayer a la 1:05'));
  });

  test('Inicio: con la semanal no dice «quedó abierta» a los dos días', () async {
    await weekly();
    await pro(active: true);
    final now = appNow();
    await cash.openSession(businessId: biz, openingAmount: 0, openedBy: 'Ana', now: now.subtract(const Duration(days: 3)));
    Future<int> warnings() async =>
        (await HomeRepository.instance.load(biz)).attention.where((a) => a.kind == AttentionKind.cashLeftOpen).length;
    expect(await warnings(), 0);
    await (await appDb.database).update('businesses', {'cash_close_days': 1});
    expect(await warnings(), 1);
  });

  group('al cobrar con la caja de antes', () {
    bool? result;
    Widget app() => MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async =>
                    result = await CashGate.ensureOpen(context, business: business, userName: 'Ana', pending: 100000),
                child: const Text('Cobrar'),
              ),
            ),
          ),
        );

    void phone(WidgetTester tester) {
      result = null;
      tester.view.physicalSize = const Size(360, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('se cuenta, se cierra, se abre la de hoy y vuelve a la cuenta sin cobrar sola', (tester) async {
      phone(tester);
      await tester.runAsync(
          () => cash.openSession(businessId: biz, openingAmount: 50000, openedBy: 'Ana', now: appNow().subtract(const Duration(days: 4))));
      await tester.pumpWidget(app());
      await tester.tap(find.text('Cobrar'));
      await waitFor(tester, find.text('Contar y cerrar'));
      expect(find.textContaining('Cierra la caja del '), findsOneWidget);
      expect(find.textContaining('queda guardada mientras cierras'), findsOneWidget);
      expect(find.text('Debería haber'), findsOneWidget);

      await tester.tap(find.text('Contar y cerrar'));
      await waitFor(tester, find.text('Cerrar y abrir la de hoy'));
      await tester.enterText(find.byType(TextField).first, '50000');
      await tester.pump();
      expect(find.text('La caja está justa'), findsOneWidget);
      await tester.ensureVisible(find.text('Cerrar y abrir la de hoy'));
      await tester.tap(find.text('Cerrar y abrir la de hoy'));
      await waitFor(tester, find.text('Abre la caja de hoy'));
      await waitFor(tester, find.text('Abrir y volver a la cuenta'));
      await tester.tap(find.text('Abrir y volver a la cuenta'));
      for (var i = 0; i < 40 && result == null; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(result, isFalse, reason: 'vuelve a la cuenta: no cobra solo');
      final (closed, open) = (await tester.runAsync(() async => (await cash.getClosedSessions(biz), await cash.getOpenSession(biz))))!;
      expect(closed.single.countedAmount, 50000);
      expect(open!.isStale(), isFalse);
      expect(tester.takeException(), isNull);
      await drain(tester);
    });

    testWidgets('desde Vender: cierra la de antes, la cuenta sigue y se cobra una sola vez, en la caja de hoy', (tester) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final cart = SellCart.instance;
      final at = DateTime(2026, 11, 1).toIso8601String();
      await tester.runAsync(() async {
        await (await appDb.database).insert('products', {
          'id': 'p1', 'business_id': biz, 'code': 'G1', 'name': 'Gorra', 'category': 'Ropa', 'purchase_price': 1000,
          'sale_price': 30000, 'stock': 5, 'min_stock': 0, 'created_at': at, 'updated_at': at,
        });
        await cash.openSession(businessId: biz, openingAmount: 0, openedBy: 'Ana', now: appNow().subtract(const Duration(days: 2)));
        await cart.restore(biz);
        cart.add((await ProductRepository.instance.getProductById('p1', biz))!);
      });
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(body: SellScreen(business: business, role: 'OWNER')),
      ));
      final charge = find.text('Cobrar \$30.000');
      await waitFor(tester, charge);
      await tester.tap(charge);
      await waitFor(tester, find.text('Contar y cerrar'));
      await tester.tap(find.text('Contar y cerrar'));
      await waitFor(tester, find.text('Cerrar y abrir la de hoy'));
      await tester.enterText(find.widgetWithText(TextField, 'Efectivo contado'), '0');
      await tester.pump();
      await tester.tap(find.text('Cerrar y abrir la de hoy'));
      await waitFor(tester, find.text('Abrir y volver a la cuenta'));
      await tester.tap(find.text('Abrir y volver a la cuenta'));
      await waitFor(tester, find.text('Caja de hoy abierta. Ya puedes cobrar.'));
      Future<int?> sales() => tester.runAsync(() async => (await (await appDb.database).query('sales')).length);
      expect(cart.lines, hasLength(1), reason: 'la cuenta sigue');
      expect(await sales(), 0, reason: 'no se cobra sola');

      await tester.pumpAndSettle();
      await tester.tap(charge);
      await waitFor(tester, find.textContaining('Venta registrada'));
      expect(await sales(), 1);
      expect(cart.lines, isEmpty);
      final open = (await tester.runAsync(() async => await cash.summarize((await cash.getOpenSession(biz))!)))!;
      expect(open.soldTotal, 30000);
      expect(tester.takeException(), isNull);
      cart.reset();
      await drain(tester);
    });

    testWidgets('«Ahora no» no cierra nada ni deja cobrar', (tester) async {
      phone(tester);
      await tester.runAsync(
          () => cash.openSession(businessId: biz, openingAmount: 0, openedBy: 'Ana', now: appNow().subtract(const Duration(days: 1))));
      await tester.pumpWidget(app());
      await tester.tap(find.text('Cobrar'));
      await waitFor(tester, find.text('Ahora no'));
      await tester.tap(find.text('Ahora no'));
      await tester.pumpAndSettle();
      expect(result, isFalse);
      expect(await tester.runAsync(() => cash.getClosedSessions(biz)), isEmpty);
      await drain(tester);
    });

    testWidgets('el cajero cierra la que abrió otra persona sin ver cuánto debía haber', (tester) async {
      phone(tester);
      Permissions.current = Permissions.cashier;
      await tester.runAsync(
          () => cash.openSession(businessId: biz, openingAmount: 77000, openedBy: 'Rosa', now: appNow().subtract(const Duration(days: 2))));
      await tester.pumpWidget(app());
      await tester.tap(find.text('Cobrar'));
      await waitFor(tester, find.text('Cerrar y abrir la de hoy'));
      expect(find.textContaining('La abrió Rosa'), findsOneWidget);
      expect(find.text('Debería haber'), findsNothing);
      expect(find.textContaining('77.000'), findsNothing);
      await tester.enterText(find.byType(TextField).first, '70000');
      await tester.pump();
      expect(find.textContaining('Faltan'), findsNothing);
      await tester.ensureVisible(find.text('Cerrar y abrir la de hoy'));
      await tester.tap(find.text('Cerrar y abrir la de hoy'));
      await waitFor(tester, find.text('Abre la caja de hoy'));
      final (closed, log) = (await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return (await cash.getClosedSessions(biz), await (await appDb.database).query('activity_log', where: "action = 'cash_close'"));
      }))!;
      expect(closed.single.difference, -7000, reason: 'el dueño sí la ve');
      expect(closed.single.closedBy, 'Ana');
      expect('${log.single['summary']}', startsWith('Cerró la caja que abrió Rosa'));
      await drain(tester);
    });

    testWidgets('la caja de hoy no frena', (tester) async {
      phone(tester);
      await tester.runAsync(() => cash.openSession(businessId: biz, openingAmount: 0, openedBy: 'Ana'));
      await tester.pumpWidget(app());
      await tester.tap(find.text('Cobrar'));
      for (var i = 0; i < 40 && result == null; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      expect(result, isTrue);
      await drain(tester);
    });
  });

  testWidgets('Módulos sin Pro: «Cada semana» dice que es de Pro y no cambia nada', (tester) async {
    tester.view.physicalSize = const Size(360, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.build(Brightness.light), home: ModulesScreen(business: business, canEdit: true)));
    await waitFor(tester, find.text('Cada semana'));
    await tester.tap(find.text('Cada semana'));
    await waitFor(tester, find.text('La caja semanal es de Pro'));
    expect(find.text('Ver Stockealo Pro'), findsOneWidget);
    expect(find.text('La caja diaria sigue gratis.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Ahora no'));
    await tester.pumpAndSettle();
    final row = await tester.runAsync(() async => (await (await appDb.database).query('businesses')).single);
    expect(row!['cash_close_days'], 1);
    await drain(tester);
  });

  group('resumen de la semana', () {
    Future<void> sale(String id, double total, String method, DateTime at, {String? bank}) async => (await appDb.database).insert('sales', {
          'id': id, 'business_id': biz, 'product_name': 'Gorra', 'quantity': 1, 'date': at.toIso8601String(), 'total': total,
          'total_cost': 0, 'net_profit': total, 'payment_method': method, 'transfer_bank': bank, 'created_at': at.toIso8601String(), 'is_synced': 0,
        });

    /// Del 14 al 20 de diciembre: el lunes faltaron 5.000 y el domingo (cerrada el lunes
    /// temprano) sobraron 2.000. La semana anterior, una venta de 40.000
    Future<void> seed() async {
      final before = await cash.openSession(businessId: biz, openingAmount: 0, openedBy: 'Ana', now: DateTime(2026, 12, 9, 8));
      await sale('a', 40000, 'EFECTIVO', DateTime(2026, 12, 9, 9));
      await cash.closeSession(session: before, countedAmount: 40000, now: DateTime(2026, 12, 9, 20));

      final monday = await cash.openSession(businessId: biz, openingAmount: 10000, openedBy: 'Ana', now: DateTime(2026, 12, 14, 8));
      await sale('b', 50000, 'EFECTIVO', DateTime(2026, 12, 14, 9));
      await sale('c', 30000, 'TRANSFERENCIA', DateTime(2026, 12, 14, 10), bank: 'Bancolombia');
      await sale('d', 20000, 'FIADO', DateTime(2026, 12, 14, 11));
      await cash.closeSession(session: monday, countedAmount: 55000, notes: 'faltó', now: DateTime(2026, 12, 14, 20));

      final sunday = await cash.openSession(businessId: biz, openingAmount: 0, openedBy: 'Ana', now: DateTime(2026, 12, 20, 8));
      await sale('e', 15000, 'NEQUI', DateTime(2026, 12, 20, 9));
      await cash.closeSession(session: sunday, countedAmount: 2000, notes: 'sobró', now: DateTime(2026, 12, 21, 7));
    }

    test('da lo mismo que la suma de los cierres', () async {
      await seed();
      expect(await CashWeek.latest(biz), DateTime(2026, 12, 14));
      final week = await CashWeek.load(biz, DateTime(2026, 12, 14));
      expect(week.closings, hasLength(2));
      var sold = 0.0;
      for (final s in week.closings) {
        sold += (await cash.summarize(s)).soldTotal;
      }
      expect(week.sold, sold);
      expect(week.sold, 95000);
      expect({for (final e in week.byMethod) e.key: e.value}, {'Efectivo': 50000, 'Bancolombia': 30000, 'Nequi': 15000});
      expect(week.missing, 5000, reason: 'lo que sobró otro día no lo tapa');
      expect(week.extra, 2000);
      expect(week.label, '14 al 20 de diciembre');
      final previous = await CashWeek.load(biz, CashWeek.shift(week.monday, -1));
      expect(week.comparedTo(previous)!.diff, 55000);
      final text = week.message('Prueba');
      expect(text, contains('Vendido: \$95.000'));
      expect(text, contains('Faltó al contar: \$5.000'));
      expect((await cashWeekPdf(business: business, week: week)).bytes, isNotEmpty);
    });

    test('un cierre viejo sin bancos guardados dice «Transferencia» y suma igual', () {
      final s = CashSummary.fromJson({'by_method': {'TRANSFERENCIA': 30000, 'ABONO_EFECTIVO': 5000, 'FIADO': 9000}});
      final week = CashWeek(monday: DateTime(2026, 12, 14), closings: [at(DateTime(2026, 12, 14, 8))], summaries: [s]);
      expect({for (final e in week.byMethod) e.key: e.value}, {'Transferencia': 30000, 'Efectivo': 5000});
      expect(week.sold, 30000);
      expect(week.debtPayments, 5000);
    });

    testWidgets('la pantalla: flechas, medios y texto para WhatsApp', (tester) async {
      await tester.runAsync(seed);
      for (final width in [360.0, 1280.0]) {
        tester.view.physicalSize = Size(width, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(MaterialApp(
          key: ValueKey(width),
          theme: AppTheme.build(Brightness.light),
          home: CashWeekScreen(business: business, monday: DateTime(2026, 12, 14)),
        ));
        await waitFor(tester, find.text('Cómo te pagaron'));
        expect(find.text('\$55.000 más que la semana anterior'), findsOneWidget);
        expect(find.text('Bancolombia'), findsOneWidget);
        await tester.tap(find.text('Mandar por WhatsApp'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Resumen de caja · Prueba'), findsOneWidget);
        expect(find.text('Abrir WhatsApp'), findsOneWidget);
        expect(tester.takeException(), isNull);
        Navigator.of(tester.element(find.text('Abrir WhatsApp'))).pop();
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Semana anterior'));
        await waitFor(tester, find.text('7 al 13 de diciembre'));
        await waitFor(tester, find.textContaining('No hay cierres de la semana anterior'));
        expect(find.text('\$40.000'), findsWidgets);
      }
      await drain(tester);
    });
  });

  testWidgets('actualizar con una venta a medias: queda guardada en «En espera» antes de seguir', (tester) async {
    final cart = SellCart.instance;
    await tester.runAsync(() => cart.restore(biz));
    cart.add(Product(id: 'p1', businessId: biz, name: 'Gorra', category: 'Ropa', code: 'G1', purchasePrice: 1000, updatedAt: DateTime(2026), salePrice: 30000, stock: 5, minStock: 0, createdAt: DateTime(2026)));
    bool? go;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () async => go = await keepSaleBeforeUpdate(c, cart), child: const Text('x')))),
    ));
    await tester.tap(find.text('x'));
    await tester.pumpAndSettle();
    expect(find.text('Tienes una venta sin cobrar'), findsOneWidget);
    await tester.tap(find.text('Ahora no'));
    await tester.pumpAndSettle();
    expect((go, cart.lines.length), (false, 1));
    await tester.tap(find.text('x'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar y actualizar'));
    for (var i = 0; i < 40 && go != true; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
    }
    expect(go, isTrue);
    expect(cart.lines, isEmpty);
    expect(await tester.runAsync(() => appDb.getSetting('held_sales_$biz')), contains('p1'), reason: 'ya está en el equipo');
    cart.reset();
    await drain(tester);
  });

  test('«Listo, ya tienes lo último» sale una sola vez, y no si sigue la vieja', () async {
    await appDb.setSetting('web_update_try', jsonEncode({'build': 88, 'at': DateTime.now().toIso8601String()}));
    expect(await WebUpdateService.instance.takeJustUpdated(currentBuild: 87), isFalse);
    expect(await WebUpdateService.instance.takeJustUpdated(currentBuild: 88), isTrue);
    expect(await WebUpdateService.instance.takeJustUpdated(currentBuild: 88), isFalse);
  });
}
