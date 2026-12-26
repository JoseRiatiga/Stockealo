import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../core/design/app_dialog.dart';
import '../core/design/filter_tabs.dart';
import '../core/design/status_pill.dart';
import '../core/theme/app_tokens.dart';
import '../core/utils/currency_formatter.dart';
import '../core/utils/money_input.dart';
import '../core/widgets/app_toast.dart';
import '../features/pro/data/pro_admin_service.dart';
import '../features/pro/data/pro_service.dart' show proKindLabel;
import '../features/sales/presentation/widgets/return_pieces.dart' show SaleNote;

/// «26 dic», o «26 dic 2025» si no es de este año
String adminShortDate(DateTime d, {DateTime? now}) =>
    DateFormat(d.year == (now ?? DateTime.now()).year ? 'd MMM' : 'd MMM y', 'es_CO').format(d).replaceAll('.', '');

/// Plata en pesos, como se escribe en el panel
String adminMoney(num pesos) => CurrencyFormatter.formatIn(pesos.toDouble(), 'COP');

/// Dar Pro (0.18.29): la misma ventana desde Suscripciones y desde la ficha del cliente.
/// Pregunta si te pagó, y guarda el plan y su pago en la misma operación.
class GiveProForm extends StatefulWidget {
  /// Desde la ficha: el negocio ya está escogido
  final AdminBusiness? business;

  const GiveProForm({super.key, this.business});

  /// true si se dio
  static Future<bool> show(BuildContext context, {AdminBusiness? business}) async =>
      await AppSheet.show<bool>(
        context: context,
        title: 'Dar Pro',
        subtitle: 'Los días se suman a lo que ya tenga.',
        maxWidth: 480,
        builder: (_) => GiveProForm(business: business),
      ) ==
      true;

  @override
  State<GiveProForm> createState() => _GiveProFormState();
}

class _GiveProFormState extends State<GiveProForm> {
  /// Una por ventana: tocar dos veces, o reintentar sin señal, no da los días dos veces
  final _requestId = const Uuid().v4();
  final _payment = _PaymentFields();
  late AdminBusiness? _business = widget.business;
  List<AdminSubscription> _current = const [];
  List<AdminPlan> _plans = const [];
  String _kind = 'business';
  int _days = 30;
  bool _paid = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadPlans();
    if (_business != null) _loadCurrent(_business!);
  }

  @override
  void dispose() {
    _payment.dispose();
    super.dispose();
  }

  Future<void> _loadPlans() async {
    try {
      _plans = (await ProAdminService.instance.config()).plans;
      if (mounted) setState(_suggest);
    } catch (e) {
      // Sin precios, el valor se escribe a mano
      debugPrint('Dar Pro: sin precios: $e');
    }
  }

  Future<void> _loadCurrent(AdminBusiness b) async {
    try {
      final subs = await ProAdminService.instance.listSubscriptions(businessId: b.id);
      if (!mounted || _business?.id != b.id) return;
      setState(() {
        _current = subs;
        if (subs.any((s) => s.kind == 'services')) _kind = 'services';
        _suggest();
      });
    } catch (e) {
      debugPrint('Dar Pro: sin el plan actual: $e');
    }
  }

  void _pick(AdminBusiness? b) {
    setState(() {
      _business = b;
      _current = const [];
      _kind = 'business';
      _suggest();
    });
    if (b != null) _loadCurrent(b);
  }

  /// El precio del plan; se puede cambiar. Lo que ya se escribió a mano no se toca
  void _suggest() => _payment.suggest(suggestedPlanPrice(_plans, _kind, _days));

  /// Hasta cuándo tiene cada plan: «Pro · hasta el 26 dic»
  String get _status {
    if (_current.isEmpty) return _business?.pro == true ? 'Ya tiene Pro' : 'Sin Pro';
    return [for (final kind in {for (final s in _current) s.kind}) '${proKindLabel(kind)} · ${_until(kind)}'].join('\n');
  }

  String _until(String kind) {
    final ends = [for (final s in _current) if (s.kind == kind) s.endsAt];
    if (ends.contains(null)) return 'sin vencimiento';
    return 'hasta el ${adminShortDate(ends.reduce((a, b) => a!.isAfter(b!) ? a : b)!)}';
  }

  Future<void> _save() async {
    final b = _business;
    if (b == null || _saving) return;
    setState(() => _saving = true);
    try {
      await ProAdminService.instance.givePro(
        b.id,
        days: _days,
        kind: _kind,
        requestId: _requestId,
        gift: !_paid,
        payment: _paid ? _payment.value : null,
      );
      if (!mounted) return;
      AppToast.showSuccess(context, '${b.name} ahora tiene ${proKindLabel(_kind)}${_paid ? ' y su pago quedó anotado' : ''}');
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final other = _current.isNotEmpty && !_current.any((s) => s.kind == _kind);
    return ListenableBuilder(
      listenable: _payment,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BusinessPick(
            selected: _business,
            status: _status,
            onChanged: widget.business == null ? _pick : null,
          ),
          if (_business != null) ...[
            const _Label('¿Qué plan?'),
            Align(
              alignment: Alignment.centerLeft,
              child: FilterTabs<String>(
                options: const {'business': 'Pro', 'services': 'Pro Servicios'},
                value: _kind,
                onChanged: (v) => setState(() {
                  _kind = v;
                  _suggest();
                }),
              ),
            ),
            if (other)
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.xs),
                child: Text('Es otro plan: empieza hoy y corre aparte del que tiene.', style: AppText.small(context, color: c.warning)),
              ),
            const _Label('¿Por cuánto tiempo?'),
            _Chips<int>(
              // Sin permanente (0.17.0): lo más largo es 1 año
              options: const {7: '1 semana', 30: '1 mes', 90: '3 meses', 365: '1 año'},
              value: _days,
              onChanged: (v) => setState(() {
                _days = v;
                _suggest();
              }),
            ),
            const _Label('¿Te pagó?'),
            _Chips<bool>(
              options: const {true: 'Sí, me pagó', false: 'Es un regalo'},
              value: _paid,
              onChanged: (v) => setState(() => _paid = v),
            ),
            if (_paid)
              _PaymentInputs(_payment)
            else ...[
              const SizedBox(height: AppSpace.md),
              SaleNote(
                tone: AppTone.neutral,
                icon: Icons.card_giftcard_outlined,
                child: Text.rich(
                  const TextSpan(children: [
                    TextSpan(text: 'Queda como '),
                    TextSpan(text: 'regalo', style: TextStyle(fontWeight: FontWeight.w700)),
                    TextSpan(text: ' y no suma en tus ingresos.'),
                  ]),
                  style: AppText.body(context),
                ),
              ),
            ],
          ],
          const SizedBox(height: AppSpace.lg),
          FilledButton(
            onPressed: _business == null || _saving || (_paid && _payment.amount <= 0) ? null : _save,
            child: Text(_saving
                ? 'Guardando…'
                : _business == null
                    ? 'Escoge el negocio'
                    : !_paid
                        ? 'Dar Pro de regalo'
                        : _payment.amount <= 0
                            ? 'Escribe cuánto te pagó'
                            : 'Dar Pro y guardar ${adminMoney(_payment.amount)}'),
          ),
        ],
      ),
    );
  }
}

/// El precio de un plan para sugerirlo: 3 meses son tres mensualidades; una semana no
/// tiene precio a la venta y se escribe a mano
double suggestedPlanPrice(List<AdminPlan> plans, String kind, int days) {
  double price(String period) =>
      plans.where((p) => p.active && p.currency == 'COP' && p.kind == kind && p.period == period).firstOrNull?.price ?? 0;
  return switch (days) { 7 => price('week'), 30 => price('month'), 90 => price('month') * 3, 365 => price('year'), _ => 0 };
}

/// Registrar un pago que ya recibiste de un plan que ya diste (0.18.29). No da más días.
class RecordPaymentForm extends StatefulWidget {
  const RecordPaymentForm({super.key});

  /// El negocio del pago guardado, o null si no se guardó
  static Future<AdminBusiness?> show(BuildContext context) => AppSheet.show<AdminBusiness>(
        context: context,
        title: 'Registrar pago',
        subtitle: 'Para plata que ya recibiste. No da más días.',
        maxWidth: 480,
        builder: (_) => const RecordPaymentForm(),
      );

  @override
  State<RecordPaymentForm> createState() => _RecordPaymentFormState();
}

class _RecordPaymentFormState extends State<RecordPaymentForm> {
  final _requestId = const Uuid().v4();
  final _payment = _PaymentFields();
  final _note = TextEditingController();
  AdminBusiness? _business;

  /// null mientras se buscan
  List<AdminSubscription>? _subs;
  AdminSubscription? _sub;
  List<AdminPlan> _plans = const [];
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    ProAdminService.instance.config().then((v) {
      _plans = v.plans;
      if (mounted) setState(_suggest);
    }).catchError((Object e) {
      debugPrint('Registrar pago: sin precios: $e');
    });
  }

  @override
  void dispose() {
    _payment.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pick(AdminBusiness? b) async {
    setState(() {
      _business = b;
      _subs = null;
      _sub = null;
    });
    if (b == null) return;
    try {
      final all = await ProAdminService.instance.listSubscriptions(onlyActive: false, businessId: b.id);
      if (!mounted || _business?.id != b.id) return;
      setState(() {
        // Los pagados en línea ya tienen su pago
        _subs = [for (final s in all) if (s.source != 'gateway') s]
          ..sort((x, y) => (y.coversFrom ?? DateTime(2000)).compareTo(x.coversFrom ?? DateTime(2000)));
        _sub = _subs!.where((s) => !s.gift && s.manualPaid == null).firstOrNull ?? _subs!.firstOrNull;
        _suggest();
      });
    } catch (e) {
      if (!mounted) return;
      AppToast.showError(context, '$e');
      setState(() => _business = null);
    }
  }

  void _suggest() {
    final s = _sub;
    if (s == null) return;
    _payment.suggest(suggestedPlanPrice(_plans, s.kind, s.coveredDays));
  }

  String _label(AdminSubscription s) => [
        s.kindLabel,
        s.endsAt == null || s.coversFrom == null
            ? 'sin vencimiento'
            : '${adminShortDate(s.coversFrom!)} al ${adminShortDate(s.endsAt!)}',
      ].join(' · ');

  Future<void> _save() async {
    final b = _business, s = _sub;
    if (b == null || s == null || _saving) return;
    setState(() => _saving = true);
    try {
      await ProAdminService.instance.recordPayment(s.id, requestId: _requestId, payment: _payment.value, note: _note.text.trim());
      if (!mounted) return;
      AppToast.showSuccess(context, 'Pago de ${b.name} guardado');
      Navigator.pop(context, b);
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final subs = _subs, sub = _sub;
    return ListenableBuilder(
      listenable: _payment,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BusinessPick(selected: _business, onChanged: _pick),
          if (_business != null && subs == null)
            const Padding(padding: EdgeInsets.all(AppSpace.lg), child: Center(child: CircularProgressIndicator()))
          else if (subs != null && subs.isEmpty) ...[
            const SizedBox(height: AppSpace.md),
            SaleNote(
              tone: AppTone.neutral,
              icon: Icons.info_outlined,
              child: Text('A este negocio no le has dado ningún plan. Usa «Dar Pro» en Suscripciones: ahí también se guarda el pago.',
                  style: AppText.body(context)),
            ),
          ] else if (sub != null) ...[
            const _Label('¿De qué plan es?'),
            _Chips<String>(
              options: {for (final s in subs!) s.id: _label(s)},
              value: sub.id,
              onChanged: (id) => setState(() {
                _sub = subs.firstWhere((s) => s.id == id);
                _suggest();
              }),
            ),
            if (sub.manualPaid != null) ...[
              const SizedBox(height: AppSpace.md),
              SaleNote(
                tone: AppTone.warning,
                icon: Icons.warning_amber_outlined,
                child: Text(
                  'Este plan ya tiene un pago de ${adminMoney(sub.manualPaid!)}'
                  '${sub.manualPaidOn == null ? '' : ' anotado el ${adminShortDate(sub.manualPaidOn!)}'}. Revisa antes de guardar otro.',
                  style: AppText.body(context),
                ),
              ),
            ] else if (sub.gift)
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.xs),
                child: Text('Lo diste como regalo. Con el pago pasa a «Pagado por fuera».', style: AppText.small(context, color: c.inkMuted)),
              ),
            _PaymentInputs(_payment),
            const _Label('Nota (opcional)'),
            TextField(
              controller: _note,
              maxLength: 300,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'Ej.: me envió el comprobante', counterText: ''),
            ),
          ],
          const SizedBox(height: AppSpace.lg),
          FilledButton(
            onPressed: sub == null || _saving || _payment.amount <= 0 ? null : _save,
            child: Text(_saving ? 'Guardando…' : (_business == null ? 'Escoge el negocio' : 'Guardar pago')),
          ),
        ],
      ),
    );
  }
}

/// Escoger un negocio por su nombre o el correo del dueño. Escogido, queda en una
/// tarjeta con su plan; [onChanged] null = no se puede cambiar.
class BusinessPick extends StatefulWidget {
  final AdminBusiness? selected;
  final String? status;
  final ValueChanged<AdminBusiness?>? onChanged;

  const BusinessPick({super.key, required this.selected, this.status, required this.onChanged});

  @override
  State<BusinessPick> createState() => _BusinessPickState();
}

class _BusinessPickState extends State<BusinessPick> {
  List<AdminBusiness> _results = const [];
  bool _searching = false;
  bool _searched = false;
  Timer? _debounce;
  int _searchId = 0;

  @override
  void initState() {
    super.initState();
    // Al abrir se ven los negocios más recientes, para elegir sin escribir
    if (widget.selected == null) _search('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _onQuery(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(q));
  }

  Future<void> _search(String q) async {
    final id = ++_searchId;
    setState(() => _searching = true);
    try {
      final r = await ProAdminService.instance.findBusinesses(q.trim());
      if (!mounted || id != _searchId) return; // llegó una búsqueda más nueva
      setState(() {
        _results = r;
        _searched = true;
      });
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e');
    } finally {
      if (mounted && id == _searchId) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final b = widget.selected;
    if (b != null) {
      final tone = ToneColors.of(context, AppTone.success);
      return Container(
        padding: const EdgeInsets.all(AppSpace.md),
        decoration: BoxDecoration(color: tone.soft, borderRadius: BorderRadius.circular(AppRadius.control)),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(b.name, style: AppText.body(context, weight: FontWeight.w600)),
                  Text(widget.status ?? b.ownerEmail ?? 'sin dueño', style: AppText.small(context)),
                ],
              ),
            ),
            if (widget.onChanged == null)
              Icon(Icons.check_outlined, size: 18, color: tone.strong)
            else
              TextButton(
                onPressed: () {
                  widget.onChanged!(null);
                  _search('');
                },
                child: const Text('Cambiar'),
              ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          textInputAction: TextInputAction.search,
          onChanged: _onQuery,
          onSubmitted: _search,
          decoration: const InputDecoration(hintText: 'Nombre del negocio o correo del dueño', prefixIcon: Icon(Icons.search_outlined)),
        ),
        SizedBox(height: 3, child: _searching ? const LinearProgressIndicator() : null),
        if (_searched && !_searching && _results.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
            child: Text(
              'No encontramos ese negocio. Revisa el nombre o el correo del dueño (el negocio tiene que estar en la nube).',
              style: AppText.small(context, color: c.inkMuted),
            ),
          ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 260),
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final r in _results)
                ListTile(
                  dense: true,
                  title: Text(r.name),
                  subtitle: Text([r.ownerEmail ?? 'sin dueño', if (r.pro) 'ya tiene Pro'].join(' · ')),
                  onTap: () => widget.onChanged?.call(r),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Valor, fecha y medio de un pago por fuera
class _PaymentFields extends ChangeNotifier {
  final input = TextEditingController();
  double _suggested = 0;
  DateTime _date = DateUtils.dateOnly(DateTime.now());
  String _method = 'NEQUI';

  _PaymentFields() {
    input.addListener(notifyListeners);
  }

  double get amount => MoneyInput.parse(input.text);
  DateTime get date => _date;
  String get method => _method;
  ManualPayment get value => (amount: amount, method: _method, paidOn: _date);

  set date(DateTime v) {
    _date = v;
    notifyListeners();
  }

  set method(String v) {
    _method = v;
    notifyListeners();
  }

  void suggest(double price) {
    if (amount != _suggested) return; // lo escribió a mano
    _suggested = price;
    input.text = MoneyInput.text(price);
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }
}

class _PaymentInputs extends StatelessWidget {
  final _PaymentFields fields;

  const _PaymentInputs(this.fields);

  @override
  Widget build(BuildContext context) {
    final today = DateUtils.dateOnly(DateTime.now());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const _Label('Valor'),
                  TextField(
                    controller: fields.input,
                    keyboardType: TextInputType.number,
                    inputFormatters: MoneyInput.formatters,
                    decoration: const InputDecoration(prefixText: r'$ ', hintText: '0'),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const _Label('Fecha del pago'),
                  InkWell(
                    borderRadius: BorderRadius.circular(AppRadius.control),
                    onTap: () async {
                      final d = await showDatePicker(
                        context: context,
                        initialDate: fields.date,
                        firstDate: DateTime(today.year - 1, today.month, today.day),
                        lastDate: today,
                        helpText: 'Fecha del pago',
                        confirmText: 'Elegir',
                        cancelText: 'Cancelar',
                      );
                      if (d != null) fields.date = d;
                    },
                    child: InputDecorator(
                      decoration: const InputDecoration(suffixIcon: Icon(Icons.calendar_today_outlined, size: 18)),
                      child: Text(fields.date == today ? 'Hoy' : adminShortDate(fields.date), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const _Label('¿Cómo te pagó?'),
        _Chips<String>(
          options: const {'NEQUI': 'Nequi', 'EFECTIVO': 'Efectivo', 'TRANSFERENCIA': 'Transferencia'},
          value: fields.method,
          onChanged: (v) => fields.method = v,
        ),
      ],
    );
  }
}

class _Label extends StatelessWidget {
  final String text;

  const _Label(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: AppSpace.md, bottom: AppSpace.xs),
        child: Text(text, style: AppText.small(context, weight: FontWeight.w600, color: context.colors.ink)),
      );
}

class _Chips<T> extends StatelessWidget {
  final Map<T, String> options;
  final T value;
  final ValueChanged<T> onChanged;

  const _Chips({required this.options, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: AppSpace.sm,
        runSpacing: AppSpace.sm,
        children: [
          for (final o in options.entries)
            ChoiceChip(label: Text(o.value), selected: o.key == value, onSelected: (_) => onChanged(o.key)),
        ],
      );
}
