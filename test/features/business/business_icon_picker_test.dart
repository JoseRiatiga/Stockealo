import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/business/presentation/business_identity.dart';

void main() {
  test('las claves no se repiten', () {
    final keys = kBusinessKinds.map((k) => k.key).toList();
    expect(keys.toSet(), hasLength(keys.length));
    expect(keys.length, greaterThanOrEqualTo(100));
  });

  test('los negocios creados antes conservan su ícono', () {
    const before = {
      'tienda': Icons.storefront_outlined,
      'ropa': Icons.checkroom_outlined,
      'ferreteria': Icons.handyman_outlined,
      'comida': Icons.restaurant_outlined,
      'drogueria': Icons.local_pharmacy_outlined,
      'belleza': Icons.content_cut_outlined,
      'papeleria': Icons.edit_note_outlined,
      'tecnologia': Icons.devices_outlined,
      'regalos': Icons.redeem_outlined,
      'otro': Icons.category_outlined,
    };
    before.forEach((key, icon) => expect(businessKindFor(key).icon, icon, reason: key));
  });

  test('un valor desconocido se muestra como tienda', () {
    expect(businessKindFor('no-existe').key, 'tienda');
    expect(businessKindFor(null).key, 'tienda');
  });

  test('el buscador ignora tildes y mayúsculas y usa otras palabras', () {
    List<String> keys(String q) => searchBusinessKinds(q).map((k) => k.key).toList();
    expect(keys('PAN').first, 'panaderia'); // el nombre va antes que "pantallas"
    expect(keys('pan'), contains('tv'));
    expect(keys('farmacia'), contains('drogueria'));
    expect(keys('unas'), contains('unas'));
    expect(keys('tecnologia'), contains('celulares')); // por rubro
    expect(keys('moto taller'), isEmpty); // todas las palabras deben coincidir
    expect(searchBusinessKinds('').length, kBusinessKinds.length);
  });

  test('lo que coincide por el nombre va arriba y lo relacionado aparte', () {
    final pan = searchBusinessKindsSplit('pan');
    expect(pan.byName.map((k) => k.key), ['panaderia']);
    expect(pan.related.map((k) => k.key), contains('tv')); // por "pantallas"

    final farmacia = searchBusinessKindsSplit('farmacia');
    expect(farmacia.byName, isEmpty);
    expect(farmacia.related.map((k) => k.key), contains('drogueria'));
  });

  testWidgets('cada ícono lleva su nombre debajo, también con letra grande (0.18.22)', (tester) async {
    tester.view.physicalSize = const Size(360, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      builder: (context, child) =>
          MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.6)), child: child!),
      home: const Scaffold(body: BusinessIconPickerSheet(selected: 'tienda', color: Color(0xFF1E6B4E))),
    ));
    expect(find.text(businessKindFor('tienda').label), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('el panel muestra el título de relacionados', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: const Scaffold(body: BusinessIconPickerSheet(selected: 'tienda', color: Color(0xFF1E6B4E))),
    ));
    await tester.enterText(find.byType(TextField), 'pan');
    await tester.pumpAndSettle();
    expect(find.text('Otros íconos relacionados con «pan»'), findsOneWidget);
    expect(find.byIcon(Icons.bakery_dining_outlined), findsOneWidget);
    expect(find.byIcon(Icons.tv_outlined), findsOneWidget);
  });

  testWidgets('la fila abre el panel, se filtra y al elegir se cierra', (tester) async {
    var selected = 'tienda';
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => BusinessIconField(
            selected: selected,
            color: const Color(0xFFBE185D),
            onSelected: (key) => setState(() => selected = key),
          ),
        ),
      ),
    ));
    expect(find.text('Tienda'), findsOneWidget);
    expect(find.byIcon(Icons.pets_outlined), findsNothing); // el panel no está abierto

    await tester.tap(find.byType(BusinessIconField));
    await tester.pumpAndSettle();
    expect(find.text('¿Qué tipo de negocio es?'), findsOneWidget);

    expect(find.text('TIENDAS'), findsOneWidget); // rubros dentro de la cuadrícula
    expect(find.byType(ChoiceChip), findsNothing);

    await tester.enterText(find.byType(TextField), 'perros');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.pets_outlined));
    await tester.pumpAndSettle();

    expect(selected, 'mascotas');
    expect(find.text('¿Qué tipo de negocio es?'), findsNothing);
    expect(find.text('Mascotas'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
