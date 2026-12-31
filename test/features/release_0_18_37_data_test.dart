import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/late_columns.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/branch_repository.dart';
import 'package:stockealo/features/business/data/business_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/products/data/product_repository.dart';
import 'package:stockealo/features/products/data/stock_alerts.dart';
import 'package:stockealo/features/products/models/pack.dart';
import 'package:stockealo/features/products/models/price_tier.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/data/sell_cart.dart';
import 'package:stockealo/features/sales/models/cart_item.dart';
import 'package:stockealo/features/sales/models/promotion.dart';
import 'package:stockealo/features/sales/models/quotation.dart';
import 'package:stockealo/features/sales/models/sale.dart';
import 'package:stockealo/features/sales/presentation/widgets/digital_ticket_modal.dart';
import 'package:stockealo/features/sales/presentation/widgets/order_sale.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;

/// 0.18.37 (docs/plan-0.18.36.md): paquetes, insumos y avisos, en los datos
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'release-01837-test';
  const biz = 'biz-01837';
  final appDb = AppDatabase.instance;
  final sales = SalesRepository.instance;
  final now = DateTime(2026, 12, 30, 9);

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_01837_');
    await databaseFactory.setDatabasesPath(dbDir.path);
    SharedPreferences.setMockInitialValues({});
  });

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
    await db.insert('businesses', Business(id: biz, userId: 'u1', name: 'Tienda', createdAt: now).toMap());
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
    SellCart.instance.reset();
    SellCart.instance.businessId = biz;
  });

  tearDown(() {
    AuthRepository.debugCurrentUser = null;
    SupabaseService.debugClient = null;
    SellCart.instance.reset();
    SellCart.instance.promotions = const [];
    SellCart.instance.wholesaleEnabled = false;
  });

  Product soap({
    String id = 'jabon',
    int stock = 34,
    int? units = 10,
    double? packPrice = 22000,
    double price = 2500,
    double cost = 1800,
    bool supply = false,
    int minStock = 0,
    bool alert = true,
    List<PriceTier> tiers = const [],
  }) =>
      Product(
        id: id, businessId: biz, code: '770$id', name: 'Jabón', category: 'Aseo', purchasePrice: cost, salePrice: price,
        stock: stock, minStock: minStock, createdAt: now, updatedAt: now,
        packUnits: units, packPrice: packPrice, packCode: units == null ? null : 'PK-$id', isSupply: supply, stockAlert: alert,
        priceTiers: tiers,
      );

  Future<Product> save(Product x) async {
    await (await appDb.database).insert('products', x.toMap());
    return (await ProductRepository.instance.getProductById(x.id, biz))!;
  }

  Future<int> stockOf(String id) async =>
      (await (await appDb.database).query('products', where: 'id = ?', whereArgs: [id])).single['stock'] as int;

  Future<List<Sale>> sell(List<CartItem> items, {String method = 'EFECTIVO', Map<String, double>? split, String? customer, double discount = 0}) =>
      sales.recordMultiProductSale(
          businessId: biz, items: items, paymentMethod: method, paymentSplit: split, customerName: customer, discountAmount: discount);

  group('Base del equipo', () {
    test('de la versión 41 a la 42 no se pierde nada y todo queda como estaba', () async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await db.execute('CREATE TABLE products (id TEXT PRIMARY KEY, name TEXT, stock INTEGER)');
      await db.execute('CREATE TABLE sales (id TEXT PRIMARY KEY, quantity INTEGER)');
      await db.execute('CREATE TABLE quotation_items (id TEXT PRIMARY KEY)');
      await db.execute('CREATE TABLE businesses (id TEXT PRIMARY KEY, name TEXT)');
      await db.execute('CREATE VIEW sales_here AS SELECT * FROM sales');
      await db.insert('products', {'id': 'p', 'name': 'Viejo', 'stock': 7});
      await db.insert('sales', {'id': 's', 'quantity': 2});
      await db.insert('businesses', {'id': 'b', 'name': 'Negocio'});
      await AppDatabase.upgradeSchema(db, 41, 42);
      expect((await db.query('products')).single, {
        'id': 'p', 'name': 'Viejo', 'stock': 7,
        'pack_units': null, 'pack_price': null, 'pack_code': null, 'alert_in_packs': 0, 'is_supply': 0,
      });
      expect((await db.query('businesses')).single['stock_alerts'], 1, reason: 'a los negocios que existen no se les cambia');
      expect((await db.query('sales_here')).single.containsKey('pack_units'), isTrue);
      await db.close();
    });

    test('el producto guarda y lee el paquete y el insumo; quitar el paquete lo limpia', () async {
      final x = await save(soap(supply: false).copyWith(alertInPacks: true));
      expect((x.packUnits, x.packPrice, x.packCode, x.alertInPacks, x.isSupply), (10, 22000, 'PK-jabon', true, false));
      final off = x.copyWith(clearPack: true);
      expect((off.packUnits, off.packPrice, off.packCode, off.alertInPacks, off.hasPack), (null, null, null, false, false));
      expect(Product.fromMap(soap(supply: true).toMap()).isSupply, isTrue);
    });

    test('«3 paquetes y 4 sueltas»', () {
      expect(soap().stockText, '3 paquetes y 4 sueltas');
      expect(soap(stock: 11).stockText, '1 paquete y 1 suelta');
      expect(soap(stock: 30).stockText, '3 paquetes');
      expect(soap(stock: 9).stockText, '9 unidades');
      expect(soap(units: null).stockText, '34 unidades');
      expect(Pack.valid(1), isFalse);
    });
  });

  group('Vender por paquete', () {
    test('paquete y sueltas en una venta: dos líneas, un solo stock', () async {
      final x = await save(soap());
      final cart = SellCart.instance;
      expect(cart.addPack(x), isNull);
      expect(cart.addPack(x), isNull);
      expect(cart.add(x), isNull);
      expect([for (final l in cart.lines) (l.packUnits, l.quantity, l.subtotal)], [(10, 20, 44000), (null, 1, 2500)]);
      expect(cart.total, 46500);
      final made = await sell(cart.lines);
      expect(await stockOf('jabon'), 13);
      expect([for (final s in made) (s.packUnits, s.packCount, s.quantity, s.totalAmount)], [(10, 2, 20, 44000), (null, 0, 1, 2500)]);
      final stored = await sales.getSales(businessId: biz);
      expect({for (final s in stored) s.packUnits}, {10, null});
    });

    test('no deja pasar del stock sumando sueltas y paquetes', () async {
      final x = await save(soap(stock: 12));
      final cart = SellCart.instance;
      expect(cart.addPack(x), isNull);
      expect(cart.addPack(x), contains('No alcanza'));
      expect(cart.add(x), isNull);
      expect(cart.add(x), isNull);
      expect(cart.add(x), contains('Solo hay 12'));
      expect(cart.setQuantity(1, 3), contains('Solo hay 12'));
      expect(cart.setQuantity(0, 20), contains('Solo hay 12'));
      await expectLater(
          sell([CartItem(product: x, quantity: 10, packUnits: 10), CartItem(product: x, quantity: 3)]), throwsA(predicate((e) => '$e'.contains('insuficiente'))));
      expect(await stockOf('jabon'), 12, reason: 'no se guardó nada');
    });

    test('3 por \$10.000: la plata cuadra exacta, también con 50 paquetes', () async {
      final x = await save(soap(units: 3, packPrice: 10000, price: 4000, cost: 2000, stock: 200));
      for (final packs in [1, 7, 50]) {
        final item = CartItem(product: x, quantity: 3 * packs, packUnits: 3);
        expect(item.subtotal, 10000.0 * packs);
        // Lo que compara la nube: precio por cantidad contra lo cobrado, con 0,5 de margen
        expect((item.unitPrice * item.quantity - item.subtotal).abs(), lessThan(0.5));
      }
      final sale = (await sell([CartItem(product: x, quantity: 6, packUnits: 3)])).single;
      expect((sale.totalAmount, sale.netProfit), (20000, 8000));
      final again = (await sales.getSales(businessId: biz)).single;
      expect(again.asSold('Jabón'), (count: 2, name: 'Jabón · paquete de 3', unitPrice: 10000));
      final doc = DigitalTicketModal.buildReceipt([again]);
      expect((doc.lines.single.quantity, doc.lines.single.unitPrice, doc.lines.single.total, doc.discount), (2, 10000, 20000, 0));
    });

    test('las promociones y el precio por cantidad son solo para las sueltas', () async {
      final x = await save(soap(tiers: const [PriceTier(5, 2000)]));
      final cart = SellCart.instance
        ..wholesaleEnabled = true
        ..setPromotions([
          Promotion(id: 'promo', businessId: biz, name: 'Todo', kind: Promotion.percent, percentOff: 10, startsAt: DateTime(2020), endsAt: DateTime(2040), createdAt: now, updatedAt: now),
        ]);
      cart
        ..addPack(x)
        ..add(x);
      expect(cart.lines.first.promoDiscount, 0);
      expect((cart.lines.first.unitPrice, cart.lines.first.wholesale), (2200, false));
      expect(cart.lines.last.promoDiscount, 250);
      expect(cart.lines.last.wholesale, isFalse, reason: 'las 10 del paquete no cuentan para el escalón');
      cart.setQuantity(1, 5);
      expect((cart.lines.last.unitPrice, cart.lines.last.wholesale), (2000, true));
    });

    test('«Precio en esta venta» en un paquete', () async {
      final x = await save(soap());
      final cart = SellCart.instance..addPack(x);
      cart.setLinePrice(0, 20000 / 10);
      expect((cart.lines.single.lineDiscount, cart.total), (2000, 20000));
      final sale = (await sell(cart.lines)).single;
      expect(sale.totalAmount, 20000);
      final doc = DigitalTicketModal.buildReceipt([sale]);
      expect((doc.lines.single.listPrice, doc.lines.single.unitPrice), (22000, 20000));
    });

    test('anular devuelve todas las unidades', () async {
      final x = await save(soap());
      final sale = (await sell([CartItem(product: x, quantity: 20, packUnits: 10)])).single;
      expect(await stockOf('jabon'), 14);
      await sales.voidSale(sale, reason: 'Prueba');
      expect(await stockOf('jabon'), 34);
    });

    test('devolver una suelta de un paquete: por lo que valió dentro del paquete', () async {
      final x = await save(soap());
      final sale = (await sell([CartItem(product: x, quantity: 10, packUnits: 10)])).single;
      final back = await sales.returnSale(sale, quantity: 1, restock: true);
      expect((back.totalAmount, back.quantity), (-2200, -1));
      expect(await stockOf('jabon'), 25);
      expect(await sales.returnedQuantity(sale.id), 1);
    });

    test('fiado y pago mixto', () async {
      final x = await save(soap());
      await sell([CartItem(product: x, quantity: 10, packUnits: 10)], method: 'FIADO', customer: 'Luis');
      await sell([CartItem(product: x, quantity: 10, packUnits: 10)],
          method: 'MIXTO', split: {'EFECTIVO': 12000, 'FIADO': 10000}, customer: 'Luis');
      final debt = (await (await appDb.database).query('customers')).single['debt_balance'];
      expect(debt, 32000);
    });

    test('en espera: el paquete vuelve igual; si cambió, quedan sus unidades sueltas', () async {
      final x = await save(soap());
      final cart = SellCart.instance;
      cart.addPack(x);
      cart.add(x);
      await cart.hold();
      await cart.restore(biz);
      expect([for (final l in cart.held.single.lines) (l.packUnits, l.quantity, l.subtotal)], [(10, 10, 22000), (null, 1, 2500)]);
      await (await appDb.database).update('products', {'pack_units': 12});
      await cart.restore(biz);
      cart.resume(0);
      expect([for (final l in cart.lines) (l.packUnits, l.quantity, l.subtotal)], [(null, 10, 25000), (null, 1, 2500)]);
    });

    test('una venta en espera guardada antes de la 0.18.37 vuelve suelta', () async {
      await save(soap());
      await appDb.setSetting('held_sales_$biz', jsonEncode([
        {'at': now.toIso8601String(), 'lines': [{'product_id': 'jabon', 'quantity': 3, 'unit_price': 2500, 'auto': true}]},
      ]));
      await SellCart.instance.restore(biz);
      expect(SellCart.instance.held.single.lines.single.isPack, isFalse);
    });

    test('la cotización lleva el paquete', () async {
      final x = await save(soap());
      final q = await sales.recordQuotation(businessId: biz, items: [CartItem(product: x, quantity: 20, packUnits: 10)]);
      final Quotation saved = (await sales.getQuotations(businessId: biz)).single;
      expect((q.totalAmount, saved.items.single.packUnits), (44000, 10));
      expect(OrderSale.itemText(saved.items.single), '2 × Jabón · paquete de 10');
    });

    test('en una sede extra sale de su stock', () async {
      final db = await appDb.database;
      final x = await save(soap());
      await BranchRepository.addStock(db, businessId: biz, branchId: 'norte', productId: 'jabon', delta: 15);
      await db.insert('branches', {'id': 'norte', 'business_id': biz, 'name': 'Norte', 'status': 'ACTIVE', 'usable': 1, 'created_at': now.toIso8601String()});
      await BranchRepository.instance.use(biz, role: 'OWNER');
      await BranchRepository.instance.choose('norte');
      addTearDown(() => BranchRepository.instance.choose(null));
      await sell([CartItem(product: x.copyWith(stock: 15), quantity: 10, packUnits: 10)]);
      expect(await stockOf('jabon'), 34);
      expect((await db.query('branch_stock', where: "branch_id = 'norte'")).single['stock'], 5);
    });
  });

  group('Insumos', () {
    test('no se vende por ningún lado y no cuenta como venta por debajo del costo', () async {
      final x = await save(soap(supply: true, price: 0));
      expect(SellCart.instance.add(x), contains('insumo'));
      expect(SellCart.instance.addPack(x), contains('insumo'));
      await expectLater(sell([CartItem(product: x)]), throwsA(predicate((e) => '$e'.contains('insumo'))));
      expect((x.sellsBelowCost, x.sellsPack), (false, false));
    });
  });

  group('Avisos de stock', () {
    Future<int> low() async => (await (await appDb.database)
            .rawQuery('SELECT COUNT(*) AS n FROM products p WHERE ${StockAlerts.sqlNeedsRestock('p')}'))
        .single['n']! as int;

    test('avisa con los tres interruptores encendidos; el general calla sin borrar nada', () async {
      final x = await save(soap(minStock: 40));
      expect((x.needsRestock, await low()), (true, 1));
      await BusinessRepository.instance.updateBusiness(id: biz, stockAlerts: false);
      var read = (await ProductRepository.instance.getProductById('jabon', biz))!;
      expect((read.alertsOn, read.isLowStock, read.stockAlert, read.minStock, await low()), (false, false, true, 40, 0));
      await BusinessRepository.instance.updateBusiness(id: biz, stockAlerts: true);
      read = (await ProductRepository.instance.getProductById('jabon', biz))!;
      expect((read.needsRestock, await low()), (true, 1));
    });

    test('0 avisa solo al agotarse', () async {
      expect(soap(stock: 1).needsRestock, isFalse);
      expect(soap(stock: 0).needsRestock, isTrue);
      expect(soap(stock: 0, alert: false).needsRestock, isFalse);
      expect(soap(stock: 0, alert: false).isOutOfStock, isTrue, reason: '«Agotado» siempre se ve');
    });
  });

  group('Nube', () {
    late List<Map<String, dynamic>> sent;
    late bool migrated;
    late Map<String, List<Map<String, dynamic>>> cloud;
    const newColumns = [...LateColumns.product, ...LateColumns.business];

    SupabaseClient client() => SupabaseClient('https://nube.test', 'llave', httpClient: MockClient((r) async {
          http.Response json(Object? body, [int code = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), code,
              request: r, headers: {'content-type': 'application/json; charset=utf-8'});
          final table = r.url.pathSegments.last;
          if (r.method == 'GET') {
            final after = r.url.queryParameters.containsKey('or');
            return json(after ? [] : cloud[table] ?? []);
          }
          final body = jsonDecode(r.body);
          final row = Map<String, dynamic>.from(body is List ? body.first as Map : body as Map);
          final missing = newColumns.where(row.containsKey).firstOrNull;
          if (!migrated && missing != null) {
            return json({'code': 'PGRST204', 'message': "Could not find the '$missing' column of '$table' in the schema cache"}, 400);
          }
          sent.add(row);
          return json([{'id': 'x'}]);
        }));

    setUp(() {
      sent = [];
      cloud = {};
    });

    test('la venta sube con su paquete; sin la columna, sube igual y completa', () async {
      final row = {
        'id': 's1', 'business_id': biz, 'product_name': 'Jabón', 'quantity': 3, 'unit_price': 10000 / 3, 'total_amount': 10000.0,
        'discount_amount': 0, 'pack_units': 3, 'invoice_number': '#INV-1', 'transfer_bank': 'Nequi',
      };
      migrated = true;
      await SupabaseService.instance.sendSaleForTest(client(), row);
      expect((sent.single['pack_units'], sent.single['unit_price']), (3, 10000 / 3), reason: 'el precio por unidad no se redondea');
      migrated = false;
      sent = [];
      await SupabaseService.instance.sendSaleForTest(client(), row);
      expect((sent.single.containsKey('pack_units'), sent.single['transfer_bank'], sent.single['total_amount']), (false, 'Nequi', 10000.0));
    });

    test('nube sin migrar: el producto sube sin lo nuevo; al migrar no se pierde y se vuelve a subir', () async {
      final x = await save(soap(supply: false));
      final db = await appDb.database;
      await appDb.setSetting('cloud_sync_enabled', 'true');
      migrated = false;
      await SupabaseService.instance.sendProductForTest(client(), x.toMap());
      expect((sent.single.containsKey('pack_units'), sent.single['name'], sent.single.containsKey('stock_alert')), (false, 'Jabón', true));
      expect(await LateColumns.waiting('products'), {'jabon'});

      Map<String, dynamic> cloudRow([Map<String, dynamic> extra = const {}]) => {
            'id': 'jabon', 'business_id': biz, 'name': 'Jabón', 'sku': '770', 'category': 'Aseo', 'cost_price': 1800, 'sale_price': 2500,
            'current_stock': 34, 'min_stock_alert': 0, 'has_variants': false, 'created_at': now.toIso8601String(), ...extra,
          };
      cloud = {
        'businesses': [{'id': biz, 'user_id': 'u1', 'name': 'Tienda', 'is_deleted': 0, 'created_at': now.toIso8601String()}],
        'products': [cloudRow()],
      };
      SupabaseService.debugClient = client();
      // Bajar sin la columna: se queda lo del equipo
      await SupabaseService.instance.syncFromCloud('u1', 'ana@x.com');
      expect((await db.query('products')).single['pack_units'], 10);
      expect((await db.query('businesses')).single['stock_alerts'], 1);

      // Ya con la columna, vacía en la nube: sigue lo del equipo y queda por subir
      migrated = true;
      cloud['products'] = [cloudRow({'pack_units': null, 'pack_price': null, 'pack_code': null, 'alert_in_packs': false, 'is_supply': false})];
      await SupabaseService.instance.syncFromCloud('u1', 'ana@x.com');
      await SupabaseService.instance.waitForPendingWrites();
      expect((await db.query('products')).single['pack_units'], 10);
      expect(await LateColumns.waiting('products'), {'jabon'}, reason: 'sigue anotado hasta que el envío llegue');
      final queued = await db.query('pending_sync', where: "operation = 'upsert_product'");
      expect(sent.any((r) => r['pack_units'] == 10) || queued.any((r) => '${r['payload']}'.contains('"pack_units":10')), isTrue);
      await SupabaseService.instance.sendProductForTest(client(), (await db.query('products')).single);
      expect(await LateColumns.waiting('products'), isEmpty);
    });

    test('lo que otro equipo quitó sí se quita aquí', () async {
      await save(soap());
      final local = (await (await appDb.database).query('products')).single;
      expect(LateColumns.productToLocal({'pack_units': null, 'pack_price': null, 'pack_code': null, 'alert_in_packs': false, 'is_supply': true}, local), {
        'pack_units': null, 'pack_price': null, 'pack_code': null, 'alert_in_packs': 0, 'is_supply': 1,
      });
    });

    test('un cambio en cola de una versión vieja no borra el paquete en la nube', () {
      expect(LateColumns.productToCloud({'id': 'x', 'name': 'Jabón'}), isEmpty);
    });
  });
}
