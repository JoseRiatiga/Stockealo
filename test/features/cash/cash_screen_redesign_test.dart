import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/business_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/business/presentation/active_business_scope.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/cash/models/cash_session.dart';
import 'package:stockealo/features/cash/presentation/screens/cash_register_screen.dart';

/// 0.18.16 (Fase 1): Caja con pestañas Turno, Movimientos y Cierres y botón principal
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'cash-redesign-test';
  const businessId = 'biz-cash';
  final appDb = AppDatabase.instance;
  final cash = CashRegisterRepository.instance;
  final now = appNow();
  final business = Business(id: businessId, userId: 'u1', name: 'Barbería', cashRegisterEnabled: true, createdAt: now);

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_cash_redesign_');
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
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
    BusinessRepository.instance.activeBusinessNotifier.value = business;
  });

  tearDown(() {
    AuthRepository.debugCurrentUser = null;
    BusinessRepository.instance.activeBusinessNotifier.value = null;
  });

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  Future<void> waitFor(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 40 && f.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  Future<void> drain(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  void size(WidgetTester tester, double width) {
    tester.view.physicalSize = Size(width, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Widget app() => MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: ActiveBusinessScope(child: const CashRegisterScreen(businessId: businessId, userName: 'Ana', embedded: true)),
      );

  testWidgets('celular, caja cerrada: pestañas sin «Más», abrir desde el formulario y «Abrir caja» en las otras', (tester) async {
    size(tester, 390);
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('BARBERÍA · Caja cerrada'));
    expect(find.text('BARBERÍA · Caja cerrada'), findsOneWidget);
    for (final t in ['Turno', 'Movimientos', 'Cierres']) {
      expect(find.text(t), findsOneWidget);
    }
    expect(find.text('Más'), findsNothing, reason: 'la Caja no tiene «Más»');
    // En Turno el único «Abrir caja» es el del formulario
    expect(find.text('La caja está cerrada'), findsOneWidget);
    expect(find.text('Abrir caja'), findsOneWidget);

    await tester.tap(find.text('Movimientos'));
    await tester.pump();
    expect(find.textContaining('Aquí salen las entradas y salidas del turno abierto'), findsOneWidget);
    expect(find.text('Abrir caja'), findsOneWidget, reason: 'botón de abajo');

    // «Abrir caja» de abajo lleva a Turno
    await tester.tap(find.text('Abrir caja'));
    await tester.pump();
    expect(find.text('La caja está cerrada'), findsOneWidget);

    await tester.tap(find.text('Cierres'));
    await tester.pump();
    expect(find.text('Todavía no hay cierres de caja.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('celular, caja abierta: «± Movimiento» y «Cerrar caja» abajo; adentro se elige entrada o salida', (tester) async {
    size(tester, 390);
    await tester.runAsync(() => cash.openSession(businessId: businessId, openingAmount: 50000, openedBy: 'Ana'));
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('BARBERÍA · Caja abierta · Ana'));
    expect(find.text('BARBERÍA · Caja abierta · Ana'), findsOneWidget);
    expect(find.text('± Movimiento'), findsOneWidget);
    expect(find.text('Cerrar caja'), findsOneWidget);
    expect(find.text('+ Entrada'), findsNothing, reason: 'en el celular no caben tres');
    expect(find.text('Debería haber en la caja'), findsOneWidget);

    await tester.tap(find.text('± Movimiento'));
    await tester.pumpAndSettle();
    expect(find.text('Entrada o salida de dinero'), findsOneWidget);
    expect(find.text('Gasto'), findsOneWidget, reason: 'empieza en Salida');
    await tester.tap(find.text('Entrada'));
    await tester.pump();
    expect(find.text('Gasto'), findsNothing);
    expect(find.text('Más base'), findsOneWidget, reason: 'motivos de entrada');

    // Movimientos vacío
    Navigator.of(tester.element(find.text('Entrada o salida de dinero'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Movimientos'));
    await tester.pump();
    expect(find.text('Todavía no hay entradas ni salidas en este turno.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('computador, caja abierta: Entrada, Salida y Cerrar caja arriba; la lista de movimientos y los cierres', (tester) async {
    size(tester, 1280);
    await tester.runAsync(() async {
      final old = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
      await cash.closeSession(session: old, countedAmount: 0);
      final s = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
      await cash.addMovement(session: s, kind: CashMovement.entry, reason: 'BASE', amount: 20000);
    });
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('+ Entrada'));
    expect(find.text('+ Entrada'), findsOneWidget);
    expect(find.text('− Salida'), findsOneWidget);
    expect(find.text('Cerrar caja'), findsOneWidget);
    expect(find.text('± Movimiento'), findsNothing);

    await tester.tap(find.text('Movimientos'));
    await tester.pump();
    expect(find.text('Entradas y salidas'), findsOneWidget);
    expect(find.textContaining('Más base'), findsOneWidget);

    await tester.tap(find.text('Cierres'));
    await tester.pump();
    expect(find.text('Cierres anteriores'), findsOneWidget);
    expect(find.text('Justa'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });
}
