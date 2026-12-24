import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/reports/data/profit_report_repository.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/models/cart_item.dart';
import 'package:stockealo/features/sales/models/payment_method.dart';
import 'package:stockealo/features/sales/models/sale.dart';
import 'package:stockealo/features/sales/models/transfer_info.dart';
import 'package:stockealo/features/sales/presentation/widgets/deliveries.dart';

/// 0.18.22: «Paga al recibir» y el costo del domicilio
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const businessId = 'biz-1';
  final appDb = AppDatabase.instance;
  final cash = CashRegisterRepository.instance;
  final sales = SalesRepository.instance;
  late Product product;

  setUpAll(() async {
    dbDir = await Directory.systemTemp.createTemp('stockealo_delivery_');
    await databaseFactory.setDatabasesPath(dbDir.path);
  });

  setUp(() async {
    await appDb.useAccount(null);
    await appDb.close();
    for (final f in dbDir.listSync()) {
      f.deleteSync(recursive: true);
    }
    await appDb.useAccount('delivery-test');
    final db = await appDb.database;
    await db.insert('users', {'id': 'u1', 'email': 'a@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await db.insert('businesses',
        Business(id: businessId, userId: 'u1', name: 'Tienda', createdAt: DateTime(2026, 10, 1), cashRegisterEnabled: true).toMap());
    product = Product(
      id: 'p1',
      businessId: businessId,
      code: 'P1',
      name: 'Camiseta',
      category: 'Ropa',
      purchasePrice: 20000,
      salePrice: 35000,
      stock: 100,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    await db.insert('products', product.toMap());
  });

  tearDownAll(() async {
    await appDb.useAccount(null);
    await appDb.close();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  Future<List<Sale>> order({String method = PaymentMethod.onDelivery, int quantity = 2}) => sales.recordMultiProductSale(
        businessId: businessId,
        items: [CartItem(product: product, quantity: quantity)],
        paymentMethod: method,
        customerName: 'Ana',
        deliveryStatus: Sale.toDeliver,
        deliveryNote: 'Envío: Calle 10 # 5-20',
        deliveryFee: 5000,
      );

  test('«Paga al recibir» es venta del día, pero no entra a la caja', () async {
    final session = await cash.openSession(businessId: businessId, openingAmount: 10000, openedBy: 'Ana');
    await order();

    final s = await cash.summarize(session);
    expect(s.soldTotal, 0);
    expect(s.expected, 10000);
    expect(s.byMethod, isEmpty);
    expect(s.deliveryFees, isEmpty);
    expect(await cash.shiftSales(session), isEmpty);

    final today = await sales.getTodaySummary(businessId);
    expect(today['totalAmount'], 70000);
    expect(today['netProfit'], 30000);
    expect((today['byMethod'] as Map)[PaymentMethod.onDelivery], 70000);

    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    final report = await ProfitReportRepository.instance.buildRange(businessId, day, day.add(const Duration(days: 1)),
        prevFrom: day.subtract(const Duration(days: 1)), prevTo: day);
    expect(report.revenue, 70000);
  });

  test('al entregar y cobrar por Nequi entra al turno en que se cobra, no al que se vendió', () async {
    final first = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
    await order();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final closed = await cash.closeSession(session: first, countedAmount: 0);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final second = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Luis');

    final pending = await sales.pendingDeliveries(businessId);
    await sales.markDelivered(pending.single, paymentMethod: PaymentMethod.nequi);

    expect((await cash.summarize(closed)).soldTotal, 0);
    final s = await cash.summarize(second);
    expect(s.soldTotal, 70000);
    expect(s.byMethod, {PaymentMethod.nequi: 70000});
    final shown = await cash.shiftSales(second);
    expect(shown.single.total, 70000);
    expect(shown.single.date.isBefore(second.openedAt), isFalse);
    expect(await sales.pendingDeliveries(businessId), isEmpty);

    // Se cobró en este turno: anularla sí saca la plata de esta caja
    final line = (await sales.getSales(businessId: businessId)).single;
    expect(line.deliveryStatus, Sale.delivered);
    expect(line.paidAt, isNotNull);
  });

  test('cobrado en efectivo: la caja espera solo los productos, sin el domicilio', () async {
    final session = await cash.openSession(businessId: businessId, openingAmount: 1000, openedBy: 'Ana');
    await order();
    await sales.markDelivered((await sales.pendingDeliveries(businessId)).single, paymentMethod: PaymentMethod.cash);

    final s = await cash.summarize(session);
    expect(s.expected, 71000);
    expect(s.cashSalesCount, 1);
    // El domiciliario se quedó con su parte
    expect(s.deliveryFees, isEmpty);
    final line = (await sales.getSales(businessId: businessId)).single;
    expect(await cash.cashFromAnotherShift(line), isFalse);
  });

  test('guarda el banco de la transferencia al cobrar', () async {
    final session = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
    await order();
    await sales.markDelivered((await sales.pendingDeliveries(businessId)).single,
        paymentMethod: PaymentMethod.transfer, transfer: const TransferInfo(bank: 'Bancolombia'));
    expect((await cash.summarize(session)).byBank, {'Bancolombia': 70000});
  });

  test('sin decir cómo pagó no se puede marcar entregado, ni con la caja cerrada', () async {
    final session = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
    await order();
    final pending = (await sales.pendingDeliveries(businessId)).single;
    await expectLater(sales.markDelivered(pending), throwsStateError);
    await expectLater(sales.markDelivered(pending, paymentMethod: PaymentMethod.onDelivery), throwsStateError);
    await cash.closeSession(session: session, countedAmount: 0);
    await expectLater(sales.markDelivered(pending, paymentMethod: PaymentMethod.cash), throwsA(isA<CashClosedException>()));
    expect((await sales.pendingDeliveries(businessId)).single.first.paymentMethod, PaymentMethod.onDelivery);
  });

  test('cobrar dos veces lo mismo no cambia la primera', () async {
    final session = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
    await order();
    final pending = (await sales.pendingDeliveries(businessId)).single;
    await sales.markDelivered(pending, paymentMethod: PaymentMethod.nequi);
    await sales.markDelivered(pending, paymentMethod: PaymentMethod.cash);
    expect((await cash.summarize(session)).byMethod, {PaymentMethod.nequi: 70000});
  });

  test('«Paga al recibir» solo sirve para lo que se entrega después', () async {
    await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
    await expectLater(
      sales.recordMultiProductSale(
          businessId: businessId, items: [CartItem(product: product, quantity: 1)], paymentMethod: PaymentMethod.onDelivery),
      throwsException,
    );
  });

  // 0.18.23: lo devuelto completo ya no se entrega
  for (final method in [PaymentMethod.onDelivery, PaymentMethod.nequi]) {
    test('devolver todo antes de entregar lo saca de «Por entregar» ($method)', () async {
      final session = await cash.openSession(businessId: businessId, openingAmount: 1000, openedBy: 'Ana');
      final sold = (await order(method: method)).single;
      await sales.returnSale(sold, quantity: 1, restock: true);
      expect(await sales.pendingDeliveries(businessId), hasLength(1), reason: 'todavía queda uno por llevar');
      await sales.returnSale(sold, quantity: 1, restock: true);

      expect(await sales.pendingDeliveries(businessId), isEmpty);
      final line = (await sales.getSales(businessId: businessId)).firstWhere((s) => s.id == sold.id);
      expect(line.pendingDelivery, isFalse, reason: 'tampoco sale la etiqueta en Ventas');
      expect((await sales.linesOf(sold)).firstWhere((s) => s.id == sold.id).pendingDelivery, isFalse);
      expect((await cash.summarize(session)).expected, 1000);
    });
  }

  test('una devolución parcial: el domiciliario lleva y cobra solo lo que queda', () async {
    await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
    final sold = (await order(quantity: 3)).single;
    await sales.returnSale(sold, quantity: 2, restock: true);

    final pending = (await sales.pendingDeliveries(businessId)).single;
    final text = DeliveriesSheet.courierText(pending, toCollect: await sales.amountToCollect(pending));
    expect(text, contains('Lleva: 1 × Camiseta'));
    expect(text, contains('Cobrar: \$40.000 (\$5.000 son del domicilio)'));
  });

  test('si se devuelve un producto y queda otro, se entrega el otro y el domicilio se sigue cobrando', () async {
    final session = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
    final other = Product(
      id: 'p2',
      businessId: businessId,
      code: 'P2',
      name: 'Gorra',
      category: 'Ropa',
      purchasePrice: 10000,
      salePrice: 20000,
      stock: 10,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    await (await appDb.database).insert('products', other.toMap());
    final lines = await sales.recordMultiProductSale(
      businessId: businessId,
      items: [CartItem(product: product, quantity: 1), CartItem(product: other, quantity: 1)],
      paymentMethod: PaymentMethod.onDelivery,
      customerName: 'Ana',
      deliveryStatus: Sale.toDeliver,
      deliveryNote: 'Envío: Calle 10 # 5-20',
      deliveryFee: 5000,
    );
    // La primera línea es la que guarda el costo del domicilio
    final withFee = lines.firstWhere((l) => l.deliveryFee > 0);
    await sales.returnSale(withFee, quantity: 1, restock: true);

    final left = lines.firstWhere((l) => l.id != withFee.id);
    final pending = (await sales.pendingDeliveries(businessId)).single;
    expect(await sales.amountToCollect(pending), left.totalAmount + 5000);
    final text = DeliveriesSheet.courierText(pending, toCollect: left.totalAmount + 5000);
    expect(text, contains('Lleva: 1 × ${left.productName}\n'));
    expect(text, isNot(contains(withFee.productName)));

    await sales.markDelivered(pending, paymentMethod: PaymentMethod.cash);
    expect(await sales.pendingDeliveries(businessId), isEmpty);
    expect((await cash.summarize(session)).expected, left.totalAmount);
  });

  test('una devolución antes de cobrar no saca plata, y al cobrar entra lo que queda', () async {
    final session = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
    final sold = await order();
    await sales.returnSale(sold.single, quantity: 1, restock: true);
    var s = await cash.summarize(session);
    expect(s.expected, 0);
    expect(s.returns, 0);

    final pending = (await sales.pendingDeliveries(businessId)).single;
    expect(await sales.amountToCollect(pending), 40000);
    await sales.markDelivered(pending, paymentMethod: PaymentMethod.cash);
    s = await cash.summarize(session);
    expect(s.expected, 35000);
    expect(s.soldTotal, 35000);
    expect(s.returns, 35000);
  });

  test('pagado por Nequi con domicilio: el turno lo muestra aparte y no lo suma', () async {
    final session = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
    await order(method: PaymentMethod.nequi);
    final s = await cash.summarize(session);
    expect(s.soldTotal, 70000);
    expect(s.expected, 0);
    expect(s.deliveryFees, {PaymentMethod.nequi: 5000});
    final today = await sales.getTodaySummary(businessId);
    expect(today['totalAmount'], 70000);
    // Lo ya pagado se entrega sin preguntar nada
    await sales.markDelivered((await sales.pendingDeliveries(businessId)).single);
    expect(await sales.pendingDeliveries(businessId), isEmpty);
  });

  test('varios productos: el domicilio va una sola vez', () async {
    final session = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
    final other = product.copyWith(id: 'p2', code: 'P2', name: 'Gorra');
    await (await appDb.database).insert('products', other.toMap());
    final lines = await sales.recordMultiProductSale(
      businessId: businessId,
      items: [CartItem(product: product, quantity: 1), CartItem(product: other, quantity: 1)],
      paymentMethod: PaymentMethod.nequi,
      deliveryStatus: Sale.toDeliver,
      deliveryNote: 'Envío',
      deliveryFee: 5000,
    );
    expect(lines.map((l) => l.deliveryFee), [5000, 0]);
    expect((await cash.summarize(session)).deliveryFees, {PaymentMethod.nequi: 5000});
  });
}
