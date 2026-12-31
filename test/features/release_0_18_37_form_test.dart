import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/products/data/product_form_texts.dart';
import 'package:stockealo/features/products/data/product_repository.dart';
import 'package:stockealo/features/products/data/product_templates.dart';
import 'package:stockealo/features/products/models/price_tier.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/products/presentation/screens/product_form_screen.dart';
import 'package:stockealo/features/products/presentation/widgets/variant_editor.dart';

/// 0.18.37: el formulario de producto por bloques, igual al crear y al editar
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dbDir;
  const account = 'release-01837-form';
  const biz = 'biz-form';
  final appDb = AppDatabase.instance;
  final repo = ProductRepository.instance;
  final now = DateTime(2026, 12, 30, 9);

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    dbDir = await Directory.systemTemp.createTemp('stockealo_01837f_');
    await databaseFactory.setDatabasesPath(dbDir.path);
    final loader = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
    }
    await loader.load();
  });

  Future<void> reset({String kind = 'tienda', bool stockAlerts = true}) async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    for (final name in ['stockealo_v2.db', 'stockealo_$account.db']) {
      await databaseFactory.deleteDatabase(p.join(await getDatabasesPath(), name));
    }
    await appDb.useAccount(account);
    final db = await appDb.database;
    await db.insert('users', {'id': 'u1', 'email': 'ana@x.com', 'password': authManagedPassword, 'created_at': '2026-10-01'});
    await db.insert('businesses',
        Business(id: biz, userId: 'u1', name: 'La Esquina', icon: kind, stockAlerts: stockAlerts, createdAt: now).toMap());
    await repo.addCategory('Aseo', biz);
  }

  setUp(reset);

  tearDownAll(() async {
    await SupabaseService.instance.waitForPendingWrites();
    await appDb.useAccount(null);
    await appDb.close();
    await dbDir.delete(recursive: true);
  });

  Product soap({
    int? units = 10,
    double? packPrice = 22000,
    double cost = 1800,
    int minStock = 0,
    bool inPacks = false,
    bool alert = false,
    bool supply = false,
    List<PriceTier> tiers = const [],
    double? comparePrice,
  }) =>
      Product(
        id: 'jabon', businessId: biz, code: 'JAB-1', name: 'Jabón de baño', category: 'Aseo', description: 'Estante 2', brand: 'Aseo Caribe',
        supplierId: null, purchasePrice: cost, salePrice: supply ? 0 : 2500, comparePrice: comparePrice, stock: 34, minStock: minStock,
        createdAt: now, updatedAt: now, packUnits: units, packPrice: packPrice, packCode: units == null ? null : 'PK-1',
        alertInPacks: inPacks, stockAlert: alert, isSupply: supply, priceTiers: tiers,
      );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> open(WidgetTester tester, {Product? edit, double width = 390}) async {
    tester.view.physicalSize = Size(width, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.push<bool>(
              context, MaterialPageRoute(builder: (_) => ProductFormScreen(businessId: biz, productToEdit: edit))),
          child: const Text('abrir'),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
  }

  Finder k(String key) => find.byKey(ValueKey(key));
  Finder field(String label) => find.widgetWithText(TextFormField, label);
  String textOf(WidgetTester t, String key) =>
      t.widget<EditableText>(find.descendant(of: k(key), matching: find.byType(EditableText))).controller.text;

  Future<void> type(WidgetTester tester, Finder f, String text) async {
    await tester.enterText(f, text);
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.tap(f);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<List<Product>> all(WidgetTester tester) async => (await tester.runAsync(() => repo.getAllProducts(biz)))!;

  Future<void> save(WidgetTester tester, {bool editing = false}) async {
    await tester.tap(find.text(editing ? 'Guardar cambios' : 'Crear producto'));
    await settle(tester);
    // Que se vaya el aviso de guardado
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 1));
  }

  group('Textos', () {
    test('la ganancia dice unidad, paquete, ahorro y pérdida', () {
      ({String text, int tone}) note({double cost = 1800, double price = 2500, double pack = 22000, int? units = 10, bool on = true, bool supply = false}) =>
          ProductFormTexts.profit(
              unitCost: cost, unitPrice: price, isSupply: supply, packOn: on, packUnits: units, packCost: cost * (units ?? 0), packPrice: pack);
      String plain(String s) => s.replaceAll(RegExp(r'[^\w\sáéíóú.,]'), '').replaceAll(RegExp(r'\s+'), ' ');
      expect(plain(note().text), contains('por unidad y 4.000 por paquete. Por el paquete, el cliente se ahorra 3.000.'));
      expect(note(pack: 0).text, endsWith('El paquete no se ofrece al vender.'));
      expect(note(units: 1).text, 'Escribe cuántas unidades trae (2 o más).');
      expect(note(pack: 15000).tone, -1);
      expect(note(pack: 15000).text, allOf(startsWith('Ojo: a este precio pierdes'), endsWith('por paquete.')));
      expect(note(pack: 25000).text, isNot(contains('ahorra')));
      expect(note(supply: true, on: false), (text: 'Es un costo del negocio, no una pérdida.', tone: 0));
      expect(note(supply: true).text, startsWith('Cada unidad te cuesta'));
    });

    test('el aviso se dice en unidades o en paquetes', () {
      expect(ProductFormTexts.alert(0), 'Te avisamos cuando se agote.');
      expect(ProductFormTexts.alert(3), 'Te avisamos cuando queden 3 o menos.');
      expect(ProductFormTexts.alert(1, packUnits: 10), 'Te avisamos cuando quede 1 unidad o menos.');
      expect(ProductFormTexts.alert(2, inPacks: true, packUnits: 10), 'Te avisamos cuando queden 2 paquetes (20 unidades) o menos.');
      expect(ProductFormTexts.toPacks(4, 10), 1);
      expect(ProductFormTexts.toPacks(0, 10), 0);
    });

    test('las variantes hablan y cargan según el negocio', () {
      expect(VariantPreset.examplesFor('ropa'), 'tallas, colores…');
      expect(VariantPreset.examplesFor('tienda'), 'sabores, tamaños…');
      expect(VariantPreset.examplesFor('barberia'), 'tamaños, tonos…');
      expect(VariantPreset.examplesFor('lavadero'), 'tamaños, aromas…');
      expect(VariantPreset.startFor('ropa')!.values, ['S', 'M', 'L', 'XL']);
      for (final kind in ['tienda', 'barberia', 'lavadero']) {
        expect(VariantPreset.startFor(kind)!.values, isNot(contains('S')), reason: kind);
      }
      expect(VariantPreset.startFor('ferreteria'), isNull);
    });
  });

  testWidgets('crear: cuatro bloques, Más opciones cerrado y todo se guarda', (tester) async {
    await open(tester);
    for (final t in ['Producto', 'Precios', 'Inventario', 'Más opciones']) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    expect(field('Marca (opcional)').hitTestable(), findsNothing);
    await type(tester, field('Nombre del producto *'), 'Arroz');
    await type(tester, k('product-cost'), '1900');
    await type(tester, k('product-sale-price'), '2600');
    await type(tester, k('product-stock'), '48');
    await tap(tester, k('product-more'));
    await type(tester, field('Marca (opcional)'), 'Del Caribe');
    await tap(tester, k('product-more'));
    expect(find.text('Ya tiene: marca'), findsOneWidget);
    await save(tester);
    final saved = (await all(tester)).single;
    expect((saved.name, saved.purchasePrice, saved.salePrice, saved.stock, saved.brand), ('Arroz', 1900, 2600, 48, 'Del Caribe'));
    expect((saved.stockAlert, saved.hasPack, saved.isSupply), (false, false, false));
  });

  testWidgets('paquete: escribe uno y se llena el otro; manda el último escrito', (tester) async {
    await open(tester);
    expect(k('product-pack-units'), findsNothing, reason: 'apagado de entrada');
    await type(tester, field('Nombre del producto *'), 'Jabón');
    await tap(tester, k('product-pack-switch'));
    await type(tester, k('product-pack-units'), '7');
    await type(tester, k('product-pack-cost'), '18000');
    expect(textOf(tester, 'product-cost'), '2.571');
    await type(tester, k('product-pack-units'), '10');
    expect((textOf(tester, 'product-cost'), textOf(tester, 'product-pack-cost')), ('1.800', '18.000'));
    await type(tester, k('product-cost'), '2000');
    expect(textOf(tester, 'product-pack-cost'), '20.000');
    await type(tester, k('product-pack-units'), '7');
    expect(textOf(tester, 'product-pack-cost'), '14.000', reason: 'ahora manda la unidad');
    await type(tester, k('product-pack-cost'), '18000');
    await type(tester, k('product-sale-price'), '3000');
    expect(textOf(tester, 'product-pack-price'), '', reason: 'la venta del paquete nunca se calcula sola');
    await type(tester, k('product-pack-price'), '20000');
    await type(tester, k('product-pack-code'), 'PK-9');
    await type(tester, k('product-stock'), '16');
    expect(find.textContaining('2 paquetes y 2 sueltas'), findsOneWidget);
    // Aviso en paquetes: se guarda en unidades
    await tap(tester, k('product-stock-alert-switch'));
    expect(textOf(tester, 'product-stock-alert'), '3');
    await tap(tester, find.text('Paquetes'));
    expect(textOf(tester, 'product-stock-alert'), '1', reason: '3 unidades son 1 paquete, como poco');
    await type(tester, k('product-stock-alert'), '2');
    expect(find.text('Te avisamos cuando queden 2 paquetes (14 unidades) o menos.'), findsOneWidget);
    await save(tester);
    final s = (await all(tester)).single;
    expect((s.packUnits, s.packPrice, s.packCode, s.alertInPacks, s.minStock, s.stockAlert), (7, 20000, 'PK-9', true, 14, true));
    expect(s.packCost, 18000, reason: 'sin perder plata al partirlo');
    expect(tester.takeException(), isNull);
  });

  testWidgets('sin las unidades del paquete no se guarda', (tester) async {
    await open(tester);
    await type(tester, field('Nombre del producto *'), 'Jabón');
    await tap(tester, k('product-pack-switch'));
    await type(tester, k('product-pack-units'), '1');
    await type(tester, k('product-sale-price'), '3000');
    expect(find.text('Escribe cuántas unidades trae (2 o más).'), findsOneWidget);
    await save(tester);
    expect(await all(tester), isEmpty);
    expect(find.text('Escribe cuántas trae (2 o más)'), findsOneWidget);
  });

  testWidgets('apagar el paquete pasa el aviso a unidades y quita el paquete', (tester) async {
    final old = soap(minStock: 30, inPacks: true, alert: true);
    await tester.runAsync(() => repo.insertProduct(old));
    await open(tester, edit: old);
    expect(textOf(tester, 'product-stock-alert'), '3');
    await tap(tester, k('product-pack-switch'));
    expect(textOf(tester, 'product-stock-alert'), '30');
    expect(find.text('Paquetes'), findsNothing);
    await save(tester, editing: true);
    final s = (await all(tester)).single;
    expect((s.packUnits, s.packPrice, s.packCode, s.alertInPacks, s.minStock), (null, null, null, false, 30));
  });

  testWidgets('paquete y variantes no van juntos: prender uno apaga el otro con una nota', (tester) async {
    await open(tester);
    await tap(tester, k('product-pack-switch'));
    expect(tester.widget<SwitchListTile>(k('product-variants-switch')).onChanged, isNull);
    expect(find.text('No se puede usar en un producto que viene en paquete.'), findsOneWidget);
    await tap(tester, k('product-pack-switch'));
    await tap(tester, k('product-variants-switch'));
    expect(find.byType(VariantEditor), findsOneWidget);
    expect(tester.widget<Switch>(k('product-pack-switch')).onChanged, isNull);
    expect(find.text('«Viene en paquete» no se puede usar en un producto con variantes.'), findsOneWidget);
    expect(find.text('Pequeño'), findsWidgets, reason: 'una tienda no carga S, M, L y XL');
  });

  testWidgets('insumo: solo costo, sin venta ni ganancia', (tester) async {
    await open(tester);
    await tap(tester, k('product-supply-switch'));
    expect(find.text('Costo'), findsOneWidget);
    expect(k('product-sale-price'), findsNothing);
    expect(find.text('Escribe el costo para ver precios sugeridos'), findsNothing);
    expect(find.text('Es un costo del negocio, no una pérdida.'), findsOneWidget);
    await type(tester, field('Nombre del producto *'), 'Bolsas');
    await tap(tester, k('product-pack-switch'));
    await type(tester, k('product-pack-units'), '100');
    await type(tester, k('product-pack-cost'), '8000');
    expect(k('product-pack-price'), findsNothing);
    await tap(tester, k('product-more'));
    expect(field('Precio de antes (opcional)'), findsNothing);
    await save(tester);
    final s = (await all(tester)).single;
    expect((s.isSupply, s.salePrice, s.purchasePrice, s.packUnits, s.packPrice), (true, 0, 80, 100, null));
  });

  testWidgets('convertir en insumo un producto avisa y quita el precio al guardar', (tester) async {
    final old = soap(units: null, packPrice: null);
    await tester.runAsync(() => repo.insertProduct(old));
    await open(tester, edit: old);
    await tap(tester, k('product-supply-switch'));
    expect(find.text('¿Convertirlo en insumo?'), findsOneWidget);
    await tap(tester, find.text('Cancelar'));
    expect(k('product-sale-price'), findsOneWidget);
    await tap(tester, k('product-supply-switch'));
    await tap(tester, find.text('Convertir'));
    await save(tester, editing: true);
    final s = (await all(tester)).single;
    expect((s.isSupply, s.salePrice), (true, 0));
  });

  testWidgets('editar un producto viejo no pierde nada, en los cuatro tipos de negocio', (tester) async {
    for (final kind in ['tienda', 'barberia', 'lavadero', 'ropa']) {
      await tester.runAsync(() => reset(kind: kind));
      final old = soap(
          units: null, packPrice: null, minStock: 5, alert: true, cost: 2571.4286, comparePrice: 3000, tiers: const [PriceTier(12, 2200)]);
      await tester.runAsync(() => repo.insertProduct(old));
      await open(tester, edit: old);
      expect(find.text('¿Tiene variantes? (${VariantPreset.examplesFor(kind)})'), findsOneWidget);
      expect(find.text(ProductFormTexts.supplyHint(kind)), findsOneWidget);
      expect(find.text('Ya tiene: precio de antes, precio por cantidad, marca y descripción'), findsOneWidget);
      await save(tester, editing: true);
      final s = (await all(tester)).single;
      expect({...s.toMap()}..remove('updated_at'), {...old.toMap()}..remove('updated_at'), reason: kind);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('editar un paquete viejo tampoco pierde nada', (tester) async {
    final old = soap(cost: 2571.4286, units: 7, packPrice: 20000, minStock: 14, inPacks: true, alert: true);
    await tester.runAsync(() => repo.insertProduct(old));
    await open(tester, edit: old);
    expect(textOf(tester, 'product-pack-cost'), '18.000');
    await save(tester, editing: true);
    final s = (await all(tester)).single;
    expect({...s.toMap()}..remove('updated_at'), {...old.toMap()}..remove('updated_at'));
  });

  testWidgets('Más opciones se abre sola si adentro hay algo que no sirve', (tester) async {
    final old = soap(units: null, packPrice: null, comparePrice: 3000);
    await tester.runAsync(() => repo.insertProduct(old));
    await open(tester, edit: old);
    await type(tester, k('product-sale-price'), '3500');
    expect(field('Precio de antes (opcional)').hitTestable(), findsNothing);
    await save(tester, editing: true);
    expect(field('Precio de antes (opcional)').hitTestable(), findsOneWidget);
    expect(find.text('Debe ser mayor al precio de venta'), findsOneWidget);
    expect((await all(tester)).single.salePrice, 2500, reason: 'no se guardó');
  });

  testWidgets('avisos generales apagados: se dice y no se pierde lo del producto', (tester) async {
    await tester.runAsync(() => reset(stockAlerts: false));
    final old = soap(units: null, packPrice: null, minStock: 5, alert: true);
    await tester.runAsync(() => repo.insertProduct(old));
    await open(tester, edit: old);
    expect(find.text('Avisos de stock apagados'), findsOneWidget);
    expect(k('product-stock-alert-switch'), findsNothing);
    await save(tester, editing: true);
    final s = (await all(tester)).single;
    expect((s.stockAlert, s.minStock, s.alertsOn), (true, 5, false));
  });

  test('un código no se repite entre producto, paquete y variante', () async {
    await repo.insertProduct(soap());
    Product other(String code, {String? pack}) => Product(
        id: 'otro', businessId: biz, code: code, name: 'Otro', category: 'Aseo', purchasePrice: 1, salePrice: 2, stock: 0,
        createdAt: now, updatedAt: now, packUnits: pack == null ? null : 6, packCode: pack);
    expect(await repo.codeProblem(other('PK-1')), contains('Jabón de baño'));
    expect(await repo.codeProblem(other('X', pack: 'JAB-1')), contains('Jabón de baño'));
    expect(await repo.codeProblem(other('X', pack: 'PK-1')), contains('Jabón de baño'));
    expect(await repo.codeProblem(other('X', pack: 'X')), isNotNull);
    expect(await repo.codeProblem(other('X', pack: 'Y')), isNull);
    expect(await repo.codeProblem(soap()), isNull, reason: 'el mismo producto');
    expect((await repo.getProductByCode('PK-1', biz))!.id, 'jabon');
  });

  testWidgets('sin desbordes en celular pequeño y en computador', (tester) async {
    final old = soap(minStock: 20, inPacks: true, alert: true, tiers: const [PriceTier(12, 2200)]);
    await tester.runAsync(() => repo.insertProduct(old));
    for (final width in [340.0, 1280.0]) {
      await open(tester, edit: old, width: width);
      await tap(tester, k('product-more'));
      expect(tester.takeException(), isNull, reason: '$width');
      await tester.pumpWidget(const SizedBox());
    }
  });
}
