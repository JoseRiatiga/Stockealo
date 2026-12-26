import 'package:flutter/material.dart';
import '../../../team/data/person_names.dart';
import '../../../../core/utils/clock_text.dart';
import '../../../../core/utils/money_input.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/models/business.dart';
import '../../data/cash_days.dart';
import '../../data/cash_register_repository.dart';
import '../../models/cash_session.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/permissions/permission_guard.dart';
import '../../../../core/utils/business_clock.dart';
import 'close_cash.dart';

/// Abrir la caja: la base con atajos ($ 50.000, $ 100.000, «Lo que quedó») y el
/// aviso si no coincide con lo que se contó al cerrar. Es LA forma de abrir la caja:
/// la usan la pantalla Caja (dentro) y Vender o el cobro de servicios (en una hoja).
class OpenCashForm extends StatefulWidget {
  final String businessId;
  final String userName;

  /// Botón de abrir: «Abrir caja» en Caja; «Abrir caja y empezar a vender» al vender
  final String actionLabel;
  final ValueChanged<CashSession> onOpened;

  const OpenCashForm({
    super.key,
    required this.businessId,
    required this.userName,
    required this.onOpened,
    this.actionLabel = 'Abrir caja',
  });

  @override
  State<OpenCashForm> createState() => _OpenCashFormState();
}

class _OpenCashFormState extends State<OpenCashForm> {
  final _repo = CashRegisterRepository.instance;
  final _base = TextEditingController();
  CashSession? _last;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _repo.getClosedSessions(widget.businessId, limit: 1).then((list) {
      if (!mounted || list.isEmpty) return;
      setState(() {
        _last = list.first;
        // Por defecto se empieza con lo que quedó contado al cerrar
        if (_base.text.isEmpty && (list.first.countedAmount ?? 0) > 0) _set(list.first.countedAmount!);
      });
    });
  }

  @override
  void dispose() {
    _base.dispose();
    super.dispose();
  }

  double get _amount => MoneyInput.parse(_base.text);

  void _set(double v) => _base.text = MoneyInput.text(v);

  Future<void> _open() async {
    if (!PermissionGuard.check(context, Perm.cashOwn)) return;
    setState(() => _saving = true);
    try {
      final s = await _repo.openSession(businessId: widget.businessId, openingAmount: _amount, openedBy: widget.userName);
      if (mounted) widget.onOpened(s);
    } catch (e) {
      if (mounted) AppToast.showError(context, e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final last = _last?.countedAmount;
    final diff = last == null ? 0.0 : _amount - last;
    final shortcuts = <(String, double)>[
      ('\$ 50.000', 50000),
      ('\$ 100.000', 100000),
      if (last != null && last > 0) ('Lo que quedó', last),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Efectivo inicial (base)', style: AppText.body(context, weight: FontWeight.w600)),
        const SizedBox(height: AppSpace.sm),
        TextField(
          controller: _base,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: MoneyInput.formatters,
          style: AppText.heading(context).copyWith(fontSize: AppText.sizePage - 2),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _saving ? null : _open(),
          decoration: InputDecoration(
            prefixText: '\$ ',
            hintText: '0',
            prefixStyle: AppText.heading(context, color: c.inkMuted),
          ),
        ),
        const SizedBox(height: AppSpace.md - 2),
        Row(
          children: [
            for (var i = 0; i < shortcuts.length; i++) ...[
              if (i > 0) const SizedBox(width: AppSpace.sm),
              Expanded(
                child: OutlinedButton(
                  onPressed: () => setState(() => _set(shortcuts[i].$2)),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: _amount == shortcuts[i].$2 ? c.accent : c.line, width: _amount == shortcuts[i].$2 ? 2 : 1),
                    padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
                  ),
                  child: Text(shortcuts[i].$1, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
          ],
        ),
        if (last != null && diff.abs() >= 1) ...[
          const SizedBox(height: AppSpace.md),
          Container(
            padding: const EdgeInsets.all(AppSpace.md - 2),
            decoration: BoxDecoration(color: c.paper, borderRadius: BorderRadius.circular(AppRadius.control)),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, size: 18, color: c.info),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    'Al cerrar, ${PersonNames.display(_last!.closedBy ?? _last!.openedBy)} contó ${CurrencyFormatter.format(last)}. '
                    'Si hoy empiezas con ${CurrencyFormatter.format(_amount)}, hay ${CurrencyFormatter.format(diff.abs())} '
                    'de diferencia.',
                    style: AppText.small(context, color: c.ink),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: AppSpace.lg),
        SizedBox(
          height: 52,
          child: FilledButton(
            onPressed: _saving ? null : _open,
            child: Text(_saving ? 'Abriendo…' : widget.actionLabel),
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        Text(
          'Abre: ${widget.userName.isEmpty ? 'tú' : widget.userName} · ${clockText(appNow())} · '
          'Queda en la actividad del equipo',
          textAlign: TextAlign.center,
          style: AppText.caption(context),
        ),
      ],
    );
  }
}

/// Caja obligatoria (decisión del dueño): si el negocio usa caja y está cerrada,
/// antes de vender aparece «Abre la caja para vender» con la base ahí mismo. Si quedó
/// abierta de antes, primero se cuenta y se cierra esa (0.18.28).
class CashGate {
  CashGate._();

  /// true si se puede vender (el negocio no usa caja, ya estaba abierta o se acaba de abrir).
  /// [pending] es la cuenta que se está cobrando, para decir que no se pierde.
  /// Con [pending], después de cerrar la de antes devuelve false: se vuelve a la cuenta y
  /// se cobra con otro toque.
  static Future<bool> ensureOpen(BuildContext context, {required Business business, required String userName, double? pending}) async {
    final gate = await cashGateNow(business.id, usesCash: business.cashRegisterEnabled);
    if (gate.state == CashGateState.ok) return true;
    if (!context.mounted) return false;
    if (gate.state == CashGateState.overdue) {
      return _closeOverdue(context, business: business, userName: userName, session: gate.open!, weekly: gate.closeDays > 1, pending: pending);
    }
    final opened = await AppSheet.show<bool>(
      context: context,
      title: 'Abre la caja para vender',
      subtitle: 'Tu negocio usa caja. Escribe con cuánto efectivo empiezas, para tener con qué dar vuelto.',
      builder: (ctx) => OpenCashForm(
        businessId: business.id,
        userName: userName,
        actionLabel: 'Abrir caja y empezar a vender',
        onOpened: (_) => Navigator.pop(ctx, true),
      ),
    );
    return opened == true;
  }

  /// La caja quedó abierta de antes (0.18.28): contarla, cerrarla y abrir la de hoy, sin
  /// salir de donde se estaba cobrando. Nunca se cierra sola: la app no sabe cuánta plata hay.
  static Future<bool> _closeOverdue(
    BuildContext context, {
    required Business business,
    required String userName,
    required CashSession session,
    required bool weekly,
    double? pending,
  }) async {
    if (!Permissions.mine(Perm.cashOwn)) {
      AppToast.showPermission(context, 'La caja quedó abierta de antes. Pídele a alguien que maneje la caja que la cierre para seguir.');
      return false;
    }
    final repo = CashRegisterRepository.instance;
    await PersonNames.load(business.id);
    final summary = await repo.summarize(session);
    final (servicesLines, servicesExtra) = await ShiftServices.of(business, session);
    if (!context.mounted) return false;

    final rule = cashCloseRule(session, userName,
        overdue: true, seesExpected: Permissions.mine(Perm.cashExpected), closesOthers: Permissions.mine(Perm.cashOthers));
    final mine = session.openedBy.trim().toLowerCase() == userName.trim().toLowerCase();
    final who = PersonNames.display(session.openedBy);
    final which = weekly ? 'de la semana' : overdueName(session.openedAt, appNow());
    final title = 'Cierra la caja $which para seguir';
    final subtitle = '${mine || who.isEmpty ? 'Se abrió' : 'La abrió $who'} ${overdueWhen(session.openedAt, appNow())} y no se cerró.';
    final kept = pending == null
        ? null
        : _GateNote(icon: Icons.shopping_cart_outlined, tone: AppTone.accent, text: 'Tu cuenta de ${CurrencyFormatter.format(pending)} queda guardada mientras cierras.');
    final detail = _GateDetail(summary: summary);

    Widget form(BuildContext ctx, {required List<Widget> header}) => CloseCashForm(
          session: session,
          summary: summary,
          servicesLines: servicesLines,
          servicesExtra: servicesExtra,
          blind: rule.blind,
          header: header,
          actionLabel: 'Cerrar y abrir la de hoy',
          onClosed: (closed) => Navigator.pop(ctx, closed),
        );

    final CashSession? closed;
    if (rule.blind) {
      // A ciegas no hay nada que mirar antes: se cuenta de una
      closed = await AppSidePanel.show<CashSession>(
        context: context,
        title: title,
        subtitle: subtitle,
        builder: (ctx) => form(ctx, header: [
          if (kept != null) kept,
          if (!mine) const _GateNote(icon: Icons.lock_outline, tone: AppTone.neutral, text: 'Escribe lo que contaste. Queda anotado que la cerraste tú.'),
        ]),
      );
    } else {
      final count = await AppSidePanel.show<bool>(
        context: context,
        title: title,
        subtitle: subtitle,
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (kept != null) ...[kept, const SizedBox(height: AppSpace.md)],
            detail,
            const SizedBox(height: AppSpace.lg),
            SizedBox(height: 52, child: FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Contar y cerrar'))),
            const SizedBox(height: AppSpace.xs),
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ahora no')),
          ],
        ),
      );
      if (count != true || !context.mounted) return false;
      closed = await AppSidePanel.show<CashSession>(
        context: context,
        title: 'Cerrar la caja $which',
        subtitle: 'Cuenta los billetes y monedas que hay ahora.',
        builder: (ctx) => form(ctx, header: [detail]),
      );
    }
    if (closed == null || !context.mounted) return false;
    final opened = await AppSidePanel.show<bool>(
      context: context,
      title: 'Abre la caja de hoy',
      subtitle: 'Ya cerraste la $which. ¿Con cuánto empiezas?',
      builder: (ctx) => OpenCashForm(
        businessId: business.id,
        userName: userName,
        actionLabel: pending == null ? 'Abrir y seguir' : 'Abrir y volver a la cuenta',
        onOpened: (_) => Navigator.pop(ctx, true),
      ),
    );
    if (opened != true) return false;
    // Desde Vender el botón dice «Abrir y volver a la cuenta»: no se cobra solo
    if (pending == null) return true;
    if (context.mounted) AppToast.showSuccess(context, 'Caja de hoy abierta. Ya puedes cobrar.');
    return false;
  }
}

/// «de ayer», «de anoche» (después de medianoche) o «del 21 dic»: la app no dice «ayer»
/// de una caja que lleva una semana abierta
String overdueName(DateTime opened, DateTime now) => switch (_calendarDays(opened, now)) {
      0 => 'de anoche',
      1 => 'de ayer',
      _ => 'del ${dayText(opened, now: now)}',
    };

/// «ayer a las 8:05 a. m.», «hoy a las 2:00 a. m.» o «el 21 dic a las 8:05 a. m.»
String overdueWhen(DateTime opened, DateTime now) {
  final day = switch (_calendarDays(opened, now)) { 0 => 'hoy', 1 => 'ayer', _ => 'el ${dayText(opened, now: now)}' };
  return '$day a ${atClockText(opened)}';
}

int _calendarDays(DateTime a, DateTime b) =>
    DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

class _GateNote extends StatelessWidget {
  final IconData icon;
  final AppTone tone;
  final String text;

  const _GateNote({required this.icon, required this.tone, required this.text});

  @override
  Widget build(BuildContext context) {
    final t = ToneColors.of(context, tone);
    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(color: t.soft, borderRadius: BorderRadius.circular(AppRadius.control)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: t.strong),
          const SizedBox(width: AppSpace.sm),
          Expanded(child: Text(text, style: AppText.body(context, color: context.colors.ink))),
        ],
      ),
    );
  }
}

class _GateDetail extends StatelessWidget {
  final CashSummary summary;

  const _GateDetail({required this.summary});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpace.lg),
      decoration: BoxDecoration(border: Border.all(color: c.line), borderRadius: BorderRadius.circular(AppRadius.card)),
      child: Column(
        children: [
          for (final (label, value) in cashRows(summary)) CashRow(label, value),
          Divider(height: AppSpace.lg, color: c.line),
          CashRow('Debería haber', summary.expected, bold: true),
        ],
      ),
    );
  }
}
