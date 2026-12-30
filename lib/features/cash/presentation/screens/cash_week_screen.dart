import 'package:flutter/material.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/business_clock.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/share_pdf.dart';
import '../../../../core/utils/whatsapp_share.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/data/branch_repository.dart';
import '../../../business/models/business.dart';
import '../../../home/navigation/app_pane.dart';
import '../../data/cash_week.dart';
import '../../data/cash_week_pdf.dart';
import '../widgets/close_cash.dart';

/// «Resumen de la semana» (0.18.28, Pro): la suma de los cierres, semana por semana,
/// para mandarla por WhatsApp o en PDF. Se abre desde Caja.
class CashWeekScreen extends StatefulWidget {
  final Business business;

  /// El lunes de la semana con que abre
  final DateTime monday;

  const CashWeekScreen({super.key, required this.business, required this.monday});

  static Future<void> open(BuildContext context, Business business, DateTime monday) =>
      AppPane.open(context, (_) => CashWeekScreen(business: business, monday: monday));

  @override
  State<CashWeekScreen> createState() => _CashWeekScreenState();
}

class _CashWeekScreenState extends State<CashWeekScreen> {
  late DateTime _monday = widget.monday;
  CashWeek? _week;
  CashWeek? _previous;
  bool _sharing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final monday = _monday;
    try {
      final week = await CashWeek.load(widget.business.id, monday);
      final previous = await CashWeek.load(widget.business.id, CashWeek.shift(monday, -1));
      // Si se tocó otra flecha mientras cargaba, manda la última
      if (!mounted || monday != _monday) return;
      setState(() {
        _week = week;
        _previous = previous;
      });
    } catch (_) {
      if (mounted) AppToast.showError(context, 'No se pudo cargar el resumen de esa semana.');
    }
  }

  void _move(int weeks) {
    setState(() => _monday = CashWeek.shift(_monday, weeks));
    _load();
  }

  String? get _branch {
    final branches = BranchRepository.instance;
    return branches.hasBranches ? branches.nameOf(BranchRepository.active) : null;
  }

  String get _name => [widget.business.name, if (_branch != null) _branch!].join(' · ');

  Future<void> _pdf() async {
    final week = _week;
    if (week == null || _sharing) return;
    setState(() => _sharing = true);
    try {
      final pdf = await cashWeekPdf(business: widget.business, week: week, branch: _branch);
      await sharePdf(pdf.bytes, fileName: pdf.fileName, subject: 'Resumen de caja · $_name');
    } catch (_) {
      if (mounted) AppToast.showError(context, 'No se pudo armar el PDF. Intenta de nuevo.');
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Future<void> _whatsapp() async {
    final week = _week;
    if (week == null) return;
    final text = week.message(_name);
    await AppSidePanel.show<void>(
      context: context,
      title: 'Mandar por WhatsApp',
      subtitle: 'A ti, a tu socio o a tu contador.',
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(AppSpace.lg),
            decoration: BoxDecoration(color: ctx.colors.paper, borderRadius: BorderRadius.circular(AppRadius.card)),
            child: Text(text.replaceAll('*', ''), style: AppText.body(ctx)),
          ),
          const SizedBox(height: AppSpace.lg),
          SizedBox(
            height: 52,
            child: FilledButton(
              onPressed: () async {
                final ok = await shareByWhatsApp(text);
                if (!ctx.mounted) return;
                ok ? Navigator.pop(ctx) : AppToast.showError(ctx, 'No se pudo abrir WhatsApp.');
              },
              child: const Text('Abrir WhatsApp'),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final week = _week;
    final loading = week == null || week.monday != _monday;
    return Scaffold(
      appBar: AppBar(title: const Text('Resumen de la semana')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpace.lg),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: ContentWidth.max),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _arrows(),
                  const SizedBox(height: AppSpace.md),
                  if (loading)
                    const Padding(padding: EdgeInsets.all(AppSpace.xl), child: Center(child: CircularProgressIndicator()))
                  else if (week.isEmpty)
                    _box([
                      Text('No cerraste caja esta semana', style: AppText.title(context)),
                      const SizedBox(height: AppSpace.xs),
                      Text('El resumen suma los cierres. Cuando cierres una caja de esta semana, sale aquí.',
                          style: AppText.small(context, color: context.colors.inkMuted)),
                    ])
                  else
                    ..._body(week),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _arrows() {
    final current = CashWeek.mondayOf(appNow());
    return Row(
      children: [
        IconButton.outlined(tooltip: 'Semana anterior', onPressed: () => _move(-1), icon: const Icon(Icons.chevron_left)),
        Expanded(
          child: Text(CashWeek(monday: _monday, closings: const [], summaries: const []).label,
              textAlign: TextAlign.center, style: AppText.title(context)),
        ),
        IconButton.outlined(
          tooltip: 'Semana siguiente',
          onPressed: _monday.isBefore(current) ? () => _move(1) : null,
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    );
  }

  Widget _box(List<Widget> children) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpace.lg + 2),
      decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(AppRadius.card), border: Border.all(color: c.line)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
  }

  List<Widget> _body(CashWeek week) {
    final c = context.colors;
    final compared = _previous == null ? null : week.comparedTo(_previous!);
    final methods = week.byMethod;
    final total = methods.fold(0.0, (s, e) => s + (e.value > 0 ? e.value : 0));
    final paid = _box([
      Text('Cómo te pagaron', style: AppText.title(context)),
      const SizedBox(height: AppSpace.sm),
      if (methods.isEmpty) Text('No entró plata en estos cierres.', style: AppText.small(context, color: c.inkMuted)),
      for (final e in methods) ...[
        CashRow(e.key, e.value),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: LinearProgressIndicator(
            value: total <= 0 ? 0 : (e.value / total).clamp(0.0, 1.0),
            minHeight: 8,
            color: c.accent,
            backgroundColor: c.line,
          ),
        ),
        const SizedBox(height: AppSpace.sm),
      ],
      if (week.debtPayments >= 0.5)
        Text('Incluye ${CurrencyFormatter.format(week.debtPayments)} de abonos de fiados, que no cuentan como venta.',
            style: AppText.small(context, color: c.inkMuted)),
    ]);
    final moves = _box([
      Text('Movimientos y cierre', style: AppText.title(context)),
      const SizedBox(height: AppSpace.sm),
      CashRow('Entradas', week.entries),
      CashRow('Salidas y gastos', week.exits == 0 ? 0 : -week.exits),
      if (week.staffPaid >= 0.5) CashRow('Pagado a empleados sin efectivo', -week.staffPaid),
      CashRow('Mercancía de contado', week.purchases == 0 ? 0 : -week.purchases),
      Divider(height: AppSpace.lg, color: c.line),
      if (week.missing >= 1) CashRow('Faltó al contar', -week.missing, bold: true),
      if (week.extra >= 1) CashRow('Sobró al contar', week.extra, bold: true),
      if (week.missing < 1 && week.extra < 1) Text('La caja cuadró', style: AppText.body(context, weight: FontWeight.w700, color: c.success)),
      const SizedBox(height: AppSpace.xs),
      Text(week.closings.length == 1 ? 'Suma 1 cierre de caja.' : 'Suma ${week.closings.length} cierres de caja.',
          style: AppText.small(context, color: c.inkMuted)),
    ]);
    return [
      _box([
        Text('Vendiste', style: AppText.body(context, color: c.inkMuted)),
        Text(CurrencyFormatter.format(week.sold), style: AppText.figure(context)),
        Text(
          compared?.text ?? 'No hay cierres de la semana anterior para comparar.',
          style: AppText.body(context,
              weight: compared == null ? FontWeight.w400 : FontWeight.w600,
              color: compared == null || compared.diff == 0
                  ? c.inkMuted
                  : ToneColors.of(context, compared.diff > 0 ? AppTone.success : AppTone.danger).text),
        ),
      ]),
      const SizedBox(height: AppSpace.md),
      LayoutBuilder(
        builder: (_, box) => box.maxWidth < 600
            ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [paid, const SizedBox(height: AppSpace.md), moves])
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [Expanded(child: paid), const SizedBox(width: AppSpace.md), Expanded(child: moves)],
              ),
      ),
      const SizedBox(height: AppSpace.lg),
      Wrap(
        alignment: WrapAlignment.end,
        spacing: AppSpace.sm,
        runSpacing: AppSpace.sm,
        children: [
          OutlinedButton.icon(
            onPressed: _sharing ? null : _pdf,
            icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
            label: Text(_sharing ? 'Armando…' : 'PDF'),
          ),
          FilledButton.icon(onPressed: _whatsapp, icon: const Icon(Icons.share_outlined, size: 18), label: const Text('Mandar por WhatsApp')),
        ],
      ),
    ];
  }
}
