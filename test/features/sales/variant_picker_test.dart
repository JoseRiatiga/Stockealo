import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/products/models/product_variant.dart';
import 'package:stockealo/features/sales/presentation/widgets/variant_picker.dart';

/// 0.18.26, Fase 3: todas las tallas a la vista y se escoge con un solo toque
void main() {
  final now = DateTime(2026, 12, 24);
  final shot = GlobalKey();

  setUpAll(() async {
    final loader = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
    }
    await loader.load();
    await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  ProductVariant variant(String size, String? color, int stock, {double extra = 0, String? hex = '#1D5FA8'}) => ProductVariant(
        id: '$size-$color',
        businessId: 'b1',
        productId: 'p1',
        attributeValue: size,
        attribute2Name: color == null ? null : 'Color',
        attribute2Value: color,
        colorHex: color == null ? null : hex,
        stock: stock,
        additionalPrice: extra,
        createdAt: now,
        updatedAt: now,
      );

  Product product(List<ProductVariant> variants) => Product(
        id: 'p1',
        businessId: 'b1',
        name: 'Camiseta básica',
        code: 'CAM-1',
        category: 'Ropa',
        purchasePrice: 20000,
        salePrice: 35000,
        stock: variants.fold(0, (t, v) => t + v.stock),
        variants: variants,
        createdAt: now,
        updatedAt: now,
      );

  ProductVariant? picked;
  Future<void> open(WidgetTester tester, List<ProductVariant> variants, {double width = 390, double scale = 1, Brightness brightness = Brightness.light}) async {
    picked = null;
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RepaintBoundary(
      key: shot,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.build(brightness),
        builder: (context, child) =>
            MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async => picked = await VariantPicker.pick(context, product(variants)),
              child: const Text('abrir'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
  }

  Future<void> snapshot(WidgetTester tester, String name) async {
    final out = Platform.environment['PREVIEW_OUT'];
    if (out == null) return;
    await tester.runAsync(() async {
      final image = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  double top(WidgetTester tester, String text) => tester.getTopLeft(find.textContaining(text)).dy;

  final shirt = [
    variant('S', 'Azul', 4),
    variant('M', 'Azul con blanco', 3),
    variant('M', 'Rojo', 1, hex: '#C62828'),
    variant('L', 'Negro', 0, hex: '#1B1B1F'),
    variant('XL', 'Morado', 2, extra: 5000, hex: '#6D28D9'),
  ];

  testWidgets('las cuatro tallas van en una fila y un toque devuelve la elegida', (tester) async {
    await open(tester, shirt);
    await snapshot(tester, 'tallas_390');
    double sizeTop(String size) => tester.getTopLeft(find.text(size)).dy;
    for (final size in ['M', 'L', 'XL']) {
      expect(sizeTop(size), sizeTop('S'), reason: size);
    }
    expect(find.text('Quedan 4'), findsOneWidget);
    expect(find.text('Queda 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.textContaining('Rojo'));
    await tester.pumpAndSettle();
    expect(picked?.id, 'M-Rojo');
  });

  testWidgets('lo agotado sale tachado y no se puede escoger', (tester) async {
    await open(tester, shirt);
    final name = (tester.widget<Text>(find.textContaining('Negro')).textSpan! as TextSpan).children!.last as TextSpan;
    expect(name.style?.decoration, TextDecoration.lineThrough);
    expect(find.text('Agotada'), findsOneWidget);
    await tester.tap(find.textContaining('Negro'));
    await tester.pumpAndSettle();
    expect(find.text('Camiseta básica'), findsOneWidget, reason: 'la ventana sigue abierta');
    expect(picked, isNull);
  });

  testWidgets('la talla que cuesta más lo dice, con y sin colores', (tester) async {
    await open(tester, shirt);
    expect(find.textContaining('+ \$'), findsOneWidget);
    expect(find.textContaining('5.000'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await open(tester, [variant('S', null, 3), variant('XL', null, 3, extra: 5000)]);
    expect(find.textContaining('5.000'), findsOneWidget);
  });

  testWidgets('con un solo dato queda como estaba', (tester) async {
    await open(tester, [variant('S', null, 3), variant('M', null, 0)]);
    expect(find.text('Elige la talla'), findsOneWidget);
    expect(find.text('3 disp.'), findsOneWidget);
    await tester.tap(find.text('S'));
    await tester.pumpAndSettle();
    expect(picked?.attributeValue, 'S');
  });

  testWidgets('con más de 4 tallas en el celular siguen en otra fila; en el computador caben 6', (tester) async {
    final sizes = [for (final s in ['28', '30', '32', '34', '36', '38']) variant(s, 'Azul', 2)];
    await open(tester, sizes);
    expect(top(tester, '34'), top(tester, '28'));
    expect(top(tester, '36'), greaterThan(top(tester, '28')));
    await tester.pumpWidget(const SizedBox());
    await open(tester, sizes, width: 1200);
    expect(top(tester, '38'), top(tester, '28'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('cuatro tallas llenan el ancho en el computador y la que no tiene color lo dice', (tester) async {
    await open(tester, [variant('S', null, 3), ...shirt.skip(1)], width: 1200);
    await snapshot(tester, 'tallas_1200');
    expect(find.text('S'), findsOneWidget, reason: 'solo el título, no se repite abajo');
    expect(find.text('Sin color', findRichText: true), findsOneWidget);
    // La ventana mide 640: las cuatro columnas se la reparten
    expect(tester.getCenter(find.text('XL')).dx - tester.getCenter(find.text('S')).dx, greaterThan(430));
    await tester.tap(find.text('Sin color', findRichText: true));
    await tester.pumpAndSettle();
    expect(picked?.attributeValue, 'S');
  });

  testWidgets('una sola talla con muchos colores los pone a lo ancho', (tester) async {
    await open(tester, [for (final color in ['Azul', 'Rojo', 'Verde', 'Negro', 'Gris']) variant('Única', color, 2)]);
    expect(top(tester, 'Negro'), top(tester, 'Azul'));
    expect(top(tester, 'Gris'), greaterThan(top(tester, 'Azul')));
  });

  for (final width in [360.0, 1200.0]) {
    testWidgets('letra «Muy grande» en ${width.toInt()}, de noche: nada se sale', (tester) async {
      await open(tester, shirt, width: width, scale: 1.3, brightness: Brightness.dark);
      await snapshot(tester, 'tallas_${width.toInt()}_grande');
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Azul con blanco'), findsOneWidget);
    });
  }
}
