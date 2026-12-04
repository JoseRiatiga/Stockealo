import 'dart:convert';

/// Un turno: de [start] a [end], en minutos desde la medianoche (8:00 a. m. = 480).
/// Puede tener un descanso (almuerzo, 0.18.15) de [breakStart] a [breakEnd].
class ShiftTime {
  final int start;
  final int end;
  final int? breakStart;
  final int? breakEnd;

  const ShiftTime(this.start, this.end, {this.breakStart, this.breakEnd});

  bool get hasBreak => breakStart != null && breakEnd != null && breakStart! < breakEnd!;

  bool contains(int minute) => minute >= start && minute < end;

  /// ¿Algo de [from] a [to] (minutos del día) cabe en el turno sin tocar el descanso?
  bool fits(int from, int to) {
    if (from < start || to > end) return false;
    if (hasBreak && from < breakEnd! && to > breakStart!) return false;
    return true;
  }

  /// El mismo turno con otro descanso (null = sin descanso)
  ShiftTime withBreak(int? from, int? to) => ShiftTime(start, end, breakStart: from, breakEnd: to);

  /// Another entry or exit time, keeping the lunch. Null if the exit is not after the
  /// entry or the lunch would fall outside the shift.
  ShiftTime? moved({int? start, int? end}) {
    final next = ShiftTime(start ?? this.start, end ?? this.end, breakStart: breakStart, breakEnd: breakEnd);
    if (next.end <= next.start) return null;
    if (next.hasBreak && (next.breakStart! < next.start || next.breakEnd! > next.end)) return null;
    return next;
  }

  /// The same shift with lunch from [from] to [to] (both null = no lunch). Null if the
  /// lunch does not end after it starts or falls outside the shift.
  ShiftTime? withLunch(int? from, int? to) {
    if (from == null || to == null) return ShiftTime(start, end);
    if (to <= from || from < start || to > end) return null;
    return withBreak(from, to);
  }

  /// One hour of lunch from 12:00 p. m. (or from the entry, if later); null if it does not fit
  ShiftTime? get suggestedLunch {
    final from = start > 720 ? start : 720;
    return withLunch(from, from + 60);
  }

  static String clock(int minutes) {
    final h24 = minutes ~/ 60, m = minutes % 60;
    final h = h24 % 12 == 0 ? 12 : h24 % 12;
    return '$h:${m.toString().padLeft(2, '0')} ${h24 < 12 ? 'a. m.' : 'p. m.'}';
  }

  String get label =>
      '${clock(start)} – ${clock(end)}${hasBreak ? ' (almuerzo ${clock(breakStart!)} – ${clock(breakEnd!)})' : ''}';

  List<int> toJson() => [start, end, if (hasBreak) ...[breakStart!, breakEnd!]];

  @override
  bool operator ==(Object other) =>
      other is ShiftTime && other.start == start && other.end == end && other.breakStart == breakStart && other.breakEnd == breakEnd;

  @override
  int get hashCode => Object.hash(start, end, breakStart, breakEnd);
}

/// Cómo está un empleado frente a su turno en un momento
enum ShiftState {
  /// No tiene horario (ni propio ni del negocio)
  none,

  /// Hoy no le toca
  dayOff,

  /// Todavía no empieza su turno
  before,

  /// Está en su turno
  during,

  /// Ya terminó su turno
  after,
}

/// Horario de trabajo (0.13.1): qué días y de qué hora a qué hora. Puede ser el del
/// negocio (para todos) o el propio de un empleado, que reemplaza al del negocio.
/// Fuera del turno solo se avisa; no se bloquea (decisión del dueño, 11 nov 2026).
class WorkSchedule {
  /// Por día de la semana: 1 = lunes … 7 = domingo. Un día que no está = no trabaja.
  final Map<int, ShiftTime> days;

  const WorkSchedule(this.days);

  static const dayNames = ['Lun', 'Mar', 'Mié', 'Jue', 'Vie', 'Sáb', 'Dom'];

  /// De lunes a sábado, de 8:00 a. m. a 6:00 p. m. (para empezar a editar)
  static const typical = WorkSchedule({
    1: ShiftTime(480, 1080), 2: ShiftTime(480, 1080), 3: ShiftTime(480, 1080),
    4: ShiftTime(480, 1080), 5: ShiftTime(480, 1080), 6: ShiftTime(480, 1080),
  });

  bool get isEmpty => days.isEmpty;

  ShiftTime? on(DateTime d) => days[d.weekday];

  ShiftState stateAt(DateTime t) {
    if (days.isEmpty) return ShiftState.none;
    final shift = on(t);
    if (shift == null) return ShiftState.dayOff;
    final m = t.hour * 60 + t.minute;
    if (m < shift.start) return ShiftState.before;
    if (m >= shift.end) return ShiftState.after;
    return ShiftState.during;
  }

  /// En palabras: «Lun a sáb · 8:00 a. m. – 6:00 p. m.», o día por día si cambian
  String describe() {
    if (days.isEmpty) return 'Sin horario';
    final keys = days.keys.toList()..sort();
    final same = days.values.toSet().length == 1;
    final consecutive = keys.last - keys.first + 1 == keys.length;
    if (same) {
      final when = keys.length == 1
          ? dayNames[keys.first - 1]
          : consecutive
              ? '${dayNames[keys.first - 1]} a ${dayNames[keys.last - 1].toLowerCase()}'
              : keys.map((d) => dayNames[d - 1]).join(', ');
      return '$when · ${days[keys.first]!.label}';
    }
    return keys.map((d) => '${dayNames[d - 1]} ${days[d]!.label}').join(' · ');
  }

  /// Cada día: [inicio, fin] o, con almuerzo, [inicio, fin, inicio_almuerzo, fin_almuerzo]
  /// (las apps viejas leen solo los dos primeros números)
  String encode() => jsonEncode({for (final e in days.entries) '${e.key}': e.value.toJson()});

  static WorkSchedule? decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final days = <int, ShiftTime>{};
      for (final e in map.entries) {
        final v = e.value as List;
        days[int.parse(e.key)] = ShiftTime((v[0] as num).toInt(), (v[1] as num).toInt(),
            breakStart: v.length >= 4 ? (v[2] as num).toInt() : null, breakEnd: v.length >= 4 ? (v[3] as num).toInt() : null);
      }
      return WorkSchedule(days);
    } catch (_) {
      return null;
    }
  }
}
