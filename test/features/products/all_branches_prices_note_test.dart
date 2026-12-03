import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/branch_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/products/presentation/screens/products_list_screen.dart';

/// 0.18.15 (Fase 5): en Productos con «Todas las sedes», una nota de que los precios
/// que se ven son los del negocio y cada sede puede tener los suyos
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'all-branches-prices-test';
  const businessId = 'biz-prices';
  const note = 'Estás viendo todas las sedes: los precios son los del negocio. '
      'Una sede puede tener su propio precio; lo ves al abrir el producto.';
  final appDb = AppDatabase.instance;
  final branches = BranchRepository.instance;
  final now = appNow();
  final business = Business(id: businessId, userId: 'u1', name: 'Tienda', createdAt: now);

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    dbDir = await Directory.systemTemp.createTemp('stockealo_prices_note_');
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
    await db.insert('branches', {
      'id': 'br-norte', 'business_id': businessId, 'name': 'Norte', 'status': 'ACTIVE', 'usable': 1,
      'created_at': now.toIso8601String(),
    });
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
    await branches.use(businessId, role: 'OWNER');
  });

  tearDown(() async {
    branches.setViewAll(false);
    await branches.choose(null);
    final db = await appDb.database;
    await db.delete('branches');
    await branches.use(businessId, role: 'OWNER');
    AuthRepository.debugCurrentUser = null;
  });

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  void size(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  testWidgets('con «Todas las sedes» sale la nota y al elegir una sede se va', (tester) async {
    size(tester);
    branches.setViewAll(true);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: const ProductsListScreen(userId: 'u1', userRole: 'OWNER'),
    ));
    await settle(tester);
    expect(find.text(note), findsOneWidget);

    branches.setViewAll(false);
    await settle(tester);
    expect(find.text(note), findsNothing, reason: 'en una sede los precios ya son los de ella');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
  });

  testWidgets('en una sede no sale la nota', (tester) async {
    size(tester);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: const ProductsListScreen(userId: 'u1', userRole: 'OWNER'),
    ));
    await settle(tester);
    expect(find.text(note), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
  });
}
