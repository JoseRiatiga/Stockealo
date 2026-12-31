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
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/customers/data/customer_repository.dart';
import 'package:stockealo/features/products/data/product_repository.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/models/cart_item.dart';
import 'package:stockealo/features/sales/models/sale.dart';
import 'package:stockealo/features/sales/presentation/screens/sales_history_screen.dart';
import 'package:stockealo/features/sales/presentation/widgets/sale_card.dart';
import 'package:stockealo/features/sales/presentation/widgets/void_sale.dart';
import 'package:stockealo/features/services/data/services_repository.dart';
import 'package:stockealo/features/services/models/service_models.dart';

import '../support/settle.dart';

/// 0.18.38: al anular o devolver un fiado que ya tenía abono, la app dice cuánto hay que
/// entregarle al cliente
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'release-01838-test';
  const biz = 'biz-01838';
  final appDb = AppDatabase.instance;
  final sales = SalesRepository.instance;
  final customers = CustomerRepository.instance;

  Future<void> clean() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_01838_');
    await databaseFactory.setDatabasesPath(dbDir.path);
    SharedPreferences.setMockInitialValues({});
  });

  setUp(() async {
    await clean();
    await appDb.useAccount(account);
    final db = await appDb.database;
    final at = DateTime(2026, 12, 1);
    await db.insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await db.insert('businesses', Business(id: biz, userId: 'u1', name: 'Tienda', createdAt: at).toMap());
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: at);
    await db.insert(
        'products',
        Product(id: 'gorra', businessId: biz, code: 'G1', name: 'Gorra', category: 'Ropa', purchasePrice: 5000, salePrice: 10000, stock: 50, createdAt: at, updatedAt: at)
            .toMap());
  });

  tearDown(() => AuthRepository.debugCurrentUser = null);

  tearDownAll(() async {
    await clean();
    await dbDir.delete(recursive: true);
  });

  Future<Sale> sell(int quantity, {String method = 'FIADO', Map<String, double>? split}) async => (await sales.recordMultiProductSale(
          businessId: biz,
          items: [CartItem(product: (await ProductRepository.instance.getProductById('gorra', biz))!, quantity: quantity)],
          paymentMethod: method,
          paymentSplit: split,
          customerName: 'Luis'))
      .single;
  Future<double> debt() async => (await customers.findByName(biz, 'Luis'))!.debtBalance;
  Future<void> pay(double amount) async => customers.recordPayment(
      customerId: (await customers.findByName(biz, 'Luis'))!.id, businessId: biz, amount: amount, paymentMethod: 'EFECTIVO');
  Future<double> voided(Sale sale) async {
    var hand = 0.0;
    await sales.voidSale(sale, onHandBack: (v) => hand += v);
    return hand;
  }

  Future<double> returned(Sale sale, int quantity) async {
    var hand = 0.0;
    await sales.returnSale(sale, quantity: quantity, restock: true, onHandBack: (v) => hand += v);
    return hand;
  }

  group('Cuánto hay que entregarle', () {
    test('anular: lo que ya había abonado', () async {
      final sale = await sell(10);
      await pay(40000);
      expect(await voided(sale), 40000);
      expect(await debt(), 0);
      expect(await voided(sale), 0, reason: 'anular otra vez no hace nada');
    });

    test('anular uno pagado completo: todo', () async {
      final sale = await sell(10);
      await pay(100000);
      expect(await voided(sale), 100000);
    });

    test('sin abono, nada', () async {
      expect(await voided(await sell(10)), 0);
      expect(await returned(await sell(10), 10), 0);
      expect(await voided(await sell(10, method: 'EFECTIVO')), 0);
    });

    test('si debe otra cosa, el abono la baja y solo se entrega lo que sobre', () async {
      final sale = await sell(10);
      await sell(5);
      await pay(40000);
      expect(await voided(sale), 0);
      expect(await debt(), 10000);
    });

    test('si lo otro no alcanza, se entrega el resto', () async {
      final sale = await sell(10);
      await sell(3);
      await pay(40000);
      expect(await voided(sale), 10000);
      expect(await debt(), 0);
    });

    test('devolver por partes y después anular suma justo lo abonado', () async {
      final sale = await sell(10);
      await pay(80000);
      expect(await returned(sale, 5), 30000);
      expect(await voided(sale), 50000);
    });

    test('pago mixto: solo cuenta la parte fiada', () async {
      final sale = await sell(10, method: 'MIXTO', split: {'EFECTIVO': 60000, 'FIADO': 40000});
      await pay(15000);
      expect(await voided(sale), 15000);
    });

    test('«Anular cobro» de un trabajo suma el servicio y sus productos', () async {
      final now = DateTime.now();
      final services = ServicesRepository.instance;
      await services.saveStaff(StaffMember(id: 'andres', businessId: biz, name: 'Andrés', createdAt: now, updatedAt: now));
      final order = await services.createOrder(
        businessId: biz,
        plate: 'ABC12D',
        customerName: 'Luis',
        lines: const [WorkOrderLine(serviceId: 's1', name: 'Lavado', price: 30000, commissionPct: 40, staffIds: ['andres'])],
      );
      await sales.recordServiceSale(order: order, paymentMethod: 'FIADO', customerName: 'Luis');
      await sales.recordMultiProductSale(
          businessId: biz,
          items: [CartItem(product: (await ProductRepository.instance.getProductById('gorra', biz))!, quantity: 1)],
          paymentMethod: 'FIADO',
          customerName: 'Luis',
          workOrderId: order.id);
      await pay(35000);
      var hand = 0.0;
      await services.reopenPaid((await services.getOrder(order.id))!, onHandBack: (v) => hand += v);
      expect(hand, 35000);
      expect(await debt(), 0);
    });
  });

  group('El aviso', () {
    const notice = 'Entrégale \$40.000 y anótalo en Caja como salida.';
    String plain(String s) => s.replaceAll(RegExp(r'\s'), ' ').replaceAll('\$ ', '\$');
    Finder said(String text) => find.byWidgetPredicate((w) => w is Text && plain(w.data ?? '') == text);

    Future<void> done(WidgetTester t) async {
      await settleWork(t, rounds: 6, pump: null);
      await t.pump(const Duration(seconds: 11));
      await t.pump(const Duration(seconds: 1));
    }

    Future<void> size(WidgetTester t, double width) async {
      t.view.physicalSize = Size(width, 1500);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
    }

    for (final (width, abono) in [(360.0, 40000.0), (1280.0, 40000.0), (360.0, 0.0)]) {
      testWidgets('al anular a $width con abono de $abono', (t) async {
        await size(t, width);
        final sale = (await t.runAsync(() async {
          final s = await sell(10);
          if (abono > 0) await pay(abono);
          return s;
        }))!;
        await t.pumpWidget(MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Scaffold(body: Builder(builder: (context) => TextButton(onPressed: () => VoidSale.run(context, sale), child: const Text('ir')))),
        ));
        await t.tap(find.text('ir'));
        await settleWork(t, rounds: 6);
        await t.tap(find.text('Prueba'));
        await t.pump();
        await t.tap(find.widgetWithText(InkWell, 'Anular venta').evaluate().isEmpty ? find.text('Anular venta') : find.widgetWithText(InkWell, 'Anular venta').last);
        await settleWork(t);
        expect(said(notice), abono > 0 ? findsOneWidget : findsNothing);
        expect(find.textContaining('Venta anulada'), findsOneWidget);
        expect(t.takeException(), isNull);
        await done(t);
      });
    }

    testWidgets('al devolver desde Ventas', (t) async {
      await size(t, 1280);
      await t.runAsync(() async {
        await sell(10);
        await pay(100000);
      });
      await t.pumpWidget(MaterialApp(theme: AppTheme.build(Brightness.light), home: const SalesHistoryScreen(businessId: biz, userRole: 'OWNER')));
      await settleWork(t);
      final card = t.widget<SaleCard>(find.byType(SaleCard).first);
      card.onReturn!();
      await settleWork(t, rounds: 6);
      await t.tap(find.textContaining('Devolver 1 ·'));
      await settleWork(t);
      expect(said('Entrégale \$10.000 y anótalo en Caja como salida.'), findsOneWidget);
      expect(find.text('Devolución registrada'), findsOneWidget);
      await done(t);
    });
  });
}
