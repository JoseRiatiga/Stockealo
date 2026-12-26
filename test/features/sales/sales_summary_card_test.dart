import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/sales/presentation/widgets/sales_summary_card.dart';

void main() {
  // 0.18.21 (22, 23, 35): devolución, propina y abonos se ven en «Ventas de hoy»
  testWidgets('muestra la devolución, la propina en su forma de pago y los abonos aparte', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: const Scaffold(
        body: SingleChildScrollView(
          child: SalesSummaryCard(
            sales: [],
            showProfit: false,
            summary: {
              'count': 3,
              'totalAmount': 70000.0,
              'sold': 105000.0,
              'returned': 35000.0,
              'byMethod': <String, double>{'EFECTIVO': 0, 'NEQUI': 35000, 'FIADO': 35000},
              'tipsByMethod': <String, double>{'NEQUI': 2000},
              'paymentsByMethod': <String, double>{'NEQUI': 20000},
            },
          ),
        ),
      ),
    ));
    expect(find.text('\$70.000'), findsOneWidget, reason: 'el total no suma la propina ni el abono');
    expect(find.text('Ventas \$105.000 · Devoluciones −\$35.000'), findsOneWidget);
    expect(find.text('\$37.000'), findsOneWidget, reason: 'Nequi con la propina, para que cuadre');
    expect(find.text('Propinas (Nequi)'), findsOneWidget);
    expect(find.text('Abonos recibidos (Nequi)'), findsOneWidget);
    expect(find.text('\$20.000'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('una cifra larga queda en un renglón, también con la ganancia (0.18.27)', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<double> heightOf(double total) async {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            child: SalesSummaryCard(sales: const [], showProfit: true, summary: {'count': 3, 'totalAmount': total, 'netProfit': total}),
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
      return tester.getSize(find.byType(SalesSummaryCard)).height;
    }

    expect(await heightOf(123456789000), lessThanOrEqualTo(await heightOf(1000)));
  });
}
