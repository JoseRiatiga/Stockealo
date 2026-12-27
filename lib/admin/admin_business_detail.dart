import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/design/app_dialog.dart';
import '../core/theme/app_tokens.dart';
import '../core/utils/countries.dart';
import '../core/widgets/app_toast.dart';
import '../features/pro/data/pro_admin_service.dart';
import 'admin_payment_sheets.dart';
import 'admin_user_detail.dart';
import 'admin_widgets.dart';

/// Ficha de un negocio (0.18.30): su plan, sus sedes, su tienda y su dueño. Es el único
/// sitio para dar Pro, dar cupos de sede y marcarlo «De prueba». Nunca muestra productos,
/// ventas, clientes ni ganancias.
class AdminBusinessPanel extends StatefulWidget {
  final String businessId;
  const AdminBusinessPanel({super.key, required this.businessId});

  /// Entra por la derecha (en el celular sube desde abajo)
  static Future<void> show(BuildContext context, String businessId) => AppSidePanel.show<void>(
        context: context,
        title: 'Ficha del negocio',
        width: 480,
        builder: (_) => AdminBusinessPanel(businessId: businessId),
      );

  @override
  State<AdminBusinessPanel> createState() => _AdminBusinessPanelState();
}

class _AdminBusinessPanelState extends State<AdminBusinessPanel> {
  AdminBusinessDetail? _detail;
  String? _error;
  bool _showPayments = false;
  bool _marking = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_error != null) setState(() => _error = null);
    try {
      final d = await ProAdminService.instance.businessDetail(widget.businessId);
      if (mounted) setState(() => _detail = d);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _givePro(AdminBusinessDetail d) async {
    if (await GiveProForm.show(context, business: d.asBusiness) && mounted) _load();
  }

  /// Cupos de sedes extra (0.18.0). Dice cuántos tiene ya y hasta cuándo, y no da más
  /// tiempo del que le queda al plan (el cupo vence con él).
  Future<void> _giveSlots(AdminBusinessDetail d) async {
    final info = d.branches;
    final planEnd = d.pro ? d.proUntil : null;
    // Redondeado hacia arriba: con .inDays el cupo vencía unas horas antes que el plan
    final daysLeft = planEnd == null ? null : (planEnd.difference(DateTime.now()).inHours / 24).ceil().clamp(1, 366);
    int cap(int days) => daysLeft == null ? days : (days < daysLeft ? days : daysLeft);
    String length(int days) =>
        daysLeft != null && days >= daysLeft ? 'Hasta el fin de su plan (${adminDay(planEnd)})' : (days >= 365 ? 'Por 1 año' : 'Por 1 mes');
    final options = <(int, int)>{for (final (slots, days) in const [(1, 30), (2, 30), (3, 30), (1, 365)]) (slots, cap(days))}.toList();
    final c = context.colors;
    final choice = await adminChoose<(int, int)>(
      context,
      title: 'Cupos de sede',
      subtitle: d.name,
      icon: Icons.place_outlined,
      info: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!d.pro)
            Text('Sin Pro activo: los cupos no cuentan hasta que tenga Pro.',
                style: AppText.small(context, weight: FontWeight.w600, color: c.warning)),
          Text(
            'Puede tener ${info.allowance} ${info.allowance == 1 ? 'sede extra' : 'sedes extra'} '
            'y tiene ${info.open} ${info.open == 1 ? 'abierta' : 'abiertas'}.',
            style: AppText.small(context, color: c.inkMuted),
          ),
          for (final s in info.slots)
            Text('${s.slots} ${s.slots == 1 ? 'cupo' : 'cupos'} hasta el ${adminDay(s.endsAt)}',
                style: AppText.small(context, color: c.inkMuted)),
        ],
      ),
      options: [
        for (final (slots, days) in options)
          AdminChoice((slots, days), 'Dar $slots ${slots == 1 ? 'sede' : 'sedes'}', detail: length(days)),
      ],
    );
    if (choice == null || !mounted) return;
    try {
      final allowed = await ProAdminService.instance.grantBranchSlots(d.id, choice.$1, choice.$2);
      if (!mounted) return;
      AppToast.showSuccess(context, '${d.name} puede tener $allowed ${allowed == 1 ? 'sede extra' : 'sedes extra'}');
      _load();
    } catch (e) {
      if (mounted) AppToast.showError(context, 'No se pudo: $e');
    }
  }

  Future<void> _setTest(AdminBusinessDetail d) async {
    final mark = !d.test;
    if (mark) {
      final ok = await AppDialog.confirm(
        context: context,
        icon: Icons.science_outlined,
        title: '¿Es un negocio de prueba?',
        message: '${d.name} sale de la plata, las suscripciones y los números del panel. '
            'En la app no cambia nada y lo puedes desmarcar.',
        confirmText: 'Sí, marcarlo',
      );
      if (ok != true || !mounted) return;
    }
    setState(() => _marking = true);
    try {
      await ProAdminService.instance.setTestBusiness(d.id, mark);
      if (mounted) AppToast.showSuccess(context, mark ? '${d.name} ya no suma en el panel' : '${d.name} vuelve a sumar en el panel');
      await _load();
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e');
    } finally {
      if (mounted) setState(() => _marking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _detail;
    if (_error != null) {
      return AdminLoadState(loading: false, error: _error, empty: false, emptyText: '', onRetry: _load);
    }
    if (d == null) return const SizedBox(height: 160, child: Center(child: CircularProgressIndicator()));
    final c = context.colors;
    // Solo el dueño del panel da Pro, da cupos y marca de prueba (la nube también lo exige)
    final owner = ProAdminService.instance.isOwner;
    final last = d.lastPayment;
    final url = d.storeUrl;
    final live = d.storeEnabled && d.pro;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: AppSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(d.name, style: AppText.heading(context)),
            if (d.test) const AdminBadge('De prueba'),
          ],
        ),
        Text(
          [
            if (d.country != null) countryByCode(d.country).name,
            if (d.createdAt != null) 'creado el ${adminDay(d.createdAt)}',
          ].join(' · '),
          style: AppText.small(context, color: c.inkMuted),
        ),
        const SizedBox(height: AppSpace.md),
        _block('Plan', trailing: AdminBadge(d.planLabel, tone: d.pro ? AdminTone.good : AdminTone.neutral), children: [
          if (d.pro) _fact('Vence', d.proUntil == null ? 'Sin vencimiento' : adminDay(d.proUntil)),
          _fact('Último pago', last == null ? 'Ninguno' : '${adminMoney(last.amount)} · ${adminDay(last.paidOn ?? last.createdAt)}'),
          _actions([
            if (owner) FilledButton(onPressed: () => _givePro(d), child: const Text('Dar Pro')),
            if (d.payments.isNotEmpty)
              OutlinedButton(
                onPressed: () => setState(() => _showPayments = !_showPayments),
                child: Text(_showPayments ? 'Ocultar sus pagos' : 'Ver sus pagos'),
              ),
          ]),
          if (_showPayments) ...[
            const SizedBox(height: AppSpace.sm),
            for (final p in d.payments)
              Builder(builder: (context) {
                final at = p.paidOn ?? p.createdAt;
                final state = adminPaymentState(p.status, p.createdAt);
                return AdminTimelineRow(
                  tone: state.tone,
                  text: '${adminMoney(p.amount)} · ${p.planLabel} · ${p.manual ? 'por fuera' : 'Wompi'} · ${state.label.toLowerCase()}',
                  trailing: adminDay(at),
                );
              }),
          ],
        ]),
        _block('Sedes', children: [
          _fact('Abiertas', '${d.branches.open} de ${d.branches.allowance} extra'),
          if (owner) _actions([OutlinedButton(onPressed: () => _giveSlots(d), child: const Text('Cupos de sede'))]),
        ]),
        _block(
          'Tienda en línea',
          trailing: AdminBadge(d.storeLabel, tone: live ? AdminTone.good : (d.storeEnabled ? AdminTone.warn : AdminTone.neutral)),
          children: [
            if (url != null) ...[
              _fact('Productos con stock', '${d.storeProducts}'),
              if (d.storeUpdatedAt != null) _fact('Actualizada', adminDay(d.storeUpdatedAt)),
              _actions([
                OutlinedButton.icon(
                  onPressed: () => launchUrl(Uri.parse(url), webOnlyWindowName: '_blank'),
                  icon: const Icon(Icons.open_in_new_outlined, size: 18),
                  label: const Text('Abrir'),
                ),
                OutlinedButton.icon(
                  onPressed: () => adminCopy(context, url, 'Enlace'),
                  icon: const Icon(Icons.copy_outlined, size: 18),
                  label: const Text('Enlace'),
                ),
              ]),
            ],
          ],
        ),
        if (d.ownerEmail != null)
          AdminCard(
            padding: EdgeInsets.zero,
            child: ListTile(
              onTap: () => AdminUserDetailDialog.show(context, d.ownerEmail!),
              leading: AdminAvatar(adminInitials(d.ownerName, d.ownerEmail!), size: 36),
              title: Text((d.ownerName ?? '').trim().isEmpty ? d.ownerEmail! : d.ownerName!, overflow: TextOverflow.ellipsis),
              subtitle: const Text('Dueño · ver su ficha'),
              trailing: Icon(Icons.chevron_right_outlined, color: c.inkFaint),
            ),
          ),
        if (owner)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _marking ? null : () => _setTest(d),
              icon: const Icon(Icons.science_outlined, size: 18),
              label: Text(d.test ? 'Quitar «De prueba»' : 'Marcar «De prueba»'),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: AppSpace.sm),
          child: Text(
            'Por privacidad, aquí no se ven productos, ventas, clientes ni ganancias.',
            style: AppText.caption(context, color: c.inkFaint),
          ),
        ),
      ],
    );
  }

  Widget _block(String title, {Widget? trailing, required List<Widget> children}) => AdminCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Expanded(child: Text(title, style: AppText.body(context, weight: FontWeight.w700))),
              if (trailing != null) trailing,
            ]),
            ...children,
          ],
        ),
      );

  Widget _fact(String label, String value) => Padding(
        padding: const EdgeInsets.only(top: AppSpace.xs),
        child: Row(children: [
          Text(label, style: AppText.small(context, color: context.colors.inkMuted)),
          const SizedBox(width: AppSpace.md),
          Expanded(child: Text(value, textAlign: TextAlign.right, style: AppText.small(context, color: context.colors.ink))),
        ]),
      );

  Widget _actions(List<Widget> buttons) => buttons.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: AppSpace.md),
          child: Wrap(spacing: AppSpace.sm, runSpacing: AppSpace.sm, children: buttons),
        );
}
