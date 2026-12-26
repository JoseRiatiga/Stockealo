import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/products/models/product_variant.dart';
import 'package:stockealo/features/sales/models/sale.dart';
import 'package:stockealo/features/sales/presentation/widgets/digital_ticket_modal.dart';
import 'package:stockealo/features/sales/presentation/widgets/exchange_sheet.dart';
import 'package:stockealo/features/sales/presentation/widgets/sale_card.dart';

/// «Cambiar por otra talla» (0.18.29): lo que se ve antes de confirmar
void main() {
  final now = DateTime(2026, 12, 24, 15);
  final shot = GlobalKey();

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    final loader = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
    }
    await loader.load();
    await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  ProductVariant variant(String size, String color, int stock, {double extra = 0, String hex = '#1B1B1F'}) => ProductVariant(
        id: '$size-$color', businessId: 'b1', productId: 'p1', attributeValue: size, attribute2Name: 'Color', attribute2Value: color,
        colorHex: hex, stock: stock, additionalPrice: extra, createdAt: now, updatedAt: now,
      );
  final variants = [
    variant('S', 'Negro', 4),
    variant('S', 'Blanco', 0, hex: '#FFFFFF'),
    variant('M', 'Negro', 3),
    variant('M', 'Blanco', 2, hex: '#FFFFFF'),
    variant('L', 'Negro', 1),
    variant('XL', 'Negro', 2, extra: 5000),
  ];
  final product = Product(
    id: 'p1', businessId: 'b1', name: 'Camiseta básica', code: 'CAM', category: 'Ropa', purchasePrice: 20000, salePrice: 35000,
    stock: 12, hasVariants: true, variants: variants, createdAt: now, updatedAt: now,
  );
  Sale line(String id, String variant, {int quantity = 1, double unit = 35000, String method = 'EFECTIVO', String? returnOf, String? exchangeOf, String? customer}) => Sale(
        id: id, businessId: 'b1', productId: 'p1', productName: 'Camiseta básica (${variant.replaceFirst('-', ' · ')})', currentName: 'Camiseta básica',
        quantity: quantity, unitPrice: unit, unitCost: 20000, totalAmount: unit * quantity, netProfit: 0, paymentMethod: method, date: now,
        variantId: variant, variantName: variant.replaceFirst('-', ' · '), invoiceNumber: '#INV-1', returnOf: returnOf, exchangeOf: exchangeOf, customerName: customer,
      );

  Future<void> pump(WidgetTester tester, Widget child, {double width = 390, double height = 900, double scale = 1}) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RepaintBoundary(
      key: shot,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.build(Brightness.light),
        builder: (context, c) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: c!),
        home: Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(18), child: child)),
      ),
    ));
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

  Finder cell(String size, String color) => find.bySemanticsLabel(RegExp('^$size · $color'));
  bool enabled(WidgetTester tester, String label) =>
      tester.widget<FilledButton>(find.widgetWithText(FilledButton, label)).onPressed != null;

  testWidgets('mismo precio, más cara y la que trajo', (tester) async {
    await pump(tester, ExchangeForm(sale: line('a', 'M-Negro', quantity: 2), product: product, left: 2));
    expect(find.text('Compró 2'), findsOneWidget);
    expect(find.text('Igual'), findsNWidgets(3));
    expect(find.text('+ \$5.000'), findsOneWidget);
    expect(find.text('Trajo esta'), findsOneWidget);
    await tester.tap(cell('M', 'Negro'));
    await tester.pumpAndSettle();
    expect(enabled(tester, 'Escoge la que se lleva'), isFalse, reason: 'la que trajo no se escoge');

    await tester.tap(cell('L', 'Negro'));
    await tester.pumpAndSettle();
    await snapshot(tester, 'cambio_igual');
    expect(find.textContaining('No se cobra ni se devuelve nada.', findRichText: true), findsOneWidget);
    expect(enabled(tester, 'Cambiar por la L · Negro'), isTrue);

    // Dos unidades y de la L queda una: no deja
    await tester.tap(find.byTooltip('Una más'));
    await tester.pumpAndSettle();
    expect(find.textContaining('De la L · Negro queda 1.', findRichText: true), findsOneWidget);
    expect(enabled(tester, 'Cambiar por la L · Negro'), isFalse);

    await tester.tap(cell('XL', 'Negro'));
    await tester.pumpAndSettle();
    await snapshot(tester, 'cambio_cobra');
    expect(find.text('+ \$5.000'), findsOneWidget, reason: 'la diferencia de cada talla es por unidad');
    expect(find.textContaining('Cobra \$10.000.', findRichText: true), findsOneWidget);
    expect(enabled(tester, 'Cambiar y cobrar \$10.000'), isTrue);
  });

  testWidgets('más barata: por el mismo medio', (tester) async {
    await pump(tester, ExchangeForm(sale: line('a', 'XL-Negro', unit: 40000), product: product, left: 1));
    expect(find.text('- \$5.000'), findsNWidgets(3));
    await tester.tap(cell('M', 'Negro'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Devuélvele \$5.000 en efectivo.', findRichText: true), findsOneWidget);
  });

  testWidgets('fiado: habla de la deuda y no pregunta cómo paga', (tester) async {
    await pump(tester, ExchangeForm(sale: line('a', 'M-Negro', method: 'FIADO', customer: 'Ana'), product: product, left: 1, debt: (total: 35000, here: 35000)));
    await tester.tap(cell('L', 'Negro'));
    await tester.pumpAndSettle();
    expect(find.textContaining('La deuda de Ana queda igual. Sigue debiendo \$35.000.', findRichText: true), findsOneWidget);
    await tester.tap(cell('XL', 'Negro'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Queda debiendo \$40.000.', findRichText: true), findsOneWidget);
    expect(find.textContaining('¿Cómo paga'), findsNothing);
  });

  testWidgets('celular angosto con letra grande: nada se desborda', (tester) async {
    await pump(tester, ExchangeForm(sale: line('a', 'M-Negro'), product: product, left: 1), width: 340, scale: 1.3, height: 1200);
    await tester.tap(cell('XL', 'Negro'));
    await tester.pumpAndSettle();
    await snapshot(tester, 'cambio_340_grande');
    expect(tester.takeException(), isNull);
  });

  final back = line('b', 'M-Negro', quantity: -1, returnOf: 'a', exchangeOf: '#INV-1');
  final taken = line('t', 'L-Negro', exchangeOf: '#INV-1');
  for (final width in [390.0, 1200.0]) {
    testWidgets('en Ventas las dos filas dicen «Cambio» en ${width.toInt()}', (tester) async {
      final original = line('a', 'M-Negro');
      await pump(
        tester,
        SaleDaySection(day: now, rows: [
          SaleCard(sale: taken, showProfit: false, exchangedFor: back, origin: original, onExchange: () {}, onReturn: () {}, onCancel: () {}),
          SaleCard(sale: back, showProfit: false, exchangedFor: taken, origin: original),
        ]),
        width: width,
      );
      await snapshot(tester, 'cambio_ventas_${width.toInt()}');
      expect(find.text('Cambio'), findsNWidgets(2));
      expect(find.text('Devolución'), findsNothing);
      expect(find.textContaining('Se la llevó por la M · Negro'), findsOneWidget);
      expect(find.textContaining('Volvió · de la venta de'), findsOneWidget);
      await tester.tap(find.textContaining('Se la llevó por la M · Negro'));
      await tester.pumpAndSettle();
      await snapshot(tester, 'cambio_detalle_${width.toInt()}');
      double y(String t) => tester.getTopLeft(find.text(t)).dy;
      expect(y('Cambiar por otra talla'), lessThan(y('Devolver')));
      expect(y('Devolver'), lessThan(y('Anular venta')));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('el recibo del cambio', (tester) async {
    late BuildContext ctx;
    await pump(tester, Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    }));
    DigitalTicketModal.showExchange(ctx, back: back, taken: line('t', 'XL-Negro', unit: 40000, exchangeOf: '#INV-1'), justDone: true);
    await tester.pumpAndSettle();
    await snapshot(tester, 'cambio_recibo');
    expect(find.text('Cambio registrado'), findsOneWidget);
    expect(find.text('\$5.000 en efectivo'), findsOneWidget);
    expect(find.text('TRAJO'), findsOneWidget);
    expect(find.text('CAMBIO'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
