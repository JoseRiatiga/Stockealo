import 'package:flutter/material.dart';

import '../../../../core/theme/app_tokens.dart';
import '../../models/service_models.dart';

/// Cómo se reconoce un trabajo de un vistazo (0.18.31): la placa como en la calle, el
/// serial en su cajita o la inicial del cliente donde no hay placa.
class OrderTag extends StatelessWidget {
  final WorkOrder order;
  final ServiceTemplate template;
  final bool large;

  const OrderTag({super.key, required this.order, required this.template, this.large = false});

  /// Ancho fijo en la lista, para que los nombres queden alineados
  static const width = 92.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final code = order.plate ?? '';
    if (code.isEmpty) {
      return PersonTag(name: order.customerName ?? '', size: large ? 52 : 40);
    }
    final plate = template.identifier == IdentifierKind.plate;
    return Container(
      constraints: BoxConstraints(minWidth: large ? 132 : width, maxWidth: large ? 200 : width),
      padding: EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: large ? AppSpace.sm : 3),
      decoration: BoxDecoration(
        color: plate ? AppPalette.plate : c.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.small),
        border: Border.all(color: plate ? AppPalette.ink : c.lineStrong, width: large ? 2 : 1.5),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          code,
          style: AppText.amount(context, size: large ? AppText.sizePage : AppText.sizeTitle, color: plate ? AppPalette.ink : c.ink),
        ),
      ),
    );
  }
}

/// La inicial de una persona en un círculo; [tone] la pinta (verde = libre)
class PersonTag extends StatelessWidget {
  final String name;
  final double size;
  final Color? background;
  final Color? color;

  const PersonTag({super.key, required this.name, this.size = 40, this.background, this.color});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final letter = name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: background ?? c.surfaceMuted, shape: BoxShape.circle),
        child: Text(letter, style: AppText.bodyLarge(context, weight: FontWeight.w700, color: color ?? c.ink)),
      ),
    );
  }
}
