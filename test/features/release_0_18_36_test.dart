import 'dart:convert';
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
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/business_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/home/presentation/screens/main_navigation_screen.dart';
import 'package:stockealo/features/services/models/work_schedule.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/products/models/product_variant.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/models/cart_item.dart';
import 'package:stockealo/core/permissions/permissions.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/pro/data/pro_service.dart';
import 'package:stockealo/features/pro/presentation/screens/pro_screen.dart';
import 'package:stockealo/features/services/models/service_models.dart';
import 'package:stockealo/features/services/presentation/screens/services_tab.dart';
import 'package:stockealo/features/services/presentation/widgets/services_actions.dart';
import 'package:stockealo/features/team/data/roles_repository.dart';
import 'package:stockealo/features/team/presentation/screens/roles_screen.dart';

import '../support/settle.dart';

/// 0.18.36 (docs/plan-0.18.36.md)
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'release-01836-test';
  const businessId = 'biz-01836';
  final appDb = AppDatabase.instance;
  final now = DateTime(2026, 12, 30, 9);
  final business = Business(id: businessId, userId: 'u1', name: 'Ropa', createdAt: now);

  setUpAll(() async {
    dbDir = await Directory.systemTemp.createTemp('stockealo_01836_');
    await databaseFactory.setDatabasesPath(dbDir.path);
  });

  setUp(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
    await appDb.useAccount(account);
    final db = await appDb.database;
    await db.insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await db.insert('businesses', business.toMap());
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
  });

  tearDown(() {
    AuthRepository.debugCurrentUser = null;
    ProService.instance.status.value = ProStatus.none;
    Permissions.current = Permissions.owner;
  });

  group('Dos tallas del mismo producto en una venta', () {
    ProductVariant size(String id, String value, int stock) => ProductVariant(
        id: id, businessId: businessId, productId: 'camisa', attributeValue: value, stock: stock, createdAt: now, updatedAt: now);

    Future<Product> shirt() async {
      final s = size('v-s', 'S', 4), m = size('v-m', 'M', 6);
      final product = Product(
        id: 'camisa',
        businessId: businessId,
        code: 'C1',
        name: 'Camisa',
        category: 'Ropa',
        purchasePrice: 20000,
        salePrice: 40000,
        stock: 10,
        hasVariants: true,
        variants: [s, m],
        createdAt: now,
        updatedAt: now,
      );
      final db = await appDb.database;
      await db.insert('products', {
        'id': 'camisa',
        'business_id': businessId,
        'code': 'C1',
        'name': 'Camisa',
        'category': 'Ropa',
        'purchase_price': 20000,
        'sale_price': 40000,
        'stock': 10,
        'has_variants': 1,
        'created_at': now.toIso8601String(),
        'updated_at': now.toIso8601String(),
      });
      for (final v in [s, m]) {
        await db.insert('product_variants', v.toMap());
      }
      return product;
    }

    test('el total baja por las dos y cada talla por la suya', () async {
      final product = await shirt();
      await SalesRepository.instance.recordMultiProductSale(businessId: businessId, paymentMethod: 'EFECTIVO', items: [
        CartItem(product: product, variant: product.variants[0], quantity: 2),
        CartItem(product: product, variant: product.variants[1], quantity: 3),
      ]);
      final db = await appDb.database;
      expect((await db.query('products')).single['stock'], 5);
      final sizes = {for (final v in await db.query('product_variants')) v['id']: v['stock']};
      expect(sizes, {'v-s': 2, 'v-m': 3});
      final moves = await db.query('stock_movements', orderBy: 'resulting_stock DESC');
      expect([for (final m in moves) m['resulting_stock']], [8, 5]);

      // Anular la venta completa devuelve las dos
      final sale = (await SalesRepository.instance.getSales(businessId: businessId)).first;
      await SalesRepository.instance.voidSale(sale, reason: 'prueba');
      expect((await db.query('products')).single['stock'], 10);
      expect({for (final v in await db.query('product_variants')) v['id']: v['stock']}, {'v-s': 4, 'v-m': 6});
    });
  });

  const noPlan = ProStatus(active: false);
  const onlyPro = ProStatus(active: true, kind: 'business');
  const withServices = ProStatus(active: true, kind: 'services', services: true);

  Future<void> settle(WidgetTester tester) => settleWork(tester, pump: const Duration(milliseconds: 80));

  Future<void> show(WidgetTester tester, Widget child, {double width = 390}) async {
    tester.view.physicalSize = Size(width, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.build(Brightness.light), home: Scaffold(body: child)));
    await settle(tester);
  }

  group('Servicios es de Pro Servicios', () {
    test('se cierra solo cuando se sabe que no hay plan', () {
      expect(ProStatus.none.servicesLocked, isFalse, reason: 'sin respuesta de la nube no se cierra nada');
      expect(noPlan.servicesLocked, isTrue);
      expect(onlyPro.servicesLocked, isTrue);
      expect(withServices.servicesLocked, isFalse);
    });

    test('sin internet, un plan ya vencido se recuerda', () async {
      await appDb.setSetting('pro_last_$businessId', jsonEncode({'active': true, 'kind': 'services', 'services': true, 'ends_at': '2020-01-01T00:00:00Z'}));
      await ProService.instance.refresh(businessId);
      expect(ProService.instance.status.value.servicesLocked, isTrue);
      await ProService.instance.refresh('otro-negocio');
      expect(ProService.instance.status.value.servicesLocked, isFalse);
    });

    test('sin internet, el plan pagado y vigente no se cierra', () async {
      await appDb.setSetting('pro_last_$businessId', jsonEncode({'active': true, 'kind': 'services', 'services': true, 'ends_at': '2099-01-01T00:00:00Z'}));
      await ProService.instance.refresh(businessId);
      expect(ProService.instance.status.value.services, isTrue);
      expect(ProService.instance.status.value.servicesLocked, isFalse);
    });

    test('los planes ya no hablan de 3 empleados', () {
      expect(proServicesBenefits.map((b) => '${b.$2} ${b.$3}').join(' '), isNot(contains('hasta 3')));
    });

    for (final status in [ProStatus.none, noPlan, onlyPro]) {
      testWidgets('sin usarlo y sin el plan se ve qué trae (${status.kind}, ${status.known})', (tester) async {
        ProService.instance.status.value = status;
        final b = Business(id: businessId, userId: 'u1', name: 'Barbería', icon: 'content_cut', createdAt: now);
        await show(tester, ServicesTab(business: b, userRole: 'OWNER'));
        expect(find.text('Servicios viene con Pro Servicios'), findsOneWidget);
        expect(find.text('Ver Pro Servicios'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    final used = Business(
        id: businessId, userId: 'u1', name: 'Lavadero', servicesEnabled: true, serviceType: ServiceTemplate.lavadero.code, createdAt: now);

    for (final width in [390.0, 1200.0]) {
      testWidgets('si el plan se vence se ve lo guardado, sin recibir nuevos, a ${width.toInt()} px', (tester) async {
        ProService.instance.status.value = noPlan;
        await show(tester, ServicesTab(business: used, userRole: 'OWNER'), width: width);
        expect(find.textContaining('Este negocio no tiene Pro Servicios.'), findsOneWidget);
        expect(find.textContaining('+ Recibir'), findsNothing);
        expect(find.text('Comisiones'), findsOneWidget, reason: 'lo que ya ganó el equipo se puede pagar');
        expect(find.text('Mensajes'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('con el plan sigue igual', (tester) async {
      ProService.instance.status.value = withServices;
      await show(tester, ServicesTab(business: used, userRole: 'OWNER'));
      expect(find.textContaining('no tiene Pro Servicios'), findsNothing);
      expect(find.textContaining('+ Recibir'), findsOneWidget);
    });

    testWidgets('pedir «Recibir» desde Inicio explica por qué no se puede', (tester) async {
      ProService.instance.status.value = noPlan;
      Permissions.current = Permissions.cashier;
      await show(tester, ServicesTab(business: used, userRole: 'OWNER'));
      ServicesActions.receiveRequest.value = true;
      await settle(tester);
      expect(find.text('Necesitas Pro Servicios'), findsOneWidget);
      expect(find.textContaining('Pídele al dueño'), findsWidgets);
    });
  });

  for (final (status, blocked) in [(withServices, true), (noPlan, false), (ProStatus.none, true)]) {
    testWidgets('horario de acceso: ${blocked ? 'bloquea' : 'en pausa'} (plan ${status.kind}, ${status.known})', (tester) async {
      tester.view.physicalSize = const Size(1300, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // Un turno que hoy no toca: siempre está fuera de su horario
      final otherDay = DateTime.now().weekday % 7 + 1;
      await tester.runAsync(() async {
        SharedPreferences.setMockInitialValues({});
        await initializeDateFormatting('es_CO');
        final db = await appDb.database;
        await db.insert('users', {'id': 'otra', 'email': 'otra@x.com', 'password': '', 'created_at': '2026-10-01'});
        await db.update('businesses', {'user_id': 'otra'});
        await db.insert('business_members', {
          'id': 'm1',
          'business_id': businessId,
          'user_id': 'u1',
          'email': 'ana@x.com',
          'role': 'CASHIER',
          'status': 'ACTIVE',
          'access_schedule': WorkSchedule({otherDay: WorkSchedule.typical.days.values.first}).encode(),
          'created_at': now.toIso8601String(),
        });
        // El plan se lee de lo último guardado, como sin internet
        if (status.known) {
          await appDb.setSetting('pro_last_$businessId', jsonEncode({'active': status.active, 'kind': status.kind, 'services': status.services}));
        }
        ProService.instance.debugForgetBusiness();
        BusinessRepository.instance.setActiveBusiness(null);
      });
      await tester.pumpWidget(MaterialApp(home: MainNavigationScreen(userId: 'u1', onLogout: () {})));
      await settle(tester);
      await settle(tester);
      expect(find.text('Estás fuera de tu horario'), blocked ? findsOneWidget : findsNothing);
      expect(find.text('Inicio'), blocked ? findsNothing : findsWidgets);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    });
  }

  group('Topes por rol sin Pro', () {
    Future<Map<RoleLimit, double>> limits() async =>
        (await RolesRepository.instance.list(businessId)).firstWhere((r) => r.builtin == Permissions.cashier).limits;

    Finder field(String text) => find.widgetWithText(TextField, text);

    testWidgets('el que quedó se sube, pero no se baja ni se pone otro', (tester) async {
      await tester.runAsync(() async {
        final repo = RolesRepository.instance;
        await repo.save(
            repo.builtinWith(businessId, Permissions.cashier, Permissions.defaultsFor(Permissions.cashier), limits: {RoleLimit.discountPct: 10}),
            summary: 'x');
      });
      ProService.instance.status.value = noPlan;
      await show(tester, RolesScreen(business: business, canEdit: true), width: 1400);
      expect(tester.widgetList<TextField>(find.byType(TextField)).where((f) => f.enabled ?? true).length, 1);
      await tester.enterText(field('10'), '5');
      await tester.pump();
      await tester.tap(find.textContaining('Guardar').last);
      await settle(tester);
      expect(find.textContaining('pero no bajarlo'), findsOneWidget);
      expect(await tester.runAsync(limits), {RoleLimit.discountPct: 10});
      await tester.enterText(field('5'), '20');
      await tester.pump();
      await tester.tap(find.textContaining('Guardar').last);
      await settle(tester);
      expect(await tester.runAsync(limits), {RoleLimit.discountPct: 20});
      await tester.pump(const Duration(seconds: 6));
    });
  });
}
