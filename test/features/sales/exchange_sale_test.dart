import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/features/business/data/branch_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/dashboard/data/home_data.dart';
import 'package:stockealo/features/products/data/product_repository.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/products/models/product_variant.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/models/cart_item.dart';
import 'package:stockealo/features/sales/models/payment_method.dart';
import 'package:stockealo/features/sales/models/sale.dart';
import 'package:stockealo/features/sales/models/transfer_info.dart';
import 'package:stockealo/features/sales/presentation/screens/sales_history_screen.dart';
import 'package:stockealo/features/sales/presentation/widgets/digital_ticket_modal.dart';

/// «Cambiar por otra talla» (0.18.29): la talla vuelve, la otra sale y solo se mueve la diferencia
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_exchange_');
    await databaseFactory.setDatabasesPath(dbDir.path);
  });
  tearDownAll(() async {
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  const account = 'exchange-test';
  const biz = 'biz-1';
  final repo = SalesRepository.instance;

  Future<Database> db() => AppDatabase.instance.database;
  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUp(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await AppDatabase.instance.useAccount(null);
    await AppDatabase.instance.close();
    await deleteDbFile();
    await AppDatabase.instance.useAccount(account);
    final now = DateTime(2026, 10, 30);
    await (await db()).insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await (await db()).insert('businesses', Business(id: biz, userId: 'u1', name: 'Tienda', createdAt: now).toMap());
    await (await db()).insert('branches', {'id': 'b1', 'business_id': biz, 'name': 'Centro', 'status': 'ACTIVE', 'usable': 1, 'created_at': now.toIso8601String()});
    await BranchRepository.instance.use(biz, role: 'OWNER');
    await (await db()).insert('products', Product(
      id: 'cam', businessId: biz, code: 'CAM', name: 'Camiseta', category: 'General',
      purchasePrice: 20000, salePrice: 35000, stock: 12, hasVariants: true, createdAt: now, updatedAt: now,
    ).toMap());
    for (final (id, extra, stock) in [('M', 0.0, 5), ('L', 0.0, 4), ('XL', 5000.0, 3), ('S', 0.0, 0)]) {
      await (await db()).insert('product_variants', ProductVariant(
        id: id, businessId: biz, productId: 'cam', attributeValue: id, stock: stock,
        additionalPrice: extra, createdAt: now, updatedAt: now,
      ).toMap());
    }
  });
  tearDown(() async {
    await BranchRepository.instance.choose(null);
    await SupabaseService.instance.waitForPendingWrites();
    await AppDatabase.instance.useAccount(null);
    await AppDatabase.instance.close();
    await deleteDbFile();
  });

  Future<ProductVariant> v(String id) async =>
      (await ProductRepository.instance.getVariantsForProduct('cam')).firstWhere((x) => x.id == id);
  Future<int> stock(String id) async => (await v(id)).stock;
  Future<int> total() async => (await (await db()).query('products')).single['stock'] as int;
  Future<double> debt() async => ((await (await db()).query('customers')).single['debt_balance'] as num).toDouble();
  Future<Map<String, double>> byMethod() async =>
      ((await repo.getTodaySummary(biz))['byMethod'] as Map<String, double>)..removeWhere((_, a) => a.abs() < 0.5);

  Future<Sale> sell(String variant, {int qty = 1, String method = 'EFECTIVO', double discount = 0, String? customer, TransferInfo? transfer, Map<String, double>? split, String? delivery}) async {
    final product = (await ProductRepository.instance.getProductById('cam', biz))!;
    return (await repo.recordMultiProductSale(
      businessId: biz,
      items: [CartItem(product: product, variant: await v(variant), quantity: qty)],
      paymentMethod: method, discountAmount: discount, customerName: customer, transfer: transfer, paymentSplit: split, deliveryStatus: delivery,
    )).single;
  }

  test('mismo precio: baja una talla, sube la otra y la plata no se mueve', () async {
    final sale = await sell('M');
    final before = await byMethod();
    final x = await repo.exchangeSale(sale, to: await v('L'), quantity: 1, restock: true);
    expect([await stock('M'), await stock('L'), await total()], [5, 3, 11]);
    expect(await byMethod(), before);
    expect(x.difference, 0);
    expect(x.back.isReturn, isTrue);
    expect(x.taken.variantId, 'L');
    expect(x.taken.invoiceNumber, isNot(sale.invoiceNumber));
    expect([x.back.exchangeOf, x.taken.exchangeOf], [sale.invoiceNumber, sale.invoiceNumber]);
    final read = await repo.getSales(businessId: biz);
    expect(read.where((s) => s.exchangeOf == sale.invoiceNumber), hasLength(2), reason: 'la marca queda guardada');
    expect((await repo.getTodaySummary(biz))['netProfit'], 15000);
  });

  test('llegó dañada: no vuelve al inventario', () async {
    final sale = await sell('M');
    await repo.exchangeSale(sale, to: await v('L'), quantity: 1, restock: false);
    expect([await stock('M'), await stock('L'), await total()], [4, 3, 10]);
  });

  test('más cara, por otro medio: cada medio cambia solo en la diferencia', () async {
    final sale = await sell('M', method: 'NEQUI');
    final x = await repo.exchangeSale(sale, to: await v('XL'), quantity: 1, restock: true, extraMethod: PaymentMethod.cash);
    expect(x.difference, 5000);
    expect(x.taken.totalAmount, 40000);
    expect(await byMethod(), {'NEQUI': 35000, 'EFECTIVO': 5000});
  });

  test('más barata: sale la diferencia por el mismo medio', () async {
    final sale = await sell('XL', method: 'NEQUI');
    final x = await repo.exchangeSale(sale, to: await v('M'), quantity: 1, restock: true);
    expect(x.difference, -5000);
    expect(await byMethod(), {'NEQUI': 35000});
  });

  test('con descuento se respeta lo que pagó y conserva el banco', () async {
    final sale = await sell('M', qty: 3, method: 'TRANSFERENCIA', discount: 15000, transfer: const TransferInfo(bank: 'Nu'));
    final x = await repo.exchangeSale(sale, to: await v('XL'), quantity: 1, restock: true, extraMethod: PaymentMethod.transfer);
    expect(x.taken.totalAmount, 35000, reason: 'pagó 30.000 y la XL vale 5.000 más');
    expect(x.taken.unitPrice, 35000, reason: 'la nube no lo ve como descuento');
    expect([x.taken.paymentMethod, x.taken.transferBank], ['TRANSFERENCIA', 'Nu']);
    expect(await repo.returnedQuantity(sale.id), 1);
    // Se puede volver a cambiar la que ya se cambió
    final again = await repo.exchangeSale(x.taken, to: await v('L'), quantity: 1, restock: true);
    expect(again.taken.totalAmount, 30000);
    expect(again.taken.exchangeOf, x.taken.invoiceNumber);
    expect([await stock('M'), await stock('L'), await stock('XL')], [3, 3, 3]);
  });

  group('fiado', () {
    test('sin pagar: la deuda solo cambia en la diferencia', () async {
      final sale = await sell('M', method: 'FIADO', customer: 'Ana');
      await repo.exchangeSale(sale, to: await v('L'), quantity: 1, restock: true);
      expect(await debt(), 35000);
    });
    test('ya pagado: no vuelve a quedar debiendo todo', () async {
      final sale = await sell('M', method: 'FIADO', customer: 'Ana');
      await (await db()).update('customers', {'debt_balance': 0});
      final x = await repo.exchangeSale(sale, to: await v('XL'), quantity: 1, restock: true);
      expect(await debt(), 5000);
      expect(x.handBack, 0);
    });
    test('pagado a medias y más barata: baja hasta cero y el resto se entrega', () async {
      final sale = await sell('XL', method: 'FIADO', customer: 'Ana');
      await (await db()).update('customers', {'debt_balance': 2000});
      final x = await repo.exchangeSale(sale, to: await v('M'), quantity: 1, restock: true);
      expect([await debt(), x.handBack], [0, 3000]);
    });
    test('la nueva no queda pendiente: Reportes no cuenta el fiado dos veces', () async {
      final sale = await sell('M', method: 'FIADO', customer: 'Ana');
      final x = await repo.exchangeSale(sale, to: await v('L'), quantity: 1, restock: true);
      final row = (await (await db()).query('sales', where: 'id = ?', whereArgs: [x.taken.id])).single;
      expect(row['payment_status'], 'PAGADO');
      await repo.voidSale(x.taken);
      expect(await debt(), 0, reason: 'la deuda baja una sola vez');
    });
  });

  test('la original no se anula mientras el cambio siga vigente', () async {
    final sale = await sell('M');
    final x = await repo.exchangeSale(sale, to: await v('L'), quantity: 1, restock: true);
    expect((await repo.liveExchangeOf(sale))?.id, x.taken.id);
    await expectLater(repo.voidSale(sale), throwsStateError);
    await repo.voidSale(x.taken);
    expect([await stock('M'), await stock('L')], [5, 4]);
    expect(await byMethod(), isEmpty, reason: 'sale la plata completa');
    expect(await repo.liveExchangeOf(sale), isNull);
    await repo.voidSale(sale);
    expect([await stock('M'), await total()], [5, 12]);
  });

  test('si se vuelve a cambiar, la primera tampoco se anula hasta deshacer el último cambio', () async {
    final sale = await sell('M');
    final first = await repo.exchangeSale(sale, to: await v('L'), quantity: 1, restock: true, now: DateTime(2026, 11, 1, 10));
    final second = await repo.exchangeSale(first.taken, to: await v('XL'), quantity: 1, restock: true, extraMethod: 'EFECTIVO', now: DateTime(2026, 11, 1, 11));
    expect((await repo.liveExchangeOf(sale))?.id, second.taken.id);
    await expectLater(repo.voidSale(sale), throwsStateError);
    await expectLater(repo.voidSale(first.taken), throwsStateError);
    await repo.returnSale(second.taken, quantity: 1, restock: true);
    expect(await repo.liveExchangeOf(sale), isNull);
  });

  test('el recibo junta las dos filas de ese cambio, no las de otro de la misma venta', () async {
    final sale = await sell('M', qty: 2);
    final a = await repo.exchangeSale(sale, to: await v('L'), quantity: 1, restock: true, now: DateTime(2026, 11, 1, 10));
    final b = await repo.exchangeSale(sale, to: await v('XL'), quantity: 1, restock: true, extraMethod: 'EFECTIVO', now: DateTime(2026, 11, 1, 11));
    for (final x in [a, b]) {
      final read = (await repo.getSaleById(x.taken.id))!;
      final pair = (await repo.exchangePair(read))!;
      expect([pair.back.id, pair.taken.id], [x.back.id, x.taken.id]);
    }
    final doc = DigitalTicketModal.buildExchange(back: b.back, taken: b.taken);
    expect([doc.total, doc.paymentMethod, doc.stamp!.label], [5000, 'Efectivo', 'CAMBIO']);
    final text = doc.toText('Prueba Ropa');
    expect(text, contains('TRAJO: -\$35.000\nCamiseta (M)'));
    expect(text, contains('Venta original: ${sale.invoiceNumber!.substring(1)}'));
  });

  test('devolver la nueva también libera la original', () async {
    final sale = await sell('M');
    final x = await repo.exchangeSale(sale, to: await v('L'), quantity: 1, restock: true);
    await repo.returnSale(x.taken, quantity: 1, restock: true);
    expect(await repo.liveExchangeOf(sale), isNull);
    expect(await byMethod(), isEmpty);
  });

  test('si no se puede, no queda nada guardado', () async {
    final sale = await sell('M');
    Future<void> fails(Future<Object?> Function() run) async {
      await expectLater(run(), throwsStateError);
      expect(await (await db()).query('sales'), hasLength(1));
      expect([await stock('M'), await stock('L'), await stock('XL')], [4, 4, 3]);
    }

    await fails(() async => repo.exchangeSale(sale, to: await v('S'), quantity: 1, restock: true));
    await fails(() async => repo.exchangeSale(sale, to: await v('M'), quantity: 1, restock: true));
    await fails(() async => repo.exchangeSale(sale, to: await v('L'), quantity: 2, restock: true));
    await fails(() async => repo.exchangeSale(sale, to: await v('XL'), quantity: 1, restock: true)); // sin decir cómo paga
  });

  test('dos toques casi a la vez cambian una sola vez', () async {
    final sale = await sell('M');
    final to = await v('L');
    var ok = 0;
    await Future.wait([
      for (var i = 0; i < 2; i++)
        repo.exchangeSale(sale, to: to, quantity: 1, restock: true).then<void>((_) => ok++, onError: (Object _) {}),
    ]);
    expect([ok, await stock('M'), await stock('L')], [1, 5, 3]);
  });

  test('pago mixto o sin entregar: dice qué hacer', () async {
    final mixed = await sell('M', method: 'MIXTO', split: {'EFECTIVO': 20000, 'NEQUI': 15000});
    expect(repo.exchangeBlock(mixed), contains('pago mixto'));
    await expectLater(repo.exchangeSale(mixed, to: await v('L'), quantity: 1, restock: true), throwsStateError);
    expect(repo.exchangeBlock(await sell('M', delivery: Sale.toDeliver)), contains('Aún no se la has entregado'));
    expect(repo.exchangeBlock(await sell('M')), isNull);
  });

  test('sede extra: mueve el inventario de esa sede y no el de la Principal', () async {
    final now = appNow().toIso8601String();
    for (final (key, n) in [('', 4), ('M', 2), ('L', 2)]) {
      await (await db()).insert('branch_stock', {'branch_id': 'b1', 'business_id': biz, 'product_id': 'cam', 'variant_key': key, 'stock': n, 'updated_at': now});
    }
    final sale = await sell('M');
    await (await db()).update('sales', {'branch_id': 'b1'}, where: 'id = ?', whereArgs: [sale.id]);
    final there = (await repo.getSaleById(sale.id))!;
    expect(repo.exchangeBlock(there), contains('Esta venta es de la sede Centro'));
    await BranchRepository.instance.choose('b1');
    await repo.exchangeSale(there, to: await v('L'), quantity: 1, restock: true);
    Future<int> at(String key) async =>
        (await (await db()).query('branch_stock', where: 'variant_key = ?', whereArgs: [key])).single['stock'] as int;
    expect([await at('M'), await at('L')], [3, 1]);
    expect([await stock('M'), await stock('L')], [4, 4], reason: 'la Principal no cambia');
  });

  test('con la nube sin responder, todos los pasos quedan anotados para subir', () async {
    final sale = await sell('M', method: 'FIADO', customer: 'Ana');
    await SupabaseService.instance.waitForPendingWrites();
    await AppDatabase.instance.setSetting('cloud_sync_enabled', 'true');
    final never = Completer<int>();
    SupabaseService.instance.flushForTest = () => never.future;
    addTearDown(() {
      SupabaseService.instance.flushForTest = null;
      if (!never.isCompleted) never.complete(0);
    });

    final exchange = repo.exchangeSale(sale, to: await v('XL'), quantity: 1, restock: true);
    var operations = <Object?>[];
    for (var i = 0; i < 40 && operations.length < 7; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
      operations = [for (final r in await (await db()).query('pending_sync', orderBy: 'id')) r['operation']];
    }
    // Las ventas van primero: la nube pide que existan antes de mover lo demás
    expect(operations, [
      'upsert_sale', 'upsert_sale', 'adjust_stock', 'adjust_variant_stock', 'adjust_stock', 'adjust_variant_stock', 'adjust_debt',
    ]);
    never.complete(0);
    await exchange;
  });

  test('fiado que llegó de otro equipo (solo con el nombre): devolver y cambiar mueven la deuda (0.18.30)', () async {
    final sale = await sell('M', qty: 2, method: 'FIADO', customer: 'Ana');
    await (await db()).update('sales', {'customer_id': null}, where: 'id = ?', whereArgs: [sale.id]);
    final before = await debt();
    await repo.returnSale(sale, quantity: 1, restock: true);
    expect(await debt(), before - sale.totalAmount / 2);
    await repo.exchangeSale(sale, to: await v('XL'), quantity: 1, restock: true);
    expect(await debt(), before - sale.totalAmount / 2 + 5000);
  });

  test('Inicio y Ventas cuentan lo mismo con un cambio, una devolución y una anulada (0.18.30)', () async {
    Future<Sale> next(String v, {int qty = 1}) async {
      await Future<void>.delayed(const Duration(milliseconds: 5)); // cada venta con su número
      return sell(v, qty: qty);
    }

    await next('M');
    await repo.returnSale(await next('M', qty: 2), quantity: 1, restock: true);
    await repo.voidSale(await next('L'));
    await repo.exchangeSale(await next('M'), to: await v('L'), quantity: 1, restock: true);
    final all = SalesHistoryScreen.groupByInvoice(await repo.getSales(businessId: biz));
    expect(SalesHistoryScreen.countLabel(all), '4 ventas · 1 anulada · 2 devoluciones');
    expect((await HomeRepository.instance.load(biz)).todayCount, 4);
    expect((await repo.getTodaySummary(biz))['count'], 4);
  });

  group('con la nube sin responder, todo queda anotado para subir (0.18.30)', () {
    /// Enciende la nube, la deja sin responder y corre [work]: lo que alcanzó a quedar anotado
    Future<List<Object?>> queued(Future<Object?> Function() work, int expected) async {
      await SupabaseService.instance.waitForPendingWrites();
      await AppDatabase.instance.setSetting('cloud_sync_enabled', 'true');
      final never = Completer<int>();
      SupabaseService.instance.flushForTest = () => never.future;
      addTearDown(() {
        SupabaseService.instance.flushForTest = null;
        if (!never.isCompleted) never.complete(0);
      });
      final done = work();
      var operations = <Object?>[];
      for (var i = 0; i < 40 && operations.length < expected; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        operations = [
          for (final r in await (await db()).query('pending_sync', where: "operation <> 'insert_activity'", orderBy: 'id')) r['operation']
        ];
      }
      never.complete(0);
      await done;
      return operations;
    }

    test('devolver', () async {
      final sale = await sell('M', method: 'FIADO', customer: 'Ana');
      expect(await queued(() => repo.returnSale(sale, quantity: 1, restock: true), 4),
          ['upsert_sale', 'adjust_stock', 'adjust_variant_stock', 'adjust_debt']);
    });

    test('anular', () async {
      final sale = await sell('M', method: 'FIADO', customer: 'Ana');
      expect(await queued(() => repo.voidSale(sale), 4), ['upsert_sale', 'adjust_stock', 'adjust_variant_stock', 'adjust_debt']);
    });

    test('fiarle a un cliente nuevo: primero el cliente', () async {
      expect(await queued(() => sell('M', method: 'FIADO', customer: 'Luis'), 4),
          ['upsert_customer', 'upsert_sale', 'adjust_stock', 'adjust_variant_stock']);
    });

    test('fiar en una sede extra a un cliente nuevo: el cliente, su deuda y la venta', () async {
      for (final key in ['', 'M']) {
        await (await db()).insert('branch_stock',
            {'branch_id': 'b1', 'business_id': biz, 'product_id': 'cam', 'variant_key': key, 'stock': 5, 'updated_at': '2026-10-30'});
      }
      await BranchRepository.instance.choose('b1');
      expect(await queued(() => sell('M', method: 'FIADO', customer: 'Luis'), 4),
          ['upsert_customer', 'adjust_debt', 'upsert_sale', 'adjust_branch_stock']);
    });
  });

  test('la marca viaja a la nube; el motivo no', () {
    expect(SupabaseService.cloudSaleNote(SalesRepository.exchangeNote('#INV-123')), 'Cambio de la venta #INV-123');
    expect(SupabaseService.cloudSaleNote('Pedido T-0008 de la tienda'), isNotNull);
    expect(SupabaseService.cloudSaleNote('Devolución: le quedó grande'), isNull);
  });
}
