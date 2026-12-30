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
import '../../../cash/presentation/widgets/close_cash.dart' show CashRow;
import '../../data/commissions_repository.dart';
import '../../../business/data/branch_repository.dart';
import '../../data/services_repository.dart';
import '../../models/commission_models.dart';
import '../../models/service_models.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/choice_box.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../sales/models/payment_method.dart';
import '../../../../core/design/status_pill.dart';
import '../../../sales/presentation/widgets/sale_document.dart';
import 'order_tag.dart';
import 'split_view.dart';

/// Qué días se ven y se pagan, para todos a la vez (0.18.35: antes, dentro de cada persona)
enum CommissionPeriod {
  today('Hoy', 'hoy', 'de días anteriores'),
  week('Esta semana', 'esta semana', 'de semanas anteriores'),
  month('Este mes', 'este mes', 'de meses anteriores'),
  all('Todo lo pendiente', '', '');

  final String label;

  /// «Ganaron hoy»
  final String when;

  /// «Aparte hay $64.000 de días anteriores»
  final String before;
  const CommissionPeriod(this.label, this.when, this.before);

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

/// Lo que se le va a pagar a una persona, con el alquiler de la silla ya descontado
typedef _Due = ({StaffEarnings earnings, double balance, double rent, int periods});

/// Servicios › Comisiones (0.18.31): a quién se le debe y quién está al día; al lado, de
/// dónde sale cada peso, pagar (queda como pagado), enviar el detalle y los pagos hechos.
/// Desde la 0.18.35: cuánto ganaron todos hoy, cuánto falta, y pagarles a todos de una vez.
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

  /// Qué días se ven y se pagan. Desde Empleados se llega a lo pendiente de esa persona
  late CommissionPeriod _period = widget.initialStaffId == null ? CommissionPeriod.today : CommissionPeriod.all;
  late String? _selectedId = widget.initialStaffId;
  Map<String, StaffEarnings> _pending = const {};
  List<StaffPayout> _payouts = const [];
  Map<String, StaffMember> _staff = const {};

  /// Cómo va cada uno en el periodo elegido (en «Todo lo pendiente», cómo va hoy)
  Map<String, StaffDay> _days = const {};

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
    final byId = {for (final s in staff) s.id: s};
    final days = await _daysOf(_period, byId, pending);
    if (!mounted) return;
    setState(() {
      _days = days;
      _pending = {for (final e in pending) e.staffId: e};
      _payouts = payouts;
      _staff = byId;
      _orders = orders;
      _loading = false;
    });
    _changed.value++;
  }

  Future<Map<String, StaffDay>> _daysOf(CommissionPeriod p, Map<String, StaffMember> staff, List<StaffEarnings> pending) {
    final (from, to) = (p == CommissionPeriod.all ? CommissionPeriod.today : p).range(appNow());
    return _repo.summaryBetween(widget.business.id, from!, to!, staff: staff, pending: pending);
  }

  /// Lo pendiente de una persona en el periodo elegido
  StaffEarnings _earningsOf(String staffId) {
    final (from, to) = _period.range(appNow());
    return (_pending[staffId] ?? StaffEarnings(staffId, const []))
        .only((i) => (from == null || !i.date.isBefore(from)) && (to == null || i.date.isBefore(to)));
  }

  _Due _dueOf(String staffId) {
    final e = _earningsOf(staffId);
    final b = CommissionsRepository.balanceFor(_staff[staffId], e);
    return (earnings: e, balance: b.balance, rent: b.rent, periods: b.periods);
  }

  /// Lo que se le debe de antes del periodo elegido
  double _before(String staffId) {
    final all = _pending[staffId];
    if (all == null || _period == CommissionPeriod.all) return 0;
    return math.max(0, CommissionsRepository.balanceFor(_staff[staffId], all).balance - math.max(0, _dueOf(staffId).balance));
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

  /// Paga a una persona o a varias: una sola pregunta (con qué) y cada una con su pago
  Future<void> _pay(BuildContext context, List<_Due> people) async {
    if (_paying) return;
    // Servicios por sede (0.18.13): con «Todas las sedes» se mira; se paga en cada sede
    if (BranchRepository.instance.viewAll.value) {
      AppToast.showWarning(context, 'Para pagar, elige la sede donde se ganó. «Todas las sedes» es solo para mirar.');
      return;
    }
    people = [for (final p in people) if (p.earnings.items.isNotEmpty && p.balance > 0) p];
    if (people.isEmpty) return;
    final one = people.length == 1 ? people.single : null;
    final name = one == null ? '' : _name(one.earnings.staffId);
    final who = one == null ? 'a ${people.length} empleados' : 'a $name';
    // Si usa caja, se pregunta con qué se paga y se descuenta de ahí (0.18.32, 0.18.35)
    final repo = CashRegisterRepository.instance;
    final usesCash = widget.business.cashRegisterEnabled;
    final cash = usesCash ? await repo.getOpenSession(widget.business.id) : null;
    final inCash = cash == null ? null : await repo.summarize(cash);
    if (!context.mounted) return;
    // Quien cuenta a ciegas no ve cuánto hay (arqueo ciego)
    final seesCash = Permissions.mine(Perm.cashExpected);
    var method = PaymentMethod.cash;
    var tipGiven = false;
    const money = CurrencyFormatter.format;
    final total = people.fold(0.0, (s, p) => s + p.balance);
    final tips = people.fold(0.0, (s, p) => s + math.max(0.0, p.earnings.tips));
    double outOf(_Due p) => tipGiven ? math.max(0, p.balance - math.max(0, p.earnings.tips)) : p.balance;
    double out() => people.fold(0.0, (s, p) => s + outOf(p));
    double has(String m) => m == PaymentMethod.cash ? inCash!.expected : inCash!.inMethod(m);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final c = ctx.colors;
          final short = cash != null && out() > has(method) + 0.5;
          final blocked = short && method == PaymentMethod.cash;
          String detail(String m) => [
                if (m == PaymentMethod.transfer) PaymentMethod.banksHint,
                if (seesCash)
                  '${m == PaymentMethod.cash ? 'Hay' : 'Entraron'} ${money(math.max(0.0, has(m)))}'
                      '${out() <= has(m) + 0.5 ? ', quedan ${money(has(m) - out())}' : ''}',
              ].join('\n');
          return AppDialog(
            title: '¿Pagar ${money(total)} $who?',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (one == null)
                  for (final p in people) CashRow(_name(p.earnings.staffId), p.balance)
                else
                  Text([
                    '${_summary(one.earnings)}.',
                    if (one.rent > 0)
                      '${CommissionsRepository.rentLabel(_staff[one.earnings.staffId]!, one.periods)}: −${money(one.rent)}. '
                          'Le pagas ${money(one.balance)}.',
                  ].join('\n')),
                if (cash != null) ...[
                  const SizedBox(height: AppSpace.md),
                  Text(one == null ? '¿Con qué les pagas?' : '¿Con qué le pagas?', style: AppText.body(ctx, weight: FontWeight.w600)),
                  const SizedBox(height: AppSpace.sm),
                  ChoiceBoxes<String>(
                    neutral: true,
                    columns: 1,
                    options: [
                      for (final m in const [PaymentMethod.cash, PaymentMethod.nequi, PaymentMethod.transfer])
                        (value: m, label: PaymentMethod.label(m), detail: detail(m).isEmpty ? null : detail(m)),
                    ],
                    value: method,
                    onChanged: (v) => setLocal(() => method = v),
                  ),
                  if (short && (blocked || seesCash))
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpace.md),
                      child: Text(
                        !blocked
                            ? 'Es más de lo que entró por ahí en este turno. Puedes pagar si tienes saldo de antes.'
                            : '${seesCash ? 'Faltan ${money(out() - has(method))} en efectivo.' : 'El efectivo de la caja no alcanza.'} '
                                '${one == null ? 'Págales por otro medio, o uno por uno.' : 'Págale por otro medio.'}',
                        style: AppText.small(ctx, weight: blocked ? FontWeight.w600 : FontWeight.w400, color: blocked ? c.danger : c.inkMuted),
                      ),
                    ),
                ] else if (usesCash)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpace.md),
                    child: Text('La caja está cerrada. Si le pagas en efectivo, ábrela primero para que cuadre.', style: AppText.small(ctx)),
                  ),
                // La propina que ya se le dio (y se anotó en Caja) no sale otra vez
                if (cash != null && tips > 0)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: tipGiven,
                    onChanged: (v) => setLocal(() => tipGiven = v ?? false),
                    title: Text(
                        one == null ? 'Las propinas (${money(tips)}) ya se las había dado' : 'La propina de ${money(tips)} ya se la había dado',
                        style: AppText.body(ctx)),
                  ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
              FilledButton(onPressed: blocked ? null : () => Navigator.pop(ctx, true), child: const Text('Pagar')),
            ],
          );
        },
      ),
    );
    if (ok != true || _paying || !context.mounted) return;
    _paying = true;
    try {
      final fromCash = cash != null && method == PaymentMethod.cash;
      // Antes de tocar nada: que alcance para todos y que pueda sacarla
      if (fromCash && out() > 0) {
        final problem = await repo.movementProblem(
            session: cash, kind: CashMovement.exit, amount: out(), reason: CashMovement.staffPayReason);
        if (!context.mounted) return;
        if (problem != null) return AppToast.showWarning(context, problem);
      }
      final payments = <StaffPayment>[];
      for (final p in people) {
        final id = p.earnings.staffId;
        final amount = cash == null ? null : outOf(p);
        String? auth;
        // Cada salida de caja pide su permiso: la nube revisa una por una
        if (fromCash && amount! > 0) {
          auth = await authorizeCashMove(context,
              businessId: widget.business.id,
              kind: CashMovement.exit,
              amount: amount,
              action: 'Pagarle ${money(amount)} a ${_name(id)} con plata de la caja');
          if (auth == null || !context.mounted) return;
        }
        final e = p.rent > 0 ? await _repo.withChairRent(widget.business.id, p.earnings, _staff[id]!) : p.earnings;
        payments.add((earnings: e, staffName: _name(id), amount: amount, authRequestId: (auth ?? '').isEmpty ? null : auth));
        if (!context.mounted) return;
      }
      await _repo.payAll(widget.business.id, payments, fromCash: fromCash ? cash : null, method: cash == null || fromCash ? null : method);
      if (!mounted) return;
      await _load();
      if (!context.mounted) return;
      if (one == null) {
        return AppToast.showSuccess(
            context, 'Pagaste ${money(total)} $who${cash == null ? '' : ' ${fromCash ? 'en efectivo' : method == PaymentMethod.nequi ? 'por Nequi' : 'por otro banco'}'}.');
      }
      final e = payments.single.earnings;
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

  Future<void> _setPeriod(CommissionPeriod p) async {
    setState(() => _period = p);
    final days = await _daysOf(p, _staff, _pending.values.toList());
    if (!mounted || _period != p) return;
    setState(() => _days = days);
    _changed.value++;
  }

  void _open(String staffId, bool wide) {
    setState(() => _selectedId = staffId);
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
          final dues = {for (final id in _pending.keys) if (_earningsOf(id).items.isNotEmpty) id: _dueOf(id)};
          final pay = [for (final d in dues.values) if (d.balance > 0) d];
          final total = pay.fold(0.0, (s, d) => s + d.balance);
          final due = dues.keys.toList()..sort((a, b) => dues[b]!.balance.compareTo(dues[a]!.balance));
          final upToDate = [
            for (final s in _staff.values)
              if (!dues.containsKey(s.id) && (s.isActive || _pending.containsKey(s.id) || _days.containsKey(s.id))) s.id,
          ];
          final everyone = [...due, ...upToDate];
          if (everyone.isEmpty) {
            return const [EmptyList('Aún no hay comisiones', detail: 'Cada servicio cobrado suma la comisión de quien lo hizo.')];
          }
          final selected = everyone.contains(_selectedId) ? _selectedId! : everyone.first;
          Widget row(String id) {
            final d = dues[id];
            final c = context.colors;
            final owes = (d?.balance ?? 0) < 0;
            return SplitRow(
              leading: PersonTag(name: _name(id)),
              title: _name(id),
              subtitle: _rowDetail(id, d),
              subtitleLines: 3,
              trailing: d == null
                  ? null
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(owes ? 'Te debe ${CurrencyFormatter.format(-d.balance)}' : CurrencyFormatter.format(d.balance),
                            style: AppText.amount(context, color: owes ? c.warning : c.ink)),
                        if (d.balance > 0)
                          OutlinedButton(
                            onPressed: () => _pay(context, [d]),
                            child: Text('Pagar', semanticsLabel: 'Pagar a ${_name(id)}'),
                          ),
                      ],
                    ),
              selected: wide && id == selected,
              onTap: () => _open(id, wide),
            );
          }

          return [
            ChoicePills<CommissionPeriod>(
              options: {for (final p in CommissionPeriod.values) p: p.label},
              value: _period,
              onChanged: _setPeriod,
            ),
            const SizedBox(height: AppSpace.md),
            _totals(context, pay, total),
            const SizedBox(height: AppSpace.md),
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

  /// «2 servicios · ganó $20.000 · pagado $12.000», y lo de antes aparte
  String _rowDetail(String id, _Due? d) {
    const money = CurrencyFormatter.format;
    if (_period == CommissionPeriod.all) {
      if (d != null) return '${d.earnings.services} ${d.earnings.services == 1 ? 'servicio' : 'servicios'} sin pagar';
      final last = _payouts.where((p) => p.staffId == id).firstOrNull;
      return last == null ? 'Sin pagos todavía' : 'Último pago: ${dayText(last.paidAt, now: appNow())}';
    }
    final day = _days[id];
    final before = _before(id);
    return [
      if (day == null)
        'Sin servicios cobrados ${_period.when}'
      else
        [
          '${day.services} ${day.services == 1 ? 'servicio' : 'servicios'}',
          '${_staff[id]?.rentsChair ?? false ? 'le toca' : 'ganó'} ${money(day.earned)}',
          if (day.paid.abs() >= 0.5) 'pagado ${money(day.paid)}',
        ].join(' · '),
      if (before >= 0.5) 'Aparte, ${money(before)} ${_period.before}',
    ].join('\n');
  }

  /// Lo que ganaron entre todos, lo ya pagado, lo que falta y «Pagar a todos» (0.18.35)
  Widget _totals(BuildContext context, List<_Due> pay, double total) {
    final c = context.colors;
    const money = CurrencyFormatter.format;
    final all = _period == CommissionPeriod.all;
    final when = all ? CommissionPeriod.today.when : _period.when;
    final before = _pending.keys.fold(0.0, (s, id) => s + _before(id));
    Widget figure(String label, double value, {bool big = false}) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: AppText.small(context)),
            Text(money(value), style: big ? AppText.display(context) : AppText.heading(context)),
          ],
        );
    final missing = figure(all ? 'Falta en total' : 'Falta pagarles $when', total, big: true);
    final earned = figure('Ganaron $when', _days.values.fold(0.0, (s, d) => s + d.earned));
    final paid = figure('Ya les pagaste', _days.values.fold(0.0, (s, d) => s + d.paid));
    return AppCard(
      padding: const EdgeInsets.all(AppSpace.xl),
      child: LayoutBuilder(
        builder: (context, box) {
          final roomy = box.maxWidth >= 560;
          final button = pay.length < 2
              ? null
              : FilledButton(onPressed: () => _pay(context, pay), child: Text('Pagar a todos ${money(total)}'));
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!roomy) ...[missing, const SizedBox(height: AppSpace.md)],
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (roomy) Expanded(child: missing),
                  Expanded(child: earned),
                  Expanded(child: paid),
                ],
              ),
              if (button != null) ...[
                const SizedBox(height: AppSpace.lg),
                roomy ? Align(alignment: Alignment.centerLeft, child: button) : button,
              ],
              const SizedBox(height: AppSpace.md),
              Text(
                before >= 0.5
                    ? 'Aparte hay ${money(before)} ${_period.before}. Míralo en «${CommissionPeriod.all.label}».'
                    : 'Suma los servicios ya cobrados, también los fiados.',
                style: AppText.small(context, color: c.inkMuted),
              ),
            ],
          );
        },
      ),
    );
  }

  /// «Pagar $32.000»; null si no hay nada que pagarle
  Widget? _payButton(BuildContext context, String staffId) {
    final d = _dueOf(staffId);
    if (d.earnings.items.isEmpty || d.balance <= 0) return null;
    return FilledButton(onPressed: () => _pay(context, [d]), child: Text('Pagar ${CurrencyFormatter.format(d.balance)}'));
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
            if (dates.isEmpty)
              Text(_period == CommissionPeriod.all ? 'Está al día.' : 'No hay nada sin pagar ${_period.when}.',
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
