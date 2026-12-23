import 'package:flutter/material.dart';

import '../theme/app_tokens.dart';

/// Una opción en su cajita, con una línea de ayuda si hace falta (0.18.22): cómo se
/// entrega, cómo paga, cuánto cuesta el domicilio. La elegida lleva el color y el borde
/// del negocio.
class ChoiceBox extends StatelessWidget {
  final String label;
  final String? detail;
  final bool selected;
  final VoidCallback? onTap;

  const ChoiceBox({super.key, required this.label, this.detail, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? c.accent.withValues(alpha: 0.1) : c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.control),
          side: BorderSide(color: selected ? c.accent : c.lineStrong, width: selected ? 2 : 1),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.control),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: AppText.body(context, weight: selected ? FontWeight.w700 : FontWeight.w600)),
                  if (detail != null) Text(detail!, style: AppText.small(context, color: c.inkMuted)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Varias [ChoiceBox] del mismo ancho y alto, [columns] por fila
class ChoiceBoxes<T> extends StatelessWidget {
  final List<({T value, String label, String? detail})> options;
  final T? value;
  final ValueChanged<T> onChanged;
  final int columns;

  const ChoiceBoxes({super.key, required this.options, required this.value, required this.onChanged, this.columns = 2});

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < options.length; i += columns) ...[
            if (i > 0) const SizedBox(height: AppSpace.sm),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var j = i; j < i + columns; j++) ...[
                    if (j > i) const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: j >= options.length
                          ? const SizedBox.shrink()
                          : ChoiceBox(
                              label: options[j].label,
                              detail: options[j].detail,
                              selected: options[j].value == value,
                              onTap: () => onChanged(options[j].value),
                            ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      );
}
