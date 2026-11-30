import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/app_version.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/home/presentation/widgets/where_things_moved_sheet.dart';
import 'package:stockealo/features/home/data/app_functions.dart';
import 'package:stockealo/features/home/presentation/widgets/whats_new_sheet.dart';

/// 0.16.0, fase 7: «Novedades» y «Lo nuevo»
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'whats-new-test';
  final appDb = AppDatabase.instance;

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    dbDir = await Directory.systemTemp.createTemp('stockealo_whatsnew_');
    await databaseFactory.setDatabasesPath(dbDir.path);
    final loader = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
    }
    await loader.load();
  });

  setUp(() async {
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    await appDb.useAccount(account);
    await appDb.database;
  });

  tearDownAll(() async {
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  test('la versión de esta app tiene sus novedades escritas', () {
    expect(WhatsNewSheet.entryFor(kAppVersion), isNotNull, reason: 'al publicar, agrega la versión a WhatsNewSheet.entries');
    final versions = WhatsNewSheet.entries.map((e) => e.version).toList();
    expect(versions.toSet().length, versions.length, reason: 'sin versiones repetidas');
  });

  /// Deja que la base responda. Con [until], espera hasta verlo (máximo ~4 s): en la
  /// máquina de GitHub la base tarda más y 8 vueltas fijas a veces no alcanzaban
  Future<void> settle(WidgetTester tester, {Finder? until}) async {
    for (var i = 0; i < (until == null ? 8 : 80); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 100));
      if (until != null && until.evaluate().isNotEmpty) break;
    }
  }

  Future<void> pumpBanner(WidgetTester tester, {ValueChanged<int>? onTab}) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(body: Column(children: [WhatsNewBanner(onNavigateToTab: onTab ?? (_) {})])),
    ));
  }

  // 0.18.9: sin ventana. Las versiones con algo para usar avisan con una línea en el
  // Inicio; las de solo arreglos no avisan.
  test('cada novedad destacada es de una versión publicada', () {
    for (final h in WhatsNewSheet.highlights) {
      expect(WhatsNewSheet.entryFor(h.version), isNotNull, reason: '${h.version} debe estar en entries');
    }
    expect(WhatsNewSheet.compareVersions('0.18.10', '0.18.9'), 1);
    expect(WhatsNewSheet.compareVersions('0.18.7', '0.18.7'), 0);
  });

  test('a quien recién se registra no le sale ninguna novedad vieja', () async {
    await WhatsNewSheet.prepare(version: '0.18.9');
    expect(await WhatsNewSheet.pending(version: '0.18.9'), isNull);
  });

  test('a quien venía de la 0.18.6 le sale la novedad de la 0.18.7, una sola', () async {
    await appDb.setSetting(WhereThingsMovedSheet.pendingKey, '1');
    await appDb.setSetting(WhatsNewSheet.seenKey, '0.18.6');
    await WhatsNewSheet.prepare(version: '0.18.9');
    final h = await WhatsNewSheet.pending(version: '0.18.9');
    expect(h?.version, '0.18.7');
    await WhatsNewSheet.dismiss('0.18.7');
    expect(await WhatsNewSheet.pending(version: '0.18.9'), isNull, reason: 'ya la cerró');
  });

  test('quien ya vio la de la 0.18.8 (ventana vieja) no ve otra vez la 0.18.7', () async {
    await appDb.setSetting(WhereThingsMovedSheet.pendingKey, '1');
    await appDb.setSetting(WhatsNewSheet.seenKey, '0.18.8');
    await WhatsNewSheet.prepare(version: '0.18.9');
    expect(await WhatsNewSheet.pending(version: '0.18.9'), isNull);
  });

  test('el aviso se va solo a los 3 días', () async {
    await appDb.setSetting(WhereThingsMovedSheet.pendingKey, '1');
    await appDb.setSetting(WhatsNewSheet.seenKey, '0.18.6');
    await WhatsNewSheet.prepare(version: '0.18.9');
    final day1 = DateTime(2026, 12, 1, 9);
    expect((await WhatsNewSheet.pending(version: '0.18.9', now: day1))?.version, '0.18.7');
    expect((await WhatsNewSheet.pending(version: '0.18.9', now: day1.add(const Duration(days: 2))))?.version, '0.18.7');
    expect(await WhatsNewSheet.pending(version: '0.18.9', now: day1.add(const Duration(days: 3))), isNull);
  });

  testWidgets('el aviso de una línea: «Ver» abre la novedad y la × lo cierra', (tester) async {
    await tester.runAsync(() async {
      await appDb.setSetting(WhereThingsMovedSheet.pendingKey, '1');
      await appDb.setSetting(WhatsNewSheet.seenKey, '0.18.6');
      await WhatsNewSheet.prepare(version: kAppVersion);
    });
    await pumpBanner(tester);
    final headline = WhatsNewSheet.highlights.first.headline;
    await settle(tester, until: find.text(headline));
    expect(find.text(headline), findsOneWidget);
    expect(find.text('NUEVO'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Cerrar aviso'));
    await settle(tester);
    expect(find.text(headline), findsNothing);
    expect(await tester.runAsync(() => appDb.getSetting(WhatsNewSheet.dismissedKey)), WhatsNewSheet.highlights.first.version);
  });

  testWidgets('«Probarlo ahora» lleva al lugar de la función', (tester) async {
    await tester.runAsync(() async {
      await appDb.setSetting(WhereThingsMovedSheet.pendingKey, '1');
      await appDb.setSetting(WhatsNewSheet.seenKey, '0.18.6');
      await WhatsNewSheet.prepare(version: kAppVersion);
    });
    int? tab;
    await pumpBanner(tester, onTab: (t) => tab = t);
    await settle(tester, until: find.text('Ver'));
    await tester.tap(find.text('Ver'));
    await settle(tester, until: find.text('Probarlo ahora'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Probarlo ahora'));
    await tester.pumpAndSettle();
    await settle(tester);
    await tester.pumpAndSettle();
    final f = kAppFunctions.firstWhere((f) => f.id == WhatsNewSheet.highlights.first.functionId);
    expect(tab, f.tab, reason: 'lleva al lugar de la función de la novedad');
  });
}
