import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/qty_stepper.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/business_clock.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/money_input.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/models/business.dart';
import '../../../pro/data/pro_service.dart';
import '../../../services/data/commissions_repository.dart';
import '../../../services/data/services_repository.dart';
import '../../../services/models/service_models.dart';
import '../../data/cash_register_repository.dart';
import '../../models/cash_session.dart';

/// Lo escrito en un campo de plata; null si está vacío
double? cashAmountOf(String text) {
  final clean = text.replaceAll(RegExp(r'[^0-9]'), '');
  return clean.isEmpty ? null : MoneyInput.parse(clean);
}

/// Resultado de contar la caja: justa, faltan o sobran (con su tono)
({String text, AppTone tone}) cashResult(double diff) {
  if (diff.abs() < 1) return (text: 'La caja está justa', tone: AppTone.success);
  if (diff < 0) return (text: 'Faltan ${CurrencyFormatter.format(-diff)}', tone: AppTone.danger);
  return (text: 'Sobran ${CurrencyFormatter.format(diff)}', tone: AppTone.warning);
}

/// Diferencia del conteo contra lo esperado; null mientras no hay resultado que
/// mostrar: arqueo ciego, nada escrito o, contando por billetes, todavía en $0
/// (antes salía «Faltan» apenas se activaba el conteo)
double? countDiff({required double? counted, required double expected, required bool byDenomination, required bool blind}) {
  if (blind || counted == null) return null;
  if (byDenomination && counted <= 0) return null;
  return counted - expected;
}

/// Lo que entró y salió en efectivo en el turno, desde la base
List<(String, double)> cashRows(CashSummary s) => [
      ('Base inicial', s.openingAmount),
      ('Ventas en efectivo (${s.cashSalesCount})', s.cashSales + s.cashReturns),
      if (s.cashReturns != 0) ('Devoluciones en efectivo', -s.cashReturns),
      if (s.cashPayments != 0) ('Abonos de fiados en efectivo', s.cashPayments),
      if (s.tipsIn != 0) ('Propinas en efectivo', s.tipsIn),
      if (s.tipsOut != 0) ('Propinas entregadas', -s.tipsOut),
      if (s.entries != 0) ('Entradas', s.entries),
      if (s.exits != 0) ('Salidas', -s.exits),
      if (s.cashPurchases != 0) ('Mercancía de contado', -s.cashPurchases),
    ];

/// Un renglón «Salidas … −$ 20.000»
class CashRow extends StatelessWidget {
  final String label;
  final double amount;
  final bool bold;

  const CashRow(this.label, this.amount, {super.key, this.bold = false});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label, style: AppText.body(context, weight: bold ? FontWeight.w700 : FontWeight.w400))),
          Text(CurrencyFormatter.format(amount),
              style: AppText.amount(context,
                  size: AppText.sizeBody, weight: bold ? FontWeight.w700 : FontWeight.w600, color: amount < 0 ? c.danger : c.ink)),
        ],
      ),
    );
  }
}

/// Lo de Servicios que va en el cierre de caja
abstract final class ShiftServices {
  /// El negocio usa Servicios: tiene Pro Servicios y el módulo encendido. Con solo el
  /// plan, el tiquete decía «Servicios: 0 trabajos entregados» (0.18.18, el dueño)
  static bool usedBy(Business? business) =>
      ProService.instance.status.value.services && (business?.servicesEnabled ?? false);

  /// Con Pro Servicios: lo atendido en el turno y lo que hizo cada persona
  static Future<(List<String>, Map<String, dynamic>)> of(Business? business, CashSession session) async {
    if (!usedBy(business)) return (const <String>[], const <String, dynamic>{});
    final until = appNow();
    // Solo lo de la sede de esta caja (Servicios por sede, 0.18.13)
    final orders = (await ServicesRepository.instance.searchHistory(session.businessId, '', limit: 500))
        .where((o) =>
            o.branchId == session.branchId &&
            o.status == WorkOrder.delivered &&
            !o.updatedAt.isBefore(session.openedAt) &&
            !o.updatedAt.isAfter(until))
        .toList();
    final earned = await CommissionsRepository.instance.earnedBetween(
        session.businessId, session.openedAt, until.add(const Duration(seconds: 1)),
        branch: (id: session.branchId));
    final staff = {
      for (final s in await ServicesRepository.instance.getStaff(session.businessId, includeInactive: true, where: StaffWhere.all))
        s.id: s.name
    };
    final extra = <String, dynamic>{
      'services_delivered': orders.length,
      'services_by_staff': {for (final e in earned) e.staffId: {'services': e.services, 'commissions': e.commissions, 'tips': e.tips}},
    };
    return (lines(extra, staff), extra);
  }

  /// «Te falta pagarle $43.000 de este turno a Mateo y Luis» (0.18.35): solo avisa antes
  /// de cerrar, no se guarda. Null si no falta nada o si no ve las comisiones de todos
  static Future<String?> unpaid(CashSession session) async {
    if (!Permissions.mine(Perm.allCommissions)) return null;
    final repo = CommissionsRepository.instance;
    final staff = {
      for (final s in await ServicesRepository.instance.getStaff(session.businessId, includeInactive: true, where: StaffWhere.all)) s.id: s
    };
    var total = 0.0;
    final names = <String>[];
    for (final e in await repo.pending(session.businessId, from: session.openedAt)) {
      final due = CommissionsRepository.balanceFor(staff[e.staffId], e.only((c) => c.branchId == session.branchId)).balance;
      if (due < 0.5) continue;
      total += due;
      names.add(staff[e.staffId]?.name ?? 'un empleado');
    }
    if (names.isEmpty) return null;
    final who = switch (names.length) {
      1 => names.first,
      2 || 3 => '${names.sublist(0, names.length - 1).join(', ')} y ${names.last}',
      final n => '$n empleados',
    };
    return 'Te falta ${names.length == 1 ? 'pagarle' : 'pagarles'} ${CurrencyFormatter.format(total)} de este turno a $who. '
        'Si lo pagas de esta caja, hazlo antes de cerrar, en Servicios › Comisiones.';
  }

  /// Las líneas de servicios del tiquete, con lo que se guarda en el resumen del cierre
  static List<String> lines(Map<String, dynamic> extra, Map<String, String> staff) {
    final delivered = (extra['services_delivered'] as num?)?.toInt();
    if (delivered == null) return const [];
    final byStaff = extra['services_by_staff'];
    num n(Object? v) => v is num ? v : 0;
    return [
      'Servicios: $delivered ${delivered == 1 ? 'trabajo entregado' : 'trabajos entregados'}',
      if (byStaff is Map)
        for (final e in byStaff.entries)
          if (e.value is Map)
            () {
              final v = e.value as Map;
              final services = n(v['services']).toInt();
              final tips = n(v['tips']).toDouble();
              return '${staff[e.key] ?? 'Persona'}: $services ${services == 1 ? 'servicio' : 'servicios'} · '
                  'comisión ${CurrencyFormatter.format(n(v['commissions']).toDouble())}'
                  '${tips != 0 ? ' · propinas ${CurrencyFormatter.format(tips)}' : ''}';
            }(),
    ];
  }
}

/// Cierre: efectivo contado (a mano o por billetes y monedas), el resultado en
/// grande mientras se cuenta y nota obligatoria si no cuadra
class CloseCashForm extends StatefulWidget {
  final CashSession session;
  final CashSummary summary;
  final List<String> servicesLines;
  final Map<String, dynamic> servicesExtra;

  /// Arqueo ciego: sin lo esperado ni el resultado
  final bool blind;

  /// El resumen del turno, arriba del conteo
  final List<Widget> header;

  /// «Cerrar caja»; al cobrar con la caja de ayer, «Cerrar y abrir la de hoy» (0.18.28)
  final String actionLabel;
  final ValueChanged<CashSession> onClosed;

  const CloseCashForm({
    super.key,
    required this.onClosed,
    this.actionLabel = 'Cerrar caja',
    this.header = const [],
    required this.session,
    required this.summary,
    required this.servicesLines,
    required this.servicesExtra,
    this.blind = false,
  });

  @override
  State<CloseCashForm> createState() => _CloseCashFormState();
}

class _CloseCashFormState extends State<CloseCashForm> {
  final _counted = TextEditingController();
  final _notes = TextEditingController();
  final Map<int, int> _units = {};
  bool _byDenomination = false;
  bool _saving = false;

  /// Lo que falta pagarles a los empleados, si el negocio usa Servicios
  String? _unpaid;

  @override
  void initState() {
    super.initState();
    if (widget.servicesLines.isEmpty) return;
    ShiftServices.unpaid(widget.session).then((v) {
      if (mounted && v != null) setState(() => _unpaid = v);
    }, onError: (Object e) => debugPrint('Pago a empleados al cerrar: $e'));
  }

  @override
  void dispose() {
    _counted.dispose();
    _notes.dispose();
    super.dispose();
  }

  double? get _total {
    if (_byDenomination) return _units.entries.fold<double>(0, (s, e) => s + e.key * e.value);
    return cashAmountOf(_counted.text);
  }

  Future<void> _save() async {
    final counted = _total;
    if (counted == null) {
      AppToast.showWarning(context, 'Escribe cuánto efectivo contaste.');
      return;
    }
    setState(() => _saving = true);
    try {
      final closed = await CashRegisterRepository.instance.closeSession(
        session: widget.session,
        countedAmount: counted,
        notes: _notes.text,
        blind: widget.blind,
        denominations: _byDenomination ? {for (final e in _units.entries) if (e.value > 0) e.key: e.value} : const {},
        extra: widget.servicesExtra,
      );
      if (mounted) widget.onClosed(closed);
    } on StateError catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        AppToast.showWarning(context, e.message);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        AppToast.showError(context, e.toString().replaceFirst('Exception: ', ''));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final expected = widget.summary.expected;
    final counted = _total;
    final diff = countDiff(counted: counted, expected: expected, byDenomination: _byDenomination, blind: widget.blind);
    final result = diff == null ? null : cashResult(diff);
    final t = result == null ? null : ToneColors.of(context, result.tone);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_unpaid case final text?)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.md),
            child: AppCard(child: Text(text, style: AppText.body(context, color: ToneColors.of(context, AppTone.warning).text))),
          ),
        for (final h in widget.header) ...[h, const SizedBox(height: AppSpace.md)],
        if (widget.header.isNotEmpty)
          const SectionLabel('CUENTA EL EFECTIVO', padding: EdgeInsets.fromLTRB(0, AppSpace.sm, 0, AppSpace.xs)),
        if (widget.blind)
          Text('Cuenta todo el efectivo de la caja y escribe cuánto hay.', style: AppText.body(context, color: c.inkMuted))
        else if (widget.header.isEmpty)
          Row(
            children: [
              Expanded(child: Text('Debería haber', style: AppText.body(context, color: c.inkMuted))),
              Text(CurrencyFormatter.format(expected), style: AppText.amount(context, size: AppText.sizeTitle)),
            ],
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _byDenomination,
          onChanged: (v) => setState(() => _byDenomination = v),
          title: Text('Contar por billetes y monedas', style: AppText.body(context)),
        ),
        if (_byDenomination)
          for (final d in kCopDenominations)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(child: Text(CurrencyFormatter.format(d), style: AppText.body(context))),
                  QtyStepper(
                    value: _units[d] ?? 0,
                    label: CurrencyFormatter.format(d),
                    onRemove: (_units[d] ?? 0) == 0 ? null : () => setState(() => _units[d] = (_units[d] ?? 0) - 1),
                    onAdd: () => setState(() => _units[d] = (_units[d] ?? 0) + 1),
                  ),
                ],
              ),
            )
        else
          TextField(
            controller: _counted,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: MoneyInput.formatters,
            onChanged: (_) => setState(() {}),
            style: AppText.heading(context),
            decoration: const InputDecoration(labelText: 'Efectivo contado', prefixText: '\$ '),
          ),
        const SizedBox(height: AppSpace.md),
        // El resultado: una franja baja a todo el ancho (0.16.3). Mientras se cuenta por
        // billetes y no hay resultado, se ve lo que llevas en gris
        AnimatedSwitcher(
          duration: AppMotion.of(context, AppMotion.quick),
          child: result == null
              ? (_byDenomination
                  ? SizedBox(
                      key: const ValueKey('counting'),
                      width: double.infinity,
                      child: Text('Llevas ${CurrencyFormatter.format(counted ?? 0)}',
                          style: AppText.body(context, color: c.inkMuted)),
                    )
                  : const SizedBox(key: ValueKey('none'), height: 0))
              : Container(
                  key: ValueKey(result.text),
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
                  decoration: BoxDecoration(color: t!.soft, borderRadius: BorderRadius.circular(AppRadius.control)),
                  child: Semantics(
                    liveRegion: true,
                    child: Row(
                      children: [
                        Expanded(child: Text(result.text, style: AppText.title(context, color: t.text))),
                        if (_byDenomination && counted != null)
                          Text('Contaste ${CurrencyFormatter.format(counted)}', style: AppText.small(context, color: t.text)),
                      ],
                    ),
                  ),
                ),
        ),
        const SizedBox(height: AppSpace.md),
        TextField(
          controller: _notes,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            labelText: diff != null && diff.abs() >= 1 ? 'Nota (obligatoria: explica la diferencia)' : 'Nota (opcional)',
          ),
        ),
        if (widget.servicesLines.isNotEmpty) ...[
          const SectionLabel('SERVICIOS DEL TURNO', padding: EdgeInsets.fromLTRB(0, AppSpace.lg, 0, AppSpace.xs)),
          for (final l in widget.servicesLines) Text(l, style: AppText.small(context)),
        ],
        const SizedBox(height: AppSpace.lg),
        SizedBox(
          height: 52,
          child: FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Cerrando…' : widget.actionLabel)),
        ),
      ],
    );
  }
}
