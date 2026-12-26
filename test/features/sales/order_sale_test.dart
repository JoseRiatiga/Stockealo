import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
import 'package:stockealo/features/store/data/store_order_claims.dart';
import 'package:stockealo/features/store/data/store_orders_repository.dart';
import 'package:stockealo/features/store/presentation/screens/store_orders_screen.dart';
import 'package:stockealo/features/store/presentation/widgets/twice_sold.dart';
import 'package:stockealo/features/team/data/activity_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;

CloudOrder _cloud(String status, [OrderHold? hold]) => (status: status, hold: hold);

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
        'otro-vendio': _cloud('CONFIRMADO'),
        'otro-borro': _cloud('RECHAZADO'),
        'sigue': _cloud('PENDIENTE'),
        // Lo que ya es venta en este equipo no se borra, diga lo que diga la nube
        'vendido-aqui': _cloud('RECHAZADO'),
        // Una cotización propia no es un pedido de la tienda
        'q1': _cloud('CONFIRMADO'),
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
      StoreOrdersRepository.debugClaim = (_) async => _cloud('CONFIRMADO');
      await trySell(tester);
      await tester.tap(find.text('Vender \$70.000'));
      await waitFor(tester, find.text('Otra persona del equipo ya vendió este pedido.'));
      await waitFor(tester, find.text('Vendido'));
      expect(find.text('Vender'), findsNothing);
      expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, isEmpty);
      await drain(tester);
    });

    testWidgets('si otro lo eliminó tampoco se vende', (tester) async {
      StoreOrdersRepository.debugClaim = (_) async => _cloud('RECHAZADO');
      await trySell(tester);
      await tester.tap(find.text('Vender \$70.000'));
      await waitFor(tester, find.text('Otra persona del equipo ya eliminó este pedido.'));
      expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, isEmpty);
      await drain(tester);
      final left = (await tester.runAsync(() => sales.getQuotations(businessId: businessId)))!;
      expect(left.map((q) => q.id), ['q1']);
    });

    testWidgets('apartado por este equipo, o sin conexión, se vende normal', (tester) async {
      for (final cloud in <Future<CloudOrder?> Function(String)>[(_) async => _cloud('PENDIENTE'), (_) async => throw Exception('sin internet')]) {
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
        await repo.applyCloudStatuses(businessId, {'o1': _cloud('CONFIRMADO')});
        return _cloud('PENDIENTE');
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

      Future<void> sellSlow(WidgetTester tester, {Future<CloudOrder?> Function()? second}) async {
        StoreOrdersRepository.debugClaim = (_) {
          tries++;
          return tries > 1 && second != null ? second() : Completer<CloudOrder?>().future;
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
        await sellSlow(tester, second: () async => _cloud('CONFIRMADO'));
        await tester.tap(find.text('Intentar de nuevo'));
        await waitFor(tester, find.text('Otra persona del equipo ya vendió este pedido.'));
        expect(tries, 2);
        expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, isEmpty);
        await drain(tester);
      });

      testWidgets('«Intentar de nuevo» y ya responde: se vende sin volver a preguntar nada', (tester) async {
        await sellSlow(tester, second: () async => _cloud('PENDIENTE'));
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
        final late = Completer<CloudOrder?>();
        StoreOrdersRepository.debugClaim = (_) => late.future;
        expect(await repo.claim(q), OrderClaim.slow);
        await repo.release(q);
        expect(released, ['o1']);
        late.complete(_cloud('PENDIENTE'));
        await Future<void>.delayed(Duration.zero);
      });
      expect(released, ['o1', 'o1']);
    });

    test('no se suelta un pedido que ya es venta en este equipo (0.18.25)', () async {
      final released = <String>[];
      StoreOrdersRepository.debugRelease = released.add;
      StoreOrdersRepository.debugClaim = (_) async => _cloud('PENDIENTE');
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

  // 0.18.27: apartado en otro equipo no es vendido
  group('Apartado en otro equipo', () {
    final repo = StoreOrdersRepository.instance;
    OrderHold juan(Duration ago) => (mark: 'equipoB:9', by: 'juan@x.com', at: DateTime.now().toUtc().subtract(ago));

    setUp(() async {
      await (await appDb.database).insert('business_members', {
        'id': 'm2', 'business_id': businessId, 'email': 'Juan@x.com', 'name': 'Juan', 'role': 'CASHIER', 'created_at': '2026-11-01',
      });
    });
    tearDown(() {
      StoreOrdersRepository.debugClaim = null;
      StoreOrdersRepository.debugReject = null;
      StoreOrdersRepository.debugReleaseHeld = null;
    });

    Future<Quotation> o1() async => (await sales.getQuotations(businessId: businessId)).firstWhere((q) => q.id == 'o1');

    // La nube, con un solo pedido
    late Map<String, dynamic> cloud;
    Future<void> catchUp() async {
      final client = SupabaseClient('https://nube.test', 'llave', httpClient: MockClient((r) async {
        return http.Response(jsonEncode([cloud]), 200, request: r, headers: {'content-type': 'application/json'});
      }));
      await repo.catchUp(client, businessId, {if (cloud['status'] == 'PENDIENTE') 'o1'});
    }

    test('se aparta, se suelta y se vende: este equipo se corrige solo cada vez', () async {
      cloud = {
        'id': 'o1', 'status': 'CONFIRMADO', 'claimed_by': 'equipoB:9', 'claimed_email': 'juan@x.com',
        'claimed_at': DateTime.now().toUtc().toIso8601String(),
      };
      await catchUp();
      var q = await o1();
      expect((q.status, q.isHeld, q.isNew, q.heldBy), ('PENDIENTE', true, false, 'juan@x.com'));
      expect(q.heldAt!.difference(appNow()).inMinutes.abs(), 0, reason: 'con la hora del negocio');
      expect(await repo.pendingCount(businessId), 0);
      expect(await repo.refreshUnseen(businessId), 0);
      expect(await repo.dueReminders(businessId, now: appNow().add(const Duration(hours: 5))), isEmpty);

      // La venta falló y lo soltó
      cloud = {'id': 'o1', 'status': 'PENDIENTE', 'claimed_by': null};
      await catchUp();
      q = await o1();
      expect((q.status, q.isHeld, q.heldBy, q.heldAt), ('PENDIENTE', false, null, null));
      expect(await repo.pendingCount(businessId), 1);

      cloud = {'id': 'o1', 'status': 'CONFIRMADO', 'claimed_by': 'equipoB:9'};
      await catchUp();
      expect((await o1()).isHeld, isTrue);
      cloud = {'id': 'o1', 'status': 'CONFIRMADO', 'claimed_by': null};
      await catchUp();
      q = await o1();
      expect((q.status, q.isHeld), ('FACTURADA', false));
    });

    test('un equipo que ya lo vendió sin internet no lo vuelve a ofrecer', () async {
      final db = await appDb.database;
      await db.update('quotations', {'status': 'FACTURADA'}, where: "id = 'o1'");
      for (final state in [_cloud('PENDIENTE'), _cloud('CONFIRMADO', juan(Duration.zero)), _cloud('RECHAZADO')]) {
        await repo.applyCloudStatuses(businessId, {'o1': state});
        final q = await o1();
        expect((q.status, q.isHeld), ('FACTURADA', false));
      }
    });

    testWidgets('justo al vender lo apartó otro: dice quién y no se vende', (tester) async {
      StoreOrdersRepository.debugClaim = (_) async => _cloud('CONFIRMADO', juan(Duration.zero));
      await tester.runAsync(() => cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Rosa'));
      await show(tester, StoreOrdersScreen(business: business, role: 'CASHIER'));
      await waitFor(tester, find.text('Vender'));
      await tester.tap(find.text('Vender'));
      await waitFor(tester, find.text('¿Cómo se entrega?'));
      await tester.tap(find.text('Vender \$70.000'));
      await waitFor(tester, find.text('Juan tiene apartado este pedido. Si no lo vende, vuelve a quedar por vender.'));
      await waitFor(tester, find.text('Apartado en otro equipo'));
      expect(find.text('Vendido'), findsNothing);
      expect(find.text('Vender'), findsNothing);
      expect(find.byTooltip('Más opciones'), findsNothing, reason: 'tampoco se elimina');
      expect((await tester.runAsync(() => sales.getSales(businessId: businessId)))!, isEmpty);
      await drain(tester);
    });

    test('eliminar uno que apartó otro no lo borra', () async {
      StoreOrdersRepository.debugReject = (_) async => _cloud('CONFIRMADO', juan(Duration.zero));
      await expectLater(sales.deleteQuotation('o1'), throwsA(isA<StateError>().having((e) => e.message, 'mensaje', startsWith('Juan tiene apartado'))));
      expect((await o1()).isHeld, isTrue);
    });

    test('sin respuesta de la nube, uno que ya se veía apartado no se elimina', () async {
      StoreOrdersRepository.debugReject = (_) async => null;
      await repo.applyCloudStatuses(businessId, {'o1': _cloud('CONFIRMADO', juan(Duration.zero))});
      await expectLater(sales.deleteQuotation('o1'), throwsA(isA<StateError>()));
      expect((await o1()).isHeld, isTrue);
    });

    test('un equipo que estaba cerrado cuando llegó el pedido también ve quién lo apartó', () async {
      late Uri asked;
      var rows = <Map<String, dynamic>>[];
      final client = SupabaseClient('https://nube.test', 'llave', httpClient: MockClient((r) async {
        if (r.url.queryParameters.containsKey('or')) asked = r.url;
        final only = r.url.queryParameters['id'];
        final found = [for (final o in rows) if (only == null || only.contains(o['id'] as String)) o];
        return http.Response(jsonEncode(found), 200, request: r, headers: {'content-type': 'application/json'});
      }));
      Map<String, dynamic> order(String id, String status, String? mark) => {
            'id': id, 'code': 'T-$id', 'customer_name': 'Ana', 'total': 35000, 'status': status, 'claimed_by': mark,
            'claimed_email': mark == null ? null : 'juan@x.com', 'claimed_at': DateTime.now().toUtc().toIso8601String(),
            'created_at': DateTime.now().toUtc().toIso8601String(),
            'lines': [{'product_id': 'p1', 'name': 'Camiseta', 'quantity': 1, 'unit_price': 35000}],
          };
      Future<Quotation?> local(String id) async =>
          (await sales.getQuotations(businessId: businessId)).where((q) => q.id == id).firstOrNull;

      rows = [order('n1', 'PENDIENTE', null), order('n2', 'CONFIRMADO', 'equipoB:9')];
      final added = await repo.downloadFrom(client, businessId);
      expect(asked.queryParameters['or'], '(status.eq.PENDIENTE,and(status.eq.CONFIRMADO,claimed_by.not.is.null))');
      expect(added.map((o) => o.id), ['n1'], reason: 'el apartado no se anuncia como nuevo');
      final held = (await local('n2'))!;
      expect((held.isHeld, held.isNew, held.heldBy, held.items.length), (true, false, 'juan@x.com', 1));
      expect((await local('n1'))!.isHeld, isFalse);

      // Lo soltaron: aquí queda por vender, sin repetirse
      rows = [order('n1', 'PENDIENTE', null), order('n2', 'PENDIENTE', null)];
      expect(await repo.downloadFrom(client, businessId), isEmpty);
      final free = (await local('n2'))!;
      expect((free.isHeld, free.isNew, free.items.length), (false, true, 1));

      // Lo que apartó este mismo equipo no se vuelve a crear
      final device = await appDb.getSetting('order_claim_device');
      rows = [order('n3', 'CONFIRMADO', '$device:1')];
      await repo.downloadFrom(client, businessId);
      expect(await local('n3'), isNull);
    });

    testWidgets('el cajero ve quién lo tiene pero no lo suelta; el dueño, solo después de una hora', (tester) async {
      await tester.runAsync(() => repo.applyCloudStatuses(businessId, {'o1': _cloud('CONFIRMADO', juan(const Duration(hours: 2, minutes: 31)))}));
      await show(tester, StoreOrdersScreen(business: business, role: 'CASHIER'));
      await waitFor(tester, find.textContaining('Lo apartó Juan'));
      expect(find.text('Si no lo vende, vuelve solo a quedar por vender.'), findsOneWidget);
      expect(find.text('Soltar pedido'), findsNothing);
      expect(find.text('Ver pedido'), findsOneWidget);
      await drain(tester);

      await show(tester, StoreOrdersScreen(business: business, role: 'OWNER'));
      await waitFor(tester, find.text('Soltar pedido'));
      expect(find.text('Lleva 2 horas y media apartado.'), findsOneWidget);
      await drain(tester);

      await tester.runAsync(() => repo.applyCloudStatuses(businessId, {'o1': _cloud('CONFIRMADO', juan(const Duration(minutes: 20)))}));
      await show(tester, StoreOrdersScreen(business: business, role: 'ADMIN'));
      await waitFor(tester, find.textContaining('Lo puedes soltar desde la'));
      expect(find.text('Soltar pedido'), findsNothing);
      await drain(tester);
    });

    testWidgets('soltarlo avisa del riesgo, queda por vender y se anota en la actividad', (tester) async {
      final asked = <(String, String)>[];
      StoreOrdersRepository.debugReleaseHeld = (id, mark) async {
        asked.add((id, mark));
        return 'RELEASED';
      };
      await tester.runAsync(() => repo.applyCloudStatuses(businessId, {'o1': _cloud('CONFIRMADO', juan(const Duration(hours: 3)))}));
      await show(tester, StoreOrdersScreen(business: business, role: 'OWNER'));
      await waitFor(tester, find.text('Soltar pedido'));
      await tester.tap(find.text('Soltar pedido'));
      await waitFor(tester, find.text('¿Soltar el pedido T-0012?'));
      expect(find.textContaining('Pregúntale a Juan antes de soltarlo.', findRichText: true), findsOneWidget);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(asked, isEmpty);

      await tester.tap(find.text('Soltar pedido'));
      await waitFor(tester, find.text('¿Soltar el pedido T-0012?'));
      await tester.tap(find.text('Soltar pedido').last);
      await waitFor(tester, find.text('Soltaste el pedido T-0012. Ya se puede vender.'));
      await waitFor(tester, find.text('Vender'));
      expect(asked, [('o1', 'equipoB:9')]);
      await drain(tester);
      final log = (await tester.runAsync(() async => (await appDb.database).query('activity_log')))!;
      expect(log.map((r) => (r['action'], r['summary'])),
          contains((ActivityAction.orderRelease, 'Soltó el pedido T-0012, que tenía apartado Juan')));
    });

    test('la nube dice que no, o no responde: el pedido sigue como estaba', () async {
      Future<void> hold() => repo.applyCloudStatuses(businessId, {'o1': _cloud('CONFIRMADO', juan(const Duration(hours: 3)))});
      for (final (answer, result) in [('TOO_SOON', HeldRelease.tooSoon), ('CHANGED', HeldRelease.changed), (null, HeldRelease.failed)]) {
        await hold();
        StoreOrdersRepository.debugReleaseHeld = (_, __) async => answer;
        expect(await repo.releaseHeld(await o1()), result);
        expect((await o1()).isHeld, isTrue);
      }
      StoreOrdersRepository.debugReleaseHeld = (_, __) async => throw Exception('sin internet');
      expect(await repo.releaseHeld(await o1()), HeldRelease.failed);
      // Lo vendieron justo antes
      StoreOrdersRepository.debugReleaseHeld = (_, __) async => 'SOLD';
      expect(await repo.releaseHeld(await o1()), HeldRelease.sold);
      expect((await o1()).status, 'FACTURADA');
    });
  });

  // 0.18.27: dos ventas del mismo pedido
  group('Vendido dos veces', () {
    var n = 0;
    // Una venta del pedido, como la que baja de otro equipo
    Future<void> sale(String invoice, {String id = '', String seller = 'Rosa', int quantity = 2, String? note, String? returnOf}) async {
      await (await appDb.database).insert('sales', {
        'id': id.isEmpty ? 's${n++}' : id, 'business_id': businessId, 'product_id': 'p1', 'product_name': 'Camiseta', 'quantity': quantity,
        'total': 35000.0 * quantity, 'total_cost': 20000.0 * quantity, 'net_profit': 15000.0 * quantity, 'payment_method': 'EFECTIVO',
        'seller_name': seller, 'date': appNow().toIso8601String(), 'created_at': appNow().toIso8601String(), 'invoice_number': invoice,
        'notes': note ?? 'Pedido T-0012 de la tienda', 'return_of': returnOf,
      });
    }

    test('dos recibos del mismo pedido sí; líneas, anuladas, devueltas y otras ventas no', () async {
      Future<List<String>> codes() async => [for (final o in await sales.ordersSoldTwice(businessId)) o.code];
      await sale('#A', id: 'a1');
      await sale('#A', id: 'a2');
      expect(await codes(), isEmpty, reason: 'dos productos de una sola venta');
      await sale('#B', note: 'Pedido T-0013 de la tienda');
      await sale('#C', note: '');
      await sale('#D', note: '');
      expect(await codes(), isEmpty);

      await sale('#E', id: 'e1', seller: 'Juan');
      final twice = (await sales.ordersSoldTwice(businessId)).single;
      expect(twice.code, 'T-0012');
      expect(twice.sales.map((l) => l.length), [2, 1]);

      // Devuelta entera ya no sobra
      await sale('#E', quantity: -2, note: 'Devolución', returnOf: 'e1');
      expect(await codes(), isEmpty);
      final db = await appDb.database;
      await db.delete('sales', where: "return_of = 'e1'");
      expect(await codes(), ['T-0012']);
      await db.update('sales', {'voided_at': '2026-12-26T10:00:00'}, where: "id = 'e1'");
      expect(await codes(), isEmpty);

      // Solo lo de los últimos 90 días
      Future<void> agedBy(int days) =>
          db.update('sales', {'voided_at': null, 'date': appNow().subtract(Duration(days: days)).toIso8601String()});
      await agedBy(80);
      expect(await codes(), ['T-0012']);
      await agedBy(100);
      expect(await codes(), isEmpty);
    });

    test('avisa una sola vez, y solo al dueño y al administrador', () async {
      final told = <String>[];
      OrderAlerts.onSoldTwice = told.add;
      addTearDown(() => OrderAlerts.onSoldTwice = null);
      await sale('#A');
      await sale('#B');
      Permissions.current = Permissions.cashier;
      await StoreOrdersRepository.instance.pull(businessId);
      expect(told, isEmpty);
      Permissions.current = Permissions.admin;
      await StoreOrdersRepository.instance.pull(businessId);
      await StoreOrdersRepository.instance.pull(businessId);
      expect(told, ['T-0012']);
    });

    test('si cambian de negocio mientras se baja, el aviso no se le pega al otro', () async {
      final here = <String>[], other = <String>[];
      OrderAlerts.onSoldTwice = here.add;
      addTearDown(() => OrderAlerts.onSoldTwice = null);
      Permissions.current = Permissions.admin;
      await sale('#A');
      await sale('#B');
      final pulling = StoreOrdersRepository.instance.pull(businessId);
      OrderAlerts.onSoldTwice = other.add;
      await pulling;
      expect([here, other], [['T-0012'], isEmpty]);
    });

    testWidgets('el aviso lleva a las dos ventas, y al anular una desaparece', (tester) async {
      await tester.runAsync(() async {
        await sale('#A', id: 'a1');
        await sale('#E', id: 'e1', seller: 'Juan');
        await (await appDb.database).update('quotations', {'status': 'FACTURADA'}, where: "id = 'o1'");
      });
      await show(tester, StoreOrdersScreen(business: business, role: 'CASHIER'));
      await waitFor(tester, find.text('Vendido'));
      expect(find.byType(TwiceSoldCard), findsNothing);
      await drain(tester);

      await show(tester, StoreOrdersScreen(business: business, role: 'OWNER'));
      await waitFor(tester, find.text('El pedido T-0012 se vendió dos veces'));
      expect(find.text('Vendido dos veces'), findsOneWidget);
      await tester.tap(find.text('Ver las dos ventas'));
      await waitFor(tester, find.text('Vendió Juan'));
      expect(find.text('Vendió Rosa'), findsOneWidget);
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('sale-e1')), matching: find.text('Anular esta venta')));
      await waitFor(tester, find.text('Cobro repetido'));
      await tester.tap(find.text('Cobro repetido'));
      await tester.pump();
      await tester.tap(find.text('Anular venta'));
      await waitFor(tester, find.text('Venta anulada. El stock volvió al inventario.'));
      await waitFor(tester, find.text('Vendido'));
      for (var i = 0; i < 40 && find.text('Dos ventas del pedido T-0012').evaluate().isNotEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Dos ventas del pedido T-0012'), findsNothing, reason: 'el panel se cierra solo');
      expect(find.text('El pedido T-0012 se vendió dos veces'), findsNothing);
      expect(find.byType(StoreOrdersScreen), findsOneWidget);
      final rows = (await tester.runAsync(() async => (await appDb.database).query('sales')))!;
      expect({for (final r in rows) r['id']: r['voided_at'] != null}, {'a1': false, 'e1': true});
      await drain(tester);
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

    StoreOrdersRepository.debugReject = (_) async => _cloud('CONFIRMADO');
    await expectLater(sales.deleteQuotation('a'), throwsStateError);
    expect((await db.query('quotations', where: "id = 'a'")).single['status'], 'FACTURADA');
    expect(await db.query('quotation_items', where: "quotation_id = 'a'"), hasLength(1));

    StoreOrdersRepository.debugReject = (_) async => _cloud('RECHAZADO');
    await sales.deleteQuotation('b');
    // Sin internet se elimina aquí y la nube se entera después
    StoreOrdersRepository.debugReject = (_) async => throw Exception('sin internet');
    await sales.deleteQuotation('c');
    expect((await db.query('quotations')).map((r) => r['id']), ['a']);
  });
}
