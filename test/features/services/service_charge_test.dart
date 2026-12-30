import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/customers/data/customer_repository.dart';
import 'package:stockealo/features/products/data/product_repository.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/models/cart_item.dart';
import 'package:stockealo/features/sales/models/sale.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/models/order_extra.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/services/presentation/widgets/checkout_form.dart';

/// Un trabajo se cobra una sola vez y «Anular cobro» lo deshace completo (0.18.30)
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  TestWidgetsFlutterBinding.ensureInitialized();

  const account = 'service-charge-test';
  const biz = 'biz-1';
  final now = DateTime(2026, 11, 3, 15);
  final business = Business(id: biz, userId: 'u1', name: 'Prueba Lavadero', createdAt: now);
  final repo = ServicesRepository.instance;
  final sales = SalesRepository.instance;
  late Directory dbDir;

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
    dbDir = await Directory.systemTemp.createTemp('stockealo_charge_');
    await databaseFactory.setDatabasesPath(dbDir.path);
  });
  setUp(() async {
    await close();
    await AppDatabase.instance.useAccount(account);
    await (await db()).insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await (await db()).insert('businesses', business.toMap());
    await repo.saveStaff(StaffMember(id: 'andres', businessId: biz, name: 'Andrés', createdAt: now, updatedAt: now));
    await ProductRepository.instance.insertProduct(Product(
        id: 'sha', businessId: biz, code: 'SHA', name: 'Shampoo', category: 'G', purchasePrice: 5000, salePrice: 10000, stock: 10, createdAt: now, updatedAt: now));
  });
  tearDownAll(() async {
    await close();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  Future<WorkOrder> job() => repo.createOrder(
        businessId: biz,
        plate: 'ABC12D',
        customerName: 'Carlos',
        lines: const [WorkOrderLine(serviceId: 's1', name: 'Lavado', price: 30000, commissionPct: 40, staffIds: ['andres'])],
        now: now,
      );
  Future<int> stock() async => (await ProductRepository.instance.getProductById('sha', biz))!.stock;
  Future<List<Sale>> products(WorkOrder order, {int quantity = 2, String method = 'EFECTIVO'}) async => sales.recordMultiProductSale(
      businessId: biz,
      items: [CartItem(product: (await ProductRepository.instance.getProductById('sha', biz))!, quantity: quantity)],
      paymentMethod: method,
      customerName: 'Carlos',
      workOrderId: order.id);

  test('el mismo trabajo no se cobra dos veces', () async {
    final order = await job();
    await sales.recordServiceSale(order: order, paymentMethod: 'FIADO', customerName: 'Carlos', tipAmount: 2000);
    await expectLater(sales.recordServiceSale(order: order, paymentMethod: 'FIADO', customerName: 'Carlos', tipAmount: 2000), throwsException);
    expect(await sales.getSales(businessId: biz), hasLength(1));
    expect((await CustomerRepository.instance.findByName(biz, 'Carlos'))!.debtBalance, 30000);
    expect(await (await db()).query('commissions'), hasLength(2), reason: 'una comisión y una propina');
  });

  test('al cobrar, el trabajo queda pagado en el mismo paso', () async {
    final order = await job();
    final sold = await sales.recordServiceSale(order: order, paymentMethod: 'NEQUI', discountAmount: 5000, tipAmount: 2000);
    final saved = (await repo.getOrder(order.id))!;
    expect(saved.isPaid, isTrue);
    expect(saved.saleIds, [sold.single.id]);
    expect([saved.status, saved.paymentMethod, saved.total, saved.discount, saved.tip], [WorkOrder.delivered, 'NEQUI', 25000, 5000, 2000]);
  });

  test('un producto del trabajo no frena el cobro del servicio', () async {
    final order = await job();
    await products(order);
    expect(await sales.recordServiceSale(order: order, paymentMethod: 'EFECTIVO'), hasLength(1));
  });

  test('«Anular cobro» también anula los productos y deja cobrar de nuevo', () async {
    final order = await job();
    await sales.recordServiceSale(order: order, paymentMethod: 'FIADO', customerName: 'Carlos');
    await products(order, method: 'FIADO');
    expect(await stock(), 8);
    expect((await CustomerRepository.instance.findByName(biz, 'Carlos'))!.debtBalance, 50000);

    final open = await repo.reopenPaid((await repo.getOrder(order.id))!, note: 'Cobré mal');
    expect(await stock(), 10);
    expect((await CustomerRepository.instance.findByName(biz, 'Carlos'))!.debtBalance, 0);
    expect((await sales.getSales(businessId: biz)).every((s) => s.isVoided), isTrue);
    expect(open.isPaid, isFalse);

    expect(await sales.recordServiceSale(order: open, paymentMethod: 'EFECTIVO'), hasLength(1));
  });

  test('«Anular cobro» no espera a la nube: el trabajo vuelve al tablero aunque no responda', () async {
    final order = await job();
    await sales.recordServiceSale(order: order, paymentMethod: 'EFECTIVO');
    await products(order);
    await SupabaseService.instance.waitForPendingWrites();
    await AppDatabase.instance.setSetting('cloud_sync_enabled', 'true');
    final never = Completer<int>();
    SupabaseService.instance.flushForTest = () => never.future;
    addTearDown(() => SupabaseService.instance.flushForTest = null);
    final done = repo.reopenPaid((await repo.getOrder(order.id))!);
    await done.timeout(const Duration(seconds: 2), onTimeout: () => order);
    final open = (await repo.getOrder(order.id))!;
    final queued = [for (final r in await (await db()).query('pending_sync')) r['operation']];
    never.complete(0);
    await done;
    expect(open.isPaid, isFalse);
    expect(queued.where((o) => o == 'upsert_sale'), hasLength(2));
    expect(queued, contains('adjust_stock'));
    expect(queued.last, 'upsert_work_order', reason: 'el trabajo se anota de último, con todo lo demás ya anotado');
  });

  test('«Anular cobro» conserva las fotos, la garantía y lo que dejó el cliente', () async {
    final order = await repo.setExtra(await job(), const OrderExtra(photos: ['foto-1'], warrantyDays: 30, accessories: 'Llaves'));
    await sales.recordServiceSale(order: order, paymentMethod: 'EFECTIVO');
    await repo.reopenPaid((await repo.getOrder(order.id))!);
    final open = (await repo.getOrder(order.id))!;
    expect([open.extra.photos, open.extra.warrantyDays, open.extra.accessories], [['foto-1'], 30, 'Llaves']);
    expect([open.tip, open.discount, open.isPaid], [0, 0, false]);
  });

  test('los servicios de un cobro suben con el mismo número de recibo', () async {
    final created = await sales.recordServiceSale(order: await job(), paymentMethod: 'EFECTIVO');
    final saved = (await (await db()).query('sales', columns: ['invoice_number'], where: 'work_order_id IS NOT NULL')).first['invoice_number'];
    expect(saved, isNotNull);
    expect([for (final s in created) s.toMap()['invoice_number']], everyElement(saved));
  });

  test('un cobro de antes que quedó a medias se reconoce y no se repite', () async {
    final order = await job();
    final sold = await sales.recordServiceSale(order: order, paymentMethod: 'NEQUI', discountAmount: 5000, tipAmount: 2000);
    // Así quedaba si la app se cerraba entre la venta y el trabajo
    await (await db()).update('work_orders', order.toMap(), where: 'id = ?', whereArgs: [order.id]);
    final settled = await repo.settleIfCharged((await repo.getOrder(order.id))!);
    expect(settled!.saleIds, [sold.single.id]);
    expect([settled.paymentMethod, settled.total, settled.discount, settled.tip], ['NEQUI', 25000, 5000, 2000]);
    expect(await repo.settleIfCharged(await job()), isNull);
  });

  testWidgets('al cobrar se puede anotar el WhatsApp que no dejó, y uno malo avisa (0.18.32)', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    final order = (await tester.runAsync(job))!;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Scaffold(
        body: Builder(
          builder: (c) => TextButton(
            onPressed: () => CheckoutForm.open(c, order: order, business: business, staffNames: const {'andres': 'Andrés'}),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await settle();
    final field = find.byKey(const ValueKey('checkout-phone'));
    await tester.enterText(field, '300');
    await tester.tap(find.textContaining('Cobrar \$30.000'));
    await settle();
    expect(find.textContaining('Revisa el WhatsApp'), findsOneWidget);
    expect((await tester.runAsync(() => repo.getOrder(order.id)))!.isPaid, isFalse);
    await tester.pump(const Duration(seconds: 10));
    await settle();
    await tester.enterText(field, '3001112233');
    await tester.tap(find.textContaining('Cobrar \$30.000'));
    await settle();
    final saved = (await tester.runAsync(() => repo.getOrder(order.id)))!;
    expect(saved.isPaid, isTrue);
    expect(saved.customerPhone, '3001112233');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    await tester.runAsync(() => SupabaseService.instance.waitForPendingWrites());
  });

  for (final (width, finish) in [(390.0, true), (1200.0, false)]) {
    testWidgets('si falla el producto, ${finish ? 'se cobra solo lo que falta' : 'se puede terminar sin él'} ($width)', (tester) async {
      tester.view.physicalSize = Size(width, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // La base de datos corre fuera del reloj de la prueba
      Future<void> settle() async {
        for (var i = 0; i < 12; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      late WorkOrder order;
      await tester.runAsync(() async {
        order = await job();
        await (await db()).execute(
            "CREATE TRIGGER falla BEFORE INSERT ON sales WHEN NEW.product_id = 'sha' BEGIN SELECT RAISE(ABORT, 'falla de prueba'); END");
      });
      bool? charged;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (c) => TextButton(
              onPressed: () async => charged = await CheckoutForm.open(c, order: order, business: business, staffNames: const {'andres': 'Andrés'}),
              child: const Text('abrir'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('abrir'));
      await settle();
      await tester.tap(find.text('Producto'));
      await settle();
      await tester.tap(find.text('Shampoo'));
      await settle();
      await tester.tap(find.textContaining('Cobrar \$40.000'));
      await settle();
      expect(find.textContaining('El servicio ya quedó cobrado.'), findsOneWidget);
      expect(find.text('Producto'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.runAsync(() async => (await db()).execute('DROP TRIGGER falla'));
      await tester.pump(const Duration(seconds: 10)); // se va el aviso
      await settle();
      await tester.tap(find.text(finish ? 'Cobrar lo que falta: \$10.000' : 'Terminar sin cobrar lo demás'));
      await settle();
      expect(charged, isTrue);
      await tester.runAsync(() async {
        final all = await sales.getSales(businessId: biz);
        expect(all.where((s) => s.isService), hasLength(1), reason: 'el servicio se cobró una vez');
        expect(all.where((s) => !s.isService), hasLength(finish ? 1 : 0));
        expect(await stock(), finish ? 9 : 10);
        await SupabaseService.instance.waitForPendingWrites();
      });
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    });
  }
}
