import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/theme/app_tokens.dart';

/// El marco de Recibir y Cobrar (0.18.31): en el computador va al lado de la lista de Hoy
/// ([embedded]); en el celular es una pantalla con su botón siempre abajo.
class ServiceForm extends StatelessWidget {
  final String title;
  final bool embedded;
  final VoidCallback onClose;
  final List<Widget> children;

  /// El total y el botón principal
  final Widget? footer;

  const ServiceForm({super.key, required this.title, required this.embedded, required this.onClose, required this.children, this.footer});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (embedded) {
      return AppCard(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(title, style: AppText.heading(context))),
                OutlinedButton(onPressed: onClose, child: const Text('Cerrar')),
              ],
            ),
            const SizedBox(height: AppSpace.lg),
            ...children,
            if (footer != null) ...[
              const SizedBox(height: AppSpace.lg),
              Divider(height: 1, color: c.lineStrong),
              const SizedBox(height: AppSpace.lg),
              footer!,
            ],
          ],
        ),
      );
    }
    return Scaffold(
      backgroundColor: c.paper,
      appBar: AppBar(title: Text(title)),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(child: ContentListView(padding: const EdgeInsets.all(AppSpace.lg), children: children)),
            if (footer != null)
              Container(
                decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.line))),
                padding: const EdgeInsets.all(AppSpace.lg),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: ContentWidth.max), child: footer),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Título pequeño de un grupo del formulario
class FormLabel extends StatelessWidget {
  final String text;
  const FormLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: AppSpace.lg, bottom: AppSpace.sm),
        child: Text(text, style: AppText.small(context, weight: FontWeight.w600, color: context.colors.ink)),
      );
}
