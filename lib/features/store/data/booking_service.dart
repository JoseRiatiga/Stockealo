import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';
import '../../services/models/work_schedule.dart';
import '../../../core/utils/business_clock.dart';

/// Un servicio que se puede reservar en línea
class BookableService {
  final String id;
  final String name;
  final double price;
  final int durationMin;

  /// Precio más bajo cuando el servicio cambia de precio (por largo o por vehículo):
  /// la tienda muestra «desde $X» y el precio se acuerda en el local (0.18.15)
  final double? fromPrice;

  const BookableService(
      {required this.id, required this.name, required this.price, required this.durationMin, this.fromPrice});
}

/// Reglas de las reservas que pone el negocio en la tienda (0.18.15)
class BookingRules {
  /// La nube exige estas reglas (anticipación, límite y horario)
  final bool on;
  final int leadMin;
  final int maxDays;
  final bool autoConfirm;

  /// Tiempo que aparta una cita «Lo decido en el local»
  final int openMin;

  const BookingRules(
      {this.on = true, this.leadMin = 60, this.maxDays = 30, this.autoConfirm = false, this.openMin = 30});

  factory BookingRules.fromJson(Map<String, dynamic> j) => BookingRules(
        on: j['on'] != false,
        leadMin: (j['lead_min'] as num?)?.toInt() ?? 60,
        maxDays: (j['max_days'] as num?)?.toInt() ?? 30,
        autoConfirm: j['auto_confirm'] == true,
        openMin: (j['open_min'] as num?)?.toInt() ?? 30,
      );

  BookingRules copyWith({int? leadMin, int? maxDays, bool? autoConfirm, int? openMin}) => BookingRules(
        on: on,
        leadMin: leadMin ?? this.leadMin,
        maxDays: maxDays ?? this.maxDays,
        autoConfirm: autoConfirm ?? this.autoConfirm,
        openMin: openMin ?? this.openMin,
      );

  /// Parameters of `save_my_store_booking`
  Map<String, dynamic> toParams(String businessId) => {
        'p_business_id': businessId,
        'p_lead_min': leadMin,
        'p_max_days': maxDays,
        'p_auto_confirm': autoConfirm,
        'p_open_min': openMin,
      };

  /// «30 min», «1 h», «1 día»
  static String minutesText(int m) => m >= 1440 && m % 1440 == 0
      ? '${m ~/ 1440} ${m == 1440 ? 'día' : 'días'}'
      : m >= 60 && m % 60 == 0
          ? '${m ~/ 60} h'
          : '$m min';

  /// One line for the owner: «Con 1 h de anticipación · hasta 30 días · las confirmas tú»
  String get summary => 'Con ${minutesText(leadMin)} de anticipación · hasta $maxDays días · '
      '${autoConfirm ? 'se confirman solas' : 'las confirmas tú'}';

  /// What the «Confirmar las reservas automáticamente» switch does, for each case
  static String autoConfirmHelp(bool on) => on
      ? 'Encendido: la cita queda confirmada de una y el cliente lo ve al reservar. Revisa la Agenda seguido.'
      : 'Apagado: la cita llega «Por confirmar»; tú la confirmas en la Agenda y le avisas al cliente por WhatsApp.';

  /// Is there any schedule (the business's or an employee's)? Without one, once the rules
  /// are on, the store offers no hours.
  static bool anySchedule(WorkSchedule? business, Iterable<WorkSchedule?> staff) =>
      (business != null && !business.isEmpty) || staff.any((s) => s != null && !s.isEmpty);
}

/// Quien atiende en la tienda: su horario propio, o null si usa el del negocio
typedef BookableStaff = ({String id, String name, WorkSchedule? schedule});

/// Una hora para mostrar: libre o «Reservada», y con quién queda libre
typedef BookingSlot = ({DateTime start, bool free, List<String> who});

/// Cómo sale un día en el calendario de la reserva (0.18.15)
enum DayLevel {
  /// No se atiende (día libre, ya pasó o pasa del límite): tachado
  closed,

  /// Se atiende, pero no queda ninguna hora: tachado, «Lleno»
  full,

  /// Quedan pocas horas (3 o menos): punto naranja
  few,

  /// Hay horas: punto verde
  open,
}

/// Lo que ve el cliente para reservar (0.14.0): servicios, empleados, horario y lo ocupado
class PublicBooking {
  final List<BookableService> services;
  final List<BookableStaff> staff;
  final WorkSchedule? schedule;
  final List<({String? staffId, DateTime start, DateTime end})> busy;

  /// Reglas del negocio (0.18.15); null = nube sin actualizar
  final BookingRules? rules;

  /// Zona del negocio (0.16.9): las horas se muestran con la hora del negocio, no
  /// con la del celular de quien reserva. null = la del equipo (nube sin actualizar)
  final String? zone;

  /// Sede de la reserva (0.18.13); null o '' = Principal
  final String? branchId;

  const PublicBooking(
      {required this.services,
      required this.staff,
      this.schedule,
      this.busy = const [],
      this.rules,
      this.zone,
      this.branchId});

  /// Ahora, con la hora del negocio
  DateTime get now => BusinessClock.wallOf(DateTime.now(), zone: zone);

  /// Una hora del negocio → la hora real, para guardar la cita
  DateTime instantOf(DateTime wall) => BusinessClock.instantOf(wall, zone: zone);

  factory PublicBooking.fromJson(Map<String, dynamic> j) {
    final zone = j['time_zone'] as String?;
    final rules = j['rules'];
    return PublicBooking(
        zone: zone,
        branchId: j['branch_id'] as String?,
        rules: rules is Map ? BookingRules.fromJson(Map<String, dynamic>.from(rules)) : null,
        services: [
          for (final s in (j['services'] as List? ?? const []))
            BookableService(
              id: s['id'] as String,
              name: s['name'] as String? ?? '',
              price: (s['price'] as num?)?.toDouble() ?? 0,
              durationMin: (s['duration_min'] as num?)?.toInt() ?? 30,
              fromPrice: (s['from_price'] as num?)?.toDouble(),
            ),
        ],
        staff: [
          for (final s in (j['staff'] as List? ?? const []))
            (id: s['id'] as String, name: s['name'] as String? ?? '', schedule: WorkSchedule.decode(s['schedule'] as String?)),
        ],
        schedule: WorkSchedule.decode(j['schedule'] as String?),
        busy: [
          for (final b in (j['busy'] as List? ?? const []))
            (
              staffId: b['staff_id'] as String?,
              start: BusinessClock.wallOf(DateTime.parse(b['starts_at'] as String), zone: zone),
              end: BusinessClock.wallOf(DateTime.parse(b['ends_at'] as String), zone: zone),
            ),
        ],
      );
  }

  bool get _rulesOn => rules?.on ?? false;

  /// Minutos de anticipación: los del negocio, o media hora con la nube vieja
  int get _leadMin => _rulesOn ? rules!.leadMin : 30;

  /// Tiempo de una cita «Lo decido en el local»
  int get undecidedMinutes => rules?.openMin ?? 30;

  WorkSchedule? _own(WorkSchedule? s) => s == null || s.isEmpty ? null : s;

  /// El horario de alguien: el suyo, o el del negocio
  WorkSchedule? scheduleOf(String? staffId) {
    final mine = staffId == null ? null : staff.where((s) => s.id == staffId).firstOrNull?.schedule;
    return _own(mine) ?? _own(schedule);
  }

  /// ¿Hay algún horario puesto? Sin horario, con las reglas, no se ofrecen horas
  bool get hasSchedule => _own(schedule) != null || staff.any((s) => _own(s.schedule) != null);

  /// Último día que se puede reservar
  DateTime lastDay({DateTime? now}) {
    final at = now ?? this.now;
    final last = at.add(Duration(days: _rulesOn ? rules!.maxDays : 30));
    return DateTime(last.year, last.month, last.day);
  }

  /// El turno de alguien un día. Sin horario: de 8:00 a 6:00 solo con la nube vieja.
  ShiftTime? _shift(String? staffId, DateTime day) {
    final s = scheduleOf(staffId);
    if (s == null) return _rulesOn ? null : const ShiftTime(480, 1080);
    return s.on(day);
  }

  /// Las horas de un día, cada [step] minutos, para [minutes] de servicio con
  /// [staffId] (null = con cualquiera). Cada hora dice si está libre y con quién.
  /// Las que nadie trabaja no salen; las que están ocupadas salen como «Reservada».
  List<BookingSlot> slotsOf(DateTime day, int minutes, {String? staffId, DateTime? now, int step = 30}) {
    final at = now ?? this.now;
    final date = DateTime(day.year, day.month, day.day);
    if (_rulesOn && date.isAfter(lastDay(now: at))) return const [];
    final earliest = at.add(Duration(minutes: _leadMin));
    final people = staffId != null ? <String?>[staffId] : (staff.isEmpty ? <String?>[null] : [for (final s in staff) s.id]);
    final shifts = {for (final p in people) p: _shift(p, date)};
    final open = [for (final t in shifts.values) if (t != null) t];
    if (open.isEmpty) return const [];
    final from = open.map((t) => t.start).reduce((a, b) => a < b ? a : b);
    final to = open.map((t) => t.end).reduce((a, b) => a > b ? a : b);
    final slots = <BookingSlot>[];
    for (var m = from; m + minutes <= to; m += step) {
      final start = DateTime(date.year, date.month, date.day, m ~/ 60, m % 60);
      if (start.isBefore(earliest)) continue;
      final end = start.add(Duration(minutes: minutes));
      final working = [for (final p in people) if (shifts[p]?.fits(m, m + minutes) ?? false) p];
      if (working.isEmpty) continue;
      bool freeFor(String? who) => !busy.any((b) =>
          (who == null || b.staffId == null || b.staffId == who) && b.start.isBefore(end) && start.isBefore(b.end));
      final who = [for (final p in working) if (freeFor(p)) p];
      slots.add((start: start, free: who.isNotEmpty, who: [for (final w in who) if (w != null) w]));
    }
    return slots;
  }

  /// Horas libres de un día (ver [slotsOf])
  List<DateTime> freeSlots(DateTime day, int minutes, {String? staffId, DateTime? now, int step = 30}) => [
        for (final s in slotsOf(day, minutes, staffId: staffId, now: now, step: step))
          if (s.free) s.start
      ];

  /// Cómo sale [day] en el calendario
  DayLevel dayLevel(DateTime day, int minutes, {String? staffId, DateTime? now}) {
    final slots = slotsOf(day, minutes, staffId: staffId, now: now);
    if (slots.isEmpty) return DayLevel.closed;
    final free = slots.where((s) => s.free).length;
    if (free == 0) return DayLevel.full;
    return free <= 3 ? DayLevel.few : DayLevel.open;
  }

  /// Precio y tiempo de los servicios elegidos. [from]: alguno cambia de precio
  /// (por largo o vehículo), así que el total es «desde». Sin servicios: «Lo decido en
  /// el local», con el tiempo que pone el negocio.
  ({double total, bool from, int minutes}) quote(Set<String> serviceIds) {
    final chosen = services.where((s) => serviceIds.contains(s.id)).toList();
    if (chosen.isEmpty) return (total: 0.0, from: false, minutes: undecidedMinutes);
    return (
      total: chosen.fold(0.0, (t, s) => t + (s.fromPrice ?? s.price)),
      from: chosen.any((s) => s.fromPrice != null),
      minutes: chosen.fold(0, (t, s) => t + s.durationMin),
    );
  }

  /// «Lo antes posible»: la próxima hora libre, desde hoy hasta el último día
  BookingSlot? earliest(int minutes, {String? staffId, DateTime? now}) {
    final at = now ?? this.now;
    final last = lastDay(now: at);
    for (var d = DateTime(at.year, at.month, at.day); !d.isAfter(last); d = DateTime(d.year, d.month, d.day + 1)) {
      for (final s in slotsOf(d, minutes, staffId: staffId, now: at)) {
        if (s.free) return s;
      }
    }
    return null;
  }
}

class BookingException implements Exception {
  final String message;
  const BookingException(this.message);
  @override
  String toString() => message;
}

/// Reservas en línea desde la tienda (Pro Servicios)
class BookingService {
  BookingService._();
  static final BookingService instance = BookingService._();

  SupabaseClient? get _client => SupabaseService.instance.client;

  /// null si el negocio no recibe reservas (sin Pro Servicios o tienda apagada).
  /// [branchId]: sede que mira quien reserva (0.18.13); vacío = Principal.
  Future<PublicBooking?> get(String slug, {required DateTime from, required DateTime to, String? branchId}) async {
    final client = _client;
    if (client == null) return null;
    try {
      final data = await client.rpc('get_public_booking', params: {
        'p_slug': slug,
        'p_from': from.toUtc().toIso8601String(),
        'p_to': to.toUtc().toIso8601String(),
        // Solo con una sede extra: así la Principal funciona también con la nube vieja
        if ((branchId ?? '').isNotEmpty) 'p_branch_id': branchId,
      });
      return data == null ? null : PublicBooking.fromJson(Map<String, dynamic>.from(data as Map));
    } catch (e) {
      debugPrint('Reservas: $e');
      return null;
    }
  }

  /// Ajustes de las reservas de mi tienda (0.18.15). null = todavía no hay tienda.
  Future<BookingRules?> mine(String businessId) async {
    final client = _client;
    if (client == null || client.auth.currentSession == null) {
      throw const BookingException('Necesitas iniciar sesión y tener internet.');
    }
    await SupabaseService.instance.ensureFreshSession();
    try {
      final data = await client.rpc('get_my_store_booking', params: {'p_business_id': businessId});
      return data == null ? null : BookingRules.fromJson(Map<String, dynamic>.from(data as Map));
    } on PostgrestException catch (e) {
      throw BookingException(_settingsError(e.message));
    }
  }

  /// Guarda los ajustes. Desde ese momento la nube exige margen, límite y horario
  /// en esta tienda (`booking_rules_on`).
  Future<BookingRules> saveMine(String businessId, BookingRules rules) async {
    final client = _client;
    if (client == null || client.auth.currentSession == null) {
      throw const BookingException('Necesitas iniciar sesión y tener internet.');
    }
    await SupabaseService.instance.ensureFreshSession();
    try {
      final data = await client.rpc('save_my_store_booking', params: rules.toParams(businessId));
      return BookingRules.fromJson(Map<String, dynamic>.from(data as Map));
    } on PostgrestException catch (e) {
      throw BookingException(_settingsError(e.message));
    }
  }

  static String _settingsError(String m) => switch (m) {
        _ when m.contains('not_allowed') => 'Solo el dueño o un administrador cambia las reservas.',
        _ when m.contains('not_member') => 'No tienes acceso a este negocio.',
        _ when m.contains('store_not_found') => 'Primero publica tu tienda.',
        _ => 'No se pudo guardar. Revisa tu conexión e inténtalo de nuevo.',
      };

  /// Pide la cita. Devuelve true si quedó confirmada sola (el negocio confirma
  /// automáticamente) y false si queda por confirmar. Sin servicios = «Lo decido en el local».
  Future<bool> create({
    required String slug,
    required String name,
    required String phone,
    required List<String> serviceIds,
    String? staffId,
    required DateTime startsAt,
    String? note,
    String? branchId,
  }) async {
    final client = _client;
    if (client == null) throw const BookingException('No hay conexión. Inténtalo de nuevo.');
    try {
      final data = await client.rpc('create_booking', params: {
        'p_slug': slug,
        'p_customer_name': name.trim(),
        'p_customer_phone': phone.trim(),
        'p_service_ids': serviceIds,
        'p_staff_id': staffId,
        'p_starts_at': startsAt.toUtc().toIso8601String(),
        'p_note': note?.trim(),
        if ((branchId ?? '').isNotEmpty) 'p_branch_id': branchId,
      });
      return data is Map && data['status'] == 'CONFIRMADA';
    } on PostgrestException catch (e) {
      final m = e.message;
      throw BookingException(switch (m) {
        _ when m.contains('slot_taken') => 'Esa hora la acaban de tomar, elige otra.',
        // Muchas reservas seguidas (0.18.14)
        _ when m.contains('too_many_attempts') => 'Ya pediste varias citas seguidas. Inténtalo más tarde o escríbele al negocio.',
        _ when m.contains('past_time') => 'Esa hora ya pasó. Elige otra.',
        // Reglas del negocio (0.18.15)
        _ when m.contains('too_soon') => 'Esa hora está muy cerca. Elige una más tarde.',
        _ when m.contains('too_far') => 'Todavía no se puede reservar para ese día. Elige uno más cercano.',
        _ when m.contains('outside_hours') => 'A esa hora no hay quien atienda. Elige otra.',
        _ when m.contains('phone_required') => 'Escribe tu celular para confirmarte la cita.',
        _ when m.contains('name_required') => 'Escribe tu nombre.',
        _ when m.contains('staff_not_found') || m.contains('services_required') =>
          'Ese servicio o esa persona ya no está en esta sede. Elige otra opción.',
        _ when m.contains('branch_not_found') => 'Esa sede ya no recibe reservas.',
        _ => 'No se pudo pedir la cita. Inténtalo de nuevo.',
      });
    }
  }
}
