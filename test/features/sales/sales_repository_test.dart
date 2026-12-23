import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/features/reports/data/profit_report_repository.dart';
import 'package:stockealo/features/dashboard/data/home_data.dart';
import 'package:stockealo/features/dashboard/data/dashboard_repository.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/models/cart_item.dart';
import 'package:stockealo/features/sales/models/payment_method.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  // Carpeta propia por archivo de pruebas: flutter test ejecuta los archivos en paralelo
  late Directory dbDir;
  setUpAll(() async {
    dbDir = await Directory.systemTemp.createTemp('stockealo_sales_');
    await databaseFactory.setDatabasesPath(dbDir.path);
  });
  tearDownAll(() async {
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  const account = 'sales-test';
  const businessId = 'biz-1';
  final appDb = AppDatabase.instance;
  final repo = SalesRepository.instance;

  // La primera cuenta se queda con el archivo compartido; se borran ambos por si acaso
  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  Future<Product> addProduct(String id, {double cost = 600, double price = 1000, int stock = 10}) async {
    final now = DateTime(2026, 10, 30);
    final product = Product(
      id: id,
      businessId: businessId,
      code: 'SKU-$id',
      name: 'Producto $id',
      category: 'General',
      purchasePrice: cost,
      salePrice: price,
      stock: stock,
      createdAt: now,
      updatedAt: now,
    );
    await (await appDb.database).insert('products', product.toMap());
    return product;
  }

  Future<int> stockOf(String productId) async {
    final rows = await (await appDb.database).query('products', where: 'id = ?', whereArgs: [productId]);
    return rows.single['stock'] as int;
  }

  Future<double> debtOf(String name) async {
    final rows = await (await appDb.database).query('customers', where: 'name = ?', whereArgs: [name]);
    return (rows.single['debt_balance'] as num).toDouble();
  }

  setUp(() async {
    // Cada prueba usa un archivo propio y vacío; no toca la base de ninguna cuenta real.
    // Antes se espera a las escrituras a la nube de la prueba anterior, que aún leen la base
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    await appDb.useAccount(account);
    final db = await appDb.database;
    await db.insert('users', {
      'id': 'u1',
      'email': 'dueno@x.com',
      'password': authManagedPassword,
      'created_at': '2026-10-01',
    });
    await db.insert(
      'businesses',
      Business(id: businessId, userId: 'u1', name: 'Tienda', createdAt: DateTime(2026, 10, 1)).toMap(),
    );
  });

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
  });

  group('recordSale', () {
    test('descuenta stock, registra el movimiento y calcula total y ganancia', () async {
      final product = await addProduct('p1');

      final sale = await repo.recordSale(product: product, quantity: 3, paymentMethod: 'EFECTIVO');

      expect(sale.totalAmount, 3000);
      expect(sale.netProfit, 1200);
      expect(await stockOf('p1'), 7);
      final db = await appDb.database;
      final movement = (await db.query('stock_movements')).single;
      expect(movement['type'], 'SALIDA_VENTA');
      expect(movement['resulting_stock'], 7);
      expect((await db.query('sales')).single['payment_status'], 'PAGADO');
    });

    test('rechaza vender más de lo que hay y no cambia nada', () async {
      final product = await addProduct('p1', stock: 2);

      await expectLater(
        repo.recordSale(product: product, quantity: 3, paymentMethod: 'EFECTIVO'),
        throwsA(isA<Exception>()),
      );
      expect(await stockOf('p1'), 2);
      expect(await (await appDb.database).query('sales'), isEmpty);
    });

    test('rechaza un producto agotado', () async {
      final product = await addProduct('p1', stock: 0);

      await expectLater(
        repo.recordSale(product: product, quantity: 1, paymentMethod: 'EFECTIVO'),
        throwsA(isA<Exception>()),
      );
    });

    test('el fiado crea al cliente y acumula su deuda sin importar mayúsculas', () async {
      final product = await addProduct('p1');

      await repo.recordSale(product: product, quantity: 1, paymentMethod: 'FIADO', customerName: 'Ana');
      await repo.recordSale(
        product: product.copyWith(stock: 9),
        quantity: 2,
        paymentMethod: 'FIADO',
        customerName: ' ANA ',
      );

      expect(await debtOf('Ana'), 3000);
      expect(await (await appDb.database).query('customers'), hasLength(1));
      final statuses = (await (await appDb.database).query('sales')).map((s) => s['payment_status']);
      expect(statuses, everyElement('PENDIENTE'));
    });
  });

  group('voidSale', () {
    test('anular repone el stock y descuenta la deuda, y la venta queda en el historial como anulada', () async {
      final product = await addProduct('p1');
      final sale = await repo.recordSale(product: product, quantity: 3, paymentMethod: 'FIADO', customerName: 'Ana');

      await repo.voidSale(sale, reason: 'Se equivocó de producto');

      expect(await stockOf('p1'), 10);
      expect(await debtOf('Ana'), 0);
      final db = await appDb.database;
      final row = (await db.query('sales')).single;
      expect(row['voided_at'], isNotNull);
      expect(row['void_reason'], 'Se equivocó de producto');
      expect(await db.query('sales_ok'), isEmpty, reason: 'una venta anulada no cuenta en los totales');
      // Anular dos veces no repone dos veces
      await repo.voidSale(sale);
      expect(await stockOf('p1'), 10);
      final reversal = (await db.query('stock_movements', where: "type = 'AJUSTE'")).single;
      expect(reversal['resulting_stock'], 10);
    });

    // Hallazgo 63 (0.16.6): anular una venta fiada que ya tuvo una devolución «llegó dañado»
    test('anular después de una devolución sin reponer: stock, deuda y un solo movimiento claro', () async {
      final a = await addProduct('a', price: 1000, stock: 10);
      final sold = await repo.recordMultiProductSale(
        businessId: businessId,
        items: [CartItem(product: a, quantity: 3)],
        paymentMethod: 'FIADO',
        customerName: 'Ana',
      );
      expect(await stockOf('a'), 7);
      expect(await debtOf('Ana'), 3000);

      // Una unidad llegó dañada: se le devuelve la plata, pero no vuelve al inventario
      await repo.returnSale(sold.single, quantity: 1, restock: false, reason: 'Llegó dañado');
      expect(await stockOf('a'), 7);
      expect(await debtOf('Ana'), 2000);

      await repo.voidSale(sold.single, reason: 'Se arrepintió');

      // Vuelven las 2 que tenía el cliente; la dañada no regresa
      expect(await stockOf('a'), 9);
      expect(await debtOf('Ana'), 0, reason: 'no queda debiendo lo que ya se le descontó');
      final db = await appDb.database;
      final moves = await db.query('stock_movements', where: "reason LIKE 'Venta anulada%'");
      expect(moves, hasLength(1), reason: 'un solo movimiento, no +3 y −1');
      expect(moves.single['quantity'], 2);
      expect(moves.single['resulting_stock'], 9);
      expect(moves.single['reason'] as String, contains('vuelven 2'));
    });

    test('un día con solo una devolución dice 0 ventas en Ventas, Inicio y Reportes', () async {
      final product = await addProduct('dev', stock: 10);
      final sale = await repo.recordSale(product: product, quantity: 2, paymentMethod: 'EFECTIVO');
      final db = await appDb.database;
      final now = appNow();
      final yesterday = DateTime(now.year, now.month, now.day).subtract(const Duration(hours: 12));
      await db.update('sales', {'date': yesterday.toIso8601String()}, where: 'id = ?', whereArgs: [sale.id]);
      await repo.returnSale(sale, quantity: 1, restock: true);

      Future<List<Object?>> counts() async {
        final today = DateTime(now.year, now.month, now.day);
        final report = await ProfitReportRepository.instance.buildRange(businessId, today, today.add(const Duration(days: 1)),
            prevFrom: today.subtract(const Duration(days: 1)), prevTo: today);
        expect(report.isEmpty, isFalse, reason: 'la devolución se sigue viendo en Reportes');
        return [
          (await repo.getTodaySummary(businessId))['count'],
          (await DashboardRepository.instance.getDashboardSummary(businessId, period: 'today'))['periodCount'],
          (await HomeRepository.instance.load(businessId)).todayCount,
          report.salesCount,
        ];
      }

      expect(await counts(), [0, 0, 0, 0]);
      expect((await repo.getTodaySummary(businessId))['returned'], greaterThan(0));

      await repo.recordSale(product: product, quantity: 1, paymentMethod: 'EFECTIVO');
      expect(await counts(), [1, 1, 1, 1], reason: 'una venta y una devolución es 1 venta');
    });

    test('anular una venta sin comprobante que ya tuvo devolución: también se anula la devolución', () async {
      final product = await addProduct('p2', stock: 10);
      final sale = await repo.recordSale(product: product, quantity: 3, paymentMethod: 'FIADO', customerName: 'Eva');
      await repo.returnSale(sale, quantity: 1, restock: true);
      expect(await stockOf('p2'), 8);
      expect(await debtOf('Eva'), 2000);

      await repo.voidSale(sale);

      expect(await stockOf('p2'), 10, reason: 'vuelven las 2 que faltaban, no las 3');
      expect(await debtOf('Eva'), 0);
      final db = await appDb.database;
      final active = await db.query('sales', where: 'voided_at IS NULL');
      expect(active, isEmpty, reason: 'la devolución queda anulada con su venta');
    });

    test('dos anulaciones al mismo tiempo reponen el stock una sola vez', () async {
      final product = await addProduct('p4', stock: 10);
      final sale = await repo.recordSale(product: product, quantity: 3, paymentMethod: 'FIADO', customerName: 'Iris');
      await Future.wait([repo.voidSale(sale), repo.voidSale(sale)]);
      expect(await stockOf('p4'), 10);
      expect(await debtOf('Iris'), 0);
    });

    test('una devolución sola no se anula (no se sabe si volvió al inventario)', () async {
      final product = await addProduct('p3', stock: 5);
      final sale = await repo.recordSale(product: product, quantity: 1, paymentMethod: 'EFECTIVO');
      final dev = await repo.returnSale(sale, quantity: 1, restock: false, reason: 'Dañado');
      await expectLater(repo.voidSale(dev), throwsStateError);
      expect(await stockOf('p3'), 4, reason: 'el stock no cambia');
    });
  });

  group('recordMultiProductSale', () {
    test('reparte un descuento fijo en proporción al subtotal de cada producto', () async {
      final a = await addProduct('a', price: 1000);
      final b = await addProduct('b', price: 2000);

      final sales = await repo.recordMultiProductSale(
        businessId: businessId,
        items: [CartItem(product: a, quantity: 2), CartItem(product: b, quantity: 1)],
        paymentMethod: 'EFECTIVO',
        discountAmount: 400,
      );

      // Subtotales 2000 y 2000: el descuento de 400 se reparte 200 y 200
      expect(sales.map((s) => s.totalAmount), [1800, 1800]);
      expect(await stockOf('a'), 8);
      expect(await stockOf('b'), 9);
      final invoices = (await (await appDb.database).query('sales')).map((s) => s['invoice_number']).toSet();
      expect(invoices, hasLength(1));
    });

    test('aplica el descuento porcentual sobre el total del carrito', () async {
      final a = await addProduct('a', price: 1000);

      final sales = await repo.recordMultiProductSale(
        businessId: businessId,
        items: [CartItem(product: a, quantity: 5)],
        paymentMethod: 'EFECTIVO',
        discountPercent: 10,
      );

      expect(sales.single.totalAmount, 4500);
    });

    test('el fiado del carrito suma a la deuda el total ya descontado', () async {
      final a = await addProduct('a', price: 1000);

      await repo.recordMultiProductSale(
        businessId: businessId,
        items: [CartItem(product: a, quantity: 2)],
        paymentMethod: 'FIADO',
        customerName: 'Luis',
        discountAmount: 500,
      );

      expect(await debtOf('Luis'), 1500);
    });

    // 0.16.8 (#19): pago mixto con una parte fiada
    test('mixto con una parte fiada: solo esa parte va a la deuda y anular la quita', () async {
      final a = await addProduct('a', price: 1000);
      final c = await addProduct('c', price: 500);
      // Ya debía 500 de antes
      await repo.recordMultiProductSale(
        businessId: businessId,
        items: [CartItem(product: c, quantity: 1)],
        paymentMethod: 'FIADO',
        customerName: 'Marta',
      );
      final lines = await repo.recordMultiProductSale(
        businessId: businessId,
        items: [CartItem(product: a, quantity: 3)],
        paymentMethod: PaymentMethod.mixed,
        customerName: 'Marta',
        paymentSplit: {PaymentMethod.cash: 1000, PaymentMethod.credit: 2000},
      );
      expect(await debtOf('Marta'), 2500);
      expect(PaymentMethod.creditPart(lines.single.paymentMethod, lines.single.totalAmount, lines.single.paymentSplit), 2000);
      final row = (await (await appDb.database).query('sales', where: 'id = ?', whereArgs: [lines.single.id])).single;
      expect(row['payment_status'], 'PENDIENTE');
      expect(SalesRepository.refundMethods(lines.single), [PaymentMethod.cash, PaymentMethod.credit]);

      await repo.voidSale(lines.single);
      expect(await debtOf('Marta'), 500, reason: 'la deuda de antes se queda');
    });

    // 0.16.8 (D1): la lista con el nombre de hoy; el recibo con el de ese día
    test('producto renombrado: Ventas muestra el nombre nuevo y el recibo el de ese día', () async {
      final a = await addProduct('a');
      await repo.recordMultiProductSale(businessId: businessId, items: [CartItem(product: a, quantity: 1)], paymentMethod: 'EFECTIVO');
      await (await appDb.database).update('products', {'name': 'Gaseosa 400 ml'}, where: 'id = ?', whereArgs: ['a']);
      final sale = (await repo.getSales(businessId: businessId)).single;
      expect(sale.listName, 'Gaseosa 400 ml');
      expect(sale.productName, 'Producto a');
      expect((await repo.linesOf(sale)).single.listName, 'Gaseosa 400 ml');
    });

    test('mixto con una parte fiada pide el cliente', () async {
      final a = await addProduct('a', price: 1000);
      await expectLater(
        repo.recordMultiProductSale(
          businessId: businessId,
          items: [CartItem(product: a, quantity: 1)],
          paymentMethod: PaymentMethod.mixed,
          paymentSplit: {PaymentMethod.cash: 400, PaymentMethod.credit: 600},
        ),
        throwsA(isA<Exception>()),
      );
      expect(await stockOf('a'), 10);
    });

    test('si un producto no alcanza, no se registra ninguna venta del carrito', () async {
      final a = await addProduct('a', stock: 10);
      final b = await addProduct('b', stock: 1);

      await expectLater(
        repo.recordMultiProductSale(
          businessId: businessId,
          items: [CartItem(product: a, quantity: 2), CartItem(product: b, quantity: 5)],
          paymentMethod: 'EFECTIVO',
        ),
        throwsA(isA<Exception>()),
      );
      expect(await stockOf('a'), 10);
      expect(await (await appDb.database).query('sales'), isEmpty);
    });
  });
}
