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

  // 0.18.17: una versión sin nada para la persona puede no tener novedades
  test('las novedades no pasan de la versión de esta app', () {
    expect(WhatsNewSheet.compareVersions(WhatsNewSheet.entries.first.version, kAppVersion), lessThanOrEqualTo(0));
    final versions = WhatsNewSheet.entries.map((e) => e.version).toList();
    expect(versions.toSet().length, versions.length, reason: 'sin versiones repetidas');
  });

  // 0.18.17: cada versión dice por su cuenta si es «Novedad» o «Arreglos»; antes
  // dependía del aviso de Inicio y varias versiones nuevas salían como «Arreglos»
  test('las versiones que traen algo para usar dicen «Novedad»', () {
    for (final v in ['0.18.9', '0.18.13', '0.18.14', '0.18.15', '0.18.16']) {
      expect(WhatsNewSheet.entryFor(v)?.isNew, isTrue, reason: '$v trae cosas nuevas');
    }
    for (final h in WhatsNewSheet.highlights) {
      expect(WhatsNewSheet.entryFor(h.version)?.isNew, isTrue, reason: '${h.version} tiene aviso en Inicio');
    }
  });

  test('cada versión tiene fecha, título y puntos, de la más nueva a la más vieja', () {
    const entries = WhatsNewSheet.entries;
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      expect(RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(e.date), isTrue, reason: '${e.version}: fecha AAAA-MM-DD');
      expect(e.title.trim(), isNotEmpty, reason: e.version);
      expect(e.items, isNotEmpty, reason: e.version);
      if (i > 0) {
        expect(WhatsNewSheet.compareVersions(entries[i - 1].version, e.version), 1, reason: 'orden en ${e.version}');
        expect(entries[i - 1].date.compareTo(e.date) >= 0, isTrue, reason: 'fecha de ${e.version}');
      }
    }
  });

  testWidgets('Novedades muestra solo las 4 versiones más nuevas y el enlace a todas', (tester) async {
    tester.view.physicalSize = const Size(400, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Builder(builder: (context) => TextButton(onPressed: () => WhatsNewSheet.show(context), child: const Text('abrir'))),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    const entries = WhatsNewSheet.entries;
    for (final e in entries.take(WhatsNewSheet.shownInApp)) {
      expect(find.text('${e.version} · ${e.title}'), findsOneWidget);
    }
    final old = entries[WhatsNewSheet.shownInApp];
    expect(find.text('${old.version} · ${old.title}'), findsNothing);
    expect(find.text('Novedad'), findsNWidgets(entries.take(4).where((e) => e.isNew).length));
    expect(find.text('Arreglos'), findsNWidgets(entries.take(4).where((e) => !e.isNew).length));
    expect(find.text('Ver todas las versiones'), findsOneWidget);
    expect(tester.takeException(), isNull);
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
