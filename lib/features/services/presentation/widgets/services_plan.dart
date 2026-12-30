import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../business/models/business.dart';
import '../../../pro/data/pro_service.dart';
import '../../../pro/presentation/screens/pro_screen.dart';

/// Servicios es un módulo de Pro Servicios (0.18.36). Si el plan se vence no se borra nada:
/// se ve lo guardado y se termina y cobra lo que quedó abierto, pero no se crea nada nuevo.
abstract final class ServicesPlan {
  /// Se sabe que el negocio no tiene Pro Servicios. Mientras no se sepa (sin internet la
  /// primera vez) no se cierra nada.
  static bool get locked => ProService.instance.status.value.servicesLocked;

  static bool get _owner => Permissions.current == Permissions.owner;

  static const _paused = 'Puedes ver lo guardado y cobrar los trabajos abiertos.';

  /// ¿Se puede crear algo nuevo en Servicios? Si no, explica por qué
  static Future<bool> ensure(BuildContext context, Business business) async {
    if (!locked) return true;
    final see = await AppDialog.confirm(
      context: context,
      icon: Icons.view_kanban_outlined,
      title: 'Necesitas Pro Servicios',
      message: _owner ? 'Con Pro Servicios vuelves a recibir trabajos y agendar citas. $_paused' : 'Pídele al dueño que active Pro Servicios. $_paused',
      confirmText: _owner ? 'Ver Pro Servicios' : 'Entendido',
      cancelText: 'Cerrar',
    );
    if (see && _owner && context.mounted) await ProScreen.open(context, business);
    return false;
  }
}

/// Arriba de Servicios cuando ya no hay Pro Servicios
class ServicesPausedNotice extends StatelessWidget {
  final Business business;

  const ServicesPausedNotice({super.key, required this.business});

  @override
  Widget build(BuildContext context) {
    final owner = ServicesPlan._owner;
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.lg, 0),
      child: AppCard(
        child: Wrap(
          spacing: AppSpace.md,
          runSpacing: AppSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${owner ? 'Este negocio no tiene Pro Servicios.' : 'Pídele al dueño que active Pro Servicios.'} ${ServicesPlan._paused}',
              style: AppText.body(context),
            ),
            if (owner)
              FilledButton(onPressed: () => ProScreen.open(context, business), child: const Text('Ver Pro Servicios')),
          ],
        ),
      ),
    );
  }
}

/// Servicios sin el plan y sin nada guardado: qué trae y cómo tenerlo
class ServicesPlanPage extends StatelessWidget {
  final Business business;

  const ServicesPlanPage({super.key, required this.business});

  static const _brings = [
    'Trabajos del día y cola por orden de llegada',
    'Agenda y reservas en línea',
    'Empleados, asistencia y comisiones',
    'Precios de cada servicio y su cobro',
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final owner = ServicesPlan._owner;
    return Scaffold(
      backgroundColor: c.paper,
      body: ContentListView(
        padding: const EdgeInsets.all(AppSpace.lg),
        children: [
          AppCard(
            padding: const EdgeInsets.all(AppSpace.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Servicios viene con Pro Servicios', style: AppText.heading(context)),
                const SizedBox(height: AppSpace.xs),
                Text('Para lavaderos, barberías, talleres y otros negocios que atienden clientes.',
                    style: AppText.body(context, color: c.inkMuted)),
                const SizedBox(height: AppSpace.lg),
                for (final text in _brings)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpace.sm),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.check_outlined, size: 18, color: c.success),
                        const SizedBox(width: AppSpace.sm),
                        Expanded(child: Text(text, style: AppText.body(context))),
                      ],
                    ),
                  ),
                const SizedBox(height: AppSpace.md),
                if (owner)
                  FilledButton(onPressed: () => ProScreen.open(context, business), child: const Text('Ver Pro Servicios'))
                else
                  Text('Pídele al dueño que lo active.', style: AppText.body(context, weight: FontWeight.w600)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
