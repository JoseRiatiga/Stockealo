import 'package:flutter/material.dart';

import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../models/payment_method.dart';
import '../../models/sale.dart';

/// Resumen de las ventas de hoy: total, ganancia y lo que entró por cada forma de
/// pago (las anuladas no suman).
class SalesSummaryCard extends StatelessWidget {
  /// Resultado de SalesRepository.getTodaySummary
  final Map<String, dynamic> summary;
  final List<Sale> sales;

  /// Mostrar la ganancia (solo dueño y admin)
  final bool showProfit;

  const SalesSummaryCard({super.key, required this.summary, required this.sales, required this.showProfit});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final double total = (summary['totalAmount'] as num?)?.toDouble() ?? 0;
    final double profit = (summary['netProfit'] as num?)?.toDouble() ?? 0;
    final int count = (summary['count'] as int?) ?? 0;
    final sales0 = (summary['byMethod'] as Map<String, double>?) ?? const {};
    // Propinas en su forma de pago, para que el Nequi cuadre; no suman al total (0.18.21)
    final tips = (summary['tipsByMethod'] as Map<String, double>?) ?? const {};
    final payments = (summary['paymentsByMethod'] as Map<String, double>?) ?? const {};
    final byMethod = {...sales0};
    for (final e in tips.entries) {
      byMethod[e.key] = (byMethod[e.key] ?? 0) + e.value;
    }
    final returned = (summary['returned'] as num?)?.toDouble() ?? 0;
    final sold = (summary['sold'] as num?)?.toDouble() ?? total;
    final tipsTotal = tips.values.fold(0.0, (a, b) => a + b);
    final paymentsTotal = payments.values.fold(0.0, (a, b) => a + b);
    // «Paga al recibir» sin cobrar (0.18.22): ya es venta, pero la plata no ha entrado
    final toCollect = sales0[PaymentMethod.onDelivery] ?? 0;
    String methodsOf(Map<String, double> m) => m.keys.map(PaymentMethod.label).join(', ');
    // Siempre efectivo, transferencia y fiado; los demás solo si hubo
    const always = [PaymentMethod.cash, PaymentMethod.transfer, PaymentMethod.credit];
    final methods = [
      for (final m in PaymentMethod.forSale)
        if (m != PaymentMethod.mixed && (always.contains(m) || (byMethod[m] ?? 0) > 0)) m,
    ];

    return Container(
      padding: const EdgeInsets.all(AppSpace.lg + 2),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, box) => Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Ventas de hoy', style: AppText.body(context, weight: FontWeight.w600, color: c.inkMuted)),
                      // Una cifra larga se achica en vez de partirse en dos renglones (0.18.27)
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(CurrencyFormatter.format(total), style: AppText.display(context)),
                      ),
                      Text(count == 1 ? '1 venta' : '$count ventas', style: AppText.small(context)),
                      // La devolución se ve (0.18.21): antes el total bajaba sin decir por qué
                      if (returned >= 0.5)
                        Text(
                          'Ventas ${CurrencyFormatter.format(sold)} · Devoluciones −${CurrencyFormatter.format(returned)}',
                          style: AppText.small(context, color: c.inkMuted),
                        ),
                    ],
                  ),
                ),
                if (showProfit) ...[
                  const SizedBox(width: AppSpace.md),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: box.maxWidth * 0.4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text('Ganancia', style: AppText.small(context)),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            CurrencyFormatter.format(profit),
                            style: AppText.amount(context, size: AppText.sizeHeading, color: profit < 0 ? c.danger : c.success),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          Divider(height: AppSpace.xl, color: c.line),
          Wrap(
            spacing: AppSpace.xl,
            runSpacing: AppSpace.md,
            children: [
              for (final m in methods)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(PaymentMethod.label(m), style: AppText.caption(context)),
                    const SizedBox(height: 2),
                    Text(
                      CurrencyFormatter.format(byMethod[m] ?? 0),
                      style: AppText.amount(
                        context,
                        size: AppText.sizeBody,
                        weight: FontWeight.w600,
                        color: (byMethod[m] ?? 0) <= 0 ? c.inkFaint : (m == PaymentMethod.credit ? c.warning : c.ink),
                      ),
                    ),
                  ],
                ),
            ],
          ),
          // Aparte, sin restar ni sumar al total (0.18.21): las propinas son de quien
          // atendió y un abono puede ser de un fiado de otro día
          if (tipsTotal >= 0.5 || paymentsTotal >= 0.5 || toCollect >= 0.5) ...[
            Divider(height: AppSpace.xl, color: c.line),
            if (toCollect >= 0.5)
              _extra(context, 'Por cobrar al entregar', toCollect, 'Entra a la caja cuando lo marques «Entregado»'),
            if (tipsTotal >= 0.5)
              _extra(context, 'Propinas (${methodsOf(tips)})', tipsTotal, 'Ya están en su forma de pago; no suman a las ventas'),
            if (paymentsTotal >= 0.5)
              _extra(context, 'Abonos recibidos (${methodsOf(payments)})', paymentsTotal, 'Pagos de fiados; no son ventas de hoy'),
          ],
        ],
      ),
    );
  }

  Widget _extra(BuildContext context, String label, double value, String hint) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: AppText.body(context, weight: FontWeight.w600)),
                Text(hint, style: AppText.caption(context, color: c.inkMuted)),
              ],
            ),
          ),
          const SizedBox(width: AppSpace.md),
          Text(CurrencyFormatter.format(value), style: AppText.amount(context, size: AppText.sizeBody, weight: FontWeight.w600)),
        ],
      ),
    );
  }
}
