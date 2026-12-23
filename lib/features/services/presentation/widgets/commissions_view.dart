import 'dart:math' as math;

import '../../../../core/utils/clock_text.dart';
import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/models/business.dart';
import '../../data/commissions_repository.dart';
import '../../../business/data/branch_repository.dart';
import '../../data/services_repository.dart';
import '../../models/commission_models.dart';
import '../../models/service_models.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/status_pill.dart';
import '../../../sales/presentation/widgets/sale_document.dart';

/// Periodo para ver lo pendiente
enum CommissionPeriod {
  today('Hoy'),
  week('Esta semana'),
  month('Este mes'),
  all('Todo lo pendiente');

  final String label;
  const CommissionPeriod(this.label);

  /// Desde y hasta (sin incluir) para el periodo; null = sin límite
  (DateTime?, DateTime?) range(DateTime now) {
    final day = DateTime(now.year, now.month, now.day);
    return switch (this) {
      today => (day, day.add(const Duration(days: 1))),
      week => (day.subtract(Duration(days: day.weekday - 1)), day.add(const Duration(days: 1))),
      month => (DateTime(now.year, now.month), day.add(const Duration(days: 1))),
      all => (null, null),
    };
  }
}

/// Servicios › Comisiones y liquidaciones: lo pendiente de cada persona, pagar
/// (queda como pagado) y enviar el detalle por WhatsApp. Debajo, los pagos hechos.
class CommissionsView extends StatefulWidget {
  final Business business;

  const CommissionsView({super.key, required this.business});

  @override
  State<CommissionsView> createState() => _CommissionsViewState();
}

class _CommissionsViewState extends State<CommissionsView> {
  final _repo = CommissionsRepository.instance;
  CommissionPeriod _period = CommissionPeriod.all;
  List<StaffEarnings> _pending = const [];
  List<StaffPayout> _payouts = const [];
  Map<String, StaffMember> _staff = const {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final (from, to) = _period.range(DateTime.now());
    final results = await Future.wait([
      _repo.pending(widget.business.id, from: from, to: to),
      _repo.payouts(widget.business.id, limit: 20),
      ServicesRepository.instance.getStaff(widget.business.id, includeInactive: true, where: StaffWhere.all),
    ]);
    if (!mounted) return;
    setState(() {
      _pending = (results[0] as List<StaffEarnings>)..sort((a, b) => b.total.compareTo(a.total));
      _payouts = results[1] as List<StaffPayout>;
      _staff = {for (final s in results[2] as List<StaffMember>) s.id: s};
      _loading = false;
    });
  }

  String _name(String id) => _staff[id]?.name ?? 'Persona eliminada';

  /// «2 servicios · comisiones $X · propinas $Y»; para quien alquila la silla, «Le toca
  /// $X» (0.18.21: no son comisiones, se queda con todo)
  String _summary(StaffEarnings e) {
    final renter = _staff[e.staffId]?.rentsChair ?? false;
    return '${e.services} ${e.services == 1 ? 'servicio' : 'servicios'} · '
        '${renter ? 'le toca ${CurrencyFormatter.format(e.total)}' : 'comisiones ${CurrencyFormatter.format(e.commissions)}'
            '${e.tips != 0 ? ' · propinas ${CurrencyFormatter.format(e.tips)}' : ''}'}';
  }

  Future<void> _pay(StaffEarnings e) async {
    // Servicios por sede (0.18.13): con «Todas las sedes» se mira; se paga en cada sede
    if (BranchRepository.instance.viewAll.value) {
      AppToast.showWarning(context, 'Para pagar, elige la sede donde se ganó. «Todas las sedes» es solo para mirar.');
      return;
    }
    final name = _name(e.staffId);
    // Alquiler de silla (0.14.0): se descuenta de lo que le toca, una sola vez, en la
    // sede donde trabaja ahora (0.18.13). Si vendió menos, no se le paga (0.18.21)
    final renter = _staff[e.staffId];
    final bal = CommissionsRepository.balanceFor(renter, e);
    if (bal.owes) {
      AppToast.showWarning(context, '$name te debe ${CurrencyFormatter.format(-bal.balance)} del alquiler. No hay nada que pagarle.');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
title: '¿Pagar ${CurrencyFormatter.format(bal.balance)} a $name?',
content: Text(
          '${_summary(e)}.\n'
          '${bal.rent > 0 ? '${CommissionsRepository.rentLabel(renter!, bal.periods)}: −${CurrencyFormatter.format(bal.rent)}. '
              'Le pagas ${CurrencyFormatter.format(bal.balance)}.\n' : ''}\n'
          'Queda como pagado y ya no aparece pendiente.',
        ),
actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Marcar como pagado')),
        ],
),
    );
    if (ok != true) return;
    try {
      if (bal.rent > 0) e = await _repo.withChairRent(widget.business.id, e, renter!);
      await _repo.pay(widget.business.id, e, staffName: name);
      if (!mounted) return;
      final staff = _staff[e.staffId];
      // La liquidación como tiquete (0.14.0): cada servicio con su comisión, las
      // propinas y el sello PAGADO. Se comparte como imagen o por WhatsApp.
      final now = DateTime.now();
      await TicketViewer.show(
        context,
        business: widget.business,
        businessName: widget.business.name,
        doc: SaleDocument(
          title: 'Liquidación',
          number: 'L-${now.year % 100}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}',
          date: now,
          lines: [
            for (final c in e.items)
              SaleDocumentLine(quantity: 1, name: c.isTip ? 'Propina' : c.label, unitPrice: c.amount, total: c.amount),
          ],
          total: e.total,
          totalLabel: 'Total pagado',
          customerName: name,
          customerLabel: 'Empleado',
          closing: _summary(e),
          stamp: TicketStamp('PAGADO', detail: dayText(now), tone: AppTone.success),
        ),
        headline: 'Pago registrado',
        headlineTone: AppTone.success,
        subline: '${CurrencyFormatter.format(e.total)} a $name',
        primary: staff == null || (staff.phone ?? '').trim().isEmpty
            ? null
            : (
                label: 'Enviar detalle por WhatsApp',
                icon: Icons.chat_outlined,
                onTap: () => CommissionsRepository.sendDetail(staff: staff, business: widget.business, earnings: e, paid: true),
              ),
      );
    } on StateError catch (err) {
      if (mounted) AppToast.showWarning(context, err.message);
    }
    await _load();
  }

  Future<void> _detail(StaffEarnings e) async {
    final staff = _staff[e.staffId];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) {
        final c = ctx.colors;
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.lg),
          children: [
            Text(_name(e.staffId), style: TextStyle(fontSize: AppText.sizeHeading, fontWeight: FontWeight.w700, color: c.ink)),
            Text('Pendiente: ${CurrencyFormatter.format(e.total)}', style: TextStyle(color: c.inkMuted)),
            const SizedBox(height: AppSpace.md),
            for (final item in e.items)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${dayText(item.date)} · ${item.label}'
                        '${item.kind == Commission.kindService ? ' (${item.pct.toStringAsFixed(item.pct % 1 == 0 ? 0 : 1)} % de ${CurrencyFormatter.format(item.base)})' : ''}',
                        style: TextStyle(fontSize: AppText.sizeSmall, color: c.ink),
                      ),
                    ),
                    Text(CurrencyFormatter.format(item.amount),
                        style: TextStyle(color: item.amount < 0 ? c.danger : c.ink, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            const SizedBox(height: AppSpace.lg),
            if (staff != null)
              OutlinedButton.icon(
                onPressed: () => CommissionsRepository.sendDetail(staff: staff, business: widget.business, earnings: e),
                icon: const Icon(Icons.chat_outlined, size: 18),
                label: const Text('Enviar detalle por WhatsApp'),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (_loading) return const Center(child: CircularProgressIndicator());
    // Con el alquiler de la silla ya descontado (0.18.21); quien debe no resta
    final balances = {for (final e in _pending) e.staffId: CommissionsRepository.balanceFor(_staff[e.staffId], e)};
    final total = _pending.fold(0.0, (s, e) => s + math.max(0.0, balances[e.staffId]!.balance));

    return RefreshIndicator(
      onRefresh: _load,
      child: ContentListView(
          padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.xs, AppSpace.lg, AppSpace.xxl),
          children: [
            Text('Cada servicio cobrado suma la comisión de quien lo hizo. Paga al final del día, la semana o el mes.',
                style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
            const SizedBox(height: AppSpace.md),
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
              children: [
                for (final p in CommissionPeriod.values)
                  ChoiceChip(
                    label: Text(p.label),
                    selected: _period == p,
                    onSelected: (_) {
                      setState(() => _period = p);
                      _load();
                    },
                  ),
              ],
            ),
            const SizedBox(height: AppSpace.md),
            if (_pending.isEmpty)
              AppCard(child: Text('No hay nada pendiente por pagar en este periodo.', style: TextStyle(color: c.inkMuted)))
            else ...[
              Text('Pendiente: ${CurrencyFormatter.format(total)}',
                  style: TextStyle(fontSize: AppText.sizeBodyLarge, fontWeight: FontWeight.w700, color: c.ink)),
              const SizedBox(height: AppSpace.sm),
              for (final e in _pending) ...[
                if (balances[e.staffId]! case final bal)
                AppCard(
                  onTap: () => _detail(e),
                  padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.sm, AppSpace.md),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(_name(e.staffId), style: TextStyle(fontWeight: FontWeight.w700, color: c.ink)),
                            Text(_summary(e), style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
                            // Alquiler de la silla (0.18.21): se ve antes de pagar
                            if (bal.rent > 0)
                              Text(
                                '${CommissionsRepository.rentLabel(_staff[e.staffId]!, bal.periods)} −${CurrencyFormatter.format(bal.rent)}',
                                style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted),
                              ),
                          ],
                        ),
                      ),
                      if (bal.owes)
                        Text('Te debe ${CurrencyFormatter.format(-bal.balance)}',
                            style: TextStyle(fontWeight: FontWeight.w700, color: c.warning))
                      else ...[
                        Text(CurrencyFormatter.format(bal.balance), style: TextStyle(fontWeight: FontWeight.w700, color: c.ink)),
                        const SizedBox(width: AppSpace.sm),
                        FilledButton(onPressed: bal.balance <= 0 ? null : () => _pay(e), child: const Text('Pagar')),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: AppSpace.sm),
              ],
            ],
            if (_payouts.isNotEmpty) ...[
              const SizedBox(height: AppSpace.lg),
              Text('Pagos hechos', style: TextStyle(fontSize: AppText.sizeBodyLarge, fontWeight: FontWeight.w700, color: c.ink)),
              const SizedBox(height: AppSpace.sm),
              for (final p in _payouts)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${dayText(p.paidAt)} · ${_name(p.staffId)}',
                          style: TextStyle(color: c.ink),
                        ),
                      ),
                      Text(CurrencyFormatter.format(p.total), style: TextStyle(color: c.ink, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
            ],
          ],
        ),
    );
  }
}
