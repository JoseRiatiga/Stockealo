import 'dart:math' as math;

import '../../../../core/utils/business_clock.dart';
import '../../../../core/utils/clock_text.dart';
import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/models/business.dart';
import '../../../cash/data/cash_register_repository.dart';
import '../../../cash/models/cash_session.dart';
import '../../../cash/presentation/widgets/cash_move_auth.dart';
import '../../../cash/presentation/widgets/money_source_choice.dart';
import '../../data/commissions_repository.dart';
import '../../../business/data/branch_repository.dart';
import '../../data/services_repository.dart';
import '../../models/commission_models.dart';
import '../../models/service_models.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/status_pill.dart';
import '../../../sales/presentation/widgets/sale_document.dart';
import 'order_tag.dart';
import 'split_view.dart';

/// Periodo para ver lo pendiente
enum CommissionPeriod {
  all('Sin pagar'),
  today('Hoy'),
  week('Esta semana'),
  month('Este mes');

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

/// Servicios › Comisiones (0.18.31): a quién se le debe y quién está al día; al lado, de
/// dónde sale cada peso, pagar (queda como pagado), enviar el detalle y los pagos hechos.
class CommissionsView extends StatefulWidget {
  final Business business;

  /// La persona que se abre de una (desde Empleados)
  final String? initialStaffId;

  const CommissionsView({super.key, required this.business, this.initialStaffId});

  @override
  State<CommissionsView> createState() => _CommissionsViewState();
}

class _CommissionsViewState extends State<CommissionsView> {
  final _repo = CommissionsRepository.instance;

  /// Avisa al detalle del celular que los datos cambiaron
  final _changed = ValueNotifier<int>(0);

  /// Qué parte de lo pendiente se ve (y se paga) de la persona elegida
  CommissionPeriod _period = CommissionPeriod.all;
  late String? _selectedId = widget.initialStaffId;
  Map<String, StaffEarnings> _pending = const {};
  List<StaffPayout> _payouts = const [];
  Map<String, StaffMember> _staff = const {};

  /// Los trabajos de lo pendiente, para mostrar su placa
  Map<String, WorkOrder> _orders = const {};
  bool _loading = true;
  bool _paying = false;

  late final ServiceTemplate _t = ServiceTemplate.of(widget.business.serviceType);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _changed.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final services = ServicesRepository.instance;
    final pending = await _repo.pending(widget.business.id);
    final payouts = await _repo.payouts(widget.business.id, limit: 500);
    final staff = await services.getStaff(widget.business.id, includeInactive: true, where: StaffWhere.all);
    final orders = await services.ordersByIds({
      for (final e in pending)
        for (final i in e.items)
          if (i.workOrderId != null) i.workOrderId!,
    });
    if (!mounted) return;
    setState(() {
      _pending = {for (final e in pending) e.staffId: e};
      _payouts = payouts;
      _staff = {for (final s in staff) s.id: s};
      _orders = orders;
      _loading = false;
    });
    _changed.value++;
  }

  /// Lo pendiente de una persona en el periodo elegido
  StaffEarnings _earningsOf(String staffId) {
    final (from, to) = _period.range(appNow());
    return StaffEarnings(staffId, [
      for (final i in _pending[staffId]?.items ?? const <Commission>[])
        if ((from == null || !i.date.isBefore(from)) && (to == null || i.date.isBefore(to))) i,
    ]);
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

  Future<void> _pay(BuildContext context, StaffEarnings e) async {
    if (_paying) return;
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
    // Si usa caja, se pregunta si la plata salió de ahí (0.18.32)
    final usesCash = widget.business.cashRegisterEnabled;
    final cash = usesCash ? await CashRegisterRepository.instance.getOpenSession(widget.business.id) : null;
    if (!context.mounted) return;
    bool? fromCash;
    var tipGiven = false;
    double cashOut() => tipGiven ? math.max(0, bal.balance - e.tips) : bal.balance;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AppDialog(
        title: '¿Pagar ${CurrencyFormatter.format(bal.balance)} a $name?',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${_summary(e)}.\n'
              '${bal.rent > 0 ? '${CommissionsRepository.rentLabel(renter!, bal.periods)}: −${CurrencyFormatter.format(bal.rent)}. '
                  'Le pagas ${CurrencyFormatter.format(bal.balance)}.\n' : ''}\n'
              'Queda como pagado y ya no aparece pendiente.',
            ),
            if (cash != null)
              MoneySourceChoice(
                value: fromCash,
                onChanged: (v) => setLocal(() => fromCash = v),
                cashNote: 'Se registra una sola salida de la caja: ${CurrencyFormatter.format(cashOut())}.',
              )
            else if (usesCash)
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.md),
                child: Text('La caja está cerrada. Si le pagas en efectivo, ábrela primero para que cuadre.',
                    style: AppText.small(ctx)),
              ),
            // La propina que ya se le dio (y se anotó en Caja) no sale otra vez
            if (fromCash == true && e.tips > 0)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: tipGiven,
                onChanged: (v) => setLocal(() => tipGiven = v ?? false),
                title: Text('La propina de ${CurrencyFormatter.format(e.tips)} ya se la había dado', style: AppText.body(ctx)),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
            onPressed: cash != null && fromCash == null ? null : () => Navigator.pop(ctx, true),
            child: const Text('Marcar como pagado'),
          ),
        ],
        ),
      ),
    );
    if (ok != true || _paying || !context.mounted) return;
    _paying = true;
    try {
      // Antes de tocar nada: que alcance y que pueda sacarla
      final out = fromCash == true ? cashOut() : 0.0;
      String? authId;
      if (out > 0) {
        final problem = await CashRegisterRepository.instance.movementProblem(
            session: cash!, kind: CashMovement.exit, amount: out, reason: CashMovement.staffPayReason);
        if (!context.mounted) return;
        if (problem != null) return AppToast.showWarning(context, problem);
        final auth = await authorizeCashMove(context,
            businessId: widget.business.id,
            kind: CashMovement.exit,
            amount: out,
            action: 'Pagarle ${CurrencyFormatter.format(out)} a $name con plata de la caja');
        if (auth == null) return;
        authId = auth.isEmpty ? null : auth;
      }
      if (bal.rent > 0) e = await _repo.withChairRent(widget.business.id, e, renter!);
      await _repo.pay(widget.business.id, e,
          staffName: name, fromCash: out > 0 ? cash : null, cashAmount: out, authRequestId: authId);
      if (!mounted) return;
      await _load();
      if (!context.mounted) return;
      final staff = _staff[e.staffId];
      // La liquidación como tiquete (0.14.0): cada servicio con su comisión, las
      // propinas y el sello PAGADO. Se comparte como imagen o por WhatsApp.
      final now = appNow();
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
      if (mounted) AppToast.showWarning(this.context, err.message);
      if (mounted) await _load();
    } finally {
      _paying = false;
    }
  }

  void _setPeriod(CommissionPeriod p) {
    setState(() => _period = p);
    _changed.value++;
  }

  void _open(String staffId, bool wide) {
    setState(() {
      _selectedId = staffId;
      _period = CommissionPeriod.all;
    });
    if (wide) return;
    DetailPage.open(
      context,
      DetailPage(
        title: _name(staffId),
        refresh: _changed,
        children: (ctx) => _detail(ctx, staffId, page: true),
        footer: (ctx) => _payButton(ctx, staffId),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SplitView(
        onRefresh: _load,
        builder: (context, wide) {
          if (_loading) {
            return const [Padding(padding: EdgeInsets.all(AppSpace.xl), child: Center(child: CircularProgressIndicator()))];
          }
          // Con el alquiler de la silla ya descontado (0.18.21); quien debe no resta
          final balances = {for (final e in _pending.values) e.staffId: CommissionsRepository.balanceFor(_staff[e.staffId], e)};
          final total = balances.values.fold(0.0, (s, b) => s + math.max(0.0, b.balance));
          final due = balances.keys.toList()..sort((a, b) => balances[b]!.balance.compareTo(balances[a]!.balance));
          final upToDate = [for (final s in _staff.values) if (s.isActive && !balances.containsKey(s.id)) s.id];
          final everyone = [...due, ...upToDate];
          if (everyone.isEmpty) {
            return const [EmptyList('Aún no hay comisiones', detail: 'Cada servicio cobrado suma la comisión de quien lo hizo.')];
          }
          final selected = everyone.contains(_selectedId) ? _selectedId! : everyone.first;
          Widget row(String id) {
            final b = balances[id];
            final c = context.colors;
            final n = _pending[id]?.services ?? 0;
            final last = _payouts.where((p) => p.staffId == id).firstOrNull;
            return SplitRow(
              leading: PersonTag(name: _name(id)),
              title: _name(id),
              subtitle: b != null
                  ? '$n ${n == 1 ? 'servicio' : 'servicios'} sin pagar'
                  : (last == null ? 'Sin pagos todavía' : 'Último pago: ${dayText(last.paidAt, now: appNow())}'),
              trailing: b == null
                  ? null
                  : Text(b.owes ? 'Te debe ${CurrencyFormatter.format(-b.balance)}' : CurrencyFormatter.format(b.balance),
                      style: AppText.amount(context, color: b.owes ? c.warning : c.ink)),
              selected: wide && id == selected,
              onTap: () => _open(id, wide),
            );
          }

          return [
            SplitView.columns(
              wide: wide,
              list: ListCard(
                children: [
                  if (due.isNotEmpty) GroupTitle('Por pagar', CurrencyFormatter.format(total)),
                  for (final id in due) row(id),
                  if (upToDate.isNotEmpty) GroupTitle('Al día', '${upToDate.length}'),
                  for (final id in upToDate) row(id),
                ],
              ),
              detail: () => _detail(context, selected),
            ),
          ];
        },
      );

  /// «Pagar $32.000»; null si no hay nada que pagarle
  Widget? _payButton(BuildContext context, String staffId) {
    final e = _earningsOf(staffId);
    final balance = CommissionsRepository.balanceFor(_staff[staffId], e).balance;
    if (e.items.isEmpty || balance <= 0) return null;
    return FilledButton(onPressed: () => _pay(context, e), child: Text('Pagar ${CurrencyFormatter.format(balance)}'));
  }

  static String _pct(double v) => v.toStringAsFixed(v % 1 == 0 ? 0 : 1);

  List<Widget> _detail(BuildContext context, String staffId, {bool page = false}) {
    final c = context.colors;
    final staff = _staff[staffId];
    final e = _earningsOf(staffId);
    final b = CommissionsRepository.balanceFor(staff, e);
    final first = _name(staffId).split(' ').first;
    final payouts = _payouts.where((p) => p.staffId == staffId).take(12).toList();
    final pay = page ? null : _payButton(context, staffId);
    final dates = [...e.items]..sort((a, b) => b.date.compareTo(a.date));

    Widget line(Widget? leading, String title, String detail, double amount) => Column(
          children: [
            Divider(height: 1, color: c.line),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
              child: Row(
                children: [
                  if (leading != null) ...[leading, const SizedBox(width: AppSpace.md)],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: AppText.body(context, weight: FontWeight.w600)),
                        Text(detail, style: AppText.small(context)),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpace.sm),
                  Text(CurrencyFormatter.format(amount), style: AppText.amount(context, color: amount < 0 ? c.danger : c.ink)),
                ],
              ),
            ),
          ],
        );

    return [
      AppCard(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(b.owes ? '$first te debe' : 'Le debes a $first', style: AppText.body(context, color: c.inkMuted)),
            Text(CurrencyFormatter.format(b.balance.abs()), style: AppText.display(context, color: b.owes ? c.warning : c.ink)),
            if (e.items.isNotEmpty) Text(_summary(e), style: AppText.small(context)),
            // Alquiler de la silla (0.18.21): se ve antes de pagar
            if (b.rent > 0)
              Text('${CommissionsRepository.rentLabel(staff!, b.periods)} −${CurrencyFormatter.format(b.rent)}', style: AppText.small(context)),
            if (e.items.isNotEmpty) ...[
              const SizedBox(height: AppSpace.md),
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.sm,
                children: [
                  if (pay != null) pay,
                  if (staff != null)
                    OutlinedButton.icon(
                      onPressed: () => CommissionsRepository.sendDetail(staff: staff, business: widget.business, earnings: e),
                      icon: const Icon(Icons.chat_outlined, size: 18),
                      label: const Text('Enviar detalle'),
                    ),
                ],
              ),
            ],
            const SizedBox(height: AppSpace.lg),
            ChoicePills<CommissionPeriod>(
              options: {for (final p in CommissionPeriod.values) p: p.label},
              value: _period,
              onChanged: _setPeriod,
            ),
            const SizedBox(height: AppSpace.lg),
            if (dates.isEmpty)
              Text(_period == CommissionPeriod.all ? 'Está al día.' : 'No hay nada sin pagar en esos días.',
                  style: AppText.body(context, color: c.inkMuted)),
            for (final i in dates)
              line(
                (_orders[i.workOrderId]?.plate ?? '').isEmpty ? null : OrderTag(order: _orders[i.workOrderId]!, template: _t),
                i.label,
                [
                  whenText(i.date, now: appNow()),
                  if (i.kind == Commission.kindService) '${_pct(i.pct)} % de ${CurrencyFormatter.format(i.base)}',
                ].join(' · '),
                i.amount,
              ),
          ],
        ),
      ),
      if (payouts.isNotEmpty) ...[
        const SizedBox(height: AppSpace.md),
        AppCard(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.xl, vertical: AppSpace.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Pagos hechos', style: AppText.title(context)),
              for (final p in payouts)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpace.md),
                  child: Row(
                    children: [
                      Expanded(child: Text(dayText(p.paidAt, now: appNow()), style: AppText.body(context))),
                      Text(CurrencyFormatter.format(p.total), style: AppText.amount(context)),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    ];
  }
}
