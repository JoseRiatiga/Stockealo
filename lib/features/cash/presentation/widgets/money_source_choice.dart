import 'package:flutter/material.dart';

import '../../../../core/theme/app_tokens.dart';

/// «¿De dónde salió la plata?» al pagarle a un proveedor (0.18.15) o a un empleado
/// (0.18.32): «De la caja» u «Otro medio». Hay que elegir uno antes de guardar.
class MoneySourceChoice extends StatelessWidget {
  /// true = de la caja; null = sin elegir
  final bool? value;
  final ValueChanged<bool> onChanged;

  /// Cómo queda anotado si salió de la caja
  final String cashNote;

  const MoneySourceChoice({super.key, required this.value, required this.onChanged, required this.cashNote});

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: AppSpace.md),
          Text('¿De dónde salió la plata?', style: AppText.body(context, weight: FontWeight.w600)),
          const SizedBox(height: AppSpace.xs),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            children: [
              ChoiceChip(
                label: const Text('De la caja'),
                selected: value == true,
                showCheckmark: false,
                onSelected: (_) => onChanged(true),
              ),
              ChoiceChip(
                label: const Text('Otro medio (Nequi, banco…)'),
                selected: value == false,
                showCheckmark: false,
                onSelected: (_) => onChanged(false),
              ),
            ],
          ),
          if (value == true)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.xs),
              child: Text(cashNote, style: AppText.caption(context)),
            ),
        ],
      );
}
