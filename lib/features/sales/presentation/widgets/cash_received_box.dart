import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/money_input.dart';

/// Efectivo: «Recibí» con atajos de billetes y el vuelto en grande. La misma en Vender y
/// en Cobrar de Servicios (0.18.31).
class CashReceivedBox extends StatelessWidget {
  final double total;

  /// Con cuánto pagó; null = exacto
  final double? received;
  final ValueChanged<double?> onChanged;

  const CashReceivedBox({super.key, required this.total, required this.received, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final bills = <double>{
      for (final step in [10000.0, 20000.0, 50000.0, 100000.0])
        if ((total / step).ceil() * step > total) (total / step).ceil() * step,
    }.toList()
      ..sort();
    final paid = received;
    final short = paid != null && paid < total;
    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(color: c.paper, borderRadius: BorderRadius.circular(AppRadius.control)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Recibí', style: AppText.small(context)),
          const SizedBox(height: AppSpace.sm),
          Wrap(
            spacing: AppSpace.sm - 2,
            runSpacing: AppSpace.sm - 2,
            children: [
              SizedBox(height: 36, width: 86, child: CompactChoice('Exacto', selected: paid == null, onTap: () => onChanged(null))),
              for (final b in bills.take(3))
                SizedBox(
                    height: 36,
                    width: 96,
                    child: CompactChoice(CurrencyFormatter.format(b), selected: paid == b, onTap: () => onChanged(b))),
              SizedBox(
                height: 36,
                width: 110,
                child: TextField(
                  keyboardType: TextInputType.number,
                  inputFormatters: MoneyInput.formatters,
                  onChanged: (t) => onChanged(t.isEmpty ? null : MoneyInput.parse(t)),
                  style: AppText.small(context),
                  decoration: const InputDecoration(
                      isDense: true, hintText: 'Otro valor', contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 9)),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(child: Text('Vuelto', style: AppText.body(context, weight: FontWeight.w600))),
              Text(
                short ? 'Faltan ${CurrencyFormatter.format(total - paid)}' : CurrencyFormatter.format(paid == null ? 0 : math.max(0, paid - total)),
                style: AppText.amount(context, size: AppText.sizeHeading + 2, color: short ? c.danger : c.success),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Opción corta: la elegida va en negro
class CompactChoice extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  const CompactChoice(this.label, {super.key, required this.selected, required this.onTap, this.icon});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? c.ink : c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.tile),
          side: BorderSide(color: selected ? c.ink : c.line),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.tile),
          onTap: onTap,
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[Icon(icon, size: 16, color: selected ? c.surface : c.inkMuted), const SizedBox(width: 6)],
                Flexible(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.small(context, weight: FontWeight.w600, color: selected ? c.surface : c.ink)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
