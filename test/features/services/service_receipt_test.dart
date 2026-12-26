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
import 'package:stockealo/features/business/data/business_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/business/presentation/active_business_scope.dart';
import 'package:stockealo/features/customers/data/customer_repository.dart';
import 'package:stockealo/features/products/data/product_repository.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/models/cart_item.dart';
import 'package:stockealo/features/sales/models/sale.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/services/presentation/widgets/service_receipt.dart';

/// El recibo al cobrar un servicio (0.18.29)
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  TestWidgetsFlutterBinding.ensureInitialized();

  const account = 'service-receipt-test';
  const biz = 'biz-1';
  final now = DateTime(2026, 11, 3, 15);
  final business = Business(id: biz, userId: 'u1', name: 'Prueba Lavadero', createdAt: now);
  final repo = ServicesRepository.instance;
  final sales = SalesRepository.instance;
  final shot = GlobalKey();
  late Directory dbDir;

  Future<Database> db() => AppDatabase.instance.database;
  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  Future<void> close() async {
    await SupabaseService.instance.waitForPendingWrites();
    await AppDatabase.instance.useAccount(null);
    await AppDatabase.instance.close();
    await deleteDbFile();
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_receipt_');
    await databaseFactory.setDatabasesPath(dbDir.path);
    final loader = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
    }
    await loader.load();
    await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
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

  const lines = [
    WorkOrderLine(serviceId: 's1', name: 'Lavado completo', price: 30000, staffIds: ['andres']),
    WorkOrderLine(serviceId: 's2', name: 'Aspirado', price: 20000, staffIds: ['andres']),
  ];

  /// Lo mismo que hace «Cobrar», en el mismo orden
  Future<Sale> pay({String method = 'EFECTIVO', double discount = 0, double tip = 0, int products = 0, double deposit = 0, Map<String, double>? split}) async {
    final order = await repo.createOrder(businessId: biz, plate: 'ABC12D', customerName: 'Carlos Pérez', customerPhone: '3001234567', lines: lines, now: now);
    final sold = await sales.recordServiceSale(
        order: order, paymentMethod: method, customerName: 'Carlos Pérez', discountAmount: discount, tipAmount: tip, paymentSplit: split, staffNames: const {'andres': 'Andrés'});
    await repo.markPaid(order, saleIds: [for (final s in sold) s.id], paymentMethod: method, total: 50000 - discount, discount: discount, tip: tip);
    if (deposit > 0) {
      final c = (await CustomerRepository.instance.findByName(biz, 'Carlos Pérez'))!;
      await CustomerRepository.instance
          .recordPayment(customerId: c.id, businessId: biz, amount: deposit, paymentMethod: 'EFECTIVO', notes: ServiceReceipt.depositNote(order), debtBranchId: null);
    }
    if (products > 0) {
      final sha = (await ProductRepository.instance.getProductById('sha', biz))!;
      await sales.recordMultiProductSale(
          businessId: biz, items: [CartItem(product: sha, quantity: products)], paymentMethod: method == 'MIXTO' ? 'EFECTIVO' : method, customerName: 'Carlos Pérez', workOrderId: order.id);
    }
    return (await sales.getSaleById(sold.last.id))!;
  }

  test('servicios, producto, descuento y propina: cada uno en su renglón', () async {
    final doc = (await ServiceReceipt.of(await pay(method: 'NEQUI', discount: 5000, tip: 4000, products: 1)))!.document();
    expect([for (final l in doc.lines) (l.name, l.total)], [('Lavado completo', 30000), ('Aspirado', 20000), ('Shampoo', 10000)]);
    expect([doc.subtotal, doc.discount, doc.total], [60000, 5000, 55000]);
    expect(doc.sellerName, 'Andrés');
    expect(doc.stamp!.label, 'PAGADO');
    expect(doc.paymentMethod, 'Nequi');
    final text = doc.toText('Prueba Lavadero');
    expect(text, contains('Placa: ABC12D'));
    expect(text, contains('Propina para Andrés: \$4.000'));
    expect(text, contains('Pagó en total: \$59.000'));
    expect(text, contains('¡Gracias por tu visita!'));
  });

  test('pago mixto con producto: suma lo que entró por cada medio', () async {
    final doc = (await ServiceReceipt.of(await pay(method: 'MIXTO', split: {'EFECTIVO': 20000, 'NEQUI': 30000}, products: 1)))!.document();
    expect(doc.paymentMethod, 'Mixto');
    expect({for (final r in doc.after) r.label.trim(): r.value}, {'Efectivo': '\$30.000', 'Nequi': '\$30.000'});
  });

  test('fiado con abono y producto: lo que abonó y lo que queda debiendo', () async {
    final receipt = (await ServiceReceipt.of(await pay(method: 'FIADO', deposit: 20000, products: 1)))!;
    expect(receipt.deposit, 20000);
    // Al abrirlo después: lo que quedó de este cobro
    expect({for (final r in receipt.document().after) r.label: r.value}, {'Abonó hoy': '\$20.000', 'Queda debiendo': '\$40.000'});
    expect((await CustomerRepository.instance.findByName(biz, 'Carlos Pérez'))!.debtBalance, 40000, reason: 'es lo mismo que dice su cuenta');
    // Si ya debía de antes, recién cobrado dice el total
    expect(receipt.document(debtAfter: 70000).stamp!.detail, 'Debe \$70.000');
  });

  test('el producto sale del inventario, no se vuelve servicio y sigue en su venta', () async {
    await pay(products: 2);
    final all = await sales.getSales(businessId: biz);
    final product = all.singleWhere((s) => s.productId == 'sha');
    expect(product.isService, isFalse);
    expect(product.workOrderId, isNotNull);
    expect(product.invoiceNumber, isNot(all.firstWhere((s) => s.isService).invoiceNumber));
    expect((await ProductRepository.instance.getProductById('sha', biz))!.stock, 8);
    expect(await ServiceReceipt.of(product), isNull, reason: 'su comprobante es el de una venta');
  });

  test('anulado: el sello lo dice y no suma la propina', () async {
    final sale = await pay(tip: 4000);
    await sales.voidSale(sale, reason: 'Prueba');
    final doc = (await ServiceReceipt.of((await sales.getSaleById(sale.id))!))!.document();
    expect(doc.stamp!.label, 'ANULADA');
    expect(doc.lines, hasLength(2));
    expect(doc.after, isEmpty);
  });

  test('si se anula y se vuelve a cobrar, el recibo no junta los dos cobros', () async {
    final first = await pay(products: 1);
    final order = (await repo.getOrder(first.workOrderId!))!;
    final open = await repo.reopenPaid(order);
    final sold = await sales.recordServiceSale(order: open, paymentMethod: 'EFECTIVO');
    await repo.markPaid(open, saleIds: [for (final s in sold) s.id], paymentMethod: 'EFECTIVO', total: 50000);
    final receipt = (await ServiceReceipt.of((await sales.getSaleById(sold.first.id))!))!;
    expect(receipt.products, isEmpty);
    expect(receipt.total, 50000);
    expect(await ServiceReceipt.of((await sales.getSaleById(first.id))!), isNull);
  });

  group('en pantalla', () {
    final order = WorkOrder(
        id: 'o', businessId: biz, number: '3', plate: 'ABC12D', customerName: 'Carlos Pérez', customerPhone: '3001234567', lines: lines, tip: 5000, saleIds: const ['a', 'b'], createdAt: now, updatedAt: now);
    Sale line(String id, String service, String name, double total) => Sale(
        id: id, businessId: biz, productId: '', productName: name, quantity: 1, unitPrice: total, unitCost: 0, totalAmount: total, netProfit: 0, paymentMethod: 'NEQUI',
        date: now, serviceId: service, workOrderId: 'o', customerName: 'Carlos Pérez', invoiceNumber: '#INV-77');

    Future<void> open(WidgetTester tester, WorkOrder order, double width) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final receipt = ServiceReceipt(
          order: order, services: [line('a', 's1', 'Lavado completo', 27000), line('b', 's2', 'Aspirado', 18000)], staffNames: const {'andres': 'Andrés'});
      BusinessRepository.instance.activeBusinessNotifier.value = business;
      addTearDown(() => BusinessRepository.instance.activeBusinessNotifier.value = null);
      await tester.pumpWidget(RepaintBoundary(
        key: shot,
        child: ActiveBusinessScope(
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.build(Brightness.light),
            home: Builder(builder: (c) => TextButton(onPressed: () => receipt.show(c, justPaid: true), child: const Text('abrir'))),
          ),
        ),
      ));
      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final out = Platform.environment['PREVIEW_OUT'];
      if (out == null) return;
      await tester.runAsync(() async {
        final image = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$out/servicio_${width.toInt()}_${order.customerPhone == null ? 'sin' : 'con'}.png').writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }

    testWidgets('con celular: un botón le escribe a Carlos', (tester) async {
      await open(tester, order, 390);
      expect(find.text('Servicio cobrado'), findsOneWidget);
      expect(find.text('\$50.000 por Nequi'), findsOneWidget);
      expect(find.text('Enviar a Carlos por WhatsApp'), findsOneWidget);
      for (final b in ['Como imagen', 'Copiar texto', 'Listo']) {
        expect(find.text(b), findsOneWidget);
      }
    });

    testWidgets('sin celular: se manda como imagen', (tester) async {
      await open(tester, WorkOrder(id: 'o', businessId: biz, number: '3', lines: lines, saleIds: const ['a'], createdAt: now, updatedAt: now), 1200);
      expect(find.text('Enviar por WhatsApp como imagen'), findsOneWidget);
      expect(find.text('Ver de nuevo'), findsOneWidget);
    });

    test('el mensaje saluda y lleva el recibo; si el negocio escribió el suyo, sale el suyo', () {
      final receipt = ServiceReceipt(order: order, services: [line('a', 's1', 'Lavado completo', 27000)], staffNames: const {'andres': 'Andrés'});
      final doc = receipt.document();
      expect(receipt.message(business, doc), startsWith('Hola Carlos, gracias por venir a Prueba Lavadero.'));
      expect(receipt.message(business, doc), contains('Lavado completo'));
      final own = business.copyWith(serviceMessages: '{"ENTREGADA":{"enabled":true,"text":"Vuelve pronto, {cliente}"}}');
      expect(receipt.message(own, doc), startsWith('Vuelve pronto, Carlos\n\n'));
    });
  });
}
