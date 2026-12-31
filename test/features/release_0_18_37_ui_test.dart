import 'dart:io';

import 'package:excel/excel.dart' show Data, Excel;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/branch_repository.dart';
import 'package:stockealo/features/business/data/business_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/dashboard/data/first_sale.dart';
import 'package:stockealo/features/dashboard/data/home_data.dart';
import 'package:stockealo/features/products/data/product_repository.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/products/presentation/screens/product_detail_screen.dart';
import 'package:stockealo/features/products/presentation/widgets/idle_products_alert.dart';
import 'package:stockealo/features/products/presentation/widgets/stock_row.dart';
import 'package:stockealo/features/profile/presentation/widgets/business_stock_alerts.dart';
import 'package:stockealo/features/reports/data/guided_import.dart';
import 'package:stockealo/features/reports/data/profit_report_repository.dart';
import 'package:stockealo/features/reports/data/report_export_service.dart' as excel;
import 'package:stockealo/features/reports/presentation/screens/profit_report_screen.dart';
import 'package:stockealo/features/sales/data/sell_cart.dart';
import 'package:stockealo/features/sales/presentation/screens/sell_screen.dart';
import 'package:stockealo/features/suppliers/models/purchase.dart';
import 'package:stockealo/features/suppliers/presentation/screens/purchase_entry_screen.dart';

/// 0.18.37: paquetes, insumos y avisos en Vender, Stock, Entrada y Ganancias
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'release-01837-ui';
  const biz = 'biz-ui';
  final appDb = AppDatabase.instance;
  final repo = ProductRepository.instance;
  final now = DateTime(2026, 12, 30, 9);
  late Business business;

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_01837u_');
    await databaseFactory.setDatabasesPath(dbDir.path);
    SharedPreferences.setMockInitialValues({});
    final loader = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
    }
    await loader.load();
  });

  Product item(String id, {String? name, int stock = 34, int min = 20, bool supply = false, bool pack = true, double cost = 1800}) => Product(
        id: id,
        businessId: biz,
        name: name ?? id,
        code: 'C-$id',
        category: 'Aseo',
        purchasePrice: cost,
        salePrice: supply ? 0 : 2500,
        stock: stock,
        minStock: min,
        packUnits: pack ? 10 : null,
        packPrice: pack && !supply ? 22000 : null,
        packCode: pack ? 'P-$id' : null,
        alertInPacks: pack,
        isSupply: supply,
        createdAt: now.subtract(const Duration(days: 90)),
        updatedAt: now,
      );

  Future<void> put(Product x) async => (await appDb.database).insert('products', x.toMap());

  setUp(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
    await appDb.useAccount(account);
    final db = await appDb.database;
    await db.insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    business = Business(id: biz, userId: 'u1', name: 'La Esquina', createdAt: now);
    await db.insert('businesses', business.toMap());
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
    BranchRepository.instance.viewAll.value = false;
    SellCart.instance.reset();
    SellCart.instance.businessId = biz;
  });

  tearDown(() {
    AuthRepository.debugCurrentUser = null;
    BranchRepository.instance.viewAll.value = false;
    SellCart.instance.reset();
  });

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await dbDir.delete(recursive: true);
  });

  Future<void> waitFor(WidgetTester t, Finder f) async {
    for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(f, findsWidgets);
  }

  Future<void> show(WidgetTester t, Widget child, Size size) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: AppTheme.build(Brightness.light), home: Scaffold(body: child)));
  }

  /// Los avisos (toast) se cierran solos con un temporizador
  Future<void> settle(WidgetTester t) async {
    await t.pump(const Duration(seconds: 6));
    await t.pump(const Duration(seconds: 1));
  }

  const phone = Size(360, 760), desktop = Size(1280, 800);

  group('Vender', () {
    for (final size in [phone, desktop]) {
      testWidgets('unidad o paquete, sin desbordes a ${size.width.toInt()}', (t) async {
        await t.runAsync(() async {
          await put(item('vasos', name: 'Vasos desechables de siete onzas transparentes'));
          await put(item('bolsas', supply: true));
        });
        await show(t, SellScreen(business: business, role: 'OWNER'), size);
        await waitFor(t, find.textContaining('Vasos desechables'));
        expect(find.textContaining('Paquete de 10 · '), findsOneWidget);
        expect(find.text('bolsas'), findsNothing, reason: 'un insumo no sale en Vender');

        await t.tap(find.textContaining('Vasos desechables').first);
        await waitFor(t, find.text('Toca cómo lo lleva'));
        await t.pump(const Duration(milliseconds: 400));
        expect(find.text('Quedan 34'), findsWidgets);
        expect(find.text('Quedan 3'), findsOneWidget);
        await t.tap(find.byKey(const ValueKey('sell-pack')));
        await t.pump(const Duration(milliseconds: 400));
        await t.pump(const Duration(milliseconds: 400));
        final l = SellCart.instance.lines.single;
        expect((l.quantity, l.packUnits, SellCart.instance.total), (10, 10, 22000));

        if (size == desktop) {
          expect(find.text('Paquete de 10'), findsOneWidget);
          expect(find.textContaining('el paquete'), findsOneWidget);
          await t.tap(find.byIcon(Icons.add).evaluate().isEmpty ? find.byIcon(Icons.add_outlined).last : find.byIcon(Icons.add).last);
          await t.pump();
          expect(l.quantity, 20, reason: 'el + suma un paquete completo');
        }
        expect(t.takeException(), isNull);
        await settle(t);
      });
    }

    testWidgets('el código del paquete agrega el paquete; el del producto, una unidad', (t) async {
      await t.runAsync(() => put(item('vasos', stock: 15)));
      await show(t, SellScreen(business: business, role: 'OWNER'), desktop);
      await waitFor(t, find.text('vasos'));
      Future<void> scan(String code, int units) async {
        await t.enterText(find.byType(TextField).first, code);
        await t.testTextInput.receiveAction(TextInputAction.search);
        await t.testTextInput.receiveAction(TextInputAction.done);
        for (var i = 0; i < 20 && SellCart.instance.units != units; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
          await t.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('Toca cómo lo lleva'), findsNothing);
      }

      SellCart.instance.reset();
      SellCart.instance.businessId = biz;
      await scan('P-vasos', 10);
      final afterPack = SellCart.instance.units;
      expect(afterPack % 10, 0);
      expect(SellCart.instance.lines.single.isPack, isTrue);
      SellCart.instance.clear();
      await scan('C-vasos', 1);
      expect(SellCart.instance.lines.single.isPack, isFalse);
      await settle(t);
    });
  });

  test('el código de un paquete sin precio propio agrega todas sus unidades sueltas', () {
    final cart = SellCart.instance;
    final x = item('vasos', stock: 15).copyWith(packPrice: 0);
    expect(x.sellsPack, isFalse);
    expect(cart.addPack(x), isNull);
    expect((cart.lines.single.quantity, cart.lines.single.isPack, cart.total), (10, false, 25000));
    expect(cart.addPack(x), contains('No alcanza'));
    expect(cart.units, 10);
  });

  group('Ficha del producto', () {
    for (final size in [phone, desktop]) {
      testWidgets('paquete e insumo, sin desbordes a ${size.width.toInt()}', (t) async {
        final vasos = item('vasos'), bolsas = item('bolsas', supply: true);
        await t.runAsync(() async {
          await put(vasos);
          await put(bolsas);
        });
        Future<void> open(Product x) async {
          await show(t, ProductDetailScreen(key: ValueKey(x.id), product: x), size);
          for (var i = 0; i < 6; i++) {
            await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
            await t.pump(const Duration(milliseconds: 50));
          }
          expect(t.takeException(), isNull);
        }

        await open(vasos);
        expect(find.text('Vender'), findsOneWidget);
        expect(find.text('3 paquetes y 4 sueltas'), findsOneWidget);
        expect(find.text('Paquete de 10'), findsOneWidget);
        await open(bolsas);
        expect(find.text('Vender'), findsNothing);
        expect(find.text('Abrí un paquete'), findsOneWidget);
        expect(find.text('Precio de venta'), findsNothing);
        expect(find.text('Ganancia proyectada'), findsNothing);
        expect(find.text('Insumo · Mínimo 2 paquetes'), findsOneWidget);
      });
    }
  });

  group('Entrada', () {
    for (final size in [phone, desktop]) {
      testWidgets('llega en paquetes y entra en unidades a ${size.width.toInt()}', (t) async {
        final vasos = item('vasos', name: 'Vasos desechables de siete onzas transparentes');
        await t.runAsync(() async {
          await put(vasos);
          await appDb.setSetting('purchase_draft_$biz',
              '{"saved_at":"2026-12-30T08:00:00","lines":[{"product_id":"vasos","qty":20,"cost":1800,"update_cost":true}]}');
        });
        await show(t, PurchaseEntryScreen(business: business), size);
        await waitFor(t, find.text('¿Cómo llegó?'));
        expect(find.text('Paquetes de 10'), findsOneWidget);
        expect(find.text('Costo por paquete'), findsOneWidget);
        expect(find.widgetWithText(TextField, '2'), findsOneWidget);
        expect(find.widgetWithText(TextField, '18000'), findsOneWidget);
        expect(find.textContaining('Entran 20 unidades a', findRichText: true), findsOneWidget);
        expect(find.textContaining('El costo cambió'), findsNothing);

        // Cambiar y volver no pierde lo escrito
        await t.drag(find.byType(Scrollable).first, const Offset(0, -300));
        await t.pump();
        await t.tap(find.text('Unidades'));
        await t.pump();
        expect(find.widgetWithText(TextField, '20'), findsOneWidget);
        expect(find.widgetWithText(TextField, '1800'), findsOneWidget);
        await t.tap(find.text('Paquetes de 10'));
        await t.pump();
        expect(find.widgetWithText(TextField, '2'), findsOneWidget);

        await t.enterText(find.widgetWithText(TextField, '18000'), '20000');
        await t.pump();
        expect(find.textContaining('El costo cambió'), findsOneWidget);
        expect(t.takeException(), isNull);
        await t.tap(find.text('Guardar entrada'));
        for (var i = 0; i < 40; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
          await t.pump(const Duration(milliseconds: 25));
        }
        final saved = await t.runAsync(() => repo.getProductById('vasos', biz));
        expect(saved!.stock, 54);
        expect(saved.purchasePrice, 2000, reason: 'el costo del producto es por unidad');
        await settle(t);
      });
    }

    test('la entrada recuerda que llegó en paquetes y la plata cuadra', () {
      const i = PurchaseItem(productId: 'x', productName: 'Vasos', quantity: 30, unitCost: 10000 / 3, packUnits: 3);
      expect(i.subtotal, 100000);
      expect(i.arrivedText, '10 × Vasos · paquete de 3');
      expect(PurchaseItem.fromJson(i.toJson()).packUnits, 3);
      expect(const PurchaseItem(productId: 'x', productName: 'Vasos', quantity: 3, unitCost: 1).arrivedText, '3 × Vasos');
    });
  });

  group('Stock', () {
    for (final width in [340.0, 1000.0]) {
      testWidgets('cada renglón dice su aviso y su paquete a ${width.toInt()}', (t) async {
        Widget row(Product x) => StockRow(product: x, onTap: () {}, onAdjust: () {});
        await show(
          t,
          ListView(children: [
            row(item('a')),
            row(item('b', stock: 12)),
            row(item('c', min: 0)),
            row(item('d').copyWith(stockAlert: false)),
            row(item('e', pack: false, min: 5)),
            row(item('f', supply: true, stock: 4)),
          ]),
          Size(width, 1200),
        );
        expect(find.text('Mínimo 2 paquetes'), findsNWidgets(2));
        expect(find.text('3 paquetes y 4 sueltas'), findsWidgets);
        expect(find.text('Por reponer'), findsNWidgets(2));
        expect(find.text('Avisa al agotarse'), findsOneWidget);
        expect(find.text('Sin aviso'), findsOneWidget);
        expect(find.text('Mínimo 5'), findsOneWidget);
        expect(find.text('Insumo · Mínimo 2 paquetes'), findsOneWidget);
        // Con 4 se puede abrir otro, pero no un paquete de 10
        expect(t.widget<OutlinedButton>(find.byKey(const ValueKey('open-one-f'))).onPressed, isNotNull);
        expect(t.widget<OutlinedButton>(find.byKey(const ValueKey('open-pack-f'))).onPressed, isNull);
        expect(find.byKey(const ValueKey('open-one-a')), findsNothing);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('«Abrí otro» resta y avisa; en «Todas las sedes» no', (t) async {
      final bags = item('bolsas', supply: true, stock: 12);
      await t.runAsync(() => put(bags));
      await show(t, StockRow(product: bags, onTap: () {}, onAdjust: () {}), desktop);
      BranchRepository.instance.viewAll.value = true;
      await t.tap(find.text('Abrí otro'));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('Estás viendo todas las sedes'), findsOneWidget);
      await settle(t);
      BranchRepository.instance.viewAll.value = false;
      await t.tap(find.text('Abrí un paquete'));
      await waitFor(t, find.textContaining('Abriste un paquete: bolsas. Quedan 2 por abrir.'));
      expect((await t.runAsync(() => repo.getProductById('bolsas', biz)))!.stock, 2);
      await settle(t);
    });
  });

  group('Insumos', () {
    test('abrir sin existencias no deja negativos, y lo que se vende no se abre', () async {
      await put(item('bolsas', supply: true, stock: 1));
      await put(item('vasos'));
      expect(await repo.openSupply('bolsas', biz, 10), isNull);
      expect(await repo.openSupply('vasos', biz, 1), isNull);
      // Dos toques seguidos: solo uno pasa
      final both = await Future.wait([repo.openSupply('bolsas', biz, 1), repo.openSupply('bolsas', biz, 1)]);
      expect(both.whereType<int>().toList(), [0]);
      expect((await repo.getProductById('bolsas', biz))!.stock, 0);
      expect((await repo.getProductById('vasos', biz))!.stock, 34);
    });

    test('Ganancias lo resta una sola vez, en su línea, y no como merma', () async {
      await put(item('bolsas', supply: true, stock: 12, cost: 800));
      await repo.openSupply('bolsas', biz, 10);
      final r = await ProfitReportRepository.instance.build(biz, ReportPeriod.today);
      expect((r.suppliesCost, r.suppliesUnits, r.shrinkageLoss, r.shrinkageUnits), (8000, 10, 0, 0));
      expect((r.grossProfit, r.netProfit), (0, -8000));
      expect(r.isEmpty, isFalse);
      expect(r.topProducts, isEmpty);
    });

    test('vuelve a ser producto normal y se vende otra vez; lo ya usado sigue como gasto, al costo de ese día', () async {
      final bolsas = item('bolsas', supply: true, stock: 12, cost: 800);
      await put(bolsas);
      await repo.openSupply('bolsas', biz, 2);
      final back = (await repo.getProductById('bolsas', biz))!.copyWith(isSupply: false, salePrice: 1500, purchasePrice: 1200);
      await repo.updateProduct(back);
      expect(await repo.openSupply('bolsas', biz, 1), isNull);
      expect(SellCart.instance.add((await repo.getProductById('bolsas', biz))!), isNull);
      expect((await repo.getAllProducts(biz)).sellable, hasLength(1));
      expect((await ProfitReportRepository.instance.build(biz, ReportPeriod.today)).suppliesCost, 1600);
    });

    testWidgets('Ganancias muestra «Insumos usados»', (t) async {
      await t.runAsync(() async {
        await put(item('bolsas', supply: true, stock: 12, cost: 800));
        await repo.openSupply('bolsas', biz, 10);
      });
      await show(t, ProfitReportScreen(business: business), phone);
      await waitFor(t, find.text('Insumos usados'));
      expect(find.text('Mermas'), findsNothing);
      expect(t.takeException(), isNull);
    });

    test('Excel: el insumo sale como gasto, debajo del total', () async {
      await put(item('bolsas', supply: true, stock: 12, cost: 800));
      await repo.openSupply('bolsas', biz, 10);
      await repo.updateProduct((await repo.getProductById('bolsas', biz))!.copyWith(purchasePrice: 5000));
      final files = await excel.ReportExportService.instance.buildFiles(
          db: await appDb.database, business: business, sections: excel.ReportSection.values, period: excel.ReportPeriod.all, singleFile: true);
      final tables = Excel.decodeBytes(files.single.bytes).tables;
      List<String> cells(List<Data?> r) => [for (final c in r) c?.value?.toString() ?? ''];
      final last = cells(tables['Ganancias']!.rows.last);
      expect(last.first, startsWith('Insumos usados'));
      expect((double.parse(last[3]), double.parse(last[4])), (8000, -8000));
      expect(tables['Movimientos']!.rows.map(cells).any((r) => r.contains('Insumo usado')), isTrue);
    });

    test('no sale en ventas quietas, primera venta ni valor de venta', () async {
      await put(item('bolsas', supply: true, stock: 12));
      expect(await IdleProducts.find(biz, now: now), isEmpty);
      expect(await FirstSale.products(biz), 0);
      expect(await FirstSale.pickProduct(biz), isNull);
      final stats = await repo.getInventoryStats(biz);
      expect((stats['totalValue'], stats['estimatedProfit']), (0, 0));
      expect([item('a'), item('b', supply: true)].sellable.map((x) => x.id), ['a']);
    });
  });

  group('Avisos', () {
    test('Inicio dice el mínimo como se escribió y calla con el general apagado', () async {
      await put(item('vasos', stock: 12));
      final low = (await HomeRepository.instance.load(biz, now: now)).attention.where((a) => a.minStock > 0).single;
      expect((low.minText, low.alertPackUnits), ('2 paquetes', 10));
      await BusinessRepository.instance.updateBusiness(id: biz, stockAlerts: false);
      expect((await HomeRepository.instance.load(biz, now: now)).attention.where((a) => a.minStock > 0), isEmpty);
      final p0 = (await repo.getProductById('vasos', biz))!;
      expect((p0.alertsOn, p0.minStock, p0.stockAlert), (false, 20, true), reason: 'lo del producto no se pierde');
      expect((await repo.getInventoryStats(biz))['alertsOn'], isFalse);
      expect(await repo.getRestockProducts(biz), isEmpty);
    });

    test('un negocio de ropa nuevo empieza sin avisos; los demás, con avisos', () async {
      final ropa = await BusinessRepository.instance.createBusiness(userId: 'u1', name: 'Moda', icon: 'ropa');
      final tienda = await BusinessRepository.instance.createBusiness(userId: 'u1', name: 'Tienda', icon: 'tienda');
      expect((ropa.stockAlerts, tienda.stockAlerts), (false, true));
    });

    test('Excel sin «Stock mínimo» no avisa; con él, sí; lo que ya existía no cambia', () async {
      await put(item('vasos'));
      await GuidedImport.apply(
        businessId: biz,
        updateExisting: true,
        stockMode: StockMode.replace,
        rows: const [
          ImportRow(line: 2, name: 'Sin mínimo', code: 'S1', price: 100, stock: 1),
          ImportRow(line: 3, name: 'Con mínimo', code: 'S2', price: 100, stock: 1, minStock: 3),
          ImportRow(line: 4, name: 'vasos', code: 'C-vasos', price: 2600),
        ],
      );
      final all = {for (final x in await repo.getAllProducts(biz)) x.code: x};
      expect((all['S1']!.stockAlert, all['S2']!.stockAlert, all['C-vasos']!.stockAlert), (false, true, true));
      expect(all['C-vasos']!.packUnits, 10);
    });

    testWidgets('el interruptor general se guarda', (t) async {
      await show(t, ListView(children: const [BusinessStockAlerts(businessId: biz)]), phone);
      await waitFor(t, find.text('Avisos de stock'));
      for (var i = 0; i < 40 && t.widget<Switch>(find.byType(Switch)).onChanged == null; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await t.pump();
      }
      await t.tap(find.byType(Switch));
      for (var i = 0; i < 10; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await t.pump(const Duration(milliseconds: 25));
      }
      final rows = await t.runAsync(() async => (await appDb.database).query('businesses', where: 'id = ?', whereArgs: [biz]));
      expect(rows!.single['stock_alerts'], 0);
      await settle(t);
    });
  });
}
