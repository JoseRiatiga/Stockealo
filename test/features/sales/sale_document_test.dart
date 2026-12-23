import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/sales/models/sale.dart';
import 'package:stockealo/features/sales/presentation/widgets/digital_ticket_modal.dart';
import 'package:stockealo/features/sales/presentation/widgets/sale_document.dart';

Sale _sale(String id, String name, int qty, double price, {String method = 'EFECTIVO'}) => Sale(
      id: id,
      productId: 'p-$id',
      productName: name,
      quantity: qty,
      unitPrice: price,
      unitCost: price / 2,
      totalAmount: qty * price,
      netProfit: qty * price / 2,
      paymentMethod: method,
      customerName: 'Olinda',
      date: DateTime(2026, 10, 30, 15, 20),
    );

Sale sales0() => _sale('abcdef123456', 'Arroz', 2, 3000);

void main() {
  setUpAll(() => initializeDateFormatting('es_CO', null));

  group('comprobante', () {
    final sales = [_sale('abcdef123456', 'Arroz', 2, 3000), _sale('x2', 'Panela', 1, 2500, method: 'FIADO')];

    test('suma el total y toma el número de la primera venta', () {
      final doc = DigitalTicketModal.buildReceipt(sales, discount: 500);
      expect(doc.number, 'ABCDEF12');
      expect(doc.total, 8500);
      expect(doc.subtotal, 9000);
      expect(doc.paymentMethod, 'Efectivo');
      expect(doc.isQuotation, isFalse);
    });

    test('el fiado lleva aviso', () {
      final doc = DigitalTicketModal.buildReceipt([sales[1]]);
      expect(doc.paymentMethod, 'Fiado');
      expect(doc.notice, contains('fiado'));
    });

    test('el texto trae negocio, líneas, descuento, total y el pie', () {
      final text = DigitalTicketModal.buildReceipt(sales, discount: 500).toText('Tienda Olinda');
      expect(text, contains('*Tienda Olinda*'));
      expect(text, contains('2 x Arroz'));
      expect(text, contains('Descuento: -'));
      expect(text, contains('Cliente: Olinda'));
      expect(text.trim().endsWith('Hecho con Stockealo'), isTrue);
    });
  });

  test('la cotización muestra la validez y "Total estimado"', () {
    final doc = SaleDocument(
      title: 'Cotización',
      number: 'COT-0001',
      date: DateTime(2026, 10, 30),
      validUntil: DateTime(2026, 11, 6),
      lines: const [SaleDocumentLine(quantity: 3, name: 'Cuaderno', unitPrice: 4000, total: 12000)],
      total: 12000,
      closing: 'Para confirmar tu pedido, responde a este mensaje.',
    );
    expect(doc.isQuotation, isTrue);
    expect(doc.toText('Papelería'), contains('Válida hasta el 06/11/2026'));
  });

  test('el sello cambia según la venta: PAGADO, FIADO con el saldo y ANULADA', () {
    expect(DigitalTicketModal.buildReceipt([sales0()]).stamp!.label, 'PAGADO');
    final fiado = DigitalTicketModal.buildReceipt([_sale('x2', 'Panela', 1, 2500, method: 'FIADO')], debtAfter: 12500);
    expect(fiado.stamp!.label, 'FIADO');
    expect(fiado.stamp!.detail, contains('12.500'));
    expect(fiado.after.map((r) => r.label), contains('Saldo pendiente'));
    final paid = DigitalTicketModal.buildReceipt([sales0()], received: 10000, change: 4000);
    expect(paid.after.map((r) => r.label), containsAll(['Recibido', 'Vuelto']));
  });

  testWidgets('el tiquete se dibuja con el negocio, el sello, el total y el pie', (tester) async {
    final business = Business(id: 'b1', userId: 'u1', name: 'Tienda Olinda', color: '#BE185D', createdAt: DateTime(2026));
    final doc = DigitalTicketModal.buildReceipt([_sale('abcdef123456', 'Arroz', 2, 3000)]);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Scaffold(
        body: SingleChildScrollView(
          child: TicketPaper(business: business, businessName: business.name, doc: doc),
        ),
      ),
    ));
    expect(find.text('TIENDA OLINDA'), findsOneWidget);
    expect(find.text('PAGADO'), findsOneWidget);
    expect(find.text('¡Gracias por tu compra!'), findsOneWidget);
    expect(find.text('Hecho con Stockealo'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // 0.18.21 (68): con 2 unidades el precio se partía en dos renglones («$70.0 / 00»)
  testWidgets('una línea de 2 unidades no parte el precio', (tester) async {
    tester.view.physicalSize = const Size(360, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final doc = DigitalTicketModal.buildReceipt([_sale('t2', 'Camiseta básica (M · Negro)', 2, 35000)]);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Scaffold(
        body: SingleChildScrollView(child: TicketPaper(business: null, businessName: 'Prueba Ropa', doc: doc)),
      ),
    ));
    // El nombre en su renglón y debajo «2 x $35.000» y «$70.000»
    expect(find.text('Camiseta básica (M · Negro)'), findsOneWidget);
    expect(find.text('2 x \$35.000'), findsOneWidget);
    int lines(Finder f) {
      final p = tester.renderObject<RenderParagraph>(f);
      final boxes = p.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: p.text.toPlainText().length));
      return boxes.map((b) => b.top.round()).toSet().length;
    }

    final prices = find.text('\$70.000');
    expect(prices, findsWidgets);
    for (var i = 0; i < prices.evaluate().length; i++) {
      expect(lines(prices.at(i)), 1, reason: 'un precio nunca se parte');
    }
    expect(tester.takeException(), isNull);
  });
}
