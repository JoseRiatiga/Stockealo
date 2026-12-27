import 'package:flutter/material.dart';

import '../core/design/app_dialog.dart';
import '../core/design/filter_tabs.dart';
import '../core/design/status_pill.dart';
import '../core/theme/app_tokens.dart';
import '../core/widgets/app_toast.dart';
import '../features/pro/data/pro_admin_service.dart';
import 'admin_payment_sheets.dart';
import 'admin_widgets.dart';

/// Ingresos › Suscripciones: un renglón por negocio, el más nuevo arriba. Al tocarlo se
/// ven sus periodos y cómo pagó cada uno (0.18.30). Pro se da desde la ficha del negocio.
class AdminSubscriptionsPage extends StatefulWidget {
  const AdminSubscriptionsPage({super.key});

  @override
  State<AdminSubscriptionsPage> createState() => _AdminSubscriptionsPageState();
}

class _AdminSubscriptionsPageState extends State<AdminSubscriptionsPage> {
  List<AdminSubscriptionGroup> _groups = const [];

  /// Negocios marcados «De prueba» que tienen suscripción: no salen en la lista
  int _tests = 0;

  /// active, ended o all
  String _show = 'active';
  AdminSubscriptionGroup? _open;
  bool _loading = true;
  bool _ending = false;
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
      _open = null;
    });
    try {
      // Siempre todas: las renovaciones viejas son parte del renglón del negocio
      final subs = await ProAdminService.instance.listSubscriptions(onlyActive: false);
      final groups = AdminSubscriptionGroup.from(subs);
      if (mounted) {
        setState(() {
          _groups = [for (final g in groups) if (!g.test) g];
          _tests = groups.length - _groups.length;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _end(AdminSubscriptionGroup g) async {
    final ok = await AppDialog.confirm(
      context: context,
      icon: Icons.workspace_premium_outlined,
      title: '¿Terminar esta suscripción?',
      message: '${g.title} pierde ${g.kindLabel} desde ya'
          '${g.activePeriods.length > 1 ? ', con sus ${g.activePeriods.length} periodos vigentes' : ''}. '
          'No se puede deshacer, pero puedes volver a darle Pro.',
      confirmText: 'Terminar',
      destructive: true,
      confirmIcon: Icons.block_outlined,
    );
    if (ok != true || !mounted) return;
    setState(() => _ending = true);
    try {
      await ProAdminService.instance.endSubscriptions([for (final p in g.activePeriods) p.id]);
      if (mounted) AppToast.showSuccess(context, 'Suscripción terminada');
      await _load();
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e');
    } finally {
      if (mounted) setState(() => _ending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final visible = [
      for (final g in _groups)
        if (switch (_show) { 'active' => g.active, 'ended' => !g.active, _ => true }) g,
    ];
    final active = _groups.where((g) => g.active).length;
    final state = AdminLoadState(
      loading: _loading,
      error: _error,
      empty: visible.isEmpty,
      emptyText: switch (_show) {
        'active' => 'Ningún negocio tiene Pro activo',
        'ended' => 'Ninguna suscripción ha terminado',
        _ => 'Todavía no hay suscripciones',
      },
      emptyDetail: _show == 'ended' ? null : 'Aparecen al dar Pro, al canjear un código o al pagar en la app.',
      emptyIcon: Icons.workspace_premium_outlined,
      onRetry: _load,
    );
    return AdminPage(
      title: 'Suscripciones',
      subtitle: _loading || _error != null ? null : '$active ${active == 1 ? 'negocio activo' : 'negocios activos'}${_tests == 0 ? '' : ' · $_tests de prueba aparte'}',
      onRefresh: _load,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: AppSpace.xs,
          children: [
            FilterTabs<String>(
              options: const {'active': 'Activas', 'ended': 'Terminadas', 'all': 'Todas'},
              value: _show,
              onChanged: (v) => setState(() => _show = v),
            ),
            Text('La más nueva arriba', style: AppText.small(context, color: c.inkMuted)),
          ],
        ),
        const SizedBox(height: AppSpace.md),
        if (state.blocking) state else for (final g in visible) _row(c, g),
      ],
    );
  }

  Widget _row(StockealoColors c, AdminSubscriptionGroup g) {
    final open = identical(g, _open);
    final last = g.periods.first;
    final until = g.until;
    final n = g.periods.length;
    return AdminCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: open,
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.card),
              onTap: () => setState(() => _open = open ? null : g),
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.lg),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Wrap(spacing: AppSpace.sm, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                        Text(g.title, style: AppText.body(context, weight: FontWeight.w600)),
                        if (!g.active)
                          const AdminBadge('Terminada')
                        else if (g.endingSoon())
                          const AdminBadge('Vence pronto', tone: AdminTone.warn),
                        StatusPill(last.sourceLabel, tone: last.manualPaid != null ? AppTone.info : AppTone.neutral, compact: true),
                      ]),
                      const SizedBox(height: 2),
                      Text(
                        '${g.kindLabel} · ${until == null ? 'sin vencimiento' : '${g.active ? 'hasta el' : 'terminó el'} ${adminDay(until)}'}',
                        style: AppText.small(context, color: c.inkMuted),
                      ),
                    ]),
                  ),
                  const SizedBox(width: AppSpace.sm),
                  Text('$n ${n == 1 ? 'periodo' : 'periodos'}', style: AppText.small(context, color: c.inkMuted)),
                  Icon(open ? Icons.expand_less_outlined : Icons.expand_more_outlined, size: 20, color: c.inkFaint),
                ]),
              ),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Divider(height: 1, color: c.line),
                  const SizedBox(height: AppSpace.sm),
                  for (final p in g.periods) _period(c, p, withKind: {for (final x in g.periods) x.kind}.length > 1),
                  if (g.active && ProAdminService.instance.isOwner)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: _ending ? null : () => _end(g),
                        style: TextButton.styleFrom(foregroundColor: c.danger),
                        child: Text(_ending ? 'Terminando…' : 'Terminar suscripción'),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// «1 dic 2026 al 31 dic 2026 · Wompi · $39.900»
  Widget _period(StockealoColors c, AdminSubscription p, {required bool withKind}) {
    final paid = (p.manualPaid ?? 0) + (p.gatewayPaid ?? 0);
    final how = p.source == 'gateway'
        ? 'Wompi'
        : p.manualPaid != null
            ? adminMethodLabel(p.paymentMethod)
            : p.sourceLabel;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Text(
            [
              if (withKind) p.kindLabel,
              p.endsAt == null ? 'Desde el ${adminDay(p.coversFrom)}' : '${adminDay(p.coversFrom)} al ${adminDay(p.endsAt)}',
              how,
            ].join(' · '),
            style: AppText.small(context, color: c.ink),
          ),
        ),
        const SizedBox(width: AppSpace.sm),
        Text(paid > 0 ? adminMoney(paid) : (p.gift ? 'No suma' : 'Sin pago anotado'), style: AppText.small(context, color: c.inkMuted)),
      ]),
    );
  }
}
