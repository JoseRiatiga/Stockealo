import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/app_date_range_picker.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/danger_button.dart';
import '../../../../core/design/stat_card.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/business_clock.dart';
import '../../../../core/utils/clock_text.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/join_names.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../sales/presentation/widgets/hand_back_notice.dart';
import '../../../business/models/business.dart';
import '../../../sales/data/sales_repository.dart';
import '../../../sales/models/payment_method.dart';
import '../../../sales/models/sale.dart';
import '../../data/order_whatsapp.dart';
import '../../data/services_repository.dart';
import '../../models/service_models.dart';
import 'order_tag.dart';
import 'service_receipt.dart';
import 'split_view.dart';

/// Qué días muestra el Historial
enum HistoryPeriod {
  recent('Hoy y ayer'),
  week('Esta semana'),
  month('Este mes'),
  custom('Elegir fecha');

  final String label;
  const HistoryPeriod(this.label);

  /// Desde y hasta (sin incluir) de [today]
  (DateTime, DateTime) range(DateTime today) {
    DateTime day(int d) => DateTime(today.year, today.month, d);
    return switch (this) {
      week => (day(today.day - today.weekday + 1), day(today.day + 1)),
      month => (day(1), day(today.day + 1)),
      _ => (day(today.day - 1), day(today.day + 1)),
    };
  }
}

/// Servicios › Historial (0.18.31): lo terminado, agrupado por día, y el detalle del que se
/// elige con su recibo. Buscar (placa o serial, nombre, teléfono) mira todas las fechas.
class HistoryView extends StatefulWidget {
  final Business business;
  final ServiceTemplate template;

  const HistoryView({super.key, required this.business, required this.template});

  @override
  State<HistoryView> createState() => _HistoryViewState();
}

class _HistoryViewState extends State<HistoryView> {
  static const _page = 80;

  final _repo = ServicesRepository.instance;
  final _query = TextEditingController();

  /// Avisa al detalle del celular que los datos cambiaron
  final _changed = ValueNotifier<int>(0);
  Timer? _debounce;
  List<WorkOrder> _orders = const [];
  Map<String, String> _staffNames = const {};
  bool _loading = true;
  bool _busy = false;
  int _request = 0;
  int _limit = _page;

  HistoryPeriod _period = HistoryPeriod.recent;
  DateTimeRange? _custom;

  String? _selectedId;
  String? _profileOf;
  Future<CustomerProfile>? _profile;

  ServiceTemplate get _t => widget.template;
  bool get _searching => _query.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _repo.getStaff(widget.business.id, includeInactive: true, where: StaffWhere.all).then((list) {
      if (mounted) setState(() => _staffNames = {for (final s in list) s.id: s.name});
    });
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    _changed.dispose();
    super.dispose();
  }

  void _onSearch(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), _load);
  }

  Future<void> _load() async {
    final request = ++_request;
    final text = _query.text.trim();
    final List<WorkOrder> found;
    if (text.isNotEmpty) {
      // Por el día en que se cerró, como se agrupan en la lista
      found = (await _repo.searchHistory(widget.business.id, text))..sort((a, b) => b.closedAt.compareTo(a.closedAt));
    } else {
      final (from, to) = _custom != null && _period == HistoryPeriod.custom
          ? (_custom!.start, DateTime(_custom!.end.year, _custom!.end.month, _custom!.end.day + 1))
          : _period.range(appNow());
      found = await _repo.finishedBetween(widget.business.id, from, to);
    }
    // Una búsqueda vieja que llega tarde no pisa la nueva
    if (!mounted || request != _request) return;
    setState(() {
      _orders = found;
      _loading = false;
      _limit = _page;
      _profileOf = null;
    });
    _changed.value++;
  }

  Future<void> _setPeriod(HistoryPeriod p) async {
    if (p == HistoryPeriod.custom) {
      final today = appNow();
      final range = await showAppDateRangePicker(context,
          initial: _custom, firstDate: DateTime(today.year - 5), lastDate: today, title: '¿De qué día a qué día?');
      if (range == null || !mounted) return;
      _custom = range;
    }
    setState(() {
      _period = p;
      _query.clear();
    });
    await _load();
  }

  Future<CustomerProfile> _profileFor(WorkOrder o) {
    if (_profileOf != o.id) {
      _profileOf = o.id;
      _profile = _repo.customerProfile(widget.business.id, o);
    }
    return _profile!;
  }

  String _who(List<String> ids) => joinNames([for (final id in ids) _staffNames[id] ?? 'Empleado']);

  // ---------------------------------------------------------------------------
  // Acciones
  // ---------------------------------------------------------------------------

  /// true si se anuló
  Future<bool> _reopen(BuildContext context, WorkOrder o) async {
    // Lo que se anula con el cobro se dice antes (0.18.30)
    final products = await SalesRepository.instance.productSalesOf(o.id);
    final loose = await SalesRepository.instance.looseProductSalesOf(o);
    if (!context.mounted) return false;
    String names(List<Sale> sales) => joinNames([for (final s in sales) '${s.quantity} × ${s.listName}'], max: 3);
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
        title: '¿Anular el cobro de ${o.title}?',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Se anulan sus ventas (y el fiado, si lo hubo) y vuelve a Hoy como listo para cobrar.'),
            if (products.isNotEmpty) ...[
              const SizedBox(height: AppSpace.sm),
              Text('También se anula y vuelve al inventario: ${names(products)}.'),
            ],
            if (loose.isNotEmpty) ...[
              const SizedBox(height: AppSpace.sm),
              Text('Esto se cobró en otra venta y no se anula aquí: ${names(loose)}. Anúlalo en Ventas.'),
            ],
            const SizedBox(height: AppSpace.md),
            TextField(
              controller: note,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Motivo (queda en la actividad)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Volver')),
          DangerButton(label: 'Anular cobro', icon: Icons.block_outlined, onPressed: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    final text = note.text;
    note.dispose();
    if (ok != true || _busy) return false;
    _busy = true;
    try {
      var handBack = 0.0;
      await _repo.reopenPaid(o, note: text, onHandBack: (v) => handBack += v);
      if (mounted) {
        handBack > 0
            ? showHandBack(this.context, handBack, title: 'Cobro anulado. ${o.title} volvió a Hoy.')
            : AppToast.showSuccess(this.context, 'Cobro anulado. ${o.title} volvió a Hoy.');
      }
      await _load();
      return true;
    } catch (e) {
      if (mounted) AppToast.showError(this.context, '$e'.replaceFirst('Bad state: ', '').replaceFirst('Exception: ', ''));
      return false;
    } finally {
      _busy = false;
    }
  }

  Future<ServiceReceipt?> _receiptOf(WorkOrder o) async {
    for (final id in o.saleIds) {
      final sale = await SalesRepository.instance.getSaleById(id);
      final receipt = sale == null ? null : await ServiceReceipt.of(sale);
      if (receipt != null) return receipt;
    }
    if (mounted) AppToast.showWarning(context, 'El recibo todavía no llega a este equipo. Intenta en un momento.');
    return null;
  }

  Future<void> _showReceipt(BuildContext context, WorkOrder o) async {
    final receipt = await _receiptOf(o);
    if (receipt != null && context.mounted) await receipt.show(context);
  }

  Future<void> _sendReceipt(WorkOrder o) async {
    final receipt = await _receiptOf(o);
    if (receipt == null || !mounted) return;
    await OrderWhatsApp.send(o, widget.business, receipt.message(widget.business, receipt.document()));
  }

  /// Todas las visitas del cliente: cada cuánto viene, qué pide y con quién
  Future<void> _openVisits(BuildContext context, WorkOrder o, CustomerProfile p) => AppSidePanel.show<void>(
        context: context,
        title: 'Historial de ${o.title}',
        subtitle: [
          if ((o.customerName ?? '').isNotEmpty && o.customerName != o.title) o.customerName!,
          if ((o.customerPhone ?? '').isNotEmpty) o.customerPhone!,
        ].join(' · ').ifEmptyNull,
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(child: StatCard(title: 'Visitas', value: '${p.visits.length}', compact: true)),
                const SizedBox(width: AppSpace.sm),
                Expanded(child: StatCard(title: 'Ha gastado', value: CurrencyFormatter.format(p.spent), compact: true)),
              ],
            ),
            const SizedBox(height: AppSpace.sm),
            if (p.everyDays != null)
              Text(
                p.everyDays! <= 1 ? 'Viene casi todos los días.' : 'Viene cada ${p.everyDays} días, más o menos.',
                style: AppText.body(ctx, weight: FontWeight.w600),
              ),
            if (p.topServices.isNotEmpty) Text('Lo que más pide: ${p.topServices.join(', ')}', style: AppText.small(ctx)),
            if (p.topStaffIds.isNotEmpty) Text('Lo atiende más: ${_who(p.topStaffIds)}', style: AppText.small(ctx)),
            const SizedBox(height: AppSpace.md),
            for (final v in p.visits.take(30))
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpace.sm),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 92, child: Text(dayText(v.createdAt, now: appNow()), style: AppText.small(ctx))),
                    Expanded(
                      child: Text(
                        [for (final l in v.lines) '${l.name}${l.staffIds.isEmpty ? '' : ' (${_who(l.staffIds)})'}'].join(', '),
                        style: AppText.small(ctx, color: ctx.colors.ink),
                      ),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Text(CurrencyFormatter.format(v.isPaid ? v.total : v.subtotal), style: AppText.small(ctx, weight: FontWeight.w600)),
                  ],
                ),
              ),
          ],
        ),
      );

  void _open(WorkOrder o, bool wide) {
    setState(() => _selectedId = o.id);
    if (wide) return;
    DetailPage.open(
      context,
      DetailPage(
        title: o.title,
        refresh: _changed,
        children: (ctx) {
          final now = _orders.where((x) => x.id == o.id).firstOrNull ?? o;
          return _detail(ctx, now, onReopened: () => Navigator.of(ctx).maybePop());
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Pantalla
  // ---------------------------------------------------------------------------

  static String _dayLabel(DateTime d) {
    final title = dayTitle(d, now: appNow());
    if (title == 'Hoy' || title == 'Ayer') return "$title, ${DateFormat("d 'de' MMMM", 'es_CO').format(d)}";
    final text = DateFormat(d.year == appNow().year ? "EEEE d 'de' MMMM" : "d 'de' MMMM 'de' y", 'es_CO').format(d);
    return text[0].toUpperCase() + text.substring(1);
  }

  @override
  Widget build(BuildContext context) => SplitView(
        onRefresh: _load,
        builder: (context, wide) => [
          Wrap(
            spacing: AppSpace.md,
            runSpacing: AppSpace.md,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: wide ? 400 : double.infinity),
                child: TextField(
                  controller: _query,
                  onChanged: _onSearch,
                  decoration: InputDecoration(
                    hintText: _t.identifierLabel == null ? 'Buscar cliente' : 'Buscar ${_t.identifierLabel!.toLowerCase()} o cliente',
                    helperText: wide ? null : 'También por teléfono',
                    prefixIcon: const Icon(Icons.search_outlined),
                  ),
                ),
              ),
              ChoicePills<HistoryPeriod>(
                options: {
                  for (final p in HistoryPeriod.values)
                    p: p == HistoryPeriod.custom && _custom != null && _period == p
                        ? '${dayText(_custom!.start, now: appNow())} a ${dayText(_custom!.end, now: appNow())}'
                        : p.label,
                },
                // Al buscar se miran todas las fechas: ninguna queda marcada
                value: _searching ? null : _period,
                onChanged: _setPeriod,
              ),
            ],
          ),
          const SizedBox(height: AppSpace.lg),
          if (_loading)
            const Padding(padding: EdgeInsets.all(AppSpace.xl), child: Center(child: CircularProgressIndicator()))
          else if (_orders.isEmpty)
            EmptyList(
              _searching ? 'No encontramos nada con esa búsqueda' : 'Nada terminado en estos días',
              detail: _searching ? null : 'Lo que cobres en Hoy queda aquí.',
            )
          else
            SplitView.columns(
              wide: wide,
              list: _list(wide),
              detail: () => _detail(context, _orders.where((o) => o.id == _selectedId).firstOrNull ?? _orders.first),
            ),
        ],
      );

  Widget _list(bool wide) {
    final selected = !wide ? null : (_orders.any((o) => o.id == _selectedId) ? _selectedId : _orders.first.id);
    final days = <DateTime, double>{};
    for (final o in _orders) {
      final day = DateUtils.dateOnly(o.closedAt);
      days[day] = (days[day] ?? 0) + (o.status == WorkOrder.delivered ? o.total : 0);
    }
    final paid = _orders.where((o) => o.status == WorkOrder.delivered);
    DateTime? last;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_searching)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.sm),
            child: Text(
              '${_orders.length} ${_orders.length == 1 ? 'visita' : 'visitas'} · '
              '${CurrencyFormatter.format(paid.fold(0.0, (s, o) => s + o.total))} cobrados',
              style: AppText.body(context, weight: FontWeight.w600),
            ),
          ),
        ListCard(
          children: [
            for (final o in _orders.take(_limit)) ...[
              if (DateUtils.dateOnly(o.closedAt) != last)
                GroupTitle(_dayLabel(last = DateUtils.dateOnly(o.closedAt)), CurrencyFormatter.format(days[last]!)),
              SplitRow(
                leading: OrderTag(order: o, template: _t),
                title: _nameOf(o),
                subtitle: '${clockText(o.closedAt)} · ${o.servicesText}',
                selected: o.id == selected,
                onTap: () => _open(o, wide),
                trailing: o.status == WorkOrder.delivered
                    ? Text(CurrencyFormatter.format(o.total), style: AppText.amount(context))
                    : StatusPill(o.statusLabelFor(_t),
                        tone: o.status == WorkOrder.cancelled ? AppTone.neutral : AppTone.info, compact: true),
              ),
            ],
          ],
        ),
        if (_orders.length > _limit)
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.md),
            child: OutlinedButton(onPressed: () => setState(() => _limit += _page), child: const Text('Ver más')),
          ),
      ],
    );
  }

  static String _nameOf(WorkOrder o) {
    final name = (o.customerName ?? '').trim();
    return name.isNotEmpty ? name : ((o.plate ?? '').isEmpty ? o.title : 'Sin nombre');
  }

  List<Widget> _detail(BuildContext context, WorkOrder o, {VoidCallback? onReopened}) {
    final c = context.colors;
    final paid = o.isPaid && o.status == WorkOrder.delivered;
    final notes = (o.notes ?? '').trim();
    final at = whenText(o.closedAt, now: appNow());
    Widget money(String label, String value, {bool strong = false}) => Padding(
          padding: const EdgeInsets.only(top: AppSpace.sm),
          child: Row(
            children: [
              Expanded(child: Text(label, style: AppText.body(context, color: c.inkMuted))),
              Text(value, style: strong ? AppText.amount(context, size: AppText.sizePage) : AppText.amount(context)),
            ],
          ),
        );
    return [
      AppCard(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                OrderTag(order: o, template: _t, large: true),
                const SizedBox(width: AppSpace.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_nameOf(o), style: AppText.heading(context)),
                      Text(
                        [
                          if (o.vehicleKind != null) _t.vehicleLabel(o.vehicleKind),
                          paid ? 'Cobrado $at' : (o.isOpen ? '${o.statusLabelFor(_t)}, está en Hoy' : '${o.statusLabelFor(_t)} $at'),
                        ].join(' · '),
                        style: AppText.body(context, color: c.inkMuted),
                      ),
                    ],
                  ),
                ),
                if (paid)
                  PopupMenuButton<String>(
                    tooltip: 'Más opciones',
                    onSelected: (_) async {
                      if (await _reopen(context, o)) onReopened?.call();
                    },
                    itemBuilder: (_) => const [PopupMenuItem(value: 'void', child: Text('Anular cobro'))],
                  ),
              ],
            ),
            const SizedBox(height: AppSpace.md),
            for (final l in o.lines) ...[
              Divider(height: 1, color: c.line),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l.quantityLabel == null ? l.name : '${l.name} · ${l.quantityLabel}',
                              style: AppText.bodyLarge(context, weight: FontWeight.w600)),
                          if (l.staffIds.isNotEmpty) Text('Lo hizo ${_who(l.staffIds)}', style: AppText.small(context)),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Text(CurrencyFormatter.format(l.price), style: AppText.amount(context)),
                  ],
                ),
              ),
            ],
            Divider(height: 1, color: c.lineStrong),
            if (paid && o.discount > 0) money('Descuento', '−${CurrencyFormatter.format(o.discount)}'),
            money(
              !paid
                  ? 'Total'
                  : o.paymentMethod == PaymentMethod.credit
                      ? 'Quedó fiado'
                      : 'Pagó ${PaymentMethod.phrase(o.paymentMethod)}',
              CurrencyFormatter.format(paid ? o.total : o.subtotal),
              strong: true,
            ),
            if (paid && o.tip > 0) money('Propina, aparte', CurrencyFormatter.format(o.tip)),
            if (notes.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.md),
                child: Text('Nota: $notes', style: AppText.small(context, color: c.ink)),
              ),
            if (paid) ...[
              const SizedBox(height: AppSpace.lg),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: c.ink, foregroundColor: c.surface),
                onPressed: () => _showReceipt(context, o),
                child: const Text('Ver recibo'),
              ),
              const SizedBox(height: AppSpace.sm),
              OutlinedButton.icon(
                onPressed: () => _sendReceipt(o),
                icon: const Icon(Icons.chat_outlined, size: 18),
                label: Text((o.customerPhone ?? '').trim().isEmpty ? 'Compartir recibo' : 'Enviar por WhatsApp'),
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: AppSpace.md),
      FutureBuilder<CustomerProfile>(
        key: ValueKey('profile-${o.id}'),
        future: _profileFor(o),
        builder: (context, snap) {
          final p = snap.data;
          if (p == null || p.visits.isEmpty) return const SizedBox.shrink();
          return AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(p.visits.length == 1 ? 'Es su primera visita' : '${p.visits.length} visitas · ha gastado ${CurrencyFormatter.format(p.spent)}',
                    style: AppText.bodyLarge(context, weight: FontWeight.w600)),
                if (p.visits.length > 1) ...[
                  if (p.topServices.isNotEmpty) Text('Lo que más pide: ${p.topServices.first}', style: AppText.small(context)),
                  const SizedBox(height: AppSpace.md),
                  OutlinedButton(onPressed: () => _openVisits(context, o, p), child: const Text('Ver sus visitas')),
                ],
              ],
            ),
          );
        },
      ),
    ];
  }
}

extension on String {
  String? get ifEmptyNull => isEmpty ? null : this;
}
