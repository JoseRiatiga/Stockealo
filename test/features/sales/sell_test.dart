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
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/dashboard/data/home_data.dart';
import 'package:stockealo/features/products/data/product_repository.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/data/sell_cart.dart';
import 'package:stockealo/features/sales/models/cart_item.dart';
import 'package:stockealo/features/sales/models/payment_method.dart';
import 'package:stockealo/features/store/data/store_orders_repository.dart';
import 'package:stockealo/features/sales/models/quotation.dart';
import 'package:stockealo/core/services/phone_alerts_service.dart';
import 'package:stockealo/features/sales/models/sale.dart';
import 'package:stockealo/features/sales/data/promotions_repository.dart';
import 'package:stockealo/features/sales/models/promotion.dart';
import 'package:stockealo/features/sales/presentation/screens/sell_screen.dart';
import 'package:stockealo/features/pro/data/pro_service.dart';
import 'package:stockealo/features/reports/data/daily_close.dart';
import 'package:stockealo/features/customers/data/customer_repository.dart';

/// Vender (bloque 4): pago mixto, caja obligatoria, anular sin borrar y cómo se
/// ve el punto de venta. Con PREVIEW_OUT=<carpeta> guarda imágenes.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'sell-test';
  const businessId = 'biz-sell';
  final appDb = AppDatabase.instance;
  final sales = SalesRepository.instance;
  final cash = CashRegisterRepository.instance;
  final today = DateTime.now();
  var business = Business(id: businessId, userId: 'u1', name: 'Variedades Rosita', color: '#1E6B4E', createdAt: today);

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  Future<void> addProduct(String id, String name, {double price = 4200, double cost = 3000, int stock = 20, String category = 'Granos'}) async {
    final db = await appDb.database;
    final at = today.toIso8601String();
    await db.insert('products', {
      'id': id, 'business_id': businessId, 'code': 'C-$id', 'name': name, 'category': category,
      'purchase_price': cost, 'sale_price': price, 'stock': stock, 'min_stock': 5, 'created_at': at, 'updated_at': at,
    });
  }

  Future<void> setCash(bool enabled) async {
    final db = await appDb.database;
    business = business.copyWith(cashRegisterEnabled: enabled);
    await db.update('businesses', {'cash_register_enabled': enabled ? 1 : 0}, where: 'id = ?', whereArgs: [businessId]);
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_sell_');
    await databaseFactory.setDatabasesPath(dbDir.path);
  });

  setUp(() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    await appDb.useAccount(account);
    final db = await appDb.database;
    business = Business(id: businessId, userId: 'u1', name: 'Variedades Rosita', color: '#1E6B4E', createdAt: today);
    await db.insert('users', {'id': 'u1', 'email': 'rosa@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await db.insert('businesses', business.toMap());
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'rosa@x.com', name: 'Rosa Pérez', createdAt: today);
    SellCart.instance.reset();
    await addProduct('arroz', 'Arroz Diana 500 g', stock: 0);
    await addProduct('huevos', 'Huevos AA x30', price: 18900, cost: 15000, stock: 14, category: 'Lácteos y huevos');
    await addProduct('aceite', 'Aceite Premier 1 L', price: 12900, cost: 10000, stock: 3);
    await addProduct('gaseosa', 'Gaseosa 1,5 L', price: 5600, cost: 4000, stock: 48, category: 'Bebidas');
  });

  tearDown(() => AuthRepository.debugCurrentUser = null);

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  Future<List<CartItem>> items(Map<String, int> qty) async => [
        for (final e in qty.entries)
          CartItem(product: (await ProductRepository.instance.getProductById(e.key, businessId))!, quantity: e.value),
      ];

  // 0.15.0: las ventas en espera no se pierden al cerrar la app
  test('las ventas en espera se guardan en el celular y vuelven al abrir la app', () async {
    final cart = SellCart.instance;
    await cart.restore(businessId);
    final huevos = (await ProductRepository.instance.getProductById('huevos', businessId))!;
    final aceite = (await ProductRepository.instance.getProductById('aceite', businessId))!;
    cart.lines
      ..add(CartItem(product: huevos, quantity: 2))
      ..add(CartItem(product: aceite, customUnitPrice: 12000));
    cart.customer = 'Doña Marta';
    cart.hold();
    expect(cart.held, hasLength(1));
    // «Se cierra la app»: la memoria se borra y al volver se carga lo guardado
    cart.reset();
    expect(cart.held, isEmpty);
    await cart.restore(businessId);
    expect(cart.held, hasLength(1));
    final h = cart.held.single;
    expect(h.customer, 'Doña Marta');
    expect(h.lines.map((l) => '${l.product.id} x${l.quantity} ${l.unitPrice.round()}'), ['huevos x2 18900', 'aceite x1 12000']);
    // Al retomarla deja de estar en espera, también en lo guardado
    cart.resume(0);
    cart.reset();
    await cart.restore(businessId);
    expect(cart.held, isEmpty);
    cart.reset();
  });

  // 0.15.0: descuento por línea
  test('descuento de una línea: baja el total, el precio queda y la venta guarda cuánto se descontó', () async {
    await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Rosa');
    final cart = SellCart.instance;
    final huevos = (await ProductRepository.instance.getProductById('huevos', businessId))!;
    final gaseosa = (await ProductRepository.instance.getProductById('gaseosa', businessId))!;
    cart.lines
      ..add(CartItem(product: huevos, quantity: 2))
      ..add(CartItem(product: gaseosa));
    cart.setLineDiscount(0, 3800); // 10 % de 37.800
    expect(cart.lines.first.netSubtotal, 34000);
    expect(cart.total, 34000 + 5600);
    expect(cart.manualDiscount, 3800);
    // No puede pasar lo que vale la línea
    cart.setLineDiscount(1, 999999);
    expect(cart.lines[1].lineDiscount, 5600);
    cart.setLineDiscount(1, 0);
    final done = await sales.recordMultiProductSale(businessId: businessId, items: List.of(cart.lines), paymentMethod: PaymentMethod.cash);
    final line = done.firstWhere((s) => s.productId == 'huevos');
    expect(line.unitPrice, 18900, reason: 'el precio no cambia: la nube calcula el descuento');
    expect(line.totalAmount, 34000);
    final row = (await (await appDb.database).query('sales', where: 'id = ?', whereArgs: [line.id])).single;
    expect(row['discount_amount'], 3800);
    cart.reset();
  });

  // 0.15.0: cierre del día por WhatsApp
  test('el cierre del día dice ventas, ganancia y cuánto entró por cada medio', () async {
    await initializeDateFormatting('es_CO');
    await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Rosa');
    await sales.recordMultiProductSale(businessId: businessId, items: await items({'huevos': 1}), paymentMethod: PaymentMethod.cash);
    await sales.recordMultiProductSale(businessId: businessId, items: await items({'gaseosa': 2}), paymentMethod: PaymentMethod.nequi);
    final text = await DailyClose.text(business);
    expect(text, contains('*Cierre del día · Variedades Rosita*'));
    expect(text, contains('Ventas: 2'));
    expect(text, contains('• Efectivo: \$18.900'));
    expect(text, contains('• Nequi: \$11.200'));
    expect(text, contains('Ganancia:'));
  });

  // 0.15.0: devolución parcial
  test('devolución parcial: efectivo vuelve al stock y baja la caja; fiado baja la deuda; no se devuelve de más', () async {
    await setCash(true);
    final session = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Rosa');
    final venta = (await sales.recordMultiProductSale(businessId: businessId, items: await items({'gaseosa': 3}), paymentMethod: PaymentMethod.cash)).single;
    final before = (await ProductRepository.instance.getProductById('gaseosa', businessId))!.stock;
    final dev = await sales.returnSale(venta, quantity: 1, restock: true, reason: 'Venía abierta');
    expect(dev.quantity, -1);
    expect(dev.totalAmount, -5600);
    expect(dev.returnOf, venta.id);
    expect((await ProductRepository.instance.getProductById('gaseosa', businessId))!.stock, before + 1);
    expect(await sales.returnedQuantity(venta.id), 1);
    // La caja espera solo lo de 2 gaseosas
    final sum = await cash.summarize(session);
    expect(sum.expected, 11200);
    // Dañada: no vuelve al inventario
    await sales.returnSale(venta, quantity: 1, restock: false);
    expect((await ProductRepository.instance.getProductById('gaseosa', businessId))!.stock, before + 1);
    // Queda 1: no deja devolver 2
    await expectLater(sales.returnSale(venta, quantity: 2, restock: true), throwsStateError);
    // Fiado: la deuda baja lo devuelto
    final fiado = (await sales.recordMultiProductSale(
      businessId: businessId,
      items: await items({'huevos': 2}),
      paymentMethod: PaymentMethod.credit,
      customerName: 'Marta',
    )).single;
    await sales.returnSale(fiado, quantity: 1, restock: true);
    final marta = await CustomerRepository.instance.findByName(businessId, 'Marta');
    expect(marta!.debtBalance, 18900);
  });

  test('caja obligatoria: con la caja cerrada no se registra ninguna venta', () async {
    await setCash(true);
    await expectLater(
      sales.recordMultiProductSale(businessId: businessId, items: await items({'gaseosa': 1}), paymentMethod: PaymentMethod.nequi),
      throwsA(isA<CashClosedException>()),
    );
    await cash.openSession(businessId: businessId, openingAmount: 100000, openedBy: 'Rosa');
    final done = await sales.recordMultiProductSale(businessId: businessId, items: await items({'gaseosa': 1}), paymentMethod: PaymentMethod.nequi);
    expect(done.single.paymentMethod, 'NEQUI');
  });

  test('promoción 2×1 en Bebidas: Vender la aplica sola y la venta guarda cuánto descontó', () async {
    await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Rosa');
    final repo = PromotionsRepository.instance;
    final now = DateTime.now();
    final base = repo.newPromotion(businessId, name: '2×1 en gaseosas', kind: Promotion.buyXPayY);
    await repo.save(Promotion(
      id: base.id,
      businessId: businessId,
      name: base.name,
      kind: Promotion.buyXPayY,
      scope: Promotion.scopeCategory,
      category: 'Bebidas',
      startsAt: now.subtract(const Duration(days: 1)),
      endsAt: now.add(const Duration(days: 1)),
      createdAt: now,
      updatedAt: now,
    ));
    final cart = SellCart.instance..reset();
    cart.setPromotions(await repo.live(businessId));
    final gaseosa = (await ProductRepository.instance.getProductById('gaseosa', businessId))!;
    final huevos = (await ProductRepository.instance.getProductById('huevos', businessId))!;
    cart.add(gaseosa);
    cart.add(gaseosa);
    cart.add(huevos);
    expect(cart.promoDiscount, 5600, reason: 'una gaseosa de regalo; los huevos no son Bebidas');
    expect(cart.total, 5600 * 2 + 18900 - 5600);

    final done = await sales.recordMultiProductSale(businessId: businessId, items: cart.lines, paymentMethod: PaymentMethod.cash);
    final line = done.firstWhere((s) => s.productId == 'gaseosa');
    expect(line.promotionName, '2×1 en gaseosas');
    expect(line.promotionDiscount, 5600);
    expect(line.totalAmount, 5600);
    expect(done.firstWhere((s) => s.productId == 'huevos').promotionName, isNull);
    final results = await repo.results(businessId, now.subtract(const Duration(days: 1)), now.add(const Duration(days: 1)));
    expect(results.single.discount, 5600);
    cart.reset();
    cart.setPromotions(const []);
  });

  test('pedido cobrado «Por entregar» queda en la lista hasta marcarlo entregado', () async {
    await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Rosa');
    final done = await sales.recordMultiProductSale(
      businessId: businessId,
      items: await items({'gaseosa': 2, 'huevos': 1}),
      paymentMethod: PaymentMethod.cash,
      customerName: 'Ana',
      deliveryStatus: Sale.toDeliver,
      deliveryNote: 'Envío: Calle 10 # 5-20',
    );
    expect(done.every((s) => s.pendingDelivery), isTrue);
    var pending = await sales.pendingDeliveries(businessId);
    expect(pending, hasLength(1), reason: 'las dos líneas son una sola venta');
    expect(pending.single.first.deliveryNote, 'Envío: Calle 10 # 5-20');
    await sales.markDelivered(pending.single);
    pending = await sales.pendingDeliveries(businessId);
    expect(pending, isEmpty);
    // Una venta normal de mostrador no queda por entregar
    final normal = await sales.recordMultiProductSale(businessId: businessId, items: await items({'gaseosa': 1}), paymentMethod: PaymentMethod.cash);
    expect(normal.single.pendingDelivery, isFalse);
  });

  test('pedidos de la tienda: número sin ver, «Nuevo» y un solo recordatorio a las 2 horas', () async {
    final db = await appDb.database;
    final orders = StoreOrdersRepository.instance;
    final now = DateTime.now();
    Future<void> order(String id, String code, DateTime at) => db.insert('quotations', {
          'id': id, 'business_id': businessId, 'quotation_number': code, 'customer_name': 'Ana',
          'total_amount': 45000.0, 'status': 'PENDIENTE', 'created_at': at.toIso8601String(),
          'valid_until': at.add(const Duration(days: 7)).toIso8601String(), 'source': Quotation.sourceStore,
        });
    await order('o1', 'T-0001', now.subtract(const Duration(hours: 3)));
    await order('o2', 'T-0002', now.subtract(const Duration(minutes: 5)));
    expect(await orders.refreshUnseen(businessId), 2);
    expect(orders.unseen.value, 2);

    // Al abrir Cotizaciones el número se quita, pero siguen «Nuevo» y por confirmar
    await orders.markAllSeen(businessId);
    expect(await orders.refreshUnseen(businessId), 0);
    var list = await sales.getQuotations(businessId: businessId);
    expect(list.where((q) => q.isNew), hasLength(2));
    expect(await orders.pendingCount(businessId), 2);

    // El de hace 3 horas se recuerda una sola vez; el de 5 minutos todavía no
    final due = await orders.dueReminders(businessId);
    expect(due.map((d) => d.code), ['T-0001']);
    expect(await orders.dueReminders(businessId), isEmpty);

    // Abrirlo le quita «Nuevo»
    await orders.markOpened('o2');
    list = await sales.getQuotations(businessId: businessId);
    expect(list.firstWhere((q) => q.id == 'o2').isNew, isFalse);
  });

  test('un pedido hecho antes de abrir la lista pero que llegó después también cuenta (0.18.27)', () async {
    final orders = StoreOrdersRepository.instance;
    await orders.markAllSeen(businessId);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await orders.saveOrders(businessId, [
      {
        'id': 'tarde', 'code': 'T-0009', 'customer_name': 'Ana', 'total': 1000, 'lines': const <Object>[],
        'created_at': DateTime.now().toUtc().subtract(const Duration(minutes: 1)).toIso8601String(),
      },
    ]);
    expect(await orders.refreshUnseen(businessId), 1);
  });

  test('los avisos del celular vienen encendidos salvo que se apaguen', () async {
    final alerts = PhoneAlertsService.instance;
    expect(await alerts.ordersEnabled(), isTrue);
    expect(await alerts.stockAlertsEnabled(), isTrue);
    expect(await alerts.summaryEnabled(), isTrue);
    // 0.15.0: recordatorio de cerrar la caja, encendido a las 7:00 p. m.
    expect(await alerts.cashReminderEnabled(), isTrue);
    expect(await alerts.cashHour(), 19);
    await appDb.setSetting(PhoneAlertsService.cashHourKey, '21');
    expect(await alerts.cashHour(), 21);
    await appDb.setSetting(PhoneAlertsService.ordersKey, '0');
    expect(await alerts.ordersEnabled(), isFalse);
  });

  test('pago mixto: cada medio suma lo suyo y la caja solo cuenta el efectivo', () async {
    await setCash(true);
    final session = await cash.openSession(businessId: businessId, openingAmount: 100000, openedBy: 'Rosa');
    // 2 huevos (37.800) + 1 gaseosa (5.600) = 43.400: 20.000 en efectivo y 23.400 por Nequi
    final done = await sales.recordMultiProductSale(
      businessId: businessId,
      items: await items({'huevos': 2, 'gaseosa': 1}),
      paymentMethod: PaymentMethod.mixed,
      paymentSplit: {PaymentMethod.cash: 20000, PaymentMethod.nequi: 23400},
    );
    expect(done, hasLength(2));
    expect(done.map((s) => s.invoiceNumber).toSet(), hasLength(1), reason: 'las dos líneas son una sola venta');
    final summary = await cash.summarize(session);
    expect(summary.cashSales, closeTo(20000, 0.01));
    expect(summary.cashSalesCount, 1);
    expect(summary.byMethod[PaymentMethod.nequi], closeTo(23400, 0.01));
    expect(summary.expected, closeTo(120000, 0.01));

    // Si las partes no suman el total, no se registra
    await expectLater(
      sales.recordMultiProductSale(
        businessId: businessId,
        items: await items({'gaseosa': 1}),
        paymentMethod: PaymentMethod.mixed,
        paymentSplit: {PaymentMethod.cash: 1000},
      ),
      throwsA(isA<Exception>()),
    );
  });

  test('devolución de una venta mixta: sale por el medio elegido, no queda «Mixto» en negativo (0.16.4)', () async {
    await setCash(true);
    final session = await cash.openSession(businessId: businessId, openingAmount: 100000, openedBy: 'Rosa');
    final done = await sales.recordMultiProductSale(
      businessId: businessId,
      items: await items({'huevos': 2, 'gaseosa': 1}),
      paymentMethod: PaymentMethod.mixed,
      paymentSplit: {PaymentMethod.cash: 20000, PaymentMethod.nequi: 23400},
    );
    final gaseosa = done.firstWhere((s) => s.quantity == 1);
    expect(SalesRepository.refundMethods(gaseosa), [PaymentMethod.cash, PaymentMethod.nequi]);

    // Sin decir el medio, se devuelve en efectivo y la caja espera menos
    final dev = await sales.returnSale(gaseosa, quantity: 1, restock: true);
    expect(dev.paymentMethod, PaymentMethod.cash);
    var summary = await cash.summarize(session);
    expect(summary.byMethod.containsKey(PaymentMethod.mixed), isFalse);
    expect(summary.expected, closeTo(120000 - gaseosa.totalAmount, 0.01));

    // Por Nequi: baja Nequi, no la caja
    final huevos = done.firstWhere((s) => s.quantity == 2);
    final before = summary.expected;
    await sales.returnSale(huevos, quantity: 1, restock: true, refundMethod: PaymentMethod.nequi);
    summary = await cash.summarize(session);
    expect(summary.expected, closeTo(before, 0.01));
    expect(summary.byMethod[PaymentMethod.nequi], closeTo(23400 - huevos.totalAmount / 2, 0.01));
  });

  test('anular sin borrar: la venta queda en el historial y deja de contar en Inicio y en la caja', () async {
    await setCash(true);
    final session = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Rosa');
    final done = await sales.recordMultiProductSale(businessId: businessId, items: await items({'huevos': 1, 'gaseosa': 2}), paymentMethod: PaymentMethod.cash);
    expect((await HomeRepository.instance.load(businessId)).todayCount, 1);

    await sales.voidSale(done.first, reason: 'Cobro repetido');

    final listed = await sales.getSales(businessId: businessId);
    expect(listed, hasLength(2), reason: 'las dos líneas siguen en el historial');
    expect(listed.every((s) => s.isVoided && s.voidReason == 'Cobro repetido'), isTrue);
    expect((await HomeRepository.instance.load(businessId)).todayTotal, 0);
    expect((await cash.summarize(session)).cashSales, 0);
    expect((await sales.getTodaySummary(businessId))['count'], 0);
    final huevos = await ProductRepository.instance.getProductById('huevos', businessId);
    expect(huevos!.stock, 14, reason: 'el stock volvió');
  });

  test('la cuenta de Vender: suma, no pasa del stock y guarda ventas para después', () async {
    final cart = SellCart.instance;
    final huevos = (await ProductRepository.instance.getProductById('huevos', businessId))!;
    final aceite = (await ProductRepository.instance.getProductById('aceite', businessId))!;
    final arroz = (await ProductRepository.instance.getProductById('arroz', businessId))!;
    expect(cart.add(arroz), contains('no tiene stock'));
    cart.add(huevos);
    cart.add(huevos);
    for (var i = 0; i < 3; i++) {
      cart.add(aceite);
    }
    expect(cart.add(aceite), 'Solo hay 3 de Aceite Premier 1 L');
    expect(cart.units, 5);
    expect(cart.total, 2 * 18900 + 3 * 12900);
    cart.setDiscount(10000); // la ganancia es 16.500
    expect(cart.hasLoss, isFalse);
    cart.setDiscount(20000);
    expect(cart.hasLoss, isTrue, reason: 'el descuento pasa la ganancia');
    cart.hold();
    expect(cart.isEmpty, isTrue);
    expect(cart.held.single.units, 5);
    cart.resume(0);
    expect(cart.units, 5);
    expect(cart.discount, 20000);

    // 0.16.6 (hallazgo 8): con descuento de línea, el de toda la venta no pasa lo que queda
    cart.setDiscount(0);
    cart.setLineDiscount(0, 30000); // huevos: 37.800
    cart.setDiscount(1000000);
    expect(cart.discount, cart.subtotal - cart.lineDiscounts, reason: 'tope = lo que queda después de la línea');
    expect(cart.total, 0);
    cart.setLineDiscount(0, 999999);
    expect(cart.lines[0].lineDiscount, 2 * 18900, reason: 'el de línea no pasa el valor de la línea');
    expect(cart.discount, cart.subtotal - cart.lineDiscounts, reason: 'y el de toda la venta se ajusta');
    cart.clear();
  });

  // 0.18.22 (hallazgos 17, 18 y 19)
  // 0.18.26, Fase 5: el botón de Stocky escucha la cuenta y está dibujado antes que Vender
  for (final otherBusiness in [false, true]) {
    testWidgets('abrir Vender con Pro${otherBusiness ? ' y una cuenta de otro negocio' : ''} no avisa a mitad del dibujo', (tester) async {
      tester.view.physicalSize = const Size(1280, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final cart = SellCart.instance..setWholesale(false);
      ProService.instance.status.value = const ProStatus(active: true, kind: 'services', services: true);
      addTearDown(() {
        ProService.instance.status.value = ProStatus.none;
        cart.setWholesale(false);
      });
      if (otherBusiness) {
        await tester.runAsync(() async {
          final huevos = (await ProductRepository.instance.getProductById('huevos', businessId))!;
          cart.lines.add(CartItem(product: Product.fromMap({...huevos.toMap(), 'business_id': 'otro'})));
        });
      }
      final open = ValueNotifier(false);
      var heard = 0;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(
          body: Column(children: [
            ListenableBuilder(listenable: cart, builder: (_, __) => Text('avisos ${heard++}')),
            Expanded(
              child: ValueListenableBuilder(
                valueListenable: open,
                builder: (_, on, __) => on ? SellScreen(business: business, role: 'OWNER') : const SizedBox(),
              ),
            ),
          ]),
        ),
      ));
      open.value = true;
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(cart.wholesaleEnabled, isTrue, reason: 'el precio por mayor queda puesto antes de dibujar');
      if (otherBusiness) expect(cart.lines, isEmpty);
      final before = heard;
      await tester.pump();
      expect(heard, greaterThan(before), reason: 'el aviso llega después del dibujo');
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
      await tester.pump(const Duration(milliseconds: 300));
    });
  }

  testWidgets('fiar: el botón dice a quién, un nombre nuevo se crea y el aviso dice a quién se le fió', (tester) async {
    tester.view.physicalSize = const Size(1280, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> waitFor(Finder f) async {
      for (var i = 0; i < 40 && f.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await tester.runAsync(() async => SellCart.instance.add((await ProductRepository.instance.getProductById('huevos', businessId))!));
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Scaffold(body: SellScreen(business: business, role: 'OWNER')),
    ));
    await waitFor(find.text('Fiado'));
    expect(find.textContaining('Cobrar'), findsOneWidget);
    await tester.tap(find.text('Fiado'));
    await tester.pump();
    expect(find.textContaining('Fiar '), findsOneWidget);

    await tester.enterText(find.widgetWithIcon(TextField, Icons.person_outline), 'Ana Prueba');
    await tester.pump();
    expect(find.textContaining('a Ana Prueba'), findsOneWidget, reason: 'el botón');
    await waitFor(find.text('Crear cliente "Ana Prueba"'));
    await tester.tap(find.text('Crear cliente "Ana Prueba"'));
    await waitFor(find.textContaining('creado'));
    final created = await tester.runAsync(() => CustomerRepository.instance.getCustomers(businessId));
    expect(created!.map((c) => c.name), ['Ana Prueba']);

    await tester.tap(find.textContaining('Fiar '));
    await waitFor(find.textContaining('Venta registrada'));
    expect(find.textContaining('Fiado a Ana Prueba'), findsOneWidget);
    final after = await tester.runAsync(() => CustomerRepository.instance.getCustomers(businessId));
    expect(after!.single.debtBalance, 18900, reason: 'no se duplicó el cliente');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 2));
    SellCart.instance.reset();
  });

  Future<void> loadInter() async {
    final loader = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
    }
    await loader.load();
  }

  for (final (size, label) in [(const Size(1280, 860), 'computador'), (const Size(390, 844), 'celular')]) {
    for (final brightness in Brightness.values) {
      testWidgets('se ve Vender en el $label (${brightness.name})', (tester) async {
        await tester.runAsync(loadInter);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(() async {
          final huevos = (await ProductRepository.instance.getProductById('huevos', businessId))!;
          final gaseosa = (await ProductRepository.instance.getProductById('gaseosa', businessId))!;
          SellCart.instance
            ..add(huevos)
            ..add(gaseosa)
            ..add(gaseosa);
        });
        final key = GlobalKey();
        await tester.runAsync(() async {
          await tester.pumpWidget(MaterialApp(
            theme: AppTheme.build(brightness),
            home: Scaffold(body: RepaintBoundary(key: key, child: SellScreen(business: business, role: 'OWNER'))),
          ));
          await Future<void>.delayed(const Duration(milliseconds: 600));
        });
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.text('Huevos AA x30'), findsWidgets);
        expect(find.text('Sin stock'), findsOneWidget);
        if (label == 'computador') {
          expect(find.text('Cuenta'), findsOneWidget);
          expect(find.textContaining('Cobrar'), findsOneWidget);
          expect(find.text('Nequi'), findsOneWidget);
          expect(find.text('Vuelto'), findsOneWidget);
        } else {
          expect(find.textContaining('3 productos'), findsOneWidget);
        }
        final out = Platform.environment['PREVIEW_OUT'];
        if (out != null) {
          await tester.runAsync(() async {
            final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
            final image = await boundary.toImage();
            final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
            File('$out/vender_${label}_${brightness.name}.png').writeAsBytesSync(bytes!.buffer.asUint8List());
          });
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(minutes: 2));
        SellCart.instance.reset();
      });
    }
  }
}
