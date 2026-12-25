import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/theme/app_tokens.dart';
import 'package:stockealo/core/theme/theme_controller.dart';
import 'package:stockealo/features/business/presentation/screens/create_initial_business_screen.dart';
import 'package:stockealo/features/business/presentation/widgets/business_color_field.dart';
import 'package:stockealo/features/business/presentation/widgets/create_business_sheet.dart';

/// 0.18.26: al crear un negocio se pregunta si la app se ve con su color
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final theme = ThemeController.instance;
  final appDb = AppDatabase.instance;
  late Directory dbDir;

  setUpAll(() async {
    dbDir = await Directory.systemTemp.createTemp('stockealo_color_');
    await databaseFactory.setDatabasesPath(dbDir.path);
  });

  setUp(() async {
    await appDb.useAccount(null);
    await appDb.close();
    for (final f in ['stockealo_v2.db', 'stockealo_a.db', 'stockealo_b.db']) {
      await databaseFactory.deleteDatabase(p.join(dbDir.path, f));
    }
    theme.setBusinessColor(null);
    await theme.initialize();
  });

  tearDownAll(() async {
    await appDb.close();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  test('escogerlo al crear se guarda en el acto y sigue al volver a abrir la app', () async {
    expect(theme.accentChosen, isFalse);
    await BusinessColorField.apply(true);
    expect(theme.accentChoice, 'business');
    expect(theme.hasPendingChanges, isFalse);
    theme.setBusinessColor('#BE185D');
    expect(theme.accent, AppPalette.fromHex('#BE185D'));

    theme.setAccentChoice('brand');
    await theme.initialize();
    expect(theme.accentChoice, 'business');
    expect(theme.accentChosen, isTrue);
  });

  test('apagado no cambia el color ni cuenta como haber escogido', () async {
    await BusinessColorField.apply(false);
    expect(theme.accentChoice, 'brand');
    expect(theme.accentChosen, isFalse);
  });

  test('con una segunda cuenta en el equipo, el color no se pierde al volver a abrir', () async {
    await appDb.useAccount('a');
    await appDb.useAccount('b');
    await BusinessColorField.apply(true);
    expect((await appDb.database).isOpen, isTrue);
    // Al abrir la app se lee antes de entrar a la cuenta
    await appDb.close();
    await appDb.useAccount(null);
    await theme.initialize();
    expect(theme.accentChoice, 'business');
  });

  test('guardar solo el tamaño de letra no cuenta como haber escogido color', () async {
    theme.setTextScale(1.15);
    await theme.saveChanges();
    await theme.initialize();
    expect(theme.textScale, 1.15);
    expect(theme.accentChosen, isFalse);
    expect(BusinessColorField.initialShowInApp(firstBusiness: true), isTrue);
    theme.setAccentChoice('#1D5FA8');
    await theme.saveChanges();
    await theme.initialize();
    expect(theme.accentChoice, '#1D5FA8');
    expect(BusinessColorField.initialShowInApp(firstBusiness: true), isFalse);
  });

  Switch theSwitch(WidgetTester tester) => tester.widget<Switch>(find.byType(Switch));

  testWidgets('primer negocio: viene prendido', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: CreateInitialBusinessScreen(userId: 'u1', userEmail: 'ana@x.com', userName: 'Ana', onBusinessCreated: () {}),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Ver la app con este color'), findsOneWidget);
    expect(theSwitch(tester).value, isTrue);
    expect(find.textContaining('Si lo apagas, la app sigue en Verde Stockealo'), findsOneWidget);
    await tester.tap(find.text('Ver la app con este color'));
    await tester.pump();
    expect(theSwitch(tester).value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('otro negocio: viene apagado, avisa y devuelve lo que se escogió', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    NewBusinessData? data;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(onPressed: () async => data = await CreateBusinessSheet.show(context), child: const Text('abrir')),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(theSwitch(tester).value, isFalse);
    expect(find.textContaining('La app sigue en Verde Stockealo en este equipo'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Prueba Dos');
    await tester.ensureVisible(find.byType(Switch));
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Crear negocio'));
    await tester.tap(find.text('Crear negocio'));
    await tester.pumpAndSettle();
    expect(data!.showColorInApp, isTrue);
  });

  testWidgets('si la app ya sigue el color del negocio, lo dice y no pregunta', (tester) async {
    theme.setAccentChoice('business');
    addTearDown(theme.discardChanges);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(body: BusinessColorField(selected: 'rosa', onSelected: (_) {}, showInApp: false, onShowInApp: (_) {})),
    ));
    expect(find.text('La app se verá con este color'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
  });
}
