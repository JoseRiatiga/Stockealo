import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/utils/clock_text.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/branch_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/dashboard/data/home_data.dart';
import 'package:stockealo/features/products/data/product_repository.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/services/models/service_template.dart';

/// 0.18.14 (docs/plan-0.18.14.md): sedes y «Todas las sedes», barbería y detalles
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'release-01814-test';
  const businessId = 'biz-01814';
  const norte = 'sede-norte';
  final appDb = AppDatabase.instance;
  final now = DateTime(2026, 12, 2, 9);
  final business = Business(id: businessId, userId: 'u1', name: 'LAVADERO', cashRegisterEnabled: true, createdAt: now);

  Product product(String id, {int stock = 10, int minStock = 2}) => Product(
        id: id, businessId: businessId, code: 'C-$id', name: 'Producto $id', category: 'Insumos',
        purchasePrice: 5000, salePrice: 10000, stock: stock, minStock: minStock, createdAt: now, updatedAt: now,
      );

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    dbDir = await Directory.systemTemp.createTemp('stockealo_01814_');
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
    await db.insert('branches',
        {'id': norte, 'business_id': businessId, 'name': 'Norte', 'status': 'ACTIVE', 'usable': 1, 'created_at': now.toIso8601String()});
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
    await BranchRepository.instance.use(businessId, role: 'OWNER');
  });

  tearDown(() async {
    BranchRepository.instance.setViewAll(false);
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

  Future<void> norteStock(String productId, int stock, {int? min}) async {
    final db = await appDb.database;
    await db.insert('branch_stock', {
      'branch_id': norte, 'business_id': businessId, 'product_id': productId, 'variant_key': '',
      'stock': stock, 'min_stock': min, 'updated_at': now.toIso8601String(),
    });
  }

  group('Todas las sedes', () {
    test('el encabezado y Reportes dicen la sede', () async {
      final repo = BranchRepository.instance;
      expect(repo.withScope('LAVADERO'), 'LAVADERO · Principal');
      await repo.choose(norte);
      expect(repo.withScope('LAVADERO'), 'LAVADERO · Norte');
      repo.setViewAll(true);
      expect(repo.withScope('LAVADERO'), 'LAVADERO · Todas las sedes');
    });

    test('Productos suma el stock de todas las sedes', () async {
      await ProductRepository.instance.insertProduct(product('aceite', stock: 6, minStock: 5));
      await norteStock('aceite', 2, min: 5);
      await BranchRepository.instance.choose(norte);
      var list = await ProductRepository.instance.productsForView(businessId);
      expect(list.single.stock, 2, reason: 'en Norte, el de Norte');
      BranchRepository.instance.setViewAll(true);
      list = await ProductRepository.instance.productsForView(businessId);
      expect(list.single.stock, 8, reason: 'con «Todas las sedes», 6 + 2 (antes salían los 2 de Norte)');
    });

    test('«Necesita atención» usa el stock de la sede elegida', () async {
      await ProductRepository.instance.insertProduct(product('aceite', stock: 6, minStock: 5));
      await norteStock('aceite', 2, min: 5);
      var home = await HomeRepository.instance.load(businessId);
      expect(home.restockCount, 0, reason: 'en la Principal hay 6 y el mínimo es 5');
      await BranchRepository.instance.choose(norte);
      home = await HomeRepository.instance.load(businessId);
      expect(home.restockCount, 1, reason: 'en Norte hay 2 con mínimo 5 (antes no salía)');
    });

    test('las cajas abiertas de todas las sedes', () async {
      final cash = CashRegisterRepository.instance;
      await cash.openSession(businessId: businessId, openingAmount: 1000, openedBy: 'Ana');
      await BranchRepository.instance.choose(norte);
      await cash.openSession(businessId: businessId, openingAmount: 2000, openedBy: 'Ana');
      final open = await cash.openSessions(businessId);
      expect(open.map((s) => s.branchId).toSet(), {null, norte});
    });
  });

  group('Barbería y salón de belleza', () {
    test('la barbería tiene un precio por servicio', () {
      expect(ServiceTemplate.barberia.usesVehicleKinds, isFalse);
      expect(ServiceTemplate.barberia.examples.every((e) => e.prices.isEmpty && e.price > 0), isTrue);
      expect(ServiceTemplate.barberia.examples.map((e) => e.name), contains('Mascarilla'));
    });

    test('el salón de belleza cobra según el largo, sin pedirlo al recibir', () {
      final salon = ServiceTemplate.of('SALON');
      expect(salon.label, 'Salón de belleza o peluquería');
      expect(salon.vehicleKinds.map((k) => k.label), ['Corto', 'Medio', 'Largo']);
      expect(salon.kindsRequired, isFalse);
    });

    test('la sugerencia separa barbería y peluquería', () {
      expect(ServiceTemplate.suggestedFor('barberia'), ServiceTemplate.barberia);
      expect(ServiceTemplate.suggestedFor('belleza'), ServiceTemplate.salon);
    });
  });

  test('la fecha corta es igual en toda la app', () {
    expect(dayText(DateTime(2026, 12, 1), now: DateTime(2026, 12, 2)), '1 dic');
    expect(dayText(DateTime(2025, 12, 1), now: DateTime(2026, 12, 2)), '1 dic 2025');
  });
}
