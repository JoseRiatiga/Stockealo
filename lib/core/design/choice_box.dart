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

  /// La elegida va con borde negro y un chulo, sin el color del negocio: para formularios
  /// donde ese color es solo del botón principal (Servicios, 0.18.31)
  final bool neutral;

  const ChoiceBox({super.key, required this.label, this.detail, required this.selected, required this.onTap, this.neutral = false});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final mark = neutral ? c.ink : c.accent;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: !selected ? c.surface : (neutral ? c.surfaceMuted : c.accent.withValues(alpha: 0.1)),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.control),
          side: BorderSide(color: selected ? mark : c.lineStrong, width: selected ? 2 : 1),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.control),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label, style: AppText.body(context, weight: selected ? FontWeight.w700 : FontWeight.w600)),
                        if (detail != null) Text(detail!, style: AppText.small(context, color: c.inkMuted)),
                      ],
                    ),
                  ),
                  if (neutral && selected && detail != null) Icon(Icons.check_outlined, size: 18, color: c.ink),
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
  final bool neutral;

  const ChoiceBoxes(
      {super.key, required this.options, required this.value, required this.onChanged, this.columns = 2, this.neutral = false});

  @override
  Widget build(BuildContext context) => EvenGrid(
        columns: columns,
        children: [
          for (final o in options)
            ChoiceBox(label: o.label, detail: o.detail, selected: o.value == value, neutral: neutral, onTap: () => onChanged(o.value)),
        ],
      );
}

/// Cajitas del mismo ancho y alto, [columns] por fila
class EvenGrid extends StatelessWidget {
  final int columns;
  final List<Widget> children;
  const EvenGrid({super.key, required this.columns, required this.children});

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i += columns) ...[
            if (i > 0) const SizedBox(height: AppSpace.sm),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var j = i; j < i + columns; j++) ...[
                    if (j > i) const SizedBox(width: AppSpace.sm),
                    Expanded(child: j < children.length ? children[j] : const SizedBox.shrink()),
                  ],
                ],
              ),
            ),
          ],
        ],
      );
}
