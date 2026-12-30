import 'dart:math' as math;

import '../models/service_models.dart';
import 'service_times.dart';
import '../models/work_schedule.dart';
import '../../../core/utils/business_clock.dart';

/// Estado de un empleado en el día
enum StaffState {
  /// Aún no se marcó si vino
  notMarked,

  /// Marcado como «No vino»
  absent,

  /// Vino y está libre
  available,

  /// Tiene todos los servicios que puede hacer a la vez
  busy,

  /// En pausa (almuerzo, permiso)
  paused,

  /// Ya se fue
  left;

  String get label => switch (this) {
        notMarked => 'Sin marcar',
        absent => 'No vino',
        available => 'Disponible',
        busy => 'Ocupado',
        paused => 'En pausa',
        left => 'Salió',
      };
}

/// Un servicio de un trabajo: la orden y la posición del servicio en ella
typedef LineRef = ({WorkOrder order, int index});

/// Reglas del tablero de Servicios (0.12.0), sin pantallas ni base de datos:
///
///   • Ningún servicio empieza sin un empleado que haya venido hoy, esté libre y
///     esté habilitado para ese servicio.
///   • Un empleado hace hasta [ServiceBoard.defaultMax] servicios a la vez (0.13.1);
///     con «Más de dos servicios a la vez» no hay límite.
///   • Si no hay nadie libre, el servicio queda en cola por orden de llegada.
///   • Cuando alguien se libera, se le sugiere el primer servicio de la cola que
///     puede hacer (el cajero confirma).
class ServiceBoard {
  /// How long a job has been waiting, short: «ahora», «hace 40 min», «hace 3 h»,
  /// «hace 2 días» (0.18.15; before it said «hace 1513 min»)
  static String waited(int minutes) {
    if (minutes < 1) return 'ahora';
    if (minutes < 60) return 'hace $minutes min';
    if (minutes < 24 * 60) return 'hace ${minutes ~/ 60} h';
    final days = minutes ~/ (24 * 60);
    return days == 1 ? 'hace 1 día' : 'hace $days días';
  }

  final List<WorkOrder> orders;
  final List<StaffMember> staff;
  final List<ShopService> services;

  /// Asistencia de hoy por empleado
  final Map<String, StaffAttendance> attendance;

  /// Servicios a la vez por empleado; null = sin límite («Más de dos servicios a la vez»)
  final int? maxPerStaff;

  /// Horario del negocio (para quien no tiene uno propio)
  final WorkSchedule? globalSchedule;

  /// Lo que se demora cada servicio en promedio (0.18.33)
  final ServiceTimes times;

  /// Límite normal (decisión del dueño, 11 nov 2026)
  static const defaultMax = 2;

  ServiceBoard({
    required this.orders,
    required this.staff,
    required this.services,
    required List<StaffAttendance> attendance,
    this.maxPerStaff = defaultMax,
    this.globalSchedule,
    this.times = ServiceTimes.none,
  }) : attendance = {for (final a in attendance) a.staffId: a};

  ShopService? serviceOf(String serviceId) {
    for (final s in services) {
      if (s.id == serviceId) return s;
    }
    return null;
  }

  StaffMember? staffOf(String staffId) {
    for (final s in staff) {
      if (s.id == staffId) return s;
    }
    return null;
  }

  /// Servicios que el empleado está haciendo ahora
  List<LineRef> activeLinesOf(String staffId) => [
        for (final o in orders)
          if (o.isOpen)
            for (var i = 0; i < o.lines.length; i++)
              if (o.lines[i].isInProgress && o.lines[i].staffIds.contains(staffId)) (order: o, index: i),
      ];

  /// El primer servicio que el empleado está haciendo ahora (si hay)
  LineRef? activeLineOf(String staffId) => activeLinesOf(staffId).firstOrNull;

  /// Puede tomar otro servicio sin pasar su límite
  bool hasRoom(String staffId) => maxPerStaff == null || activeLinesOf(staffId).length < maxPerStaff!;

  StaffState stateOf(String staffId) {
    final a = attendance[staffId];
    if (a == null) return StaffState.notMarked;
    if (a.isAbsent) return StaffState.absent;
    if (a.hasLeft) return StaffState.left;
    if (!hasRoom(staffId)) return StaffState.busy;
    if (a.onPause) return StaffState.paused;
    return StaffState.available;
  }

  /// Vino, no se ha ido, no está en pausa y le cabe otro servicio
  bool isFree(String staffId) => stateOf(staffId) == StaffState.available;

  /// Horario de un empleado: el propio o, si no tiene, el del negocio
  WorkSchedule? scheduleOf(String staffId) => WorkSchedule.decode(staffOf(staffId)?.schedule) ?? globalSchedule;

  /// Está trabajando (llegó y no se ha ido) por fuera de su turno: solo se avisa
  bool outOfShift(String staffId, DateTime now) {
    final schedule = scheduleOf(staffId);
    if (schedule == null || schedule.isEmpty) return false;
    final a = attendance[staffId];
    if (a == null || a.isAbsent || a.hasLeft) return false;
    final state = schedule.stateAt(now);
    return state == ShiftState.dayOff || state == ShiftState.before || state == ShiftState.after;
  }

  /// Aviso del turno (solo avisa, no bloquea): fuera de turno o tarde. null = nada que decir
  String? shiftWarning(String staffId, DateTime now) {
    final schedule = scheduleOf(staffId);
    if (schedule == null || schedule.isEmpty) return null;
    final shift = schedule.on(now);
    final m = now.hour * 60 + now.minute;
    if (outOfShift(staffId, now)) {
      if (shift == null) return 'Hoy no le toca: está fuera de turno';
      if (m < shift.start) return 'Fuera de turno: entra a las ${ShiftTime.clock(shift.start)}';
      return 'Terminó su turno a las ${ShiftTime.clock(shift.end)}';
    }
    // 15 minutos de margen antes de avisar que no ha llegado
    if (stateOf(staffId) == StaffState.notMarked && shift != null && m >= shift.start + 15 && m < shift.end) {
      return 'Debía llegar a las ${ShiftTime.clock(shift.start)}';
    }
    return null;
  }

  /// Está habilitado para hacer ese servicio
  bool canDo(String staffId, String serviceId) {
    final service = serviceOf(serviceId);
    // Un servicio que ya no está en el catálogo lo puede hacer cualquiera
    return service == null || service.doneBy(staffId);
  }

  /// Quiénes pueden empezar este servicio ahora; primero los que no están haciendo nada (0.18.31)
  List<StaffMember> eligibleFor(WorkOrder order, int index) {
    final line = order.lines[index];
    final able = [
      for (final s in staff)
        if (s.isActive && isFree(s.id) && canDo(s.id, line.serviceId)) s,
    ];
    return [
      for (final s in able) if (activeLinesOf(s.id).isEmpty) s,
      for (final s in able) if (activeLinesOf(s.id).isNotEmpty) s,
    ];
  }

  /// Por qué no se puede empezar un servicio con ese empleado; null si sí se puede
  String? whyNotStart(WorkOrder order, int index, String staffId) {
    final line = order.lines[index];
    if (!line.isPending) return 'Ese servicio ya empezó.';
    // 0.14.0: el presupuesto se aprueba antes de empezar
    if (order.extra.awaitingApproval) return 'Falta que el cliente apruebe el presupuesto.';
    final person = staffOf(staffId);
    final name = person?.name ?? 'Esa persona';
    if (person == null || !person.isActive) return '$name ya no está en el equipo.';
    if (!canDo(staffId, line.serviceId)) return '$name no hace ${line.name}.';
    return switch (stateOf(staffId)) {
      StaffState.notMarked => 'Primero marca la llegada de $name en Empleados.',
      StaffState.absent => '$name no vino hoy.',
      StaffState.left => '$name ya se fue.',
      StaffState.paused => '$name está en pausa.',
      StaffState.busy => maxPerStaff == null
          ? '$name ya está haciendo otro servicio.'
          : '$name ya tiene $maxPerStaff servicios a la vez. Si hay mucha cola, enciende «Más de dos servicios a la vez» en Empleados.',
      StaffState.available => null,
    };
  }

  /// Servicios pendientes de todos los trabajos abiertos, por orden de llegada
  List<LineRef> get queue {
    final open = orders.where((o) => o.isOpen && o.status != WorkOrder.ready).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return [
      for (final o in open)
        for (var i = 0; i < o.lines.length; i++)
          if (o.lines[i].isPending) (order: o, index: i),
    ];
  }

  /// Puesto en la cola de un trabajo (1 = el siguiente); null si no tiene pendientes
  int? turnOf(WorkOrder order) {
    final ids = <String>[];
    for (final ref in queue) {
      if (!ids.contains(ref.order.id)) ids.add(ref.order.id);
    }
    final i = ids.indexOf(order.id);
    return i < 0 ? null : i + 1;
  }

  /// Lo primero de la cola que este empleado puede hacer ahora
  LineRef? suggestionFor(String staffId) {
    if (!isFree(staffId)) return null;
    for (final ref in queue) {
      if (canDo(staffId, ref.order.lines[ref.index].serviceId)) return ref;
    }
    return null;
  }

  /// Lo que se demora un servicio: el promedio real de ese tipo de vehículo (0.18.33) o,
  /// si todavía no hay, la duración puesta a mano; null = no se sabe
  int? knownDurationOf(WorkOrderLine line, {String? kind}) =>
      times.of(line.serviceId, kind) ?? serviceOf(line.serviceId)?.durationMin;

  int durationOf(WorkOrderLine line, {String? kind}) => knownDurationOf(line, kind: kind) ?? 20;

  /// Minutos que le faltan a un servicio en proceso. El que ya se pasó no está por
  /// terminar «en 0 minutos»: se cuentan [overtime]
  int remainingOf(WorkOrderLine line, DateTime now, {String? kind}) {
    final total = durationOf(line, kind: kind);
    if (!line.isInProgress || line.startedAt == null) return total;
    final left = total - now.difference(line.startedAt!).inMinutes;
    return left <= 0 ? overtime : left;
  }

  static const overtime = 5;

  /// Servicio en proceso que ya pasó su duración: minutos de más, o null. Frente al
  /// promedio se da un margen, porque la mitad de los trabajos se demoran un poco más
  int? delayOf(WorkOrderLine line, DateTime now, {String? kind}) {
    if (!line.isInProgress || line.startedAt == null) return null;
    final total = durationOf(line, kind: kind);
    final over = now.difference(line.startedAt!).inMinutes - total;
    final margin = times.of(line.serviceId, kind) == null ? 0 : math.max(5, total ~/ 4);
    return over > margin ? over : null;
  }

  /// Cada cuánto se vuelve a preguntar después de «Falta un poco»
  static const askEvery = Duration(minutes: 15);

  /// Lo que se pasó bastante de su tiempo (0.18.33): la app pregunta si ya terminó, nunca
  /// lo marca sola. Sin saber cuánto se demora no se pregunta
  List<LineRef> overdue(DateTime now) => [
        for (final o in orders)
          if (o.isOpen)
            for (final (i, l) in o.lines.indexed)
              if (_wayOver(l, o.vehicleKind, now) && !(l.askAgainAt?.isAfter(now) ?? false)) (order: o, index: i),
      ];

  /// Se pasó una vez y media de su tiempo, y al menos 15 minutos
  bool _wayOver(WorkOrderLine l, String? kind, DateTime now) {
    final total = knownDurationOf(l, kind: kind);
    if (!l.isInProgress || l.startedAt == null || total == null) return false;
    return now.difference(l.startedAt!).inMinutes >= math.max(total * 3 ~/ 2, total + 15);
  }

  /// Espera aproximada en minutos hasta que empiece el primer servicio pendiente de un
  /// trabajo. null si no hay nadie hoy que lo haga.
  int? estimatedWait(WorkOrder order, {DateTime? now}) => _plan(now ?? appNow()).starts[order.id];

  /// Entre qué horas termina un trabajo (0.18.33); null si no se puede decir: falta gente,
  /// aprobar el presupuesto o saber cuánto se demora, ya se pasó bastante o tiene su propia
  /// fecha de entrega
  ({DateTime from, DateTime to})? finishRange(WorkOrder order, {DateTime? now}) {
    if (!order.isOpen || order.allDone || order.extra.awaitingApproval || order.extra.dueAt != null) return null;
    if (order.lines.any((l) => !l.isDone && knownDurationOf(l, kind: order.vehicleKind) == null)) return null;
    final at = now ?? appNow();
    // Ya se pasó bastante: cualquier hora sería inventada
    if (order.lines.any((l) => _wayOver(l, order.vehicleKind, at))) return null;
    final plan = _plan(at);
    final minutes = plan.ends[order.id];
    if (minutes == null || plan.stuck.contains(order.id) || minutes > 8 * 60) return null;
    // De 5 en 5 minutos: una hora exacta promete más de lo que se sabe
    final end = DateTime(at.year, at.month, at.day, at.hour, at.minute + minutes);
    final from = end.subtract(Duration(minutes: end.minute % 5));
    final start = from.isAfter(at) ? from : from.add(const Duration(minutes: 5));
    return (from: start, to: start.add(Duration(minutes: math.max(10, (minutes / 25).ceil() * 5))));
  }

  /// El turno que le tocaría a quien llegue ahora (0.18.31)
  int get nextTurn => {for (final r in queue) r.order.id}.length + 1;

  /// Espera aproximada de quien llegue ahora, para lo que va a pedir; null si no hay nadie
  /// trabajando hoy que lo haga
  int? waitForNext({DateTime? now, Iterable<String> serviceIds = const []}) {
    final free = _plan(now ?? appNow()).free;
    final able = [
      for (final MapEntry(:key, :value) in free.entries)
        if (serviceIds.isEmpty || serviceIds.any((s) => canDo(key, s))) value,
    ];
    return able.isEmpty ? null : able.reduce(math.min);
  }

  /// Reparte la cola entre quienes trabajan hoy, en orden de llegada y según lo que hace
  /// cada uno (0.18.33), de a un servicio por persona. Los servicios de un mismo trabajo
  /// van uno detrás de otro. Todo en minutos desde [at]
  ({Map<String, int> starts, Map<String, int> ends, Set<String> stuck, Map<String, int> free}) _plan(DateTime at) {
    final free = {for (final s in staff) if (s.isActive && (attendance[s.id]?.canWork ?? false)) s.id: 0};
    final starts = <String, int>{}, ends = <String, int>{}, stuck = <String>{};
    for (final o in orders) {
      if (!o.isOpen) continue;
      for (final l in o.lines) {
        if (!l.isInProgress) continue;
        final left = remainingOf(l, at, kind: o.vehicleKind);
        ends[o.id] = math.max(ends[o.id] ?? 0, left);
        for (final id in l.staffIds) {
          if (free.containsKey(id)) free[id] = math.max(free[id]!, left);
        }
      }
    }
    for (final r in queue) {
      final line = r.order.lines[r.index], id = r.order.id;
      final ready = ends[id] ?? 0;
      String? who;
      for (final s in free.keys) {
        if (canDo(s, line.serviceId) && (who == null || math.max(free[s]!, ready) < math.max(free[who]!, ready))) who = s;
      }
      if (who == null) {
        stuck.add(id);
        continue;
      }
      final start = math.max(free[who]!, ready);
      starts.putIfAbsent(id, () => start);
      free[who] = ends[id] = start + durationOf(line, kind: r.order.vehicleKind);
    }
    return (starts: starts, ends: ends, stuck: stuck, free: free);
  }

  /// Lo que puede empezar ya: a cada persona libre, lo primero de la cola que hace, sin
  /// repetir (0.18.31). El cajero confirma.
  List<({StaffMember staff, LineRef ref})> get nextStarts {
    final used = <String>{};
    final out = <({StaffMember staff, LineRef ref})>[];
    for (final ref in queue) {
      if (ref.order.extra.awaitingApproval) continue;
      final who = eligibleFor(ref.order, ref.index).where((s) => !used.contains(s.id)).firstOrNull;
      if (who == null) continue;
      used.add(who.id);
      out.add((staff: who, ref: ref));
    }
    return out;
  }

  /// Hay servicios esperando y nadie libre que pueda hacerlos
  bool get queueBlocked =>
      queue.isNotEmpty && !queue.any((ref) => eligibleFor(ref.order, ref.index).isNotEmpty);
}
