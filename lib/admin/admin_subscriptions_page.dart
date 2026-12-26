import 'package:flutter/material.dart';

import '../core/design/status_pill.dart';
import '../core/theme/app_tokens.dart';
import '../core/widgets/app_toast.dart';
import '../features/pro/data/pro_admin_service.dart';
import 'admin_payment_sheets.dart';
import 'admin_widgets.dart';
import '../core/design/app_dialog.dart';
import '../core/design/filter_tabs.dart';

/// Negocios con Pro: quién, qué plan y hasta cuándo. Permite dar Pro a mano y terminarlo.
class AdminSubscriptionsPage extends StatefulWidget {
  const AdminSubscriptionsPage({super.key});

  @override
  State<AdminSubscriptionsPage> createState() => _AdminSubscriptionsPageState();
}

class _AdminSubscriptionsPageState extends State<AdminSubscriptionsPage> {
  List<AdminSubscription> _subs = const [];
  bool _onlyActive = true;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final subs = await ProAdminService.instance.listSubscriptions(onlyActive: _onlyActive);
      if (mounted) setState(() => _subs = subs);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _end(AdminSubscription s) async {
    final ok = await AppDialog.confirm(
      context: context,
      icon: Icons.workspace_premium_outlined,
      title: '¿Terminar esta suscripción?',
      message: '${s.businessName ?? s.ownerEmail} pierde ${s.kindLabel} desde ya. No se puede deshacer, '
          'pero puedes volver a darle Pro.',
      confirmText: 'Terminar',
      destructive: true,
      confirmIcon: Icons.block_outlined,
    );
    if (ok != true) return;
    try {
      await ProAdminService.instance.endSubscription(s.id);
      if (mounted) AppToast.show(context, message: 'Suscripción terminada', type: ToastType.success);
      _load();
    } catch (e) {
      if (mounted) AppToast.show(context, message: '$e', type: ToastType.error);
    }
  }

  Future<void> _grant() async {
    if (await GiveProForm.show(context)) _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final state = AdminLoadState(
      loading: _loading,
      error: _error,
      empty: _subs.isEmpty,
      emptyText: _onlyActive ? 'Ningún negocio tiene Pro activo' : 'Todavía no hay suscripciones',
      emptyDetail: 'Aparecen al dar Pro, al canjear un código o al pagar en la app.',
      emptyIcon: Icons.workspace_premium_outlined,
      onRetry: _load,
    );
    return AdminPage(
      title: 'Suscripciones',
      subtitle: _loading ? null : '${_subs.length} ${_onlyActive ? 'activas' : 'en total'}',
      onRefresh: _load,
      actions: [
        // Dar y terminar Pro: solo el dueño del panel (el servidor también lo exige)
        if (ProAdminService.instance.isOwner)
        FilledButton.icon(
          onPressed: _grant,
          icon: const Icon(Icons.card_giftcard_outlined, size: 18),
          label: const Text('Dar Pro'),
        ),
        const SizedBox(width: AppSpace.sm),
      ],
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: FilterTabs<bool>(
            options: const {true: 'Activas', false: 'Todas'},
            value: _onlyActive,
            onChanged: (v) {
              _onlyActive = v;
              _load();
            },
          ),
        ),
        const SizedBox(height: AppSpace.md),
        if (state.blocking)
          state
        else
          for (final s in _subs)
            AdminCard(
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: AppSpace.sm,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(s.businessName ?? 'Todos los negocios de ${s.ownerEmail}',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontWeight: FontWeight.w600, color: c.ink)),
                            AdminBadge(
                              !s.active ? 'Terminada' : (s.endingSoon() ? 'Vence pronto' : 'Activa'),
                              tone: !s.active ? AdminTone.neutral : (s.endingSoon() ? AdminTone.warn : AdminTone.good),
                            ),
                            StatusPill(s.sourceLabel, tone: s.manualPaid != null ? AppTone.info : AppTone.neutral, compact: true),
                          ],
                        ),
                        Text(
                            [
                              s.kindLabel,
                              if (s.manualPaid != null) '${adminMoney(s.manualPaid!)} por fuera',
                              s.ownerEmail,
                            ].join(' · '),
                            overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
                        Text(
                          'Desde ${adminDate(s.startsAt)} · ${s.endsAt == null ? 'Permanente' : 'Hasta ${adminDate(s.endsAt)}'}',
                          style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkFaint),
                        ),
                      ],
                    ),
                  ),
                  if (s.active && ProAdminService.instance.isOwner)
                    TextButton(
                      onPressed: () => _end(s),
                      style: TextButton.styleFrom(foregroundColor: c.danger),
                      child: const Text('Terminar'),
                    ),
                ],
              ),
            ),
      ],
    );
  }
}
