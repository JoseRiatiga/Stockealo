import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/database/app_database.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/services/data_events.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/join_names.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/data/branch_prices.dart';
import '../../../business/data/branch_repository.dart';
import '../../../business/models/business.dart';
import '../../../team/data/activity_repository.dart';
import '../../data/service_times.dart';
import '../../data/services_repository.dart';
import '../../data/services_sync.dart';
import '../../models/service_models.dart';
import 'services_plan.dart';
import 'services_actions.dart';
import 'split_view.dart';

/// Servicios › Precios: cada servicio con su precio (o un precio por
/// tipo de vehículo), duración, % de comisión y quién lo hace.
class CatalogView extends StatefulWidget {
  final Business business;
  final ServiceTemplate template;

  /// «+ Agregar servicio» está en la pestaña Servicios y llega por aquí
  final ServicesActions? actions;

  const CatalogView({super.key, required this.business, required this.template, this.actions});

  /// Ya abrió Precios en este aparato (Primeros pasos)
  static String seenKey(String businessId) => 'prices_seen_$businessId';

  @override
  State<CatalogView> createState() => _CatalogViewState();
}

class _CatalogViewState extends State<CatalogView> {
  final _repo = ServicesRepository.instance;
  List<ShopService> _services = const [];
  List<StaffMember> _staff = const [];
  bool _loading = true;

  /// Lo de la sede elegida (0.18.14): la lista muestra el precio que se cobra ahí
  Map<String, BranchServicePrice> _here = const {};

  ServiceTemplate get _t => widget.template;

  @override
  void initState() {
    super.initState();
    widget.actions?.addListener(_onAction);
    _load();
    _markSeen();
  }

  @override
  void dispose() {
    widget.actions?.removeListener(_onAction);
    super.dispose();
  }

  /// «Revisa tus precios» de Primeros pasos: hecho al abrir Precios (0.18.35)
  Future<void> _markSeen() async {
    final key = CatalogView.seenKey(widget.business.id);
    if (await AppDatabase.instance.getSetting(key) == '1') return;
    await AppDatabase.instance.setSetting(key, '1');
    DataEvents.instance.servicesChanged();
  }

  void _onAction() {
    if (mounted && (widget.actions?.take(ServicesAction.addService) ?? false)) _edit();
  }

  /// Lo que se demora cada servicio de verdad, al lado de la duración puesta a mano (0.18.33)
  ServiceTimes _times = ServiceTimes.none;

  String? _average(ShopService s) {
    final byKind = [
      for (final k in _t.vehicleKinds)
        if (_times.of(s.id, k.code) case final m?) '${k.label.toLowerCase()} $m min',
    ];
    if (byKind.isNotEmpty) return 'en promedio ${joinNames(byKind)}';
    final plain = _times.of(s.id, null);
    return plain == null ? null : 'en promedio $plain min';
  }

  Future<void> _refresh() async {
    await ServicesSync.instance.pull(widget.business.id);
    if (mounted) await _load();
  }

  Future<void> _load() async {
    final results = await Future.wait([
      _repo.getServices(widget.business.id, includeInactive: true),
      _repo.getStaff(widget.business.id, where: StaffWhere.all),
      _repo.serviceTimes(widget.business.id),
    ]);
    final branch = BranchRepository.active;
    final here = branch == null || BranchRepository.instance.viewAll.value ? const <String, BranchServicePrice>{} : await BranchPrices.servicesIn(branch);
    if (!mounted) return;
    setState(() {
      _here = here;
      _services = results[0] as List<ShopService>;
      _staff = results[1] as List<StaffMember>;
      _times = results[2] as ServiceTimes;
      _loading = false;
    });
  }

  Future<void> _edit([ShopService? service]) async {
    // «Todas las sedes» es solo para mirar, como en Productos (0.18.31)
    if (BranchRepository.instance.viewAll.value) {
      AppToast.showWarning(context, 'Para cambiar servicios o precios, elige una sede. «Todas las sedes» es solo para mirar.');
      return;
    }
    if (service == null && (!await ServicesPlan.ensure(context, widget.business) || !mounted)) return;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => ServiceEditorSheet(
        business: widget.business,
        template: _t,
        service: service,
        staff: _staff,
        nextOrder: _services.length,
      ),
    );
    if (saved == true) await _load();
  }

  /// Lo que cobra aquí por ese tipo ([kind] null = precio único); null = no aplica
  double? _price(ShopService s, String? kind) {
    final own = _here[s.id];
    if (kind == null || s.prices.isEmpty) return own?.price ?? s.price;
    return own?.prices[kind] ?? s.priceFor(kind);
  }

  /// «No se ofrece en X», «precio de X»: lo propio de la sede elegida
  String? _branchNote(ShopService s) {
    final own = _here[s.id];
    if (own == null) return null;
    final branch = BranchRepository.instance.nameOf(BranchRepository.active);
    return own.offered ? 'precio de $branch' : 'No se ofrece en $branch';
  }

  bool _offered(ShopService s) => _here[s.id]?.offered ?? true;

  String _priceText(ShopService s) => !_t.usesVehicleKinds || s.prices.isEmpty
      ? CurrencyFormatter.format(_price(s, null)!)
      : [
          for (final k in _t.vehicleKinds)
            if (_price(s, k.code) case final p?) '${k.label} ${CurrencyFormatter.format(p)}',
        ].join(' · ');

  static String _pct(double v) => '${v.toStringAsFixed(v % 1 == 0 ? 0 : 1)} %';

  /// Cuánto dura, quién lo hace y lo que lo hace distinto
  String _about(ShopService s) {
    final names = {for (final p in _staff) p.id: p.name.split(' ').first};
    return [
      if (!s.isActive) 'Oculto',
      if (_branchNote(s) case final note?) note,
      if (s.durationMin != null) '${s.durationMin} min',
      if (_average(s) case final average?) average,
      s.staffIds.isEmpty
          ? (_staff.isEmpty ? 'sin personas' : 'lo hace cualquiera')
          : 'lo ${s.staffIds.length == 1 ? 'hace' : 'hacen'} ${joinNames([for (final id in s.staffIds) names[id] ?? '?'])}',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) => SplitView(
        onRefresh: _refresh,
        builder: (context, wide) => [
          if (_loading)
            const Padding(padding: EdgeInsets.all(AppSpace.xl), child: Center(child: CircularProgressIndicator()))
          else ...[
            if (widget.actions == null)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpace.md),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton(onPressed: _edit, child: const Text('Agregar servicio')),
                ),
              ),
            if (_services.isEmpty)
              const EmptyList('Aún no hay servicios', detail: 'Toca «Agregar servicio» para empezar.')
            else
              ListCard(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(AppSpace.lg),
                    child: Text('Toca un servicio para cambiar su precio, su comisión o quién lo hace.',
                        style: AppText.body(context, color: context.colors.inkMuted)),
                  ),
                  if (wide) ..._table() else ...[Divider(height: 1, color: context.colors.line), for (final s in _services) _row(s)],
                ],
              ),
          ],
        ],
      );

  /// Celular: un servicio por fila
  Widget _row(ShopService s) => SplitRow(
        title: s.name,
        subtitle: _offered(s) ? '${_priceText(s)}\n${_about(s)} · ${_pct(s.commissionPct)}' : _about(s),
        subtitleLines: 4,
        trailing: Icon(Icons.chevron_right_outlined, color: context.colors.inkFaint),
        onTap: () => _edit(s),
      );

  /// Computador: una columna por tipo de vehículo (o largo) y la comisión
  List<Widget> _table() {
    final c = context.colors;
    // Si ninguno cambia de precio, una sola columna
    final kinds = _t.usesVehicleKinds && _services.any((s) => s.prices.isNotEmpty) ? _t.vehicleKinds : const <VehicleKind>[];
    Widget cell(Widget child, {int flex = 2}) => Expanded(flex: flex, child: child);
    Widget cells(List<Widget> children, {Color? color, VoidCallback? onTap}) => Material(
          color: color ?? c.surface,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
              child: Row(children: children),
            ),
          ),
        );
    Widget head(String text) => Text(text, textAlign: TextAlign.end, style: AppText.small(context, weight: FontWeight.w700, color: c.ink));
    Widget value(double? p) => Text(p == null ? 'No aplica' : CurrencyFormatter.format(p),
        textAlign: TextAlign.end, style: p == null ? AppText.small(context, color: c.inkFaint) : AppText.amount(context));
    return [
      cells([
        cell(Text('Servicio', style: AppText.small(context, weight: FontWeight.w700, color: c.ink)), flex: 5),
        if (kinds.isEmpty) cell(head('Precio')) else for (final k in kinds) cell(head(k.label)),
        cell(head('Comisión')),
        const SizedBox(width: 36),
      ], color: c.surfaceMuted),
      for (final s in _services) ...[
        cells(
          [
            cell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.name, style: AppText.bodyLarge(context, weight: FontWeight.w600, color: s.isActive ? c.ink : c.inkFaint)),
                  Text(_about(s), style: AppText.small(context)),
                ],
              ),
              flex: 5,
            ),
            for (final k in kinds.isEmpty ? <VehicleKind?>[null] : kinds)
              cell(_offered(s) ? value(_price(s, k?.code)) : const SizedBox()),
            cell(Text(_pct(s.commissionPct), textAlign: TextAlign.end, style: AppText.body(context))),
            SizedBox(width: 36, child: Align(alignment: Alignment.centerRight, child: Icon(Icons.chevron_right_outlined, color: c.inkFaint))),
          ],
          onTap: () => _edit(s),
        ),
        Divider(height: 1, color: c.line),
      ],
    ];
  }
}

/// «Precio en cada sede» de un servicio (0.18.13). Por defecto cada sede cobra el
/// precio del negocio; a una sede extra se le puede poner precio propio (también por
/// tipo de vehículo) o apagar el servicio («No se ofrece en esta sede»). La Principal
/// usa siempre el precio del negocio. Se guarda al tocar «Guardar» en cada sede.
class BranchServicePrices extends StatefulWidget {
  final ShopService service;
  final ServiceTemplate template;

  const BranchServicePrices({super.key, required this.service, required this.template});

  @override
  State<BranchServicePrices> createState() => _BranchServicePricesState();
}

class _BranchServicePricesState extends State<BranchServicePrices> {
  Map<String, BranchServicePrice> _own = const {};

  ShopService get _s => widget.service;
  bool get _byKind => widget.template.usesVehicleKinds && _s.prices.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final own = await BranchPrices.ofService(_s.id);
    if (mounted) setState(() => _own = own);
  }

  String _priceText(ShopService s) {
    if (!_byKind) return CurrencyFormatter.format(s.price);
    return [
      for (final k in widget.template.vehicleKinds)
        if (s.priceFor(k.code) case final p?) '${k.label} ${CurrencyFormatter.format(p)}',
    ].join(' · ');
  }

  static String _num(double? v) => v == null || v == 0 ? '' : v.toStringAsFixed(v % 1 == 0 ? 0 : 1);

  Future<void> _edit(String branchId, String branchName) async {
    final own = _own[branchId];
    var offered = own?.offered ?? true;
    final single = TextEditingController(text: own == null ? '' : _num(own.price == _s.price ? null : own.price));
    final kinds = {
      for (final k in widget.template.vehicleKinds)
        if (_byKind && _s.prices.containsKey(k.code)) k: TextEditingController(text: _num(own?.prices[k.code])),
    };
    // 'guardar', 'negocio' o null. La ventana va en el navegador raíz: la hoja del
    // servicio está abierta debajo y un pop normal la cerraba
    final action = await AppDialog.show<String>(
      context: context,
      icon: Icons.sell_outlined,
      title: '${_s.name} en $branchName',
      subtitle: 'Vacío = cobra el precio del negocio (${_priceText(_s)}).',
      content: StatefulBuilder(
        builder: (ctx, set) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: offered,
              onChanged: (v) => set(() => offered = v),
              title: const Text('Se ofrece en esta sede'),
            ),
            if (offered && kinds.isEmpty)
              TextField(
                controller: single,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(labelText: 'Precio propio', prefixText: '\$ '),
              ),
            if (offered)
              for (final e in kinds.entries) ...[
                const SizedBox(height: AppSpace.xs),
                TextField(
                  controller: e.value,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: InputDecoration(
                      labelText: '${e.key.label} (negocio ${CurrencyFormatter.format(_s.prices[e.key.code]!)})',
                      prefixText: '\$ '),
                ),
              ],
          ],
        ),
      ),
      actions: [
        if (own != null)
          TextButton(
              onPressed: () => Navigator.of(context, rootNavigator: true).pop('negocio'),
              child: const Text('Como el negocio')),
        FilledButton(onPressed: () => Navigator.of(context, rootNavigator: true).pop('guardar'), child: const Text('Guardar')),
      ],
    );
    final price = double.tryParse(single.text.trim()) ?? 0;
    final prices = <String, double>{
      for (final e in kinds.entries)
        if ((double.tryParse(e.value.text.trim()) ?? 0) > 0 && double.parse(e.value.text.trim()) != _s.prices[e.key.code])
          e.key.code: double.parse(e.value.text.trim()),
    };
    // Se liberan cuando la ventana terminó de cerrarse (antes, la animación de cierre
    // todavía los usaba y la pantalla se caía; prueba en Chrome 0.18.13)
    Future.delayed(const Duration(seconds: 1), () {
      single.dispose();
      for (final c in kinds.values) {
        c.dispose();
      }
    });
    if (action == null || !mounted) return;
    final ownPrice = price > 0 && price != _s.price;
    // Sin nada propio y ofrecido = como el negocio (se borra la fila)
    final next = action == 'negocio' || (offered && !ownPrice && prices.isEmpty)
        ? null
        : BranchServicePrice(price: ownPrice ? price : _s.price, prices: prices, offered: offered);
    try {
      await BranchPrices.setService(businessId: _s.businessId, branchId: branchId, serviceId: _s.id, own: next);
      ActivityRepository.instance.log(
        businessId: _s.businessId,
        action: ActivityAction.priceChange,
        summary: next == null
            ? '${_s.name} vuelve al precio del negocio en $branchName'
            : (!next.offered ? '${_s.name} no se ofrece en $branchName' : 'Puso a ${_s.name} precio propio en $branchName'),
        data: {'service_id': _s.id, 'branch_id': branchId},
      );
      await _load();
      if (mounted) {
        AppToast.showSuccess(
            context,
            next == null
                ? '$branchName cobra el precio del negocio.'
                : (next.offered ? '$branchName tiene precio propio.' : '$branchName ya no ofrece ${_s.name}.'));
      }
    } catch (e) {
      if (mounted) AppToast.showError(context, e.toString().replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final repo = BranchRepository.instance;
    Widget row(String name, String value, {String? tag, VoidCallback? onTap, Key? key}) => InkWell(
          key: key,
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.small),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            // En el celular (0.18.14): la sede y su estado arriba, los precios abajo en
            // un renglón. Antes el precio se partía en 4 renglones con el texto en medio.
            child: LayoutBuilder(
              builder: (context, box) {
                final narrow = box.maxWidth < 480;
                final tagText = tag == null
                    ? null
                    : Text(tag, style: AppText.caption(context).copyWith(color: c.accent, fontWeight: FontWeight.w600));
                final arrow = onTap == null ? null : Icon(Icons.chevron_right_outlined, size: 18, color: c.inkMuted);
                if (narrow) {
                  return Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(child: Text(name, style: AppText.body(context, weight: FontWeight.w600))),
                                if (tagText != null) ...[const SizedBox(width: AppSpace.sm), tagText],
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(value, style: AppText.small(context)),
                          ],
                        ),
                      ),
                      if (arrow != null) arrow,
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: Text(name, style: AppText.body(context))),
                    if (tagText != null) ...[tagText, const SizedBox(width: AppSpace.sm)],
                    Flexible(child: Text(value, textAlign: TextAlign.end, style: AppText.body(context, weight: FontWeight.w600))),
                    if (arrow != null) arrow,
                  ],
                );
              },
            ),
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Precio en cada sede', style: AppText.title(context)),
        Text('Todas cobran el precio del negocio, salvo las que tengan precio propio o no lo ofrezcan.',
            style: AppText.small(context, color: c.inkMuted)),
        row(repo.mainName, _priceText(_s), tag: 'Precio del negocio'),
        for (final b in repo.openBranches)
          row(
            b.name,
            _own[b.id]?.offered == false ? 'No se ofrece' : _priceText(_s.inBranch(_own[b.id])),
            tag: _own[b.id] == null ? null : (_own[b.id]!.offered ? 'Precio propio' : null),
            key: ValueKey('service-branch-price-${b.id}'),
            onTap: () => _edit(b.id, b.name),
          ),
      ],
    );
  }
}

/// Crear o editar un servicio del catálogo
class ServiceEditorSheet extends StatefulWidget {
  final Business business;
  final ServiceTemplate template;
  final ShopService? service;
  final List<StaffMember> staff;
  final int nextOrder;

  const ServiceEditorSheet({
    super.key,
    required this.business,
    required this.template,
    required this.service,
    required this.staff,
    required this.nextOrder,
  });

  @override
  State<ServiceEditorSheet> createState() => _ServiceEditorSheetState();
}

class _ServiceEditorSheetState extends State<ServiceEditorSheet> {
  late final _name = TextEditingController(text: widget.service?.name ?? '');
  late final _price = TextEditingController(text: _num(widget.service?.price));
  late final _minutes = TextEditingController(text: widget.service?.durationMin?.toString() ?? '');
  late final _pct = TextEditingController(text: _num(widget.service?.commissionPct));
  late final Map<String, TextEditingController> _byKind = {
    for (final k in widget.template.vehicleKinds) k.code: TextEditingController(text: _num(widget.service?.prices[k.code])),
  };
  late final Set<String> _who = {...?widget.service?.staffIds};
  late bool _active = widget.service?.isActive ?? true;
  bool _saving = false;

  ServiceTemplate get _t => widget.template;

  static String _num(double? v) => v == null || v == 0 ? '' : v.toStringAsFixed(v % 1 == 0 ? 0 : 1);

  @override
  void dispose() {
    for (final c in [_name, _price, _minutes, _pct, ..._byKind.values]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      AppToast.showWarning(context, 'Escribe el nombre del servicio.');
      return;
    }
    final prices = <String, double>{
      for (final e in _byKind.entries)
        if ((double.tryParse(e.value.text.trim()) ?? 0) > 0) e.key: double.parse(e.value.text.trim()),
    };
    final single = double.tryParse(_price.text.trim()) ?? 0;
    // Con vehículos el precio va por tipo; en las demás variantes (largo del cabello)
    // hay un precio general y, si se quiere, uno distinto por variante
    final byKindOnly = _t.kindsRequired;
    if (byKindOnly ? prices.isEmpty : (single <= 0 && prices.isEmpty)) {
      AppToast.showWarning(context, byKindOnly ? 'Pon el precio de al menos un tipo de vehículo.' : 'Escribe el precio.');
      return;
    }
    final pct = (double.tryParse(_pct.text.trim()) ?? 0).clamp(0, 100).toDouble();
    final repo = ServicesRepository.instance;
    final base = widget.service ?? repo.newService(widget.business.id).copyWith(sortOrder: widget.nextOrder);
    setState(() => _saving = true);
    await repo.saveService(base.copyWith(
      name: name,
      price: single > 0 ? single : prices.values.reduce((a, b) => a < b ? a : b),
      prices: _t.usesVehicleKinds ? prices : const {},
      durationMin: int.tryParse(_minutes.text.trim()),
      commissionPct: pct,
      staffIds: _who.toList(),
      isActive: _active,
    ));
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final digits = [FilteringTextInputFormatter.digitsOnly];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: ContentWidth(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.lg),
          children: [
            Text(widget.service == null ? 'Nuevo servicio' : 'Editar servicio',
                style: TextStyle(fontSize: AppText.sizeHeading, fontWeight: FontWeight.w700, color: c.ink)),
            const SizedBox(height: AppSpace.md),
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Nombre'),
            ),
            const SizedBox(height: AppSpace.md),
            if (_t.usesVehicleKinds && !_t.kindsRequired) ...[
              TextField(
                controller: _price,
                keyboardType: TextInputType.number,
                inputFormatters: digits,
                decoration: const InputDecoration(labelText: 'Precio', prefixText: '\$ '),
              ),
              const SizedBox(height: AppSpace.sm),
            ],
            if (_t.usesVehicleKinds) ...[
              Text(_t.kindsRequired ? 'Precio por ${_t.kindsTitle.toLowerCase()}' : 'Precio distinto según ${_t.kindsTitle.toLowerCase()} (opcional)',
                  style: TextStyle(fontSize: AppText.sizeSmall, fontWeight: FontWeight.w600, color: c.inkMuted)),
              Text(_t.kindsRequired ? 'Deja vacío el tipo al que no se le ofrece.' : 'Vacío = cobra el precio de arriba.',
                  style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkFaint)),
              const SizedBox(height: AppSpace.xs),
              Row(
                children: [
                  for (final k in _t.vehicleKinds) ...[
                    Expanded(
                      child: TextField(
                        controller: _byKind[k.code],
                        keyboardType: TextInputType.number,
                        inputFormatters: digits,
                        decoration: InputDecoration(labelText: k.label, prefixText: '\$ ', isDense: true),
                      ),
                    ),
                    if (k != _t.vehicleKinds.last) const SizedBox(width: AppSpace.sm),
                  ],
                ],
              ),
            ] else
              TextField(
                controller: _price,
                keyboardType: TextInputType.number,
                inputFormatters: digits,
                decoration: const InputDecoration(labelText: 'Precio', prefixText: '\$ '),
              ),
            const SizedBox(height: AppSpace.md),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _minutes,
                    keyboardType: TextInputType.number,
                    inputFormatters: digits,
                    decoration: const InputDecoration(labelText: 'Duración', suffixText: 'min', isDense: true),
                  ),
                ),
                const SizedBox(width: AppSpace.md),
                Expanded(
                  child: TextField(
                    controller: _pct,
                    keyboardType: TextInputType.number,
                    inputFormatters: digits,
                    decoration: const InputDecoration(labelText: 'Comisión', suffixText: '%', isDense: true),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.md),
            Text('Quién lo hace', style: TextStyle(fontSize: AppText.sizeSmall, fontWeight: FontWeight.w600, color: c.inkMuted)),
            const SizedBox(height: AppSpace.xs),
            if (widget.staff.isEmpty)
              Text('Primero agrega a las personas en Ajustes › Equipo.', style: TextStyle(color: c.inkMuted))
            else
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.sm,
                children: [
                  // Sin nadie en particular (0.18.32): lo toma quien esté libre
                  FilterChip(
                    label: const Text('Lo hace cualquiera'),
                    selected: _who.isEmpty,
                    onSelected: (_) => setState(_who.clear),
                  ),
                  for (final s in widget.staff)
                    FilterChip(
                      label: Text(s.name),
                      selected: _who.contains(s.id),
                      onSelected: (v) => setState(() => v ? _who.add(s.id) : _who.remove(s.id)),
                    ),
                ],
              ),
            const SizedBox(height: AppSpace.sm),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _active,
              onChanged: (v) => setState(() => _active = v),
              title: const Text('Se ofrece'),
              subtitle: const Text('Apágalo para ocultarlo sin borrarlo'),
            ),
            // Precio en cada sede (0.18.13): dueño y administradores, con sedes abiertas
            if (widget.service != null &&
                BranchRepository.instance.canSwitch &&
                BranchRepository.instance.openBranches.isNotEmpty) ...[
              const SizedBox(height: AppSpace.sm),
              BranchServicePrices(service: widget.service!, template: _t),
            ],
            const SizedBox(height: AppSpace.md),
            FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Guardando...' : 'Guardar')),
          ],
        ),
      ),
    );
  }
}
