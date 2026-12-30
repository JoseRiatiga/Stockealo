import 'package:flutter/material.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/choice_box.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../data/services_repository.dart';
import '../../models/service_models.dart';
import 'identifier_field.dart';
import 'service_form.dart';

/// «Corregir datos» de un trabajo que ya se recibió (0.18.32): placa, tipo, nombre y
/// WhatsApp. Si cambia el tipo, muestra el precio nuevo antes de guardar.
class CorrectDataSheet extends StatefulWidget {
  final WorkOrder order;
  final ServiceTemplate template;

  /// Los otros trabajos de Hoy, para avisar si esa placa ya está
  final List<WorkOrder> others;

  const CorrectDataSheet({super.key, required this.order, required this.template, this.others = const []});

  /// El trabajo ya corregido; null si se cerró sin guardar
  static Future<WorkOrder?> show(BuildContext context,
          {required WorkOrder order, required ServiceTemplate template, List<WorkOrder> others = const []}) =>
      AppSidePanel.show<WorkOrder>(
        context: context,
        title: 'Corregir datos',
        subtitle: 'Queda en Actividad quién lo cambió.',
        builder: (_) => CorrectDataSheet(order: order, template: template, others: others),
      );

  @override
  State<CorrectDataSheet> createState() => _CorrectDataSheetState();
}

class _CorrectDataSheetState extends State<CorrectDataSheet> {
  late final _plate = TextEditingController(text: widget.order.plate ?? '');
  late final _name = TextEditingController(text: widget.order.customerName ?? '');
  late final _phone = TextEditingController(text: widget.order.customerPhone ?? '');
  late String? _kind = widget.order.vehicleKind;
  List<ShopService>? _services;
  bool _saving = false;
  String? _error;

  ServiceTemplate get _t => widget.template;
  WorkOrder get _o => widget.order;

  @override
  void initState() {
    super.initState();
    ServicesRepository.instance.servicesHere(_o.businessId).then((list) {
      if (mounted) setState(() => _services = list);
    });
  }

  @override
  void dispose() {
    for (final c in [_plate, _name, _phone]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _samePlateHere {
    final plate = WorkOrder.normalizePlate(_plate.text);
    return plate.isNotEmpty && plate != _o.plate && widget.others.any((o) => o.id != _o.id && o.isOpen && o.plate == plate);
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await ServicesRepository.instance.correctData(_o,
          plate: _t.usesIdentifier ? _plate.text : (_o.plate ?? ''), kind: _kind, name: _name.text, phone: _phone.text, template: _t);
      if (mounted) Navigator.pop(context, saved);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e is StateError ? e.message : 'No se pudo guardar: $e';
      });
    }
  }

  /// Lo que se cobra con el tipo elegido, servicio por servicio
  Widget _newPrice(StockealoColors c) {
    final next = ServicesRepository.linesForKind(_o, _kind, _services!);
    final missing = _t.kindsRequired ? next.missing : const <String>[];
    final total = next.lines.fold(0.0, (t, l) => t + l.price);
    final kind = _t.vehicleLabel(_kind);
    return Container(
      key: const ValueKey('correct-price'),
      margin: const EdgeInsets.only(top: AppSpace.md),
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
          color: missing.isEmpty ? c.infoSoft : c.warningSoft, borderRadius: BorderRadius.circular(AppRadius.control)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: missing.isNotEmpty
            ? [
                Text('${missing.join(' y ')}: no se hace en $kind.', style: AppText.body(context, weight: FontWeight.w700)),
                Text(ServicesRepository.howToChange(_o, missing), style: AppText.small(context, color: c.ink)),
              ]
            : [
                Text(
                    total == _o.subtotal
                        ? 'El precio sigue igual: ${CurrencyFormatter.format(total)}'
                        : 'Antes ${CurrencyFormatter.format(_o.subtotal)}, ahora ${CurrencyFormatter.format(total)}',
                    style: AppText.body(context, weight: FontWeight.w700)),
                for (final l in next.lines)
                  Text('${l.name}: ${CurrencyFormatter.format(l.price)}', style: AppText.small(context, color: c.ink)),
                if (next.kept.isNotEmpty)
                  Text('${next.kept.join(' y ')} ya no está en Precios: sigue con su precio de antes.',
                      style: AppText.small(context, color: c.ink)),
              ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final changedKind = _kind != _o.vehicleKind;
    final blocked = changedKind &&
        (_services == null || (_t.kindsRequired && ServicesRepository.linesForKind(_o, _kind, _services!).missing.isNotEmpty));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_t.usesIdentifier) ...[
          IdentifierField(
              template: _t, controller: _plate, fieldKey: const ValueKey('correct-plate'), onChanged: (_) => setState(() {})),
          if (_samePlateHere)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.sm),
              child: Text('Ya hay otro trabajo en Hoy con ${WorkOrder.normalizePlate(_plate.text)}.',
                  style: AppText.small(context, weight: FontWeight.w600, color: c.warning)),
            ),
        ],
        if (_t.usesVehicleKinds) ...[
          FormLabel(_t.kindsTitle),
          ChoiceBoxes<String>(
            neutral: true,
            columns: 3,
            options: [for (final k in _t.vehicleKinds) (value: k.code, label: k.label, detail: null)],
            value: _kind,
            onChanged: (code) => setState(() => _kind = code),
          ),
          if (changedKind && _services != null) _newPrice(c),
        ],
        const SizedBox(height: AppSpace.lg),
        TextField(
          controller: _name,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(labelText: _t.usesIdentifier ? 'Nombre (opcional)' : 'Cliente'),
        ),
        const SizedBox(height: AppSpace.md),
        TextField(
          controller: _phone,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: 'WhatsApp (opcional)'),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.md),
            child: Text(_error!, style: AppText.body(context, color: c.danger)),
          ),
        const SizedBox(height: AppSpace.lg),
        FilledButton(onPressed: _saving || blocked ? null : _save, child: Text(_saving ? 'Guardando...' : 'Guardar')),
      ],
    );
  }
}
