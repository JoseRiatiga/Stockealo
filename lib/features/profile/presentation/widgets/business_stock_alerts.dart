import 'package:flutter/material.dart';

import '../../../../core/permissions/permissions.dart';
import '../../../../core/services/data_events.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/data/business_repository.dart';
import '../../../products/data/stock_alerts.dart';
import 'settings_cards.dart';

/// «En todo el negocio» de Ajustes › Avisos (0.18.37): el interruptor general de los
/// avisos de stock. Apagado no borra lo que se puso en cada producto.
class BusinessStockAlerts extends StatefulWidget {
  final String businessId;

  /// Avisa el valor nuevo ya guardado
  final ValueChanged<bool>? onChanged;

  const BusinessStockAlerts({super.key, required this.businessId, this.onChanged});

  /// Solo esta parte, desde «Cambiar» del formulario de producto
  static Future<void> open(BuildContext context, String businessId) => SettingsSubpage.open(
        context,
        title: 'Avisos',
        children: () => [BusinessStockAlerts(businessId: businessId)],
      );

  @override
  State<BusinessStockAlerts> createState() => _BusinessStockAlertsState();
}

class _BusinessStockAlertsState extends State<BusinessStockAlerts> {
  bool? _on;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    StockAlerts.businessOn(widget.businessId).then((on) {
      if (mounted) setState(() => _on = on);
    });
  }

  Future<void> _set(bool on) async {
    if (_saving) return;
    setState(() {
      _on = on;
      _saving = true;
    });
    try {
      await BusinessRepository.instance.updateBusiness(id: widget.businessId, stockAlerts: on);
      DataEvents.instance.productsChanged();
      widget.onChanged?.call(on);
      if (mounted) {
        AppToast.showSuccess(context,
            on ? 'Avisos de stock encendidos. Cada producto queda como lo tenías.' : 'Listo: ningún producto dará avisos de stock.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _on = !on);
        AppToast.showError(context, 'No se pudo guardar: $e');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final on = _on ?? true;
    final allowed = Permissions.mine(Perm.businessInfo);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(label: 'En todo el negocio', children: [
          SettingsRow.toggle(
            icon: Icons.layers_outlined,
            title: 'Avisos de stock',
            subtitle: on
                ? 'Apágalo si tu mercancía cambia mucho y no repites los mismos productos.'
                : 'Apagados. Lo que pusiste en cada producto queda guardado.',
            value: on,
            onChanged: _on == null || !allowed ? null : _set,
          ),
        ]),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
          child: Text(
            'Vale para todo tu equipo. «Agotado» se sigue viendo en el producto.',
            style: AppText.small(context, color: context.colors.inkMuted),
          ),
        ),
        const SizedBox(height: AppSpace.lg),
      ],
    );
  }
}
