import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/design/color_swatch_dot.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/services/update_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/theme/app_tokens.dart';
import 'package:stockealo/core/utils/business_clock.dart';
import 'package:stockealo/core/utils/countries.dart';
import 'package:stockealo/core/utils/join_names.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/business_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/business/presentation/active_business_scope.dart';
import 'package:stockealo/features/business/presentation/widgets/business_trash.dart';
import 'package:stockealo/features/business/presentation/widgets/create_business_sheet.dart';
import 'package:stockealo/features/cash/data/cash_register_repository.dart';
import 'package:stockealo/features/cash/models/cash_session.dart';
import 'package:stockealo/features/cash/presentation/screens/cash_register_screen.dart';
import 'package:stockealo/features/home/presentation/places/places.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/presentation/widgets/sale_card.dart';
import 'package:stockealo/features/sales/presentation/widgets/sale_document.dart';

/// 0.18.22 (Pasos 5 y 6): textos y arreglos pequeños, uno por hallazgo
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'release-01822-test';
  const businessId = 'biz-22';
  final appDb = AppDatabase.instance;
  Business business({bool cash = true}) =>
      Business(id: businessId, userId: 'u1', name: 'Prueba Ropa', cashRegisterEnabled: cash, createdAt: DateTime(2026, 11));

  Future<void> deleteDbFile() async {
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_01822_');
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
    await db.insert('businesses', business().toMap());
    BusinessRepository.instance.activeBusinessNotifier.value = business();
    AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.com', name: 'Ana', createdAt: DateTime(2026, 11));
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
      await tester.pump(const Duration(milliseconds: 50));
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

  void size(WidgetTester tester, double width, [double height = 1400]) {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> sale(String id, {String invoice = 'V-1', String name = 'Camiseta', double total = 35000, String? order, DateTime? at}) async {
    final when = (at ?? appNow()).toIso8601String();
    await (await appDb.database).insert('sales', {
      'id': id, 'business_id': businessId, 'product_name': name, 'quantity': 1, 'date': when, 'total': total,
      'total_cost': 0, 'net_profit': total, 'payment_method': 'EFECTIVO', 'invoice_number': invoice,
      'work_order_id': order, 'created_at': when, 'is_synced': 0,
    });
  }

  test('5: con el equipo en español de Estados Unidos arranca en Colombia', () {
    for (final (locale, code) in [
      (const ui.Locale('es', 'US'), 'CO'),
      (const ui.Locale('en', 'US'), 'CO'),
      (const ui.Locale('es', 'MX'), 'MX'),
      (const ui.Locale('es', 'CO'), 'CO'),
    ]) {
      expect(countryForLocale(locale).code, code, reason: '$locale');
    }
  });

  testWidgets('6 y 7: «Crear negocio» usa el color elegido y los íconos llevan su nombre', (tester) async {
    size(tester, 390);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Builder(
        builder: (context) => Scaffold(body: TextButton(onPressed: () => CreateBusinessSheet.show(context), child: const Text('abrir'))),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    final button = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Crear negocio'));
    expect(button.style!.backgroundColor!.resolve({}), AppPalette.fromHex('#1E6B4E'));
    expect(tester.takeException(), isNull);
  });

  test('4: el nombre para confirmar se acepta sin importar mayúsculas', () {
    expect(BusinessTrash.nameMatches(' prueba ropa ', 'Prueba Ropa'), isTrue);
    expect(BusinessTrash.nameMatches('prueba', 'Prueba Ropa'), isFalse);
  });

  testWidgets('14 y 15: «Encender la caja» la enciende y deja en Caja lista para abrir', (tester) async {
    size(tester, 390);
    await tester.runAsync(() async {
      await (await appDb.database).update('businesses', {'cash_register_enabled': 0});
      BusinessRepository.instance.setActiveBusiness(business(cash: false));
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: ActiveBusinessScope(
        child: Scaffold(
          body: ValueListenableBuilder<Business?>(
            valueListenable: BusinessRepository.instance.activeBusinessNotifier,
            builder: (_, b, __) => CashPlace(business: b, role: 'OWNER'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Encender la caja'));
    await waitFor(tester, find.text('Prueba Ropa · Caja cerrada'));
    expect(find.text('Prueba Ropa · Caja cerrada'), findsOneWidget, reason: 'el nombre, sin mayúsculas de más');
    expect(find.text('Abrir caja'), findsOneWidget);
    final saved = await tester.runAsync(() async => (await appDb.database).query('businesses'));
    expect(saved!.single['cash_register_enabled'], 1);
    await drain(tester);
  });

  group('Caja', () {
    Widget app({String role = 'OWNER'}) => MaterialApp(
          theme: AppTheme.lightTheme,
          home: ActiveBusinessScope(child: CashRegisterScreen(businessId: businessId, userName: 'Ana', role: role, embedded: true)),
        );

    testWidgets('Movimientos: al tocar una venta se abre su recibo', (tester) async {
      size(tester, 390);
      await tester.runAsync(() async {
        await CashRegisterRepository.instance
            .openSession(businessId: businessId, openingAmount: 0, openedBy: 'Ana', now: appNow().subtract(const Duration(hours: 1)));
        await sale('s1', at: appNow().subtract(const Duration(minutes: 5)));
      });
      await tester.pumpWidget(app());
      await waitFor(tester, find.text('Movimientos'));
      await tester.tap(find.text('Movimientos'));
      await waitFor(tester, find.textContaining('Camiseta'));
      await tester.tap(find.textContaining('Camiseta'));
      await waitFor(tester, find.byType(TicketPaper));
      expect(find.byType(TicketPaper), findsOneWidget);
      expect(tester.takeException(), isNull);
      await drain(tester);
    });

    testWidgets('Cierres dicen quién abrió y quién cerró', (tester) async {
      size(tester, 390);
      await tester.runAsync(() async {
        final s = await CashRegisterRepository.instance
            .openSession(businessId: businessId, openingAmount: 0, openedBy: 'Luis', now: appNow().subtract(const Duration(hours: 1)));
        await CashRegisterRepository.instance.closeSession(session: s, countedAmount: 0);
      });
      await tester.pumpWidget(app());
      await waitFor(tester, find.text('Cierres'));
      await tester.tap(find.text('Cierres'));
      // Desde la 0.18.25 también dicen a qué hora
      final text = find.textContaining(RegExp(r'^Abrió Luis .*\d+:\d\d [ap]\.\sm\. · Cerró Ana \d+:\d\d [ap]\.\sm\.$'));
      await waitFor(tester, text);
      expect(text, findsOneWidget);
      await drain(tester);
    });
  });

  test('Cierres: la hora en que se abrió y se cerró, y el día si fue otro (0.18.25)', () {
    CashSession session(DateTime openedAt, {String openedBy = 'Juan'}) => CashSession(
          id: 'c', businessId: businessId, openedAt: openedAt, openingAmount: 0, openedBy: openedBy,
          closedAt: DateTime(2026, 12, 24, 20, 5), closedBy: 'Ana');
    String plain(CashSession s) => shiftText(s).replaceAll('\u202F', ' ');
    expect(plain(session(DateTime(2026, 12, 24, 8))), 'Abrió Juan 8:00 a. m. · Cerró Ana 8:05 p. m.');
    expect(plain(session(DateTime(2026, 12, 21, 8))), 'Abrió Juan 21 dic 8:00 a. m. · Cerró Ana 8:05 p. m.');
    expect(plain(session(DateTime(2026, 12, 24, 8), openedBy: '')), 'Abrió 8:00 a. m. · Cerró Ana 8:05 p. m.');
  });

  test('34: el cobro del lavadero dice la placa y lo que se hizo', () async {
    final db = await appDb.database;
    await db.insert('work_orders', {
      'id': 'o1', 'business_id': businessId, 'number': '1', 'plate': 'XYZ123', 'lines': '[]',
      'created_at': '2026-12-23T10:00:00', 'updated_at': '2026-12-23T10:00:00',
    });
    await sale('a', name: 'Lavado completo', order: 'o1');
    await sale('b', name: 'Aspirado', order: 'o1');
    await sale('c', invoice: 'V-2', name: 'Arroz');
    await sale('d', invoice: 'V-2', name: 'Panela');
    final all = await SalesRepository.instance.getSales(businessId: businessId);
    SaleGroupCard card(List<String> ids) => SaleGroupCard(
          lines: [for (final id in ids) all.firstWhere((s) => s.id == id)],
          showProfit: false,
          lineCard: (s) => SaleCard(sale: s, showProfit: false),
        );
    String title(List<String> ids) => card(ids).title;
    expect(title(['a', 'b']), 'XYZ123 · Lavado completo y Aspirado');
    expect(title(['c', 'd']), 'Arroz y 1 más', reason: 'una venta normal sigue igual');
    // Al abrirlo (0.18.30)
    expect(card(['a', 'b']).detailTitle, '2 servicios');
    expect(card(['c', 'd']).detailTitle, '2 productos · 2 unidades');
  });

  test('36: el pago de comisión dice «Empleado»; lo demás, «Cliente»', () {
    SaleDocument doc({String? label}) => label == null
        ? SaleDocument(title: 'Recibo', number: '1', date: DateTime(2026), lines: const [], total: 0, closing: 'Gracias', customerName: 'Carlos')
        : SaleDocument(
            title: 'Liquidación', number: '1', date: DateTime(2026), lines: const [], total: 0, closing: 'Gracias', customerName: 'Carlos', customerLabel: label);
    expect(doc(label: 'Empleado').toText('Barbería'), allOf(contains('Empleado: Carlos'), isNot(contains('Cliente'))));
    expect(doc().toText('Barbería'), contains('Cliente: Carlos'));
  });

  test('nombres en una frase', () {
    expect(joinNames([]), '');
    expect(joinNames(['L']), 'L');
    expect(joinNames(['M', 'L']), 'M y L');
    expect(joinNames(['S', 'M', 'L']), 'S, M y L');
    expect(joinNames(['A', 'B', 'C', 'D', 'E'], max: 3), 'A, B, C y 2 más');
  });

  testWidgets('53: el color negro tiene un borde que se ve en modo oscuro', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: AppTheme.build(Brightness.dark), home: const Center(child: ColorSwatchDot(hex: '#000000'))));
    final box = tester.widget<Container>(find.descendant(of: find.byType(ColorSwatchDot), matching: find.byType(Container)).first);
    final side = ((box.decoration! as BoxDecoration).border! as Border).top.color;
    final surface = tester.element(find.byType(ColorSwatchDot)).colors.surface;
    double lum(Color c) => c.computeLuminance() + 0.05;
    expect(lum(side) / lum(surface), greaterThan(3));
  });

  group('el actualizador elige el APK de este celular', () {
    Map<String, dynamic> apk(String name) => {'name': name, 'browser_download_url': name, 'size': 1};
    const arm64 = '3.11.0 (stable) on "android_arm64"';
    const arm32 = '3.11.0 (stable) on "android_arm"';
    final all = [apk('app-armeabi-v7a-release.apk'), apk('app-arm64-v8a-release.apk'), apk('Stockealo.apk')];

    test('el de su procesador', () {
      expect(UpdateService.apkFor(all, arm64)!['name'], 'app-arm64-v8a-release.apk');
      expect(UpdateService.apkFor(all, arm32)!['name'], 'app-armeabi-v7a-release.apk');
    });
    test('sin uno para él, el general; nunca el de otro', () {
      expect(UpdateService.apkFor([apk('app-arm64-v8a-release.apk'), apk('Stockealo.apk')], arm32)!['name'], 'Stockealo.apk');
      expect(UpdateService.apkFor([apk('Stockealo.apk')], arm64)!['name'], 'Stockealo.apk');
      expect(UpdateService.apkFor([apk('app-arm64-v8a-release.apk')], arm32), isNull);
      expect(UpdateService.apkFor(const [], arm64), isNull);
    });
  });
}
