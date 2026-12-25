import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/permissions/permissions.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/core/utils/clock_text.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/business_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/business/presentation/active_business_scope.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/home/data/app_functions.dart';
import 'package:stockealo/features/home/navigation/app_places.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/models/cart_item.dart';
import 'package:stockealo/features/sales/models/payment_method.dart';
import 'package:stockealo/features/sales/models/quotation.dart';
import 'package:stockealo/features/sales/models/sale.dart';
import 'package:stockealo/features/sales/presentation/widgets/deliveries.dart';
import 'package:stockealo/features/sales/presentation/widgets/digital_ticket_modal.dart';
import 'package:stockealo/features/sales/presentation/widgets/order_sale.dart';
import 'package:stockealo/features/sales/presentation/widgets/quotations_list_modal.dart';
import 'package:stockealo/features/store/data/store_orders_repository.dart';
import 'package:stockealo/features/store/presentation/screens/store_orders_screen.dart';

/// 0.18.22: del pedido de la tienda a la venta, la entrega y el cobro
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'order-sale-test';
  const businessId = 'biz-orders';
  final appDb = AppDatabase.instance;
  final sales = SalesRepository.instance;
  final cash = CashRegisterRepository.instance;
  final business = Business(id: businessId, userId: 'u1', name: 'Prueba', cashRegisterEnabled: true, createdAt: DateTime(2026, 11, 1));

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_order_sale_');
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
    final now = appNow();
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Rosa', createdAt: now);
    await db.insert(
        'products',
        Product(
          id: 'p1', businessId: businessId, code: 'P1', name: 'Camiseta', category: 'Ropa', purchasePrice: 20000,
          salePrice: 35000, stock: 10, createdAt: now, updatedAt: now,
        ).toMap());
    Future<void> quote(String id, String code, String name, String source, Map<String, Object?> more) async {
      await db.insert('quotations', {
        'id': id, 'business_id': businessId, 'quotation_number': code, 'customer_name': name, 'customer_phone': '300 123 4567',
        'total_amount': 70000.0, 'status': 'PENDIENTE', 'created_at': now.subtract(const Duration(minutes: 5)).toIso8601String(),
        'source': source, ...more,
      });
      await db.insert('quotation_items', {
        'id': 'i-$id', 'quotation_id': id, 'product_id': 'p1', 'product_name': 'Camiseta', 'quantity': 2, 'unit_price': 35000.0, 'subtotal': 70000.0,
      });
    }

    await quote('o1', 'T-0012', 'Ana Gómez', Quotation.sourceStore,
        {'delivery_method': 'ENVIO', 'delivery_address': 'Calle 10 # 5-20', 'delivery_fee': 5000.0});
    await quote('q1', 'COT-0001', 'Luis', Quotation.sourceLocal, {});
  });

  tearDown(() {
    AuthRepository.debugCurrentUser = null;
    BusinessRepository.instance.activeBusinessNotifier.value = null;
    Permissions.current = Permissions.owner;
    Permissions.applyBusiness();
  });

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  Future<void> waitFor(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    // Que termine de abrirse la ventana
    await tester.pump(const Duration(milliseconds: 500));
    expect(f, findsWidgets);
  }

  Future<void> drain(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  Future<void> show(WidgetTester tester, Widget body) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: ActiveBusinessScope(child: Scaffold(body: body)),
    ));
  }

  testWidgets('pedido con domicilio: caja primero, una sola ventana, y se cobra al entregarlo', (tester) async {
    await show(tester, StoreOrdersScreen(business: business, role: 'OWNER'));
    await waitFor(tester, find.text('Ana Gómez'));
    expect(find.text('Luis'), findsNothing, reason: 'las cotizaciones propias no van aquí');
    expect(find.text('1 nuevo'), findsOneWidget);
    expect(find.text('Domicilio: Calle 10 # 5-20'), findsOneWidget);
    expect(find.text('T-0012 · hace 5 min'), findsOneWidget);

    // La caja se pide ANTES de cualquier otra pregunta
    await tester.tap(find.text('Vender'));
    await waitFor(tester, find.text('Abre la caja para vender'));
    expect(find.text('¿Cómo se entrega?'), findsNothing);
    await tester.tap(find.text('Abrir caja y empezar a vender'));
    await waitFor(tester, find.text('¿Cómo se entrega?'));

    // Una sola ventana, con la entrega ya llena
    expect(find.text('Vender pedido T-0012'), findsOneWidget);
    expect(find.text('Calle 10 # 5-20'), findsOneWidget);
    expect(find.text('5.000'), findsOneWidget);
    expect(find.text('\$75.000'), findsOneWidget, reason: 'lo que paga el cliente');
    await tester.tap(find.text('Vender \$70.000'));
    await waitFor(tester, find.text('POR COBRAR'));
    expect(find.text('\$75.000 por cobrar al entregar'), findsOneWidget, reason: 'con el domicilio');
    expect(find.text('ENVÍO A'), findsOneWidget);
    expect(find.text('DOMICILIO (PARA EL DOMICILIARIO)'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final session = (await tester.runAsync(() => cash.getOpenSession(businessId)))!;
    expect((await tester.runAsync(() => cash.summarize(session)))!.soldTotal, 0, reason: 'todavía no ha pagado');

    // Por entregar
    await show(tester, const SingleChildScrollView(child: DeliveriesSheet(businessId: businessId)));
    await waitFor(tester, find.text('Ana Gómez'));
    expect(find.text('Por cobrar'), findsOneWidget);
    expect(find.text('Domicilio'), findsOneWidget);
    expect(find.textContaining('300 123 4567'), findsOneWidget);
    expect(find.text('\$75.000'), findsOneWidget);
    for (final b in ['Enviar al domiciliario', 'Copiar', 'Ver en el mapa']) {
      expect(find.text(b), findsOneWidget);
    }
    await tester.tap(find.text('Entregado'));
    await waitFor(tester, find.text('¿Cómo pagó Ana?'));
    expect(find.text('Productos (entra a tu caja)'), findsOneWidget);
    await tester.tap(find.text('Nequi'));
    await tester.pump();
    await tester.tap(find.text('Entregado y cobrado'));
    await waitFor(tester, find.text('No hay nada por entregar.'));
    final summary = (await tester.runAsync(() => cash.summarize(session)))!;
    expect(summary.soldTotal, 70000, reason: 'el domicilio no suma');
    expect(summary.byMethod[PaymentMethod.nequi], 70000);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('sin permiso de vender no se puede cobrar al entregar', (tester) async {
    await tester.runAsync(() async {
      await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Rosa');
      final q = (await sales.getQuotations(businessId: businessId)).firstWhere((q) => q.id == 'o1');
      expect(q.isShipping, isTrue);
      final db = await appDb.database;
      final now = appNow().toIso8601String();
      await db.insert('sales', {
        'id': 's1', 'business_id': businessId, 'product_name': 'Camiseta', 'quantity': 2, 'date': now, 'total': 70000, 'total_cost': 0,
        'net_profit': 0, 'payment_method': PaymentMethod.onDelivery, 'delivery_status': Sale.toDeliver,
        'delivery_note': 'Lo recoge después', 'customer_name': 'Ana', 'created_at': now, 'is_synced': 0,
      });
    });
    Permissions.applyBusiness(custom: const {'b': (name: 'Bodega', perms: {Perm.stockAdjust})});
    Permissions.current = Permissions.customRole('b');
    expect(Permissions.mine(Perm.sell), isFalse);
    await show(tester, const SingleChildScrollView(child: DeliveriesSheet(businessId: businessId)));
    await waitFor(tester, find.text('Lo recoge'));
    expect(find.text('Enviar al domiciliario'), findsNothing);
    await tester.tap(find.text('Entregado'));
    await waitFor(tester, find.textContaining('Tu rol no puede cobrar'));
    expect(find.text('¿Cómo pagó Ana?'), findsNothing);
    await drain(tester);
  });

  testWidgets('Cotizaciones ya no muestra los pedidos de la tienda y dice «Vender»', (tester) async {
    await show(tester, const QuotationsListModal(businessId: businessId));
    await waitFor(tester, find.text('COT-0001'));
    expect(find.text('T-0012'), findsNothing);
    expect(find.text('Vender'), findsOneWidget);
    expect(find.text('Facturar'), findsNothing);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('la ventana: «Ya se lo llevó» no deja «Paga al recibir» y el domicilio pide dirección', (tester) async {
    OrderSaleChoice? result;
    final order = Quotation(id: 'x', businessId: businessId, quotationNumber: 'COT-1', totalAmount: 70000, createdAt: DateTime(2026, 12, 1));
    await show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () async => result = await Navigator.of(context).push<OrderSaleChoice>(
              MaterialPageRoute(builder: (_) => Scaffold(body: SingleChildScrollView(child: OrderSaleForm(order: order))))),
          child: const Text('abrir'),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(find.text('Paga al recibir'), findsNothing);
    await tester.tap(find.text('Domicilio'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paga al recibir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Vender \$70.000'));
    await tester.pumpAndSettle();
    expect(find.text('Escribe a dónde se lleva'), findsOneWidget);
    await tester.tap(find.text('Ya se lo llevó'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Vender \$70.000'));
    await tester.pumpAndSettle();
    expect(result, (deliveryStatus: null, deliveryNote: null, deliveryFee: 0.0, paymentMethod: PaymentMethod.cash));
  });

  group('Textos', () {
    Sale sale({String method = PaymentMethod.onDelivery, double fee = 5000, String? note}) => Sale(
          id: 's1', businessId: businessId, productId: 'p1', productName: 'Camiseta', quantity: 2, unitPrice: 35000, unitCost: 0,
          totalAmount: 70000, netProfit: 0, paymentMethod: method, customerName: 'Ana', date: DateTime(2026, 12, 23, 10),
          deliveryStatus: Sale.toDeliver, deliveryFee: fee,
          deliveryNote: note ?? Sale.deliveryNoteFor(address: 'Calle 10 # 5-20', phone: '300 123 4567'),
        );

    test('la nota de entrega guarda la dirección y el celular, también las de antes', () {
      final s = sale();
      expect(s.deliveryNote, 'Envío: Calle 10 # 5-20 · Cel. 300 123 4567');
      expect((s.isShipping, s.shippingAddress, s.deliveryPhone), (true, 'Calle 10 # 5-20', '300 123 4567'));
      final old = sale(note: 'Envío: Cra 7 # 1-2');
      expect((old.isShipping, old.shippingAddress, old.deliveryPhone), (true, 'Cra 7 # 1-2', null));
      final pickup = sale(note: Sale.deliveryNoteFor(phone: '3001234567'));
      expect((pickup.isShipping, pickup.shippingAddress, pickup.deliveryPhone), (false, '', '3001234567'));
      expect(sale(note: 'Envío').shippingAddress, '');
    });

    test('lo que recibe el domiciliario', () {
      final text = DeliveriesSheet.courierText([sale()], toCollect: 75000);
      expect(text, contains('Dirección: Calle 10 # 5-20'));
      expect(text, contains('Celular: 300 123 4567'));
      expect(text, contains('Lleva: 2 × Camiseta'));
      expect(text, contains('Cobrar: \$75.000 (\$5.000 son del domicilio)'));
      expect(DeliveriesSheet.courierText([sale(method: 'NEQUI')], toCollect: 0), contains('Ya está pagado'));
      expect(DeliveriesSheet.courierText([sale(method: 'FIADO')], toCollect: 0), contains('Va fiado'));
    });

    test('el recibo: POR COBRAR, a dónde va y el domicilio aparte', () {
      final doc = DigitalTicketModal.buildReceipt([sale()]);
      expect(doc.stamp!.label, 'POR COBRAR');
      expect(doc.total, 70000);
      final text = doc.toText('Prueba');
      expect(text, contains('Calle 10 # 5-20'));
      expect(text, contains('Domicilio (para el domiciliario)'));
      expect(text, contains('\$75.000'));
      expect(text, contains('Total a pagar'));
      expect(DigitalTicketModal.buildReceipt([sale(method: 'NEQUI')]).toText('Prueba'), contains('Total pagado'));
      // Pagado y para recoger, sin domicilio
      final paid = DigitalTicketModal.buildReceipt([sale(method: 'NEQUI', fee: 0, note: 'Lo recoge después')]);
      expect(paid.stamp!.label, 'PAGADO');
      expect(paid.toText('Prueba'), allOf(contains('Para recoger'), isNot(contains('Domicilio'))));
    });

    test('«Pedidos de la tienda» tiene su lugar y sale en el buscador', () {
      expect(AppPlace.byId(11).label, 'Pedidos de la tienda');
      expect(AppPlace.visible(role: 'OWNER', services: false).map((p) => p.id), contains(AppPlace.pedidos));
      expect(findFunctions('pedidos de la tienda', role: 'OWNER', services: false).map((f) => f.tab), contains(AppPlace.pedidos));
    });

    test('hace cuánto llegó', () {
      final now = DateTime(2026, 12, 23, 15);
      expect(agoText(now, now: now), 'ahora');
      expect(agoText(DateTime(2026, 12, 23, 14, 55), now: now), 'hace 5 min');
      expect(agoText(DateTime(2026, 12, 23, 14), now: now), 'hace 1 hora');
      expect(agoText(DateTime(2026, 12, 22, 23), now: now), startsWith('ayer'));
    });
  });

  test('dos descargas a la vez guardan el pedido una sola vez', () async {
    final db = await appDb.database;
    final order = {
      'id': 'o-doble', 'code': 'T-0009', 'customer_name': 'Pedro', 'total': 35000, 'status': 'PENDIENTE',
      'created_at': appNow().toUtc().toIso8601String(),
      'lines': [
        {'product_id': 'p1', 'name': 'Camiseta', 'quantity': 1, 'unit_price': 35000, 'subtotal': 35000},
      ],
    };
    final repo = StoreOrdersRepository.instance;
    final results = await Future.wait([repo.saveOrders(businessId, [order]), repo.saveOrders(businessId, [order])]);
    expect(results.expand((r) => r), hasLength(1), reason: 'un solo aviso de pedido nuevo');
    expect(await db.query('quotation_items', where: "quotation_id = 'o-doble'"), hasLength(1));

    // Uno que ya había quedado repetido se arregla al volver a bajar, sin avisar de nuevo
    final item = (await db.query('quotation_items', where: "quotation_id = 'o-doble'")).single;
    await db.insert('quotation_items', {...item, 'id': 'repetido'});
    expect(await repo.saveOrders(businessId, [order]), isEmpty);
    final fixed = await db.query('quotation_items', where: "quotation_id = 'o-doble'");
    expect(fixed, hasLength(1));
    expect(fixed.single['quantity'], 1);
  });

  // 0.18.23: varias personas atienden los mismos pedidos desde equipos distintos
  group('Pedidos entre equipos', () {
    final repo = StoreOrdersRepository.instance;
    tearDown(() {
      StoreOrdersRepository.debugClaim = null;
      StoreOrdersRepository.debugRelease = null;
    });

    test('lo que otro equipo vendió queda vendido aquí, y lo que eliminó se quita', () async {
      final db = await appDb.database;
      Map<String, Object> order(String id) => {
            'id': id, 'code': id, 'customer_name': id, 'total': 35000, 'created_at': appNow().toUtc().toIso8601String(),
            'lines': [
              {'product_id': 'p1', 'name': 'Camiseta', 'quantity': 1, 'unit_price': 35000, 'subtotal': 35000},
            ],
          };
      await repo.saveOrders(businessId, [order('otro-vendio'), order('otro-borro'), order('sigue'), order('vendido-aqui')]);
      await db.update('quotations', {'status': 'FACTURADA'}, where: "id = 'vendido-aqui'");

      await repo.applyCloudStatuses(businessId, {
        'otro-vendio': 'CONFIRMADO',
        'otro-borro': 'RECHAZADO',
        'sigue': 'PENDIENTE',
        // Lo que ya es venta en este equipo no se borra, diga lo que diga la nube
        'vendido-aqui': 'RECHAZADO',
        // Una cotización propia no es un pedido de la tienda
        'q1': 'CONFIRMADO',
      });

      final status = {for (final r in await db.query('quotations')) r['id']: r['status']};
      expect(status, {
        'o1': 'PENDIENTE',
        'q1': 'PENDIENTE',
        'otro-vendio': 'FACTURADA',
        'sigue': 'PENDIENTE',
        'vendido-aqui': 'FACTURADA',
      });
      expect(await db.query('quotation_items', where: "quotation_id = 'otro-borro'"), isEmpty);
      expect(await repo.pendingCount(businessId), 2);
    });

    Future<void> trySell(WidgetTester tester) async {
      await tester.runAsync(() => cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Rosa'));
      await show(tester, StoreOrdersScreen(business: business, role: 'OWNER'));
      await waitFor(tester, find.text('Ana Gómez'));
      await tester.tap(find.text('Vender'));
      await waitFor(tester, find.text('¿Cómo se entrega?'));
    }

    testWidgets('si otro ya lo vendió no se vende dos veces, y aquí queda «Vendido»', (tester) async {
      StoreOrdersRepository.debugClaim = (_) async => 'CONFIRMADO';
      await trySell(tester);
      await tester.tap(find.text('Vender \$70.000'));
      await waitFor(tester, find.text('Otra persona del equipo ya vendió este pedido.'));
      await waitFor(tester, find.text('Vendido'));
      expect(find.text('Vender'), findsNothing);
      expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, isEmpty);
      await drain(tester);
    });

    testWidgets('si otro lo eliminó tampoco se vende', (tester) async {
      StoreOrdersRepository.debugClaim = (_) async => 'RECHAZADO';
      await trySell(tester);
      await tester.tap(find.text('Vender \$70.000'));
      await waitFor(tester, find.text('Otra persona del equipo ya eliminó este pedido.'));
      expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, isEmpty);
      await drain(tester);
      final left = (await tester.runAsync(() => sales.getQuotations(businessId: businessId)))!;
      expect(left.map((q) => q.id), ['q1']);
    });

    testWidgets('apartado por este equipo, o sin conexión, se vende normal', (tester) async {
      for (final cloud in <Future<String?> Function(String)>[(_) async => 'PENDIENTE', (_) async => throw Exception('sin internet')]) {
        await tester.runAsync(() async {
          final db = await appDb.database;
          await db.delete('sales');
          await db.update('quotations', {'status': 'PENDIENTE'}, where: "id = 'o1'");
          await db.delete('cash_sessions');
        });
        StoreOrdersRepository.debugClaim = cloud;
        await trySell(tester);
        await tester.tap(find.text('Vender \$70.000'));
        await waitFor(tester, find.text('POR COBRAR'));
        expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, hasLength(1));
        await drain(tester);
      }
    });

    testWidgets('si la venta falla después de apartarlo, el pedido se suelta', (tester) async {
      final released = <String>[];
      StoreOrdersRepository.debugRelease = released.add;
      StoreOrdersRepository.debugClaim = (_) async {
        // La caja se cierra justo en ese momento
        await (await appDb.database).delete('cash_sessions');
        // y la app baja los pedidos: la nube ya lo da por vendido, pero lo apartó este equipo
        await repo.applyCloudStatuses(businessId, {'o1': 'CONFIRMADO'});
        return 'PENDIENTE';
      };
      await trySell(tester);
      await tester.tap(find.text('Vender \$70.000'));
      for (var i = 0; i < 40 && released.isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(released, ['o1']);
      final q = (await tester.runAsync(() => sales.getQuotations(businessId: businessId)))!.firstWhere((q) => q.id == 'o1');
      expect(q.status, 'PENDIENTE');
      expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, isEmpty);
      await drain(tester);
    });

    // 0.18.25: internet lento, 6 segundos sin respuesta
    group('Internet lento', () {
      const question = 'El internet está muy lento y no pudimos confirmar si otra persona ya vendió este pedido.';
      late List<String> released;
      late int tries;

      setUp(() {
        released = [];
        tries = 0;
        StoreOrdersRepository.debugRelease = released.add;
      });

      Future<void> sellSlow(WidgetTester tester, {Future<String?> Function()? second}) async {
        StoreOrdersRepository.debugClaim = (_) {
          tries++;
          return tries > 1 && second != null ? second() : Completer<String?>().future;
        };
        await trySell(tester);
        await tester.tap(find.text('Vender \$70.000'));
        for (var i = 0; i < 40 && tries == 0; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pump(const Duration(seconds: 7));
        await waitFor(tester, find.text(question));
        expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, isEmpty, reason: 'pregunta antes de vender');
      }

      testWidgets('«Intentar de nuevo» y otro ya lo vendió: no se vende', (tester) async {
        await sellSlow(tester, second: () async => 'CONFIRMADO');
        await tester.tap(find.text('Intentar de nuevo'));
        await waitFor(tester, find.text('Otra persona del equipo ya vendió este pedido.'));
        expect(tries, 2);
        expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, isEmpty);
        await drain(tester);
      });

      testWidgets('«Intentar de nuevo» y ya responde: se vende sin volver a preguntar nada', (tester) async {
        await sellSlow(tester, second: () async => 'PENDIENTE');
        await tester.tap(find.text('Intentar de nuevo'));
        await waitFor(tester, find.text('POR COBRAR'));
        expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, hasLength(1));
        expect(released, isEmpty);
        await drain(tester);
      });

      testWidgets('«Vender de todas formas» vende', (tester) async {
        await sellSlow(tester);
        await tester.tap(find.text('Vender de todas formas'));
        await waitFor(tester, find.text('POR COBRAR'));
        expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, hasLength(1));
        expect(released, isEmpty);
        await drain(tester);
      });

      testWidgets('cerrar la pregunta no vende y suelta el pedido', (tester) async {
        await sellSlow(tester);
        await tester.tapAt(const Offset(5, 5));
        for (var i = 0; i < 40 && released.isEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(released, ['o1']);
        expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, isEmpty);
        await drain(tester);
      });

      testWidgets('si se vende sin saber y la venta falla, también se suelta', (tester) async {
        await sellSlow(tester);
        await tester.runAsync(() async => (await appDb.database).delete('cash_sessions'));
        await tester.tap(find.text('Vender de todas formas'));
        for (var i = 0; i < 40 && released.isEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(released, ['o1']);
        await drain(tester);
      });
    });

    test('la venta y el pedido vendido son un solo paso: los dos o ninguno (0.18.25)', () async {
      final db = await appDb.database;
      await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Rosa');
      final product = Product.fromMap((await db.query('products', where: "id = 'p1'")).single);
      Future<List<Sale>> sell() => sales.recordMultiProductSale(
            businessId: businessId,
            items: [CartItem(product: product, quantity: 2)],
            paymentMethod: PaymentMethod.cash,
            quotationId: 'o1',
          );
      await sell();
      expect((await db.query('quotations', where: "id = 'o1'")).single['status'], 'FACTURADA');
      final stock = (await db.query('products', where: "id = 'p1'")).single['stock'];

      // La segunda vez (otra pestaña, o la app que se cerró en la mitad) no deja rastro
      await expectLater(sell(), throwsException);
      expect(await db.query('sales'), hasLength(1));
      expect((await db.query('products', where: "id = 'p1'")).single['stock'], stock);
    });

    testWidgets('un intento que llega tarde a la nube también se suelta (0.18.25)', (tester) async {
      final released = <String>[];
      StoreOrdersRepository.debugRelease = released.add;
      final q = (await tester.runAsync(() => sales.getQuotations(businessId: businessId)))!.firstWhere((q) => q.id == 'o1');
      await tester.runAsync(() async {
        final late = Completer<String?>();
        StoreOrdersRepository.debugClaim = (_) => late.future;
        expect(await repo.claim(q), OrderClaim.slow);
        await repo.release(q);
        expect(released, ['o1']);
        late.complete('PENDIENTE');
        await Future<void>.delayed(Duration.zero);
      });
      expect(released, ['o1', 'o1']);
    });

    test('no se suelta un pedido que ya es venta en este equipo (0.18.25)', () async {
      final released = <String>[];
      StoreOrdersRepository.debugRelease = released.add;
      StoreOrdersRepository.debugClaim = (_) async => 'PENDIENTE';
      final db = await appDb.database;
      final q = (await sales.getQuotations(businessId: businessId)).firstWhere((q) => q.id == 'o1');
      await repo.claim(q);
      await db.update('quotations', {'status': 'FACTURADA'}, where: "id = 'o1'");
      await repo.release(q);
      expect(released, isEmpty);

      await db.update('quotations', {'status': 'PENDIENTE'}, where: "id = 'o1'");
      await repo.claim(q);
      await repo.release(q);
      expect(released, ['o1']);
    });
  });

  testWidgets('«Por entregar»: si no se puede leer, avisa y deja reintentar (0.18.25)', (tester) async {
    Future<void> rename(String from, String to) async => (await appDb.database).execute('ALTER TABLE $from RENAME TO $to');
    await tester.runAsync(() => rename('sales', 'sales_x'));
    await show(tester, const SingleChildScrollView(child: DeliveriesSheet(businessId: businessId)));
    await waitFor(tester, find.text('No se pudo cargar lo que falta por entregar.'));
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.runAsync(() => rename('sales_x', 'sales'));
    await tester.tap(find.text('Reintentar'));
    await waitFor(tester, find.text('No hay nada por entregar.'));
    await drain(tester);
  });

  test('la talla no se repite en el pedido', () {
    QuotationItem item(String name, String? variant) => QuotationItem(
        id: 'i', quotationId: 'q', productId: 'p1', productName: name, quantity: 1, unitPrice: 35000, subtotal: 35000, variantName: variant);
    expect(OrderSale.itemName(item('Camiseta (M · Negro)', 'M · Negro')), 'Camiseta (M · Negro)');
    expect(OrderSale.itemName(item('Camiseta', 'M · Negro')), 'Camiseta (M · Negro)');
    expect(OrderSale.itemName(item('Camiseta', null)), 'Camiseta');
  });

  testWidgets('un pedido ya vendido no se puede eliminar; uno sin vender sí, con sus productos', (tester) async {
    Map<String, Object> order(String id, String name) => {
          'id': id, 'code': id, 'customer_name': name, 'total': 35000, 'created_at': appNow().toUtc().toIso8601String(),
          'lines': [
            {'product_id': 'p1', 'name': 'Camiseta', 'quantity': 1, 'unit_price': 35000, 'subtotal': 35000},
          ],
        };
    await tester.runAsync(() async {
      final db = await appDb.database;
      await db.delete('quotations');
      await db.delete('quotation_items');
      await StoreOrdersRepository.instance.saveOrders(businessId, [order('vendido', 'Vera'), order('nuevo', 'Nico')]);
      await db.update('quotations', {'status': 'FACTURADA'}, where: "id = 'vendido'");
    });
    await show(tester, StoreOrdersScreen(business: business, role: 'OWNER'));
    await waitFor(tester, find.text('Vera'));
    Finder menu(String id) => find.descendant(of: find.byKey(ValueKey('order-$id')), matching: find.byTooltip('Más opciones'));
    expect(menu('vendido'), findsNothing);
    expect(menu('nuevo'), findsOneWidget);

    await tester.runAsync(() async {
      final db = await appDb.database;
      await expectLater(sales.deleteQuotation('vendido'), throwsStateError);
      await sales.deleteQuotation('nuevo');
      expect((await db.query('quotations')).map((r) => r['id']), ['vendido']);
      expect((await db.query('quotation_items')).map((r) => r['quotation_id']), ['vendido']);
    });
  });

  test('eliminar un pedido que otro equipo ya vendió no lo borra: queda vendido (0.18.24)', () async {
    addTearDown(() => StoreOrdersRepository.debugReject = null);
    Map<String, Object> order(String id) => {
          'id': id, 'code': id, 'customer_name': 'Vera', 'total': 35000, 'created_at': appNow().toUtc().toIso8601String(),
          'lines': [
            {'product_id': 'p1', 'name': 'Camiseta', 'quantity': 1, 'unit_price': 35000, 'subtotal': 35000},
          ],
        };
    final db = await appDb.database;
    await db.delete('quotations');
    await db.delete('quotation_items');
    await StoreOrdersRepository.instance.saveOrders(businessId, [order('a'), order('b'), order('c')]);

    StoreOrdersRepository.debugReject = (_) async => 'CONFIRMADO';
    await expectLater(sales.deleteQuotation('a'), throwsStateError);
    expect((await db.query('quotations', where: "id = 'a'")).single['status'], 'FACTURADA');
    expect(await db.query('quotation_items', where: "quotation_id = 'a'"), hasLength(1));

    StoreOrdersRepository.debugReject = (_) async => 'RECHAZADO';
    await sales.deleteQuotation('b');
    // Sin internet se elimina aquí y la nube se entera después
    StoreOrdersRepository.debugReject = (_) async => throw Exception('sin internet');
    await sales.deleteQuotation('c');
    expect((await db.query('quotations')).map((r) => r['id']), ['a']);
  });
}
