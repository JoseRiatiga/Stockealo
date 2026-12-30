import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/app_tokens.dart';
import '../../models/service_models.dart';

/// El campo de lo que identifica el trabajo: la placa, amarilla como la de verdad, o el
/// serial. El mismo en Recibir, en «Corregir datos» y al llegar una cita (0.18.32).
class IdentifierField extends StatelessWidget {
  final ServiceTemplate template;
  final TextEditingController controller;
  final bool autofocus;
  final ValueChanged<String>? onChanged;
  final Key? fieldKey;

  const IdentifierField(
      {super.key, required this.template, required this.controller, this.autofocus = false, this.onChanged, this.fieldKey});

  @override
  Widget build(BuildContext context) {
    final upper = TextInputFormatter.withFunction((_, v) => v.copyWith(text: v.text.toUpperCase()));
    if (template.identifier != IdentifierKind.plate) {
      return TextField(
        key: fieldKey,
        controller: controller,
        autofocus: autofocus,
        textCapitalization: TextCapitalization.characters,
        inputFormatters: [upper],
        onChanged: onChanged,
        decoration: InputDecoration(labelText: template.identifierLabel),
      );
    }
    OutlineInputBorder border(double width) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.control), borderSide: BorderSide(color: AppPalette.ink, width: width));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(template.identifierLabel!, style: AppText.small(context, weight: FontWeight.w600, color: context.colors.ink)),
        const SizedBox(height: AppSpace.sm),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: Semantics(
            label: template.identifierLabel,
            child: TextField(
              key: fieldKey,
              controller: controller,
              autofocus: autofocus,
              textAlign: TextAlign.center,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [upper],
              onChanged: onChanged,
              cursorColor: AppPalette.ink,
              style: AppText.display(context, color: AppPalette.ink),
              decoration: InputDecoration(
                filled: true,
                fillColor: AppPalette.plate,
                hintText: 'ABC12D',
                hintStyle: AppText.display(context, color: AppPalette.ink.withValues(alpha: 0.3)),
                enabledBorder: border(2),
                focusedBorder: border(3),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
