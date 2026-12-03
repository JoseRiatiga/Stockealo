import 'package:flutter/material.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../data/booking_service.dart';

/// Tienda en línea › Horario y pedidos › Reservas en línea (0.18.15): confirmar solas o
/// no, la anticipación, el límite de días y el tiempo de «Lo decido en el local».
/// Devuelve los ajustes elegidos con «Guardar reservas»; null = cancelar. Guardar es
/// aparte del resto de la tienda porque desde ese momento la nube exige estas reglas.
class BookingSettingsSheet extends StatefulWidget {
  final BookingRules initial;

  /// Hay algún horario (del negocio o de un empleado). Sin horario la tienda no ofrece horas.
  final bool hasSchedule;

  const BookingSettingsSheet({super.key, required this.initial, required this.hasSchedule});

  static Future<BookingRules?> show(BuildContext context, {required BookingRules initial, required bool hasSchedule}) =>
      AppSidePanel.show<BookingRules>(
        context: context,
        title: 'Reservas en línea',
        subtitle: 'Cómo reciben citas tus clientes desde la tienda.',
        builder: (_) => BookingSettingsSheet(initial: initial, hasSchedule: hasSchedule),
      );

  @override
  State<BookingSettingsSheet> createState() => _BookingSettingsSheetState();
}

class _BookingSettingsSheetState extends State<BookingSettingsSheet> {
  late BookingRules _rules = widget.initial;

  static const _leads = [0, 30, 60, 120, 180, 1440];
  static const _limits = [7, 15, 30, 60, 90];
  static const _openTimes = [15, 30, 45, 60, 90];

  /// Las opciones, con el valor guardado aunque no esté en la lista
  static List<int> _with(List<int> options, int value) => ({...options, value}.toList()..sort());

  Widget _choice(String label, String help, int value, List<int> options, String Function(int) text, ValueChanged<int> onChanged) =>
      Padding(
        padding: const EdgeInsets.only(bottom: AppSpace.md),
        child: DropdownButtonFormField<int>(
          initialValue: value,
          isExpanded: true,
          decoration: InputDecoration(labelText: label, helperText: help, helperMaxLines: 3),
          items: [for (final o in _with(options, value)) DropdownMenuItem(value: o, child: Text(text(o)))],
          onChanged: (v) => v == null ? null : onChanged(v),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!widget.hasSchedule)
          Container(
            margin: const EdgeInsets.only(bottom: AppSpace.md),
            padding: const EdgeInsets.all(AppSpace.md),
            decoration: BoxDecoration(
              color: c.warning.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.card),
              border: Border.all(color: c.warning),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_outlined, color: c.warning),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    'Tu negocio no tiene horario, ni tus empleados. Al guardar, la tienda no ofrecerá horas '
                    'hasta que lo pongas en Servicios › Empleados.',
                    style: AppText.small(context, color: c.ink),
                  ),
                ),
              ],
            ),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _rules.autoConfirm,
          onChanged: (v) => setState(() => _rules = _rules.copyWith(autoConfirm: v)),
          title: Text('Confirmar las reservas automáticamente', style: AppText.body(context, weight: FontWeight.w600)),
          subtitle: Text(BookingRules.autoConfirmHelp(_rules.autoConfirm), style: AppText.small(context)),
        ),
        const SizedBox(height: AppSpace.md),
        _choice(
          'Anticipación',
          'Lo mínimo que falta para la cita cuando el cliente reserva.',
          _rules.leadMin,
          _leads,
          (m) => m == 0 ? 'Sin anticipación' : BookingRules.minutesText(m),
          (v) => setState(() => _rules = _rules.copyWith(leadMin: v)),
        ),
        _choice(
          'Reservar hasta',
          'Cuántos días hacia adelante muestra el calendario.',
          _rules.maxDays,
          _limits,
          (d) => '$d días',
          (v) => setState(() => _rules = _rules.copyWith(maxDays: v)),
        ),
        _choice(
          'Tiempo de «Lo decido en el local»',
          'Lo que aparta una cita sin servicio: el cliente elige al llegar.',
          _rules.openMin,
          _openTimes,
          BookingRules.minutesText,
          (v) => setState(() => _rules = _rules.copyWith(openMin: v)),
        ),
        const SizedBox(height: AppSpace.sm),
        FilledButton(onPressed: () => Navigator.pop(context, _rules), child: const Text('Guardar reservas')),
      ],
    );
  }
}
