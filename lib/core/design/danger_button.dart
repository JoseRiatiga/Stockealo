import 'package:flutter/material.dart';

import '../theme/app_tokens.dart';

/// EL botón de lo delicado («Anular venta», «Eliminar», «Vaciar»). Va con borde, fondo
/// claro e ícono, nunca relleno: así se distingue de «Cobrar» por la forma y no solo por
/// el color, aunque el negocio tenga la app en rojo, rosa o terracota (0.18.26).
class DangerButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  /// Muestra la rueda en vez del ícono mientras termina
  final bool busy;

  /// Para renglones de una lista, junto a otros botones pequeños
  final bool compact;

  const DangerButton({
    super.key,
    required this.label,
    this.icon = Icons.delete_outline_outlined,
    required this.onPressed,
    this.busy = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final on = onPressed != null;
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: c.danger,
        backgroundColor: on ? c.dangerSoft : c.surfaceMuted,
        disabledForegroundColor: c.inkFaint,
        side: BorderSide(color: on ? c.danger : c.line),
        minimumSize: compact ? const Size(0, 36) : null,
        padding: compact ? const EdgeInsets.symmetric(horizontal: AppSpace.md) : null,
      ),
      onPressed: onPressed,
      icon: busy
          ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.inkFaint))
          : Icon(icon, size: 18),
      label: Text(label, textAlign: TextAlign.center),
    );
  }
}
