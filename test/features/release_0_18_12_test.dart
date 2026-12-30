import 'dart:io';

import 'package:stockealo/features/sales/presentation/widgets/transfer_fields.dart';
import 'package:stockealo/core/utils/money_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/branch_prices.dart';
import 'package:stockealo/features/business/data/branch_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/customers/data/branch_debts.dart';
import 'package:stockealo/features/customers/data/customer_repository.dart';
import 'package:stockealo/features/products/data/product_repository.dart';
import 'package:stockealo/features/products/models/category.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/products/models/price_tier.dart';
import 'package:stockealo/features/dashboard/data/home_data.dart';
import 'package:stockealo/features/dashboard/data/dashboard_repository.dart';
import 'package:stockealo/features/products/presentation/widgets/restock_order_modal.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/models/cart_item.dart';
import 'package:stockealo/features/sales/models/payment_method.dart';
import 'package:stockealo/features/sales/models/transfer_info.dart';
import 'package:stockealo/features/store/data/online_store_service.dart';

/// 0.18.12 (docs/plan-0.18.12.md): banco y referencia en la transferencia, avisos de
/// stock, fiados por sede y precios por sede
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'release-01812-test';
  const businessId = 'biz-01812';
  const norte = 'sede-norte';
  final appDb = AppDatabase.instance;
  final now = DateTime(2026, 11, 30, 10);
  final business = Business(id: businessId, userId: 'u1', name: 'Lavadero El Sol', createdAt: now);

  Product product(String id, {double price = 10000, int stock = 10, int minStock = 2, String category = 'Insumos'}) => Product(
        id: id, businessId: businessId, code: 'C-$id', name: 'Producto $id', category: category,
        purchasePrice: 5000, salePrice: price, stock: stock, minStock: minStock, createdAt: now, updatedAt: now,
      );

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    dbDir = await Directory.systemTemp.createTemp('stockealo_01812_');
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
    await db.insert('branches', {'id': norte, 'business_id': businessId, 'name': 'Norte', 'status': 'ACTIVE', 'usable': 1, 'created_at': now.toIso8601String()});
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
    await ProductRepository.instance.insertProduct(product('a'));
    await BranchRepository.instance.use(businessId, role: 'OWNER');
  });

  tearDown(() async {
    await BranchRepository.instance.choose(null);
    AuthRepository.debugCurrentUser = null;
  });

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  Future<Product> load(String id) async => (await ProductRepository.instance.getProductById(id, businessId))!;

  // ---------------------------------------------------------------------------
  group('Parte 1: Transferencia con banco y referencia', () {
    test('«Nequi» escrito como otro banco pasa a Nequi (0.18.35)', () {
      final t = TransferController()
        ..pickOther()
        ..otherBank.text = ' nequi ';
      expect(t.takeNequi(), isTrue);
      expect(t.info, isNull, reason: 'no queda como banco');
      t
        ..pickOther()
        ..otherBank.text = 'Bancoomeva';
      expect(t.takeNequi(), isFalse);
      expect(t.info?.bank, 'Bancoomeva');
      final split = {for (final m in PaymentMethod.forMixed) m: TextEditingController()};
      split[PaymentMethod.nequi]!.text = '5000';
      split[PaymentMethod.transfer]!.text = '7000';
      TransferController.moveToNequi(split);
      expect((MoneyInput.parse(split[PaymentMethod.nequi]!.text), split[PaymentMethod.transfer]!.text), (12000, ''));
    });

    test('los datos se limpian y solo aplican si entró algo por transferencia', () {
      expect(TransferInfo.of('  ', ''), isNull);
      expect(TransferInfo.of(' Nu ', ' 4821 ')!.bank, 'Nu');
      expect(TransferInfo.appliesTo(PaymentMethod.transfer, null), isTrue);
      expect(TransferInfo.appliesTo(PaymentMethod.cash, null), isFalse);
      expect(TransferInfo.appliesTo(PaymentMethod.mixed, {PaymentMethod.cash: 10}), isFalse);
      expect(TransferInfo.appliesTo(PaymentMethod.mixed, {PaymentMethod.transfer: 10}), isTrue);
      expect(TransferInfo.paymentLabel(PaymentMethod.transfer, 'Bancolombia', '4821'), 'Transferencia · Bancolombia · Ref. 4821');
      expect(TransferInfo.paymentLabel(PaymentMethod.transfer, null, null), 'Otro banco');
      expect(TransferInfo.paymentLabel(PaymentMethod.transfer, null, null, receipt: true), 'Transferencia', reason: 'en el recibo');
      expect(TransferInfo.mainBanks, isNot(contains('Nequi')), reason: 'Nequi es su propia forma de pago');
    });

    test('la venta guarda banco y referencia en cada línea; el cierre agrupa por banco', () async {
      await ProductRepository.instance.insertProduct(product('b', price: 5000));
      final session = await CashRegisterRepository.instance.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
      final sales = await SalesRepository.instance.recordMultiProductSale(
        businessId: businessId,
        items: [CartItem(product: await load('a'), quantity: 2), CartItem(product: await load('b'), quantity: 1)],
        paymentMethod: PaymentMethod.transfer,
        transfer: const TransferInfo(bank: 'Bancolombia', ref: '4821'),
      );
      expect(sales.every((s) => s.transferBank == 'Bancolombia' && s.transferRef == '4821'), isTrue);
      final row = (await (await appDb.database).query('sales', where: 'id = ?', whereArgs: [sales.first.id])).first;
      expect(row['transfer_bank'], 'Bancolombia');

      // Otra sin banco y una mixta con parte por transferencia desde Nu
      await SalesRepository.instance.recordMultiProductSale(
        businessId: businessId, items: [CartItem(product: await load('b'), quantity: 1)], paymentMethod: PaymentMethod.transfer);
      await SalesRepository.instance.recordMultiProductSale(
        businessId: businessId,
        items: [CartItem(product: await load('a'), quantity: 1)],
        paymentMethod: PaymentMethod.mixed,
        paymentSplit: {PaymentMethod.cash: 4000, PaymentMethod.transfer: 6000},
        transfer: const TransferInfo(bank: 'Nu'),
      );
      // En efectivo, el banco no se guarda aunque venga
      final cash = await SalesRepository.instance.recordMultiProductSale(
        businessId: businessId,
        items: [CartItem(product: await load('b'), quantity: 1)],
        paymentMethod: PaymentMethod.cash,
        transfer: const TransferInfo(bank: 'BBVA'),
      );
      expect(cash.single.transferBank, isNull);

      final sum = await CashRegisterRepository.instance.summarize(session, until: DateTime(2100));
      expect(sum.byBank['Bancolombia'], 25000, reason: 'la venta de 2 productos cuenta su total una vez');
      expect(sum.byBank['Nu'], 6000, reason: 'del mixto, solo la parte por transferencia');
      expect(sum.byBank[TransferInfo.noBank], 5000);
      expect(sum.bankBreakdown.last.key, TransferInfo.noBank, reason: '«Sin banco» al final');
      expect(sum.byBank.containsKey('BBVA'), isFalse);
    });

    test('el abono por transferencia guarda su banco y suma al cierre', () async {
      final session = await CashRegisterRepository.instance.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
      await SalesRepository.instance.recordMultiProductSale(
        businessId: businessId, items: [CartItem(product: await load('a'), quantity: 3)],
        paymentMethod: PaymentMethod.credit, customerName: 'Carlos');
      final carlos = (await CustomerRepository.instance.findByName(businessId, 'Carlos'))!;
      final r = await CustomerRepository.instance.recordPayment(
        customerId: carlos.id, businessId: businessId, amount: 10000,
        paymentMethod: PaymentMethod.transfer, transfer: const TransferInfo(bank: 'Davivienda', ref: '99'));
      expect(r.payment.transferBank, 'Davivienda');
      final sum = await CashRegisterRepository.instance.summarize(session, until: DateTime(2100));
      expect(sum.byBank['Davivienda'], 10000);
    });
  });

  // ---------------------------------------------------------------------------
  group('Parte 2: avisos de stock', () {
    test('un producto nuevo viene con mínimo 0 y el aviso encendido; los de antes conservan su mínimo', () async {
      final fresh = Product(
          id: 'n', businessId: businessId, code: 'N', name: 'Nuevo', category: 'Insumos',
          purchasePrice: 0, salePrice: 1000, stock: 0, createdAt: now, updatedAt: now);
      expect(fresh.minStock, 0);
      expect(fresh.stockAlert, isTrue);
      expect((await load('a')).minStock, 2, reason: 'no se tocan los productos que ya existen');
      // Con mínimo 0 solo avisa al agotarse
      final one = fresh.copyWith(stock: 1);
      expect(one.isLowStock, isFalse);
      expect(fresh.needsRestock, isTrue);
    });

    test('apagado en el producto: sale de stock bajo, por reponer y pedido sugerido; «Agotado» sigue', () async {
      await ProductRepository.instance.insertProduct(product('c', stock: 0));
      expect((await load('c')).needsRestock, isTrue);
      await ProductRepository.instance.setProductStockAlert('c', businessId, false);
      final c = await load('c');
      expect(c.stockAlert, isFalse);
      expect(c.needsRestock, isFalse);
      expect(c.isOutOfStock, isTrue, reason: 'es un dato, no un aviso');
      expect(RestockOrderItem.needsRestock(c), isFalse);
      final restock = await ProductRepository.instance.getRestockProducts(businessId);
      expect(restock.map((p) => p.id), isNot(contains('c')));
    });

    test('apagado en la categoría: ningún producto de esa categoría avisa', () async {
      await ProductRepository.instance.insertProduct(product('d', stock: 1, minStock: 3, category: 'Bebidas'));
      final cat = await ProductRepository.instance.addCategory('Bebidas', businessId);
      expect((await load('d')).isLowStock, isTrue);
      await ProductRepository.instance.setCategoryStockAlert(cat, false);
      final d = await load('d');
      expect(d.stockAlert, isTrue, reason: 'el del producto sigue encendido');
      expect(d.categoryAlert, isFalse);
      expect(d.isLowStock, isFalse);
      final stats = await ProductRepository.instance.getInventoryStats(businessId);
      expect(stats['lowStock'], 0);
      expect(Category.fromMap((await (await appDb.database).query('categories')).first).stockAlert, isFalse);
    });

    test('Inicio, el tablero y el resumen del día no avisan de lo apagado (regla en SQL)', () async {
      await ProductRepository.instance.insertProduct(product('e', stock: 0));
      await ProductRepository.instance.insertProduct(product('f', stock: 1, minStock: 3, category: 'Bebidas'));
      final cat = await ProductRepository.instance.addCategory('Bebidas', businessId);
      var home = await HomeRepository.instance.load(businessId);
      expect(home.attention.map((i) => i.refId), containsAll(['e', 'f']));
      var sum = await DashboardRepository.instance.getDashboardSummary(businessId, period: 'today');
      expect(sum['outOfStock'], 1);
      expect(sum['lowStock'], 1);

      await ProductRepository.instance.setProductStockAlert('e', businessId, false);
      await ProductRepository.instance.setCategoryStockAlert(cat, false);
      home = await HomeRepository.instance.load(businessId);
      expect(home.attention.map((i) => i.refId), isNot(contains('e')));
      expect(home.attention.map((i) => i.refId), isNot(contains('f')));
      sum = await DashboardRepository.instance.getDashboardSummary(businessId, period: 'today');
      expect(sum['outOfStock'], 0);
      expect(sum['lowStock'], 0);
    });

    test('guardar el producto conserva el interruptor', () async {
      await ProductRepository.instance.setProductStockAlert('a', businessId, false);
      final a = await load('a');
      await ProductRepository.instance.updateProduct(a.copyWith(name: 'Renombrado'));
      expect((await load('a')).stockAlert, isFalse);
    });
  });

  // ---------------------------------------------------------------------------
  group('Parte 3A: fiados por sede', () {
    test('repartir el total: lo de las sedes extra y el resto en la Principal', () {
      expect(BranchDebts.split(50000, {norte: 20000}), {null: 30000, norte: 20000});
      expect(BranchDebts.split(10000, {norte: 20000}), {norte: 10000}, reason: 'nunca más que el total');
      expect(BranchDebts.split(0, const {}), isEmpty);
    });

    test('fiar en Norte, abonar en Norte, devolver y «todas las sedes» cuadra', () async {
      // Ya debía 30.000 en la Principal
      await SalesRepository.instance.recordMultiProductSale(
        businessId: businessId, items: [CartItem(product: await load('a'), quantity: 3)],
        paymentMethod: PaymentMethod.credit, customerName: 'Carlos');
      // En Norte (con stock allá) fía 20.000
      await BranchRepository.instance.choose(norte);
      final db = await appDb.database;
      await BranchRepository.setStock(db, businessId: businessId, branchId: norte, productId: 'a', stock: 5);
      final sales = await SalesRepository.instance.recordMultiProductSale(
        businessId: businessId, items: [CartItem(product: await load('a'), quantity: 2)],
        paymentMethod: PaymentMethod.credit, customerName: 'Carlos');
      var carlos = (await CustomerRepository.instance.findByName(businessId, 'Carlos'))!;
      expect(carlos.debtBalance, 50000, reason: 'el total sigue siendo de todas las sedes');
      var by = await BranchDebts.ofCustomer(carlos.id, carlos.debtBalance);
      expect(by, {null: 30000, norte: 20000});

      // El abono en Norte no puede pasar de lo de Norte
      await expectLater(
        CustomerRepository.instance.recordPayment(
            customerId: carlos.id, businessId: businessId, amount: 25000, paymentMethod: PaymentMethod.cash),
        throwsA(isA<Exception>()),
      );
      final r = await CustomerRepository.instance.recordPayment(
          customerId: carlos.id, businessId: businessId, amount: 5000, paymentMethod: PaymentMethod.cash);
      expect(r.payment.branchId, norte, reason: 'la plata entra a la caja de Norte');
      carlos = (await CustomerRepository.instance.findByName(businessId, 'Carlos'))!;
      by = await BranchDebts.ofCustomer(carlos.id, carlos.debtBalance);
      expect(by, {null: 30000, norte: 15000});

      // Devolver 1 de la venta de Norte baja la deuda de Norte
      await SalesRepository.instance.returnSale(sales.single, quantity: 1, restock: true);
      carlos = (await CustomerRepository.instance.findByName(businessId, 'Carlos'))!;
      by = await BranchDebts.ofCustomer(carlos.id, carlos.debtBalance);
      expect(by, {null: 30000, norte: 5000});
      expect(by.values.fold<double>(0, (a, b) => a + b), carlos.debtBalance, reason: 'las sedes suman el total');

      // Desde Norte, el dueño paga la deuda de la Principal
      await CustomerRepository.instance.recordPayment(
          customerId: carlos.id, businessId: businessId, amount: 10000, paymentMethod: PaymentMethod.cash, debtBranchId: null);
      carlos = (await CustomerRepository.instance.findByName(businessId, 'Carlos'))!;
      expect(await BranchDebts.ofCustomer(carlos.id, carlos.debtBalance), {null: 20000, norte: 5000});
    });

    test('el cierre de una sede extra cuenta sus abonos y no los de la Principal', () async {
      await SalesRepository.instance.recordMultiProductSale(
        businessId: businessId, items: [CartItem(product: await load('a'), quantity: 3)],
        paymentMethod: PaymentMethod.credit, customerName: 'Carlos');
      final carlos = (await CustomerRepository.instance.findByName(businessId, 'Carlos'))!;
      // Abono en la Principal
      await CustomerRepository.instance.recordPayment(
          customerId: carlos.id, businessId: businessId, amount: 4000, paymentMethod: PaymentMethod.cash);
      await BranchRepository.instance.choose(norte);
      final session = await CashRegisterRepository.instance.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
      // Abono en Norte, a la deuda de la Principal
      await CustomerRepository.instance.recordPayment(
          customerId: carlos.id, businessId: businessId, amount: 6000, paymentMethod: PaymentMethod.cash, debtBranchId: null);
      final sum = await CashRegisterRepository.instance.summarize(session, until: DateTime(2100));
      expect(sum.cashPayments, 6000);
    });

    test('anular una venta fiada de Norte baja la deuda de Norte', () async {
      await BranchRepository.instance.choose(norte);
      final db = await appDb.database;
      await BranchRepository.setStock(db, businessId: businessId, branchId: norte, productId: 'a', stock: 5);
      final sales = await SalesRepository.instance.recordMultiProductSale(
        businessId: businessId, items: [CartItem(product: await load('a'), quantity: 2)],
        paymentMethod: PaymentMethod.credit, customerName: 'Luz');
      await SalesRepository.instance.voidSale(sales.single, reason: 'prueba');
      final luz = (await CustomerRepository.instance.findByName(businessId, 'Luz'))!;
      expect(luz.debtBalance, 0);
      expect((await BranchDebts.extrasOf(businessId))[luz.id], isNull);
    });
  });

  // ---------------------------------------------------------------------------
  group('Parte 3B: precios por sede', () {
    test('la sede con precio propio cobra ese; la Principal y el precio del negocio no cambian', () async {
      await BranchPrices.set(businessId: businessId, branchId: norte, itemId: 'a', price: 12000);
      await BranchRepository.instance.choose(norte);
      final inNorte = await load('a');
      expect(inNorte.salePrice, 12000);
      expect(inNorte.businessPrice, 10000);
      final db = await appDb.database;
      await BranchRepository.setStock(db, businessId: businessId, branchId: norte, productId: 'a', stock: 5);
      final sale = await SalesRepository.instance.recordMultiProductSale(
        businessId: businessId, items: [CartItem(product: await load('a'), quantity: 1)], paymentMethod: PaymentMethod.cash);
      expect(sale.single.totalAmount, 12000);

      await BranchRepository.instance.choose(null);
      final inMain = await load('a');
      expect(inMain.salePrice, 10000);
      expect(inMain.businessPrice, isNull);

      // Cambiar el precio del negocio no toca el de Norte
      await ProductRepository.instance.updateProduct(inMain.copyWith(salePrice: 11000));
      await BranchRepository.instance.choose(norte);
      expect((await load('a')).salePrice, 12000);

      // Volver al precio del negocio
      await BranchPrices.set(businessId: businessId, branchId: norte, itemId: 'a', price: null);
      expect((await load('a')).salePrice, 11000);
    });

    test('el precio por mayor nunca sale más caro que el precio de la sede', () {
      final p = product('t', price: 8000).copyWith(priceTiers: const [PriceTier(10, 9000)]);
      expect(p.unitPriceFor(12), 8000);
      final store = StoreProduct.fromJson({
        'id': 't', 'name': 'T', 'category': 'X', 'price': 10000,
        'price_tiers': [{'min': 10, 'price': 9000}],
        'branch_prices': {norte: 8500},
      });
      expect(store.inBranch(norte).priceTiers, isEmpty);
      expect(store.inBranch('').priceTiers, hasLength(1));
    });

    test('la tienda en línea muestra el precio de la sede elegida, con su promoción', () {
      final p = StoreProduct.fromJson({
        'id': 'a', 'name': 'Shampoo', 'category': 'Insumos', 'price': 10000,
        'branch_prices': {norte: 12000},
        'promo': {'name': 'Fin de mes', 'kind': 'PERCENT', 'percent_off': 10, 'buy_qty': 2, 'pay_qty': 1, 'ends_at': '2100-01-01'},
      });
      expect(p.price, 9000);
      final n = p.inBranch(norte);
      expect(n.price, 10800);
      expect(n.oldPrice, 12000);
      expect(p.inBranch('').price, 9000, reason: 'la Principal cobra el precio del negocio');
    });
  });
}
