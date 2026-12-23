import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme/app_tokens.dart';

enum ToastType { success, error, warning, info, permission }

/// Avisos de Stockealo: una barra oscura y discreta que flota sobre el contenido,
/// con un ícono según el tipo y sin emojis. Reemplaza al SnackBar estándar de Flutter.
class AppToast {
  static void show(
    BuildContext context, {
    required String message,
    String? title,
    ToastType type = ToastType.info,
    Duration duration = const Duration(seconds: 3),
    double above = 0,
  }) {
    try {
      showWith(ScaffoldMessenger.of(context), message: message, title: title, type: type, duration: duration, above: above);
    } catch (_) {}
  }

  /// Igual, con el [messenger] tomado antes de esperar algo (si la pantalla ya se
  /// cerró, el aviso igual sale en la de abajo)
  static void showWith(
    ScaffoldMessengerState messenger, {
    required String message,
    String? title,
    ToastType type = ToastType.info,
    Duration duration = const Duration(seconds: 3),

    /// Alto de una barra de botones propia que el aviso no debe tapar (0.18.22)
    double above = 0,
  }) {
    try {
      HapticFeedback.lightImpact();
    } catch (_) {}

    final context = messenger.context;
    final c = context.colors;
    final (IconData icon, Color iconColor) = switch (type) {
      ToastType.success => (Icons.check_circle_outlined, AppPalette.successDark),
      ToastType.error => (Icons.error_outlined, AppPalette.dangerDark),
      ToastType.warning => (Icons.warning_amber_outlined, AppPalette.warningDark),
      ToastType.permission => (Icons.lock_outline, AppPalette.warningDark),
      ToastType.info => (Icons.info_outline, AppPalette.infoDark),
    };

    try {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          elevation: 0,
          backgroundColor: c.toast,
          behavior: SnackBarBehavior.floating,
          margin: AppToast.marginFor(MediaQuery.sizeOf(context).width) + EdgeInsets.only(bottom: above),
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.control)),
          duration: duration,
          dismissDirection: DismissDirection.horizontal,
          content: Row(
            children: [
              Icon(icon, color: iconColor, size: 20),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (title != null)
                      Text(
                        title,
                        style: AppText.body(context, weight: FontWeight.w600, color: c.onToast),
                      ),
                    Text(
                      message,
                      style: AppText.small(context, color: title == null ? c.onToast : c.onToast.withValues(alpha: 0.78)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    } catch (_) {}
  }

  /// Ancho máximo del aviso en pantallas anchas (0.18.6): centrado abajo, para que no
  /// tape botones como «Cobrar». En el celular va a lo ancho, como siempre.
  static const maxWidth = 420.0;
  static const wideFrom = 600.0;

  static EdgeInsets marginFor(double screenWidth) {
    final side = screenWidth >= wideFrom ? math.max(AppSpace.lg, (screenWidth - maxWidth) / 2) : AppSpace.lg;
    return EdgeInsets.fromLTRB(side, 0, side, AppSpace.lg);
  }

  /// Aviso de éxito
  static void showSuccess(BuildContext context, String message, {String? title}) =>
      show(context, message: message, title: title, type: ToastType.success);

  /// Aviso de error
  static void showError(BuildContext context, String message, {String? title}) =>
      show(context, message: message, title: title, type: ToastType.error);

  /// Aviso de advertencia
  static void showWarning(BuildContext context, String message, {String? title}) =>
      show(context, message: message, title: title, type: ToastType.warning);

  /// Aviso de permiso denegado o rol restringido
  static void showPermission(BuildContext context, String message, {String? title}) =>
      show(context, message: message, title: title, type: ToastType.permission);

  /// Aviso informativo
  static void showInfo(BuildContext context, String message, {String? title}) =>
      show(context, message: message, title: title, type: ToastType.info);
}
