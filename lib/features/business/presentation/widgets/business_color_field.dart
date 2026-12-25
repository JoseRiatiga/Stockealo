import 'package:flutter/material.dart';

import '../../../../core/theme/app_tokens.dart';
import '../../../../core/theme/theme_controller.dart';

/// El color del negocio: la fila de círculos y, al crearlo, «Ver la app con este color».
/// La usan «Nuevo negocio», «Editar negocio» y la primera pantalla de una cuenta nueva.
class BusinessColorField extends StatelessWidget {
  /// Clave de [AppPalette.businessColors]
  final String selected;
  final ValueChanged<String> onSelected;

  /// ¿La app se pinta con este color? null = no se pregunta (al editar)
  final bool? showInApp;
  final ValueChanged<bool>? onShowInApp;

  const BusinessColorField({super.key, required this.selected, required this.onSelected, this.showInApp, this.onShowInApp});

  /// Prendido solo en el primer negocio de quien nunca ha escogido un color
  static bool initialShowInApp({required bool firstBusiness}) => firstBusiness && !ThemeController.instance.accentChosen;

  /// Guarda la elección al crear el negocio. Apagado no cambia nada.
  static Future<void> apply(bool showInApp) async {
    if (showInApp) await ThemeController.instance.setAccentChoiceNow('business');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Color', style: TextStyle(fontWeight: FontWeight.w600, color: c.ink)),
        const SizedBox(height: AppSpace.sm),
        Wrap(
          spacing: AppSpace.md,
          runSpacing: AppSpace.md,
          children: [
            for (final entry in AppPalette.businessColors.entries)
              Semantics(
                button: true,
                selected: selected == entry.key,
                label: 'Color ${entry.key}',
                child: GestureDetector(
                  onTap: () => onSelected(entry.key),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: entry.value,
                      shape: BoxShape.circle,
                      border: Border.all(color: selected == entry.key ? c.ink : Colors.transparent, width: 2.5),
                    ),
                    child: selected == entry.key ? const Icon(Icons.check_outlined, color: Colors.white, size: 18) : null,
                  ),
                ),
              ),
          ],
        ),
        if (showInApp != null) ...[
          const SizedBox(height: AppSpace.md),
          _inApp(context, c, showInApp!),
        ],
      ],
    );
  }

  Widget _inApp(BuildContext context, StockealoColors c, bool on) {
    final theme = ThemeController.instance;
    // Si la app ya sigue el color del negocio, el nuevo se ve sin preguntar
    final follows = theme.useBusinessColor;
    final now = ThemeController.accentLabel(theme.accentChoice);
    final Widget text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(follows ? 'La app se verá con este color' : 'Ver la app con este color',
            style: AppText.body(context, weight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(
          follows
              ? 'Hoy la app usa el color del negocio que tengas abierto. Lo cambias en Ajustes › Apariencia.'
              : on
                  ? 'Si lo apagas, la app sigue en $now. El color sale en tus recibos y tu catálogo.'
                  : 'La app sigue en $now en este equipo. El color sale en tus recibos y tu catálogo.',
          style: AppText.small(context),
        ),
      ],
    );
    return Material(
      color: c.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.control),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: follows ? null : () => onShowInApp?.call(!on),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Row(
            children: [
              Expanded(child: text),
              if (!follows) ...[
                const SizedBox(width: AppSpace.md),
                Switch(
                  value: on,
                  activeTrackColor: AppPalette.businessColors[selected],
                  onChanged: onShowInApp,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
