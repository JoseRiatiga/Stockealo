import 'package:flutter/material.dart';

import '../../../../core/design/filter_tabs.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/theme/app_tokens.dart';

/// Lo que comparten «Devolver» y «Cambiar por otra talla» (0.18.29): cuántas unidades y qué
/// pasa con lo que trajo el cliente.
class ReturnQuantity extends StatelessWidget {
  final String label;

  /// Debajo de la pregunta: «Compró 2»
  final String? detail;
  final int value;
  final int max;
  final ValueChanged<int> onChanged;

  const ReturnQuantity({super.key, required this.label, this.detail, required this.value, required this.max, required this.onChanged});

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: AppText.body(context, weight: FontWeight.w600)),
                if (detail != null) Text(detail!, style: AppText.small(context)),
              ],
            ),
          ),
          IconButton.outlined(
            tooltip: 'Una menos',
            onPressed: value > 1 ? () => onChanged(value - 1) : null,
            icon: const Icon(Icons.remove_outlined, size: 18),
          ),
          SizedBox(width: 36, child: Text('$value', textAlign: TextAlign.center, style: AppText.title(context))),
          IconButton.outlined(
            tooltip: 'Una más',
            onPressed: value < max ? () => onChanged(value + 1) : null,
            icon: const Icon(Icons.add_outlined, size: 18),
          ),
        ],
      );
}

/// ¿Vuelve al inventario o llegó dañado?
class RestockTabs extends StatelessWidget {
  final bool value;
  final String damaged;
  final ValueChanged<bool> onChanged;

  const RestockTabs({super.key, required this.value, this.damaged = 'Llegó dañado', required this.onChanged});

  @override
  Widget build(BuildContext context) => FilterTabs<bool>(
        wrap: true,
        options: {true: 'Vuelve al inventario', false: damaged},
        value: value,
        onChanged: onChanged,
      );
}

/// Una nota de color con su ícono dentro de una venta (0.18.29)
class SaleNote extends StatelessWidget {
  final AppTone tone;
  final IconData icon;
  final Widget child;

  const SaleNote({super.key, required this.tone, required this.icon, required this.child});

  @override
  Widget build(BuildContext context) {
    final t = ToneColors.of(context, tone);
    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(color: t.soft, borderRadius: BorderRadius.circular(AppRadius.control)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: t.strong),
          const SizedBox(width: AppSpace.sm),
          Expanded(child: child),
        ],
      ),
    );
  }
}
