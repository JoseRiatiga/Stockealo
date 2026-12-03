import 'package:flutter/material.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../models/work_schedule.dart';

/// LA hoja para editar un horario (del negocio o de un empleado), día por día.
/// Devuelve el horario nuevo; uno vacío ([WorkSchedule.isEmpty]) = quitarlo; null = cancelar.
/// Con [lunch] (0.18.15, horario del empleado en Servicios) cada día puede tener almuerzo;
/// el horario de acceso de Ajustes › Equipo no lo usa.
class ScheduleEditor extends StatefulWidget {
  final WorkSchedule initial;
  final String removeLabel;
  final bool lunch;

  const ScheduleEditor({super.key, required this.initial, required this.removeLabel, this.lunch = false});

  static Future<WorkSchedule?> show(
    BuildContext context, {
    required String title,
    String? subtitle,
    WorkSchedule? initial,
    String removeLabel = 'Quitar horario',
    bool lunch = false,
  }) =>
      AppSheet.show<WorkSchedule>(
        context: context,
        title: title,
        subtitle: subtitle,
        builder: (_) => ScheduleEditor(initial: initial ?? WorkSchedule.typical, removeLabel: removeLabel, lunch: lunch),
      );

  @override
  State<ScheduleEditor> createState() => _ScheduleEditorState();
}

class _ScheduleEditorState extends State<ScheduleEditor> {
  late final Map<int, ShiftTime> _days = {
    // Sin almuerzo en este horario (acceso): no se guarda uno escondido
    for (final e in widget.initial.days.entries) e.key: widget.lunch ? e.value : e.value.withLunch(null, null)!,
  };

  /// Para encender un día se copia el último turno usado
  ShiftTime get _lastShift => _days.isEmpty ? const ShiftTime(480, 1080) : _days.values.last;

  Future<int?> _time(int current, String help) async {
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current ~/ 60 % 24, minute: current % 60),
      helpText: help,
    );
    return t == null ? null : t.hour * 60 + t.minute;
  }

  Future<void> _pick(int day, bool start) async {
    final shift = _days[day]!;
    final m = await _time(start ? shift.start : shift.end, start ? 'Entra a las' : 'Sale a las');
    if (m == null || !mounted) return;
    final next = start ? shift.moved(start: m) : shift.moved(end: m);
    if (next == null) {
      AppToast.showWarning(
          context,
          shift.hasBreak
              ? 'El almuerzo debe quedar dentro del turno, y la salida después de la entrada.'
              : 'La hora de salida debe ser después de la de entrada.');
      return;
    }
    setState(() => _days[day] = next);
  }

  void _addLunch(int day) {
    final next = _days[day]!.suggestedLunch;
    if (next == null) {
      AppToast.showWarning(context, 'El turno de ese día es muy corto para un almuerzo de una hora.');
      return;
    }
    setState(() => _days[day] = next);
  }

  Future<void> _pickLunch(int day, bool start) async {
    final shift = _days[day]!;
    final m = await _time(start ? shift.breakStart! : shift.breakEnd!, start ? 'Sale a almorzar' : 'Vuelve del almuerzo');
    if (m == null || !mounted) return;
    final next = start ? shift.withLunch(m, shift.breakEnd) : shift.withLunch(shift.breakStart, m);
    if (next == null) {
      AppToast.showWarning(context, 'El almuerzo debe quedar dentro del turno y terminar después de empezar.');
      return;
    }
    setState(() => _days[day] = next);
  }

  void _copyToAll(int day) {
    final shift = _days[day]!;
    setState(() {
      for (final d in _days.keys.toList()) {
        _days[d] = shift;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var d = 1; d <= 7; d++)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.xs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 84,
                  child: CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _days.containsKey(d),
                    onChanged: (on) => setState(() => on == true ? _days[d] = _lastShift : _days.remove(d)),
                    title: Text(WorkSchedule.dayNames[d - 1], style: AppText.body(context, weight: FontWeight.w600)),
                  ),
                ),
                Expanded(
                  child: _days.containsKey(d)
                      ? Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: AppSpace.xs,
                          children: [
                            OutlinedButton(onPressed: () => _pick(d, true), child: Text(ShiftTime.clock(_days[d]!.start))),
                            Text('a', style: AppText.small(context)),
                            OutlinedButton(onPressed: () => _pick(d, false), child: Text(ShiftTime.clock(_days[d]!.end))),
                            if (_days.length > 1)
                              IconButton(
                                tooltip: 'Usar esta hora en todos los días',
                                onPressed: () => _copyToAll(d),
                                icon: const Icon(Icons.copy_all_outlined, size: 18),
                              ),
                            if (widget.lunch) ..._lunch(d),
                          ],
                        )
                      : Padding(
                          padding: const EdgeInsets.only(top: AppSpace.sm),
                          child: Text('No trabaja', style: AppText.small(context, color: c.inkMuted)),
                        ),
                ),
              ],
            ),
          ),
        const SizedBox(height: AppSpace.md),
        FilledButton(
          onPressed: _days.isEmpty ? null : () => Navigator.pop(context, WorkSchedule(Map.of(_days))),
          child: const Text('Guardar horario'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, const WorkSchedule({})),
          child: Text(widget.removeLabel),
        ),
      ],
    );
  }

  /// «Almuerzo» para agregarlo, o sus horas con una X para quitarlo
  List<Widget> _lunch(int d) {
    final shift = _days[d]!;
    if (!shift.hasBreak) {
      return [
        TextButton.icon(
          onPressed: () => _addLunch(d),
          icon: const Icon(Icons.restaurant_outlined, size: 16),
          label: const Text('Almuerzo'),
        ),
      ];
    }
    return [
      Text('Almuerza', style: AppText.small(context)),
      OutlinedButton(onPressed: () => _pickLunch(d, true), child: Text(ShiftTime.clock(shift.breakStart!))),
      Text('a', style: AppText.small(context)),
      OutlinedButton(onPressed: () => _pickLunch(d, false), child: Text(ShiftTime.clock(shift.breakEnd!))),
      IconButton(
        tooltip: 'Quitar el almuerzo',
        onPressed: () => setState(() => _days[d] = shift.withLunch(null, null)!),
        icon: const Icon(Icons.close, size: 18),
      ),
    ];
  }
}
