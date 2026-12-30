import 'package:flutter/material.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../data/services_repository.dart';
import '../../models/service_models.dart';
import 'identifier_field.dart';

/// Lo elegido: los servicios, el largo del cabello o tipo de vehículo y, si se pidió, la placa
typedef ServicePick = ({List<ShopService> services, String? kind, String? plate});

/// LA hoja para agregar, quitar o cambiar servicios en el local (0.18.15): en una cita
/// (antes de llegar, o al llegar si viene «Sin definir») y en un trabajo del tablero.
/// Precio y duración se recalculan al elegir. En el salón aquí se elige el largo.
class ServicePickerSheet extends StatefulWidget {
  final String businessId;
  final ServiceTemplate template;
  final Set<String> selected;

  /// Los que ya empezaron o terminaron: no se pueden quitar
  final Set<String> locked;
  final String? kind;
  final bool allowEmpty;
  final String action;

  /// Mostrar el largo o el tipo de vehículo. En la cita no se guarda: se elige al llegar.
  final bool showKinds;

  /// Pedir la placa (o el serial): al llegar una cita (0.18.32)
  final bool askIdentifier;
  final String? plate;

  const ServicePickerSheet({
    super.key,
    required this.businessId,
    required this.template,
    this.selected = const {},
    this.locked = const {},
    this.kind,
    this.allowEmpty = false,
    required this.action,
    this.showKinds = true,
    this.askIdentifier = false,
    this.plate,
  });

  static Future<ServicePick?> show(
    BuildContext context, {
    required String businessId,
    required ServiceTemplate template,
    required String title,
    String? subtitle,
    Set<String> selected = const {},
    Set<String> locked = const {},
    String? kind,
    bool allowEmpty = false,
    String action = 'Guardar servicios',
    bool showKinds = true,
    bool askIdentifier = false,
    String? plate,
  }) =>
      AppSidePanel.show<ServicePick>(
        context: context,
        title: title,
        subtitle: subtitle,
        builder: (_) => ServicePickerSheet(
          businessId: businessId,
          template: template,
          selected: selected,
          locked: locked,
          kind: kind,
          allowEmpty: allowEmpty,
          action: action,
          showKinds: showKinds,
          askIdentifier: askIdentifier,
          plate: plate,
        ),
      );

  @override
  State<ServicePickerSheet> createState() => _ServicePickerSheetState();
}

class _ServicePickerSheetState extends State<ServicePickerSheet> {
  List<ShopService>? _all;
  late final Set<String> _chosen = {...widget.selected, ...widget.locked};
  late String? _kind = widget.showKinds ? widget.kind : null;

  late final _plate = TextEditingController(text: widget.plate ?? '');

  /// Por qué no se puede guardar: aquí mismo, porque un aviso abajo lo tapa la hoja
  String? _error;

  ServiceTemplate get _t => widget.template;

  @override
  void dispose() {
    _plate.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    ServicesRepository.instance.servicesHere(widget.businessId).then((all) {
      if (mounted) setState(() => _all = all);
    });
  }

  List<ShopService> get _offered => [
        for (final s in _all ?? const <ShopService>[])
          if (!widget.showKinds || !_t.kindsRequired || _kind == null || s.offeredFor(_kind) || _chosen.contains(s.id)) s,
      ];

  List<ShopService> get _picked => [
        for (final s in _offered)
          if (_chosen.contains(s.id)) s,
      ];

  String _priceOf(ShopService s) {
    if (_kind == null && s.prices.isNotEmpty) {
      return 'desde ${CurrencyFormatter.format(s.prices.values.reduce((a, b) => a < b ? a : b))}';
    }
    return CurrencyFormatter.format(ServicesRepository.linePrice(s, _kind));
  }

  void _save() {
    final picked = _picked;
    if (picked.isEmpty && !widget.allowEmpty) {
      setState(() => _error = 'Elige al menos un servicio.');
      return;
    }
    if (widget.showKinds && _t.kindsRequired && _kind == null) {
      setState(() => _error = 'Elige el tipo de vehículo: de eso dependen los precios.');
      return;
    }
    // Sin precio para ese tipo se cobraría uno que no es (0.18.32)
    final missing = widget.showKinds && _t.kindsRequired && (widget.askIdentifier || _kind != widget.kind)
        ? [for (final s in picked) if (!s.offeredFor(_kind)) s.name]
        : const <String>[];
    if (missing.isNotEmpty) {
      setState(() => _error = '${missing.join(' y ')}: no se hace en ${_t.vehicleLabel(_kind)}. Quítalo o cambia el tipo.');
      return;
    }
    Navigator.pop(context, (services: picked, kind: _kind, plate: widget.askIdentifier ? _plate.text : null));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final all = _all;
    if (all == null) {
      return const Padding(padding: EdgeInsets.all(AppSpace.xl), child: Center(child: CircularProgressIndicator()));
    }
    final picked = _picked;
    final total = picked.fold<double>(0, (t, s) => t + ServicesRepository.linePrice(s, _kind));
    final minutes = picked.fold<int>(0, (t, s) => t + (s.durationMin ?? 30));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.askIdentifier) ...[
          IdentifierField(template: _t, controller: _plate, autofocus: (widget.plate ?? '').isEmpty, fieldKey: const ValueKey('arrive-plate')),
          const SizedBox(height: AppSpace.lg),
        ],
        if (widget.showKinds && _t.usesVehicleKinds) ...[
          Text(_t.kindsTitle, style: AppText.small(context, weight: FontWeight.w700, color: c.ink)),
          const SizedBox(height: AppSpace.xs),
          Wrap(
            spacing: AppSpace.xs,
            runSpacing: AppSpace.xs,
            children: [
              for (final k in _t.vehicleKinds)
                ChoiceChip(
                  label: Text(k.label),
                  selected: _kind == k.code,
                  onSelected: (_) => setState(
                      () => _kind = !_t.kindsAreVehicles && widget.kind == null && _kind == k.code ? null : k.code),
                ),
            ],
          ),
          const SizedBox(height: AppSpace.md),
        ],
        Text('Servicios', style: AppText.small(context, weight: FontWeight.w700, color: c.ink)),
        const SizedBox(height: AppSpace.xs),
        if (all.isEmpty)
          Text('Primero agrega servicios en Precios.', style: AppText.small(context))
        else
          Wrap(
            spacing: AppSpace.xs,
            runSpacing: AppSpace.xs,
            children: [
              for (final s in _offered)
                Tooltip(
                  message: widget.locked.contains(s.id) ? 'Ya empezó: no se puede quitar' : '',
                  child: FilterChip(
                    label: Text('${s.name} · ${_priceOf(s)}'),
                    selected: _chosen.contains(s.id),
                    onSelected: widget.locked.contains(s.id)
                        ? null
                        : (v) => setState(() => v ? _chosen.add(s.id) : _chosen.remove(s.id)),
                  ),
                ),
            ],
          ),
        const SizedBox(height: AppSpace.md),
        Text(
          picked.isEmpty
              ? 'Sin servicios: queda «Sin definir».'
              : 'Total ${CurrencyFormatter.format(total)} · unos $minutes min',
          style: AppText.body(context, weight: FontWeight.w700),
        ),
        if (_error != null) Text(_error!, style: AppText.body(context, color: c.danger)),
        const SizedBox(height: AppSpace.lg),
        FilledButton(onPressed: _save, child: Text(widget.action)),
      ],
    );
  }
}
