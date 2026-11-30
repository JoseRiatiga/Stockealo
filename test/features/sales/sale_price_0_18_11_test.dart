import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:stockealo/core/permissions/permissions.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/products/models/product.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:stockealo/features/sales/data/sell_cart.dart';
import 'package:stockealo/features/sales/models/promotion.dart';
import 'package:stockealo/features/sales/models/sale.dart';
import 'package:stockealo/features/sales/presentation/widgets/sale_document.dart';
import 'package:stockealo/features/sales/presentation/widgets/digital_ticket_modal.dart';
import 'package:stockealo/features/sales/presentation/widgets/price_editor.dart';

/// 0.18.11: «Precio en esta venta», «Cambiar total» y la tarjeta dentro de la cuenta
void main() {
  final at = DateTime(2026, 1, 1);
  Product product(String id, {double price = 100000, double cost = 0}) => Product(
        id: id,
        businessId: 'b',
        code: 'C-$id',
        name: 'Producto $id',
        category: 'Ropa',
        purchasePrice: cost,
        salePrice: price,
        stock: 50,
        createdAt: at,
        updatedAt: at,
      );

  final cart = SellCart.instance;
  setUp(cart.reset);

  group('Precio en esta venta', () {
    test('más bajo: el precio de lista queda y la diferencia va como descuento de la línea', () {
      cart.add(product('a'));
      cart.setLinePrice(0, 80000);
      final l = cart.lines.first;
      expect(l.unitPrice, 100000, reason: 'la nube mide el descuento contra el precio de lista');
      expect(l.lineDiscount, 20000);
      expect(l.netSubtotal, 80000);
      expect(cart.total, 80000);
      expect(cart.manualDiscount, 20000, reason: 'cuenta para el «Descuento máximo» del rol');
      expect(l.product.salePrice, 100000, reason: 'el producto no cambia');
    });

    test('sigue la cantidad', () {
      cart.add(product('a'));
      cart.setLinePrice(0, 80000);
      cart.setQuantity(0, 3);
      expect(cart.lines.first.lineDiscount, 60000);
      expect(cart.total, 240000);
    });

    test('más alto: ese pasa a ser el precio, sin descuento', () {
      cart.add(product('a'));
      cart.setLinePrice(0, 120000);
      expect(cart.lines.first.unitPrice, 120000);
      expect(cart.lines.first.lineDiscount, 0);
      expect(cart.total, 120000);
      cart.setLinePrice(0, null);
      expect(cart.lines.first.unitPrice, 100000, reason: 'al quitarlo vuelve el de siempre');
    });

    test('solo cambia ese producto', () {
      cart.add(product('a'));
      cart.add(product('b', price: 50000));
      cart.setLinePrice(0, 80000);
      expect(cart.lines[1].netSubtotal, 50000);
      expect(cart.total, 130000);
    });

    test('quita la promoción de ese producto para no descontar dos veces', () {
      cart.setPromotions([
        Promotion(
          id: 'p',
          businessId: 'b',
          name: 'Fin de mes',
          kind: Promotion.percent,
          percentOff: 10,
          buyQty: 2,
          payQty: 1,
          scope: Promotion.scopeAll,
          productIds: const [],
          startsAt: DateTime(2020),
          endsAt: DateTime(2100),
          isActive: true,
          createdAt: at,
          updatedAt: at,
        ),
      ]);
      cart.add(product('a'));
      expect(cart.lines.first.promotion, isNotNull);
      cart.setLinePrice(0, 80000);
      expect(cart.lines.first.promotion, isNull);
      expect(cart.total, 80000);
      cart.setPromotions(const []);
    });

    test('un descuento reemplaza al precio puesto a mano', () {
      cart.add(product('a'));
      cart.setLinePrice(0, 80000);
      cart.setLineDiscount(0, 5000);
      expect(cart.lines.first.manualPrice, isNull);
      expect(cart.total, 95000);
    });

    test('«Cambiar total»: la rebaja se reparte y la suma da exacto', () {
      cart.add(product('a', price: 100000));
      cart.add(product('b', price: 50000));
      cart.add(product('c', price: 33333));
      cart.setLinePrice(0, 80000);
      final base = cart.subtotal - cart.promoDiscount - cart.lineDiscounts;
      cart.setDiscount(base - 150000);
      expect(cart.total, 150000);
      final parts = SalesRepository.lineAmounts(cart.lines, discount: cart.discount);
      expect(parts.fold<double>(0, (s, p) => s + p.total), closeTo(150000, 0.01));
    });

    test('«Máximo sin perder» solo si se sabe el costo', () {
      cart.add(product('a'));
      expect(cart.knowsCost, isFalse);
      cart.add(product('b', cost: 30000));
      expect(cart.knowsCost, isFalse, reason: 'falta el costo de uno');
      cart.reset();
      cart.add(product('b', cost: 30000));
      expect(cart.knowsCost, isTrue);
    });
  });

  test('el permiso nuevo es del dueño y del Administrador, y necesita «Dar descuento»', () {
    expect(Permissions.factoryDefaults(Permissions.admin), contains(Perm.changePrice));
    expect(Permissions.factoryDefaults(Permissions.cashier), isNot(contains(Perm.changePrice)));
    expect(Permissions.withDependencies({Perm.changePrice}), containsAll([Perm.sell, Perm.discount]));
  });

  group('La tarjeta', () {
    Future<List<PriceEdit>> pump(WidgetTester tester, {bool allowPrice = true, double? maxSafe, bool onlyLower = false}) async {
      final applied = <PriceEdit>[];
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: PriceEditor(
                priceLabel: onlyLower ? 'Total a cobrar' : 'Nuevo precio',
                base: 100000,
                allowPrice: allowPrice,
                onlyLower: onlyLower,
                maxSafe: maxSafe,
                onApply: applied.add,
                onCancel: () {},
              ),
            ),
          ),
        ),
      ));
      return applied;
    }

    testWidgets('los porcentajes dicen cuánta plata es y muestra en cuánto queda', (tester) async {
      final applied = await pump(tester);
      expect(find.text('5 % · \$5.000'), findsOneWidget);
      expect(find.text('20 % · \$20.000'), findsOneWidget);
      await tester.tap(find.text('20 % · \$20.000'));
      await tester.pump();
      expect(find.textContaining('Queda en \$80.000'), findsOneWidget);
      await tester.tap(find.text('Aplicar'));
      expect((applied.single as DiscountSet).amount, 20000);
    });

    testWidgets('nuevo precio y sin «Máximo sin perder» si no se sabe el costo', (tester) async {
      final applied = await pump(tester);
      expect(find.textContaining('Máximo sin perder'), findsNothing);
      await tester.enterText(find.byType(TextField), '80000');
      await tester.pump();
      expect(find.textContaining('Queda en \$80.000'), findsOneWidget);
      // Enter no aplica: solo el botón
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(applied, isEmpty);
      await tester.tap(find.text('Aplicar'));
      expect((applied.single as PriceSet).value, 80000);
    });

    testWidgets('sin el permiso no sale «Nuevo precio»', (tester) async {
      await pump(tester, allowPrice: false, maxSafe: 30000);
      expect(find.text('Nuevo precio'), findsNothing);
      expect(find.textContaining('Máximo sin perder · \$30.000'), findsOneWidget);
    });

    testWidgets('el total solo baja', (tester) async {
      final applied = await pump(tester, onlyLower: true);
      await tester.enterText(find.byType(TextField), '120000');
      await tester.tap(find.text('Aplicar'));
      await tester.pump();
      expect(applied, isEmpty);
      expect(find.textContaining('solo puede bajar'), findsOneWidget);
    });
  });

  test('el recibo muestra el precio de lista tachado y el cobrado', () {
    final doc = SaleDocument(
      title: 'Comprobante',
      number: 'INV-1',
      date: at,
      lines: const [SaleDocumentLine(quantity: 1, name: 'Camisa', unitPrice: 80000, listPrice: 100000, total: 80000)],
      total: 80000,
      closing: 'Gracias',
    );
    expect(doc.lines.single.changedPrice, isTrue);
    expect(doc.toText('Isap'), contains('~\$100.000~ \$80.000 c/u'));
    final sale = Sale.fromMap({
      ...Sale(
        id: 's', businessId: 'b', productId: 'a', productName: 'Camisa', quantity: 2, unitPrice: 100000,
        unitCost: 0, totalAmount: 160000, netProfit: 160000, paymentMethod: 'EFECTIVO', date: at, lineDiscount: 40000,
      ).toMap(),
    });
    expect(sale.lineDiscount, 40000, reason: 'viaja con la venta');
    expect(sale.chargedUnitPrice, 80000);
  });

  test('el recibo: las líneas suman el subtotal y el ajuste va aparte (también al verlo de nuevo)', () async {
    await initializeDateFormatting('es_CO');
    Sale line(String id, double unit, double lineDisc, double total) => Sale(
          id: id, businessId: 'b', productId: id, productName: id, quantity: 1, unitPrice: unit, unitCost: 0,
          totalAmount: total, netProfit: total, paymentMethod: 'EFECTIVO', date: at, lineDiscount: lineDisc,
        );
    // Aceite 35.000 → 30.000 a mano, Shampoo 9.000; total cambiado a 35.000 (ajuste 4.000 repartido)
    final sales = [line('aceite', 35000, 5000, 26923), line('shampoo', 9000, 0, 8077)];
    for (final doc in [
      DigitalTicketModal.buildReceipt(sales, discount: 4000),
      DigitalTicketModal.buildReceipt(sales),
    ]) {
      expect(doc.lines.map((l) => l.total), [30000, 9000]);
      expect(doc.subtotal, 39000);
      expect(doc.discount, 4000);
      expect(doc.total, 35000);
    }
  });

  test('Vender: Esc no vacía la cuenta con la tarjeta abierta y no hay hoja de descuento', () {
    final src = File('lib/features/sales/presentation/screens/sell_screen.dart').readAsStringSync();
    expect(src, contains('if (_cart.isEmpty || _editing.value != null) return;'));
    expect(src, isNot(contains('_discountSheet')));
    expect(src, isNot(contains("'Descuento a toda la venta'")));
    expect(src, isNot(contains('LogicalKeyboardKey.escape')), reason: 'Esc ya no vacía la cuenta');
    expect(src, isNot(contains('LogicalKeyboardKey.f9')), reason: 'F9 ya no cobra');
    expect(src, isNot(contains('Vaciar (Esc)')));
  });
}
