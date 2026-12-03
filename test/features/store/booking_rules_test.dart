import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/features/services/models/work_schedule.dart';
import 'package:stockealo/features/store/data/booking_service.dart';

/// 0.18.15: horario de cada empleado con almuerzo, reglas de la tienda, «desde $X»,
/// «Lo antes posible» y reservas sin servicio
void main() {
  // Martes 1 de diciembre de 2026
  final day = DateTime(2026, 12, 1);
  final now = DateTime(2026, 12, 1, 7);
  String hhmm(DateTime d) => '${d.hour}:${d.minute.toString().padLeft(2, '0')}';
  String iso(DateTime d) => d.toUtc().toIso8601String();

  group('horario con almuerzo', () {
    test('se guarda y se lee con el almuerzo; sin almuerzo queda como antes', () {
      const s = WorkSchedule({2: ShiftTime(540, 1080, breakStart: 720, breakEnd: 780), 3: ShiftTime(540, 1080)});
      expect(s.encode(), '{"2":[540,1080,720,780],"3":[540,1080]}');
      final back = WorkSchedule.decode(s.encode())!;
      expect(back.days[2], const ShiftTime(540, 1080, breakStart: 720, breakEnd: 780));
      expect(back.days[3]!.hasBreak, isFalse);
    });

    test('un horario viejo de dos números se sigue leyendo', () {
      expect(WorkSchedule.decode('{"1":[480,1080]}')!.days[1], const ShiftTime(480, 1080));
    });

    test('una cita cabe si no se cruza con el almuerzo', () {
      const t = ShiftTime(540, 1080, breakStart: 720, breakEnd: 780);
      expect(t.fits(660, 720), isTrue);
      expect(t.fits(690, 750), isFalse);
      expect(t.fits(780, 810), isTrue);
      expect(t.fits(1050, 1110), isFalse, reason: 'se pasa del cierre');
    });

    test('describe el almuerzo', () {
      const s = WorkSchedule({1: ShiftTime(480, 1080, breakStart: 720, breakEnd: 780)});
      expect(s.describe(), contains('almuerzo 12:00 p. m. – 1:00 p. m.'));
    });
  });

  PublicBooking booking({
    Map<String, dynamic>? rules,
    String? schedule,
    List<Map<String, dynamic>> staff = const [],
    List<Map<String, dynamic>> busy = const [],
    List<Map<String, dynamic>>? services,
  }) =>
      PublicBooking.fromJson({
        'schedule': schedule,
        if (rules != null) 'rules': rules,
        'services': services ??
            [
              {'id': 's1', 'name': 'Corte', 'price': 20000, 'duration_min': 30},
            ],
        'staff': staff,
        'busy': busy,
      });

  final on = {'on': true, 'lead_min': 60, 'max_days': 30, 'auto_confirm': false, 'open_min': 45};

  group('horario de cada empleado', () {
    final staff = [
      // Carlos: martes de 9 a 12
      {'id': 'carlos', 'name': 'Carlos', 'schedule': '{"2":[540,720]}'},
      // Andrés: sin horario propio, usa el del negocio (martes de 14 a 16)
      {'id': 'andres', 'name': 'Andrés', 'schedule': null},
    ];

    test('con un empleado: solo sus horas', () {
      final b = booking(rules: on, schedule: '{"2":[840,960]}', staff: staff);
      expect(b.freeSlots(day, 30, staffId: 'carlos', now: now).map(hhmm), ['9:00', '9:30', '10:00', '10:30', '11:00', '11:30']);
      expect(b.freeSlots(day, 30, staffId: 'andres', now: now).map(hhmm), ['14:00', '14:30', '15:00', '15:30']);
    });

    test('con «Cualquiera»: las horas de todos, y dice con quién queda', () {
      final b = booking(rules: on, schedule: '{"2":[840,960]}', staff: staff);
      final slots = b.slotsOf(day, 30, now: now);
      expect(slots.first.who, ['carlos']);
      expect(slots.map((s) => hhmm(s.start)), containsAllInOrder(['9:00', '14:00']));
    });

    test('el almuerzo no se ofrece', () {
      final b = booking(rules: on, staff: [
        {'id': 'carlos', 'name': 'Carlos', 'schedule': '{"2":[540,840,720,780]}'},
      ]);
      expect(b.freeSlots(day, 30, now: now).map(hhmm), isNot(contains('12:00')));
      expect(b.freeSlots(day, 30, now: now).map(hhmm), contains('13:00'));
    });

    test('lo reservado sale como «Reservada» y no se puede tomar', () {
      final b = booking(rules: on, staff: [staff.first], busy: [
        {'staff_id': 'carlos', 'starts_at': iso(DateTime(2026, 12, 1, 10)), 'ends_at': iso(DateTime(2026, 12, 1, 10, 30))},
      ]);
      final ten = b.slotsOf(day, 30, now: now).firstWhere((s) => hhmm(s.start) == '10:00');
      expect(ten.free, isFalse);
      expect(b.freeSlots(day, 30, now: now).map(hhmm), isNot(contains('10:00')));
    });

    test('sin ningún horario y con las reglas: no inventa horas', () {
      final b = booking(rules: on, staff: [
        {'id': 'x', 'name': 'X'},
      ]);
      expect(b.freeSlots(day, 30, now: now), isEmpty);
      expect(b.hasSchedule, isFalse);
    });

    test('nube sin reglas (tienda vieja): de 8:00 a 6:00 como antes', () {
      final b = booking(staff: [
        {'id': 'x', 'name': 'X'},
      ]);
      expect(b.freeSlots(day, 30, now: now).map(hhmm).first, '8:00');
    });
  });

  group('margen y límite de días', () {
    final staff = [
      {'id': 'carlos', 'name': 'Carlos', 'schedule': '{"1":[540,1080],"2":[540,1080],"3":[540,1080],"4":[540,1080],"5":[540,1080]}'},
    ];

    test('no ofrece horas antes del margen del negocio', () {
      final b = booking(rules: on, staff: staff);
      expect(b.freeSlots(day, 30, now: DateTime(2026, 12, 1, 10, 10)).map(hhmm).first, '11:30');
    });

    test('no ofrece días después del límite', () {
      final b = booking(rules: {...on, 'max_days': 7}, staff: staff);
      expect(b.freeSlots(DateTime(2026, 12, 8), 30, now: now), isNotEmpty);
      expect(b.freeSlots(DateTime(2026, 12, 9), 30, now: now), isEmpty);
      expect(b.lastDay(now: now), DateTime(2026, 12, 8));
    });
  });

  test('«Lo antes posible»: la próxima hora libre, aunque sea otro día', () {
    final b = booking(rules: on, staff: [
      {'id': 'carlos', 'name': 'Carlos', 'schedule': '{"3":[600,720]}'},
    ]);
    final first = b.earliest(30, now: now)!;
    expect(first.start, DateTime(2026, 12, 2, 10));
    expect(first.who, ['carlos']);
  });

  test('las reglas de la tienda se leen; sin reglas no hay', () {
    final b = booking(rules: on);
    expect(b.rules!.autoConfirm, isFalse);
    expect(b.rules!.openMin, 45);
    expect(booking().rules, isNull);
  });

  test('«desde \$X» cuando el servicio tiene precios por largo', () {
    final b = booking(services: [
      {'id': 's1', 'name': 'Corte dama', 'price': 0, 'from_price': 35000, 'duration_min': 60},
      {'id': 's2', 'name': 'Cejas', 'price': 10000, 'duration_min': 15},
    ]);
    expect(b.services.first.fromPrice, 35000);
    expect(b.services.last.fromPrice, isNull);
  });

  test('el tiempo de «Lo decido en el local» sale de las reglas', () {
    expect(booking(rules: on).undecidedMinutes, 45);
    expect(booking().undecidedMinutes, 30);
  });

  group('calendario y precio', () {
    final staff = [
      {'id': 'carlos', 'name': 'Carlos', 'schedule': '{"2":[540,660],"3":[540,600]}'},
    ];

    test('cada día dice si hay horas, pocas, lleno o cerrado', () {
      final b = booking(rules: on, staff: staff, busy: [
        {'staff_id': 'carlos', 'starts_at': iso(DateTime(2026, 12, 2, 9)), 'ends_at': iso(DateTime(2026, 12, 2, 10))},
      ]);
      expect(b.dayLevel(day, 30, now: now), DayLevel.open, reason: 'martes: 4 horas libres');
      expect(b.dayLevel(DateTime(2026, 12, 2), 30, now: now), DayLevel.full);
      expect(b.dayLevel(DateTime(2026, 12, 3), 30, now: now), DayLevel.closed, reason: 'jueves no trabaja');
      expect(b.dayLevel(DateTime(2026, 11, 30), 30, now: now), DayLevel.closed, reason: 'ya pasó');
      final few = booking(rules: on, staff: [
        {'id': 'carlos', 'name': 'Carlos', 'schedule': '{"2":[540,600]}'},
      ]);
      expect(few.dayLevel(day, 30, now: now), DayLevel.few);
    });

    test('el precio suma los servicios y dice «desde» si alguno cambia de precio', () {
      final b = booking(services: [
        {'id': 'a', 'name': 'Corte', 'price': 20000, 'duration_min': 30},
        {'id': 'b', 'name': 'Tinte', 'price': 0, 'from_price': 60000, 'duration_min': 90},
      ]);
      expect(b.quote({'a'}), (total: 20000.0, from: false, minutes: 30));
      expect(b.quote({'a', 'b'}), (total: 80000.0, from: true, minutes: 120));
      expect(b.quote({}), (total: 0.0, from: false, minutes: 30), reason: 'lo decide en el local');
    });
  });
}
