import 'package:flutter/material.dart';

import '../core/design/app_dialog.dart';
import '../core/design/status_pill.dart';
import '../core/theme/app_tokens.dart';
import '../core/utils/currency_formatter.dart';
import '../core/widgets/app_toast.dart';
import '../features/pro/data/pro_admin_service.dart';
import '../features/pro/data/pro_service.dart' show proKindLabel;
import 'admin_payment_sheets.dart';
import 'admin_user_detail.dart';
import 'admin_widgets.dart';

/// Lo que Stockealo ha recibido: los pagos en línea con Wompi y los que llegaron por
/// fuera (Nequi, efectivo o transferencia), con lo del mes y el total (0.18.29)
class AdminPaymentsPage extends StatefulWidget {
  const AdminPaymentsPage({super.key});

  @override
  State<AdminPaymentsPage> createState() => _AdminPaymentsPageState();
}

class _AdminPaymentsPageState extends State<AdminPaymentsPage> {
  List<AdminPayment> _payments = const [];

  /// Las sumas de la nube: solo plata de clientes, igual que en Inicio. null = no se pudieron leer
  AdminPaymentTotals? _totals;
  Set<String> _team = const {};
  bool _hideNoise = true;
  bool _loading = true;
  String? _voiding;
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
      final admin = ProAdminService.instance;
      final payments = await admin.listPayments();
      // Correos del equipo del panel: sus pagos son de prueba. Si la lista no carga,
      // se muestran todos los pagos (mejor de más que esconder uno de un cliente)
      var team = <String>{};
      try {
        team = {
          for (final a in await admin.listAdmins()) '${a['email'] ?? ''}'.trim().toLowerCase(),
        }..remove('');
      } catch (e) {
        debugPrint('Pagos: sin lista del equipo: $e');
      }
      AdminPaymentTotals? totals;
      try {
        totals = await admin.paymentTotals();
      } catch (e) {
        debugPrint('Pagos: sin las sumas: $e');
      }
      if (mounted) {
        setState(() {
          _payments = payments;
          _team = team;
          _totals = totals;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _record() async {
    final b = await RecordPaymentForm.show(context);
    if (b == null || !mounted) return;
    // Un pago de un negocio del equipo o de prueba está oculto por el filtro: se muestra para que no
    // parezca que no se guardó
    if (b.test || _team.contains((b.ownerEmail ?? '').trim().toLowerCase())) _hideNoise = false;
    _load();
  }

  Future<void> _void(AdminPayment p) async {
    final ok = await AppDialog.confirm(
      context: context,
      title: '¿Anular este pago de ${adminMoney(p.amount)}?',
      message: 'Deja de sumar. ${p.businessName ?? 'El cliente'} sigue con su ${proKindLabel(p.kind)}.',
      confirmText: 'Anular pago',
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() => _voiding = p.reference);
    try {
      await ProAdminService.instance.voidPayment(p.reference);
      if (mounted) AppToast.showSuccess(context, 'Pago anulado');
      await _load();
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e');
    } finally {
      if (mounted) setState(() => _voiding = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final now = DateTime.now();
    final shown = _hideNoise
        ? _payments.where((p) => !adminPaymentHidden(p.status, p.createdAt, p.userEmail, _team, now: now, test: p.test)).toList()
        : _payments;
    final hidden = _payments.length - shown.length;
    final owner = ProAdminService.instance.isOwner;
    // El filtro solo cambia la lista: los pagos de prueba nunca suman
    final totals = _totals;
    final state = AdminLoadState(
      loading: _loading,
      error: _error,
      empty: _payments.isEmpty,
      emptyText: 'Todavía no hay pagos',
      emptyDetail: 'Aquí aparecen los pagos con Wompi y los que registres por fuera.',
      emptyIcon: Icons.payments_outlined,
      onRetry: _load,
    );
    return AdminPage(
      title: 'Pagos',
      subtitle: 'Lo que has recibido por Stockealo',
      onRefresh: _load,
      actions: [
        if (owner)
          FilledButton.icon(
            onPressed: _record,
            icon: const Icon(Icons.add_outlined, size: 18),
            label: const Text('Registrar pago'),
          ),
        const SizedBox(width: AppSpace.sm),
      ],
      children: [
        if (!owner)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.md),
            child: Text('Puedes ver los pagos, pero solo el dueño del panel los registra o los anula.',
                style: AppText.small(context, color: c.inkMuted)),
          ),
        if (state.blocking)
          state
        else ...[
          if (totals != null)
            LayoutBuilder(builder: (context, box) {
              final cards = [
                _total('Este mes', totals.monthGateway, totals.monthManual),
                _total('En total', totals.totalGateway, totals.totalManual),
              ];
              return box.maxWidth < 520
                  ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: cards)
                  : Row(children: [Expanded(child: cards[0]), const SizedBox(width: AppSpace.sm), Expanded(child: cards[1])]);
            })
          else
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.md),
              child: Text('No se pudieron sumar los pagos. Toca «Actualizar».', style: AppText.small(context, color: c.warning)),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.sm),
              child: FilterChip(
                label: Text(_hideNoise && hidden > 0
                    ? 'Ocultar sin terminar y de prueba ($hidden)'
                    : 'Ocultar sin terminar y de prueba'),
                selected: _hideNoise,
                onSelected: (v) => setState(() => _hideNoise = v),
                tooltip: 'De prueba: los de un negocio marcado «De prueba» o de alguien del equipo del panel',
              ),
            ),
          ),
          if (shown.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.lg),
              child: Text('Los $hidden pagos están ocultos por el filtro.',
                  style: AppText.small(context, color: c.inkMuted)),
            )
          else
            for (final p in shown) _row(c, p, owner),
        ],
      ],
    );
  }

  Widget _total(String title, double gateway, double manual) {
    final c = context.colors;
    Widget line(String label, double value) => Row(
          children: [
            Expanded(child: Text(label, style: AppText.small(context, color: c.inkMuted))),
            Text(adminMoney(value), style: AppText.small(context, color: c.inkMuted)),
          ],
        );
    return AdminCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: AppText.small(context, color: c.inkMuted)),
          Text(adminMoney(gateway + manual), style: AppText.amount(context, size: 24, color: c.ink)),
          const SizedBox(height: AppSpace.xs),
          line('Por Wompi', gateway),
          line('Por fuera', manual),
        ],
      ),
    );
  }

  /// Un pago: monto, estado, plan y negocio; tocarlo abre la ficha de quien pagó
  Widget _row(StockealoColors c, AdminPayment p, bool owner) {
    final state = adminPaymentState(p.status, p.createdAt);
    final voided = p.status == 'VOIDED';
    // Un pago de prueba que sí se hizo: se ve en la lista, pero no entra en las sumas
    final test = p.status == 'APPROVED' && (p.test || _team.contains(p.userEmail.trim().toLowerCase()));
    final detail = p.manual
        ? [
            'Pagado ${adminPaidWhen(p.paidOn)}',
            voided ? 'no suma' : (p.mine ? 'lo registraste tú' : 'lo registró ${p.recordedBy ?? 'otra persona'}'),
            if ((p.note ?? '').isNotEmpty) p.note!,
          ].join(' · ')
        : '${p.userEmail} · ${adminWhen(p.createdAt)} · ${p.reference}';
    return AdminCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.card),
        onTap: p.userEmail.isEmpty ? null : () => AdminUserDetailDialog.show(context, p.userEmail),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.lg),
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
                        Text(
                          CurrencyFormatter.formatIn(p.amount, p.currency),
                          style: AppText.amount(context, size: 16, color: voided ? c.inkMuted : c.ink)
                              .copyWith(decoration: voided ? TextDecoration.lineThrough : null),
                        ),
                        AdminBadge(state.label, tone: state.tone),
                        StatusPill(p.manual ? 'Por fuera' : 'Wompi', tone: p.manual ? AppTone.info : AppTone.neutral, compact: true),
                        if (test) const StatusPill('De prueba, no suma', tone: AppTone.neutral, compact: true),
                      ],
                    ),
                    Text(
                      [p.planLabel, p.businessName ?? 'negocio eliminado', if (p.paymentMethod != null) p.methodLabel].join(' · '),
                      style: AppText.small(context, color: c.inkMuted),
                    ),
                    Text(detail, maxLines: p.manual ? 3 : 1, overflow: TextOverflow.ellipsis, style: AppText.caption(context, color: c.inkFaint)),
                  ],
                ),
              ),
              if (!p.manual)
                IconButton(
                  tooltip: 'Copiar referencia',
                  onPressed: () => adminCopy(context, p.reference, 'Referencia'),
                  icon: Icon(Icons.copy_outlined, size: 18, color: c.inkMuted),
                )
              else if (owner && !voided)
                OutlinedButton(
                  onPressed: _voiding == null ? () => _void(p) : null,
                  child: Text(_voiding == p.reference ? 'Anulando…' : 'Anular pago'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
