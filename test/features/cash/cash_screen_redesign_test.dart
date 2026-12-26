import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/design/danger_button.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/permissions/permissions.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/business_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/business/presentation/active_business_scope.dart';
import 'package:stockealo/features/business/presentation/screens/modules_screen.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/cash/models/cash_session.dart';
import 'package:stockealo/features/cash/presentation/screens/cash_register_screen.dart';
import 'package:stockealo/features/pro/data/pro_service.dart';

/// 0.18.16 (Fase 1): Caja con pestañas Turno, Movimientos y Cierres y botón principal
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'cash-redesign-test';
  const businessId = 'biz-cash';
  final appDb = AppDatabase.instance;
  final cash = CashRegisterRepository.instance;
  // La hora del negocio: se toma en cada prueba, ya con la zona del negocio puesta (si no,
  // con el equipo en otra zona, como en la CI, las ventas quedan fuera del turno)
  late DateTime now;
  final business = Business(id: businessId, userId: 'u1', name: 'Barbería', cashRegisterEnabled: true, createdAt: DateTime(2026, 11, 1));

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
    BusinessRepository.instance.activeBusinessNotifier.value = business;
    now = appNow();
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: now);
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

  Widget app({String role = 'OWNER'}) => MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: ActiveBusinessScope(child: CashRegisterScreen(businessId: businessId, userName: 'Ana', role: role, embedded: true)),
      );

  Future<void> sale(String id, double total, String method, DateTime at) async {
    final db = await appDb.database;
    await db.insert('sales', {
      'id': id, 'business_id': businessId, 'product_name': 'Corte', 'quantity': 1, 'date': at.toIso8601String(),
      'total': total, 'total_cost': 0, 'net_profit': total, 'payment_method': method,
      'created_at': at.toIso8601String(), 'is_synced': 0,
    });
  }

  /// Turno abierto hace una hora con ventas en efectivo, Nequi y fiado
  Future<CashSession> shift() async {
    // Entre las 5 y las 6 a. m. hace una hora ya era la caja de ayer (0.18.28)
    final hourAgo = now.subtract(const Duration(hours: 1));
    final day = CashSession.dayOf(now);
    final dayStart = DateTime(day.year, day.month, day.day, CashSession.dayStartsAt);
    final opened = hourAgo.isBefore(dayStart) ? dayStart : hourAgo;
    final s = await cash.openSession(businessId: businessId, openingAmount: 50000, openedBy: 'Ana', now: opened);
    final at = opened.add(now.difference(opened) ~/ 2);
    await sale('s1', 30000, 'EFECTIVO', at);
    await sale('s2', 20000, 'NEQUI', at);
    await sale('s3', 10000, 'FIADO', at);
    return s;
  }

  testWidgets('celular, caja cerrada: pestañas sin «Más», abrir desde el formulario y «Abrir caja» en las otras', (tester) async {
    size(tester, 390);
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Barbería · Caja cerrada'));
    expect(find.text('Barbería · Caja cerrada'), findsOneWidget);
    for (final t in ['Turno', 'Movimientos', 'Cierres']) {
      expect(find.text(t), findsOneWidget);
    }
    expect(find.text('Más'), findsNothing, reason: 'la Caja no tiene «Más»');
    // En Turno el único «Abrir caja» es el del formulario
    expect(find.text('La caja está cerrada'), findsOneWidget);
    expect(find.text('Abrir caja'), findsOneWidget);

    await tester.tap(find.text('Movimientos'));
    await tester.pump();
    expect(find.textContaining('Aquí sale todo lo del turno abierto'), findsOneWidget);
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

  testWidgets('celular, caja abierta: «Entrada o salida» y «Cerrar caja» abajo; adentro se elige entrada o salida', (tester) async {
    size(tester, 390);
    await tester.runAsync(() => cash.openSession(businessId: businessId, openingAmount: 50000, openedBy: 'Ana'));
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Barbería · Caja abierta · Ana'));
    expect(find.text('Barbería · Caja abierta · Ana'), findsOneWidget);
    expect(find.text('Entrada o salida'), findsOneWidget);
    expect(find.text('Cerrar caja'), findsOneWidget);
    expect(find.text('+ Entrada'), findsNothing, reason: 'en el celular no caben tres');
    expect(find.text('Debería haber en efectivo'), findsOneWidget);

    await tester.tap(find.text('Entrada o salida'));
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
    expect(find.text('Todavía no hay ventas ni entradas o salidas en este turno.'), findsOneWidget);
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
    expect(find.text('Entrada o salida'), findsNothing);

    await tester.tap(find.text('Movimientos'));
    await tester.pump();
    expect(find.text('Movimientos del turno'), findsOneWidget);
    expect(find.textContaining('Más base'), findsOneWidget);

    await tester.tap(find.text('Cierres'));
    await tester.pump();
    expect(find.text('Cierres anteriores'), findsOneWidget);
    expect(find.text('Justa'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('Movimientos: se anula desde «⋮ › Anular» y queda tachado (Fase 3)', (tester) async {
    size(tester, 390);
    await tester.runAsync(() async {
      final s = await cash.openSession(businessId: businessId, openingAmount: 20000, openedBy: 'Ana');
      await cash.addMovement(session: s, kind: CashMovement.exit, reason: 'GASTO', amount: 5000, note: 'Hielo');
    });
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Movimientos'));
    await tester.tap(find.text('Movimientos'));
    await tester.pump();
    await waitFor(tester, find.byIcon(Icons.more_vert));
    expect(find.textContaining('Gasto (Hielo)'), findsOneWidget);
    expect(find.text('ana'), findsOneWidget, reason: 'quién la hizo, por su nombre y no su correo (0.18.18)');
    expect(find.text('ana@x.com'), findsNothing);
    expect(find.textContaining('Toca un movimiento'), findsNothing, reason: 'ya no se anula tocando la fila');

    await tester.tap(find.textContaining('Gasto (Hielo)'));
    await tester.pump();
    expect(find.text('Anular este movimiento'), findsNothing, reason: 'tocar la fila no hace nada');

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Anular').last);
    await tester.pumpAndSettle();
    expect(find.text('Anular este movimiento'), findsOneWidget);
    await tester.tap(find.widgetWithText(DangerButton, 'Anular'));
    await tester.pump();
    await waitFor(tester, find.text('Anulado'));
    expect(find.text('Anulado'), findsOneWidget);
    expect(find.byIcon(Icons.more_vert), findsNothing, reason: 'lo anulado ya no se puede anular otra vez');
    await drain(tester);
  });

  testWidgets('Movimientos vacío: el texto y los botones Entrada y Salida (Fase 3)', (tester) async {
    size(tester, 390);
    await tester.runAsync(() => cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana'));
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Movimientos'));
    await tester.tap(find.text('Movimientos'));
    await tester.pump();
    await waitFor(tester, find.text('Todavía no hay ventas ni entradas o salidas en este turno.'));
    expect(find.text('+ Entrada'), findsOneWidget);
    expect(find.text('− Salida'), findsOneWidget);
    await tester.tap(find.text('− Salida'));
    await tester.pumpAndSettle();
    expect(find.text('Gasto'), findsWidgets, reason: 'se abre la hoja de la salida');
    await drain(tester);
  });

  // 0.18.20: las ventas del turno también salen en Movimientos, con su filtro
  testWidgets('Movimientos: las ventas del turno con su forma de pago, el fiado marcado y el filtro', (tester) async {
    size(tester, 1280);
    await tester.runAsync(() async {
      final s = await shift();
      await cash.addMovement(session: s, kind: CashMovement.exit, reason: 'GASTO', amount: 5000, note: 'Hielo');
    });
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Movimientos'));
    await tester.tap(find.text('Movimientos'));
    await tester.pump();
    await waitFor(tester, find.text('Movimientos del turno'));
    expect(find.textContaining('· Corte'), findsNWidgets(3), reason: 'las tres ventas, una fila cada una');
    expect(find.text('Efectivo'), findsOneWidget);
    expect(find.text('Nequi'), findsOneWidget);
    expect(find.text('\$30.000'), findsOneWidget);
    expect(find.text('Fiado'), findsNWidgets(2), reason: 'su forma de pago y la marca de que no entró');
    expect(find.textContaining('Gasto (Hielo)'), findsOneWidget);

    await tester.tap(find.text('Ventas'));
    await tester.pump();
    expect(find.textContaining('Gasto (Hielo)'), findsNothing);
    expect(find.textContaining('· Corte'), findsNWidgets(3));

    await tester.tap(find.text('Entradas y salidas'));
    await tester.pump();
    expect(find.textContaining('· Corte'), findsNothing);
    expect(find.textContaining('Gasto (Hielo)'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('Movimientos con arqueo ciego: las ventas salen sin su valor', (tester) async {
    size(tester, 1280);
    await tester.runAsync(shift);
    Permissions.applyBusiness(builtins: {
      Permissions.cashier: Permissions.defaultsFor(Permissions.cashier).difference({Perm.cashExpected}),
    });
    addTearDown(Permissions.applyBusiness);
    await tester.pumpWidget(app(role: Permissions.cashier));
    await waitFor(tester, find.text('Movimientos'));
    await tester.tap(find.text('Movimientos'));
    await tester.pump();
    await waitFor(tester, find.text('Movimientos del turno'));
    expect(find.textContaining('· Corte'), findsNWidgets(3));
    expect(find.text('\$30.000'), findsNothing);
    expect(find.text('\$20.000'), findsNothing);
    await drain(tester);
  });

  testWidgets('celular: cerrar caja abre su página con el resumen arriba y el resultado en grande (Fase 4)', (tester) async {
    size(tester, 390);
    await tester.runAsync(shift);
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Cerrar caja'));
    await tester.tap(find.text('Cerrar caja'));
    await tester.pump();
    await waitFor(tester, find.byType(AppBar));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Cerrar caja'), findsOneWidget, reason: 'página propia, no una hoja abajo');
    expect(find.text('Debería haber en efectivo'), findsOneWidget);
    expect(find.text('Cobrado por otros medios'), findsOneWidget);
    expect(find.text('CUENTA EL EFECTIVO'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '80000');
    await tester.pump();
    expect(find.text('La caja está justa'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '70000');
    await tester.pump();
    expect(find.text('Faltan \$10.000'), findsOneWidget);
    expect(find.text('Nota (obligatoria: explica la diferencia)'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('computador: cerrar caja abre el panel a la derecha y al cerrar sale el tiquete (Fase 4)', (tester) async {
    size(tester, 1280);
    await tester.runAsync(shift);
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Cerrar caja'));
    await tester.tap(find.text('Cerrar caja'));
    await tester.pumpAndSettle();
    expect(find.text('Cuenta el efectivo que hay en la caja.'), findsOneWidget, reason: 'el panel de la derecha');
    expect(find.byType(AppBar), findsNothing);
    expect(find.text('Debería haber en efectivo'), findsNWidgets(2), reason: 'la pantalla detrás y el panel');

    await tester.enterText(find.widgetWithText(TextField, 'Efectivo contado'), '80000');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Cerrar caja').last);
    await tester.pump();
    await waitFor(tester, find.text('Caja cerrada'));
    expect(find.text('Caja cerrada'), findsWidgets);
    expect(find.text('La caja está justa'), findsWidgets);
    await drain(tester);
  });

  testWidgets('arqueo ciego: al cerrar no ve lo esperado, solo los otros medios (Fase 4)', (tester) async {
    size(tester, 390);
    await tester.runAsync(shift);
    Permissions.applyBusiness(builtins: {
      Permissions.cashier: Permissions.defaultsFor(Permissions.cashier).difference({Perm.cashExpected}),
    });
    addTearDown(Permissions.applyBusiness);
    await tester.pumpWidget(app(role: Permissions.cashier));
    await waitFor(tester, find.text('Cerrar caja'));
    await tester.tap(find.text('Cerrar caja'));
    await tester.pump();
    await waitFor(tester, find.byType(AppBar));
    await tester.pumpAndSettle();
    expect(find.text('Debería haber en efectivo'), findsNothing);
    expect(find.text('Cuenta todo el efectivo de la caja y escribe cuánto hay.'), findsOneWidget);
    expect(find.text('Cobrado por otros medios'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '1000');
    await tester.pump();
    expect(find.textContaining('Faltan'), findsNothing);
    await drain(tester);
  });

  testWidgets('Cierres: tocar un cierre anterior abre su tiquete (Fase 5)', (tester) async {
    size(tester, 1280);
    await tester.runAsync(() async {
      final old = await cash.openSession(
          businessId: businessId, openingAmount: 10000, openedBy: 'Ana', now: now.subtract(const Duration(days: 1, hours: 3)));
      await cash.closeSession(session: old, countedAmount: 8000, notes: 'Faltó cambio', now: now.subtract(const Duration(days: 1)));
    });
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Cierres'));
    await tester.tap(find.text('Cierres'));
    await tester.pump();
    await waitFor(tester, find.text('Cierres anteriores'));
    expect(find.text('Toca un cierre para ver su tiquete.'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.receipt_long_outlined).first);
    await tester.pump();
    await waitFor(tester, find.text('Caja cerrada'));
    expect(find.text('Caja cerrada'), findsWidgets);
    expect(find.text('Faltan \$2.000'), findsWidgets, reason: 'el sello del tiquete con lo guardado');
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  Future<void> closedWithServices(WidgetTester tester) => tester.runAsync(() async {
        final old = await cash.openSession(
            businessId: businessId, openingAmount: 0, openedBy: 'Ana', now: now.subtract(const Duration(days: 1, hours: 3)));
        await cash.closeSession(
          session: old,
          countedAmount: 0,
          now: now.subtract(const Duration(days: 1)),
          extra: {'services_delivered': 0},
        );
      });

  testWidgets('Cierres: sin el módulo Servicios encendido, el tiquete no trae líneas de servicios (0.18.18)', (tester) async {
    size(tester, 1280);
    ProService.instance.status.value = const ProStatus(active: true, kind: 'services', services: true);
    addTearDown(() => ProService.instance.status.value = ProStatus.none);
    await closedWithServices(tester);
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Cierres'));
    await tester.tap(find.text('Cierres'));
    await tester.pump();
    await waitFor(tester, find.byIcon(Icons.receipt_long_outlined));
    await tester.tap(find.byIcon(Icons.receipt_long_outlined).first);
    await tester.pump();
    await waitFor(tester, find.text('Caja cerrada'));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.text('Caja cerrada'), findsWidgets, reason: 'el tiquete sí se abrió');
    expect(find.textContaining('trabajos entregados'), findsNothing, reason: 'el negocio no usa Servicios');
    await drain(tester);
  });

  testWidgets('Cierres: el tiquete de un cierre con servicios guardados trae sus líneas (Fase 5)', (tester) async {
    size(tester, 1280);
    // Con Pro Servicios y el módulo encendido (0.18.18: antes salía solo con el plan)
    ProService.instance.status.value = const ProStatus(active: true, kind: 'services', services: true);
    addTearDown(() => ProService.instance.status.value = ProStatus.none);
    BusinessRepository.instance.activeBusinessNotifier.value = business.copyWith(servicesEnabled: true);
    await tester.runAsync(() async {
      final old = await cash.openSession(
          businessId: businessId, openingAmount: 0, openedBy: 'Ana', now: now.subtract(const Duration(days: 1, hours: 3)));
      await cash.closeSession(
        session: old,
        countedAmount: 0,
        now: now.subtract(const Duration(days: 1)),
        extra: {
          'services_delivered': 2,
          'services_by_staff': {
            'st-x': {'services': 2, 'commissions': 5000, 'tips': 0},
          },
        },
      );
    });
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Cierres'));
    await tester.tap(find.text('Cierres'));
    await tester.pump();
    await waitFor(tester, find.byIcon(Icons.receipt_long_outlined));
    await tester.tap(find.byIcon(Icons.receipt_long_outlined).first);
    await tester.pump();
    await waitFor(tester, find.textContaining('trabajos entregados'));
    expect(find.textContaining('Servicios: 2 trabajos entregados'), findsWidgets);
    expect(find.textContaining('Persona: 2 servicios · comisión \$5.000'), findsWidgets);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('Turno: el efectivo con su total y lo cobrado por otros medios, con el fiado aparte (Fase 2)', (tester) async {
    size(tester, 390);
    await tester.runAsync(shift);
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Total en efectivo'));
    expect(find.text('Debería haber en efectivo'), findsOneWidget);
    expect(find.text('Total en efectivo'), findsOneWidget);
    expect(find.text('\$80.000'), findsNWidgets(2), reason: 'la cifra grande y el total: 50.000 + 30.000');
    expect(find.text('Cobrado por otros medios'), findsOneWidget);
    expect(find.text('Nequi'), findsOneWidget);
    expect(find.text('Quedó fiado (no es plata cobrada)'), findsOneWidget);
    expect(find.text('Fiado'), findsNothing, reason: 'el fiado ya no sale como cobrado');
    expect(find.text('Efectivo'), findsNothing, reason: 'el efectivo va arriba, no repetido');
    expect(find.text('Últimos movimientos'), findsNothing, reason: 'en el celular va en su pestaña');
    // 0.18.19: todo lo vendido junto, sin lo fiado: 30.000 en efectivo + 20.000 por Nequi
    expect(find.text('Vendiste en este turno'), findsOneWidget);
    expect(find.text('\$50.000'), findsNWidgets(2), reason: 'el total vendido y la base inicial');
    expect(find.text('Solo billetes y monedas. Las transferencias van aparte.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('caja semanal: aviso gris en la semana y rojo al pasar los siete días (Fase 2b)', (tester) async {
    size(tester, 390);
    // La semanal es de Pro (0.18.28)
    await tester.runAsync(() async {
      await (await appDb.database).update('businesses', {'cash_close_days': 7});
      await appDb.setSetting('pro_last_$businessId', '{"active":true}');
    });
    await tester.runAsync(() => cash.openSession(
        businessId: businessId, openingAmount: 0, openedBy: 'Ana', now: now.subtract(const Duration(days: 3))));
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Caja de la semana'));
    expect(find.text('Día 4 de 7'), findsOneWidget);
    expect(find.textContaining('Ciérrala a más tardar el'), findsOneWidget);
    expect(find.text('Sin cerrar'), findsNothing);
    await drain(tester);

    final db = await tester.runAsync(() => appDb.database);
    await tester.runAsync(() => db!.update('cash_sessions', {'opened_at': now.subtract(const Duration(days: 8)).toIso8601String()}));
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Sin cerrar'));
    expect(find.text('Ciérrala para cuadrar la semana.'), findsOneWidget);
    expect(find.text('Caja de la semana'), findsNothing);
    await drain(tester);
  });

  testWidgets('caja diaria: una caja abierta de ayer sale en rojo', (tester) async {
    size(tester, 390);
    await tester.runAsync(() => cash.openSession(
        businessId: businessId, openingAmount: 0, openedBy: 'Ana', now: now.subtract(const Duration(days: 2))));
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Sin cerrar'));
    expect(find.text('Ciérrala para cuadrar ese día y abre la de hoy.'), findsOneWidget);
    await drain(tester);
  });

  testWidgets('Módulos: con la caja prendida se elige cerrarla cada día o cada semana', (tester) async {
    size(tester, 390);
    await tester.runAsync(() => appDb.setSetting('pro_last_$businessId', '{"active":true,"kind":"business"}'));
    addTearDown(() => ProService.instance.status.value = ProStatus.none);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: ModulesScreen(business: business, canEdit: true),
    ));
    await tester.pump();
    expect(find.text('Cierro la caja'), findsOneWidget);
    await tester.tap(find.text('Cada semana'));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    final row = await tester.runAsync(() async =>
        (await (await appDb.database).query('businesses', where: 'id = ?', whereArgs: [businessId])).single);
    expect(row!['cash_close_days'], 7);
    await drain(tester);

    // Sin la caja prendida no aparece
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: ModulesScreen(business: business.copyWith(cashRegisterEnabled: false), canEdit: true),
    ));
    await tester.pump();
    expect(find.text('Cierro la caja'), findsNothing);
    await drain(tester);
  });

  testWidgets('Turno en el computador: dos columnas con los últimos movimientos', (tester) async {
    size(tester, 1280);
    await tester.runAsync(() async {
      final s = await shift();
      await cash.addMovement(session: s, kind: CashMovement.exit, reason: 'GASTO', amount: 5000, note: 'almuerzo');
    });
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Últimos movimientos'));
    expect(find.text('Últimos movimientos'), findsOneWidget);
    expect(find.textContaining('almuerzo'), findsOneWidget);
    final cashBox = tester.getTopLeft(find.text('Debería haber en efectivo'));
    final others = tester.getTopLeft(find.text('Cobrado por otros medios'));
    expect(others.dx, greaterThan(cashBox.dx + 300), reason: 'van lado a lado');
    expect((others.dy - cashBox.dy).abs(), lessThan(40));
    await tester.tap(find.text('Ver todos'));
    await tester.pump();
    expect(find.text('Entradas y salidas'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('caja cerrada: el dueño ve dónde apagarla; el cajero no (0.18.18)', (tester) async {
    size(tester, 390);
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('La caja está cerrada'));
    expect(find.text('¿No usas la caja? Puedes apagarla en Ajustes › Módulos.'), findsOneWidget);
    await drain(tester);

    await tester.pumpWidget(app(role: 'CASHIER'));
    await waitFor(tester, find.text('La caja está cerrada'));
    expect(find.textContaining('Puedes apagarla'), findsNothing, reason: 'el cajero no cambia los módulos');
    await drain(tester);
  });

  testWidgets('caja cerrada: debajo del formulario, cómo quedó el último cierre', (tester) async {
    size(tester, 390);
    await tester.runAsync(() async {
      final s = await cash.openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana');
      await cash.closeSession(session: s, countedAmount: 0);
    });
    await tester.pumpWidget(app());
    await waitFor(tester, find.text('Último cierre'));
    expect(find.text('Último cierre'), findsOneWidget);
    expect(find.text('Justa'), findsOneWidget);
    await tester.tap(find.text('Último cierre'));
    await tester.pump();
    expect(find.text('Cierres anteriores'), findsOneWidget, reason: 'lleva a Cierres');
    expect(tester.takeException(), isNull);
    await drain(tester);
  });

  testWidgets('arqueo ciego: no ve lo esperado ni el efectivo, sí los otros medios', (tester) async {
    size(tester, 390);
    await tester.runAsync(shift);
    // Un cajero al que el dueño le quitó «Ver lo esperado en caja»
    Permissions.applyBusiness(builtins: {
      Permissions.cashier: Permissions.defaultsFor(Permissions.cashier).difference({Perm.cashExpected}),
    });
    addTearDown(Permissions.applyBusiness);
    await tester.pumpWidget(app(role: Permissions.cashier));
    await waitFor(tester, find.text('Arqueo ciego'));
    expect(find.text('Arqueo ciego'), findsOneWidget);
    expect(find.text('Debería haber en efectivo'), findsNothing);
    expect(find.text('Total en efectivo'), findsNothing);
    expect(find.textContaining('80.000'), findsNothing);
    expect(find.textContaining('30.000'), findsNothing, reason: 'las ventas en efectivo dejan sacar la cuenta');
    expect(find.text('Vendiste en este turno'), findsNothing, reason: 'con el total también se saca la cuenta');
    expect(find.textContaining('50.000'), findsNothing);
    expect(find.text('Nequi'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await drain(tester);
  });
}
