import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/design/status_pill.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/pro/data/pro_service.dart';
import 'package:stockealo/features/pro/presentation/widgets/pro_expiry.dart';

/// 0.18.20: el aviso del Pro sale como globito sobre el nombre y en «Necesita atención»
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'pro-expiry-test';
  final appDb = AppDatabase.instance;
  final now = DateTime(2026, 12, 19, 10);
  final business = Business(id: 'biz-pro', userId: 'u1', name: 'Tienda', createdAt: now);

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_pro_expiry_');
    await databaseFactory.setDatabasesPath(dbDir.path);
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    await appDb.useAccount(account);
  });

  tearDown(() => ProService.instance.status.value = ProStatus.none);

  tearDownAll(() async {
    await appDb.useAccount(null);
    await appDb.close();
    await deleteDbFile();
    if (await dbDir.exists()) await dbDir.delete(recursive: true);
  });

  test('por vencer: cuántos días y renovar para no perder todos los beneficios', () {
    final s = ProStatus(active: true, kind: 'business', endsAt: DateTime(2026, 12, 25, 10));
    final n = proExpiryNotice(s, null, now)!;
    expect(n.title, 'Tu Pro vence en 6 días');
    expect(n.detail, 'Vence el 25 de diciembre. Renuévalo para no perder todos los beneficios de Pro.');
    expect(n.tone, AppTone.warning);
    expect(n.expired, isFalse);
  });

  test('Pro Servicios que sigue con Pro: dice que se pierden los Servicios', () {
    final s = ProStatus(
        active: true, kind: 'services', services: true, endsAt: DateTime(2027, 2, 1), servicesEndsAt: DateTime(2026, 12, 20, 10));
    final n = proExpiryNotice(s, null, now)!;
    expect(n.title, 'Tu Pro Servicios vence mañana');
    expect(n.detail, contains('Después sigues con Pro, pero sin Servicios. Renuévalo para no perder sus beneficios.'));
  });

  test('vencido hace menos de 15 días: en rojo; más lejos o con más de 7 días: nada', () {
    final expired = proExpiryNotice(ProStatus.none, DateTime(2026, 12, 11), now)!;
    expect(expired.title, 'Tu Pro venció el 11 de diciembre');
    expect(expired.tone, AppTone.danger);
    expect(expired.expired, isTrue);
    expect(proExpiryNotice(ProStatus.none, DateTime(2026, 11, 1), now), isNull);
    expect(proExpiryNotice(ProStatus(active: true, kind: 'business', endsAt: DateTime(2027, 1, 30)), null, now), isNull);
  });

  Widget app() => MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(body: SizedBox(width: 260, child: ProExpiryBubble(business: business))),
      );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  testWidgets('el globito sale con «Renovar» y con la equis se esconde hasta mañana', (tester) async {
    ProService.instance.status.value = ProStatus(active: true, kind: 'business', endsAt: DateTime.now().add(const Duration(days: 3)));
    await tester.pumpWidget(app());
    await settle(tester);
    expect(find.textContaining('Tu Pro vence en'), findsOneWidget);
    expect(find.widgetWithText(StatusPill, 'Renovar'), findsOneWidget);

    await tester.tap(find.byTooltip('Cerrar hasta mañana'));
    await settle(tester);
    expect(find.textContaining('Tu Pro vence en'), findsNothing);

    // Vuelve a abrir la app el mismo día: sigue escondido
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app());
    await settle(tester);
    expect(find.textContaining('Tu Pro vence en'), findsNothing);
  });

  testWidgets('sin Pro por vencer, o ya vencido, el globito no sale', (tester) async {
    await tester.runAsync(() => appDb.setSetting('pro_bubble_closed_${business.id}', null));
    ProService.instance.status.value = ProStatus(active: true, kind: 'business', endsAt: DateTime.now().add(const Duration(days: 40)));
    await tester.pumpWidget(app());
    await settle(tester);
    expect(find.textContaining('Tu Pro'), findsNothing);

    ProService.instance.status.value = ProStatus.none;
    await tester.pump();
    expect(find.textContaining('Tu Pro'), findsNothing);
  });
}
