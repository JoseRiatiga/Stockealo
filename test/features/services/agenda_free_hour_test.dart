import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/features/services/models/appointment.dart';
import 'package:stockealo/features/services/models/work_schedule.dart';
import 'package:stockealo/features/services/presentation/widgets/agenda_view.dart';

/// 0.18.27: la hora que propone «Nueva cita»
void main() {
  // Sábado 26 de diciembre de 2026; el horario típico es de lunes a sábado, de 8 a 6
  final saturday = DateTime(2026, 12, 26);
  final sunday = DateTime(2026, 12, 27);
  final monday = DateTime(2026, 12, 28);

  Appointment at(DateTime start, {String? staff, int minutes = 60, String status = Appointment.confirmed}) => Appointment(
        id: '$start$staff', businessId: 'b', customerName: 'Ana', staffId: staff, startsAt: start, durationMin: minutes, status: status,
        createdAt: saturday, updatedAt: saturday,
      );

  DateTime? free(DateTime day, DateTime now,
          {WorkSchedule? business = WorkSchedule.typical,
          Map<String, WorkSchedule?> staff = const {'juan': null, 'rosa': null},
          List<Appointment> list = const [],
          String? only}) =>
      AgendaView.freeHour(day, now: now, business: business, staff: staff, list: list, only: only);

  final afternoon = DateTime(2026, 12, 26, 15, 10);

  test('hoy propone la próxima hora; otro día, desde que se abre', () {
    expect(free(saturday, afternoon), DateTime(2026, 12, 26, 16));
    expect(free(monday, afternoon), DateTime(2026, 12, 28, 8), reason: 'antes decía 4 p. m.');
    expect(free(saturday, DateTime(2026, 12, 26, 6)), DateTime(2026, 12, 26, 8));
  });

  test('a las 11 p. m. o en un día cerrado ya no hay hora', () {
    expect(free(saturday, DateTime(2026, 12, 26, 23)), isNull);
    expect(free(saturday, DateTime(2026, 12, 26, 17, 5)), isNull);
    expect(free(sunday, afternoon), isNull);
    expect(free(sunday, afternoon, business: null), DateTime(2026, 12, 27, 8), reason: 'sin horario, de 8 a 6 todos los días');
  });

  test('se salta la hora solo si no queda nadie desocupado', () {
    final four = DateTime(2026, 12, 26, 16), five = DateTime(2026, 12, 26, 17);
    expect(free(saturday, afternoon, list: [at(four, staff: 'juan')]), four);
    expect(free(saturday, afternoon, list: [at(four, staff: 'juan'), at(four, staff: 'rosa')]), five);
    expect(free(saturday, afternoon, list: [at(four, staff: 'juan'), at(four)]), five, reason: 'la que no tiene empleado ocupa a Rosa');
    expect(free(saturday, afternoon, list: [at(four, staff: 'juan')], only: 'juan'), five);
    expect(free(saturday, afternoon, list: [at(four, staff: 'juan', status: Appointment.cancelled)], only: 'juan'), four);
    expect(free(saturday, afternoon, list: [at(DateTime(2026, 12, 26, 15, 30), staff: 'juan')], only: 'juan'), five,
        reason: 'la de las 3:30 termina a las 4:30');
    expect(free(saturday, afternoon, staff: const {}, list: [at(four)]), five);
  });

  test('respeta el almuerzo y el horario propio del empleado', () {
    const lunch = WorkSchedule({6: ShiftTime(480, 1080, breakStart: 720, breakEnd: 780)});
    expect(free(saturday, DateTime(2026, 12, 26, 11, 30), business: lunch), DateTime(2026, 12, 26, 13));
    const late = WorkSchedule({6: ShiftTime(1020, 1260)});
    expect(free(saturday, afternoon, staff: const {'juan': late}), DateTime(2026, 12, 26, 17));
    expect(free(monday, afternoon, staff: const {'juan': late}), isNull, reason: 'el lunes no trabaja');
  });
}
