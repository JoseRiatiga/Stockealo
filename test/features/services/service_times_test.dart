import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/features/services/data/service_board.dart';
import 'package:stockealo/features/services/data/service_times.dart';
import 'package:stockealo/features/services/models/order_extra.dart';
import 'package:stockealo/features/services/models/service_models.dart';

/// 0.18.33: el tiempo promedio de verdad, entre qué horas termina y «¿Ya terminaste?»
void main() {
  final now = DateTime(2026, 12, 29, 10, 2);
  var n = 0;

  WorkOrder order(List<WorkOrderLine> lines, {String kind = 'MOTO', DateTime? at, OrderExtra extra = OrderExtra.none, String? status}) {
    final o = WorkOrder(
        id: 'o${n++}', businessId: 'b', number: '$n', plate: 'AAA${n}A', vehicleKind: kind, lines: lines, extra: extra,
        createdAt: at ?? now, updatedAt: at ?? now);
    return o.copyWith(status: status ?? o.derivedStatus);
  }

  WorkOrder done(int minutes, {String kind = 'MOTO', bool late = false}) => order([
        WorkOrderLine(serviceId: 's1', name: 'Lavado', price: 1, status: WorkOrderLine.done, lateFinish: late,
            startedAt: now, finishedAt: now.add(Duration(minutes: minutes))),
      ], kind: kind);

  const pending = WorkOrderLine(serviceId: 's1', name: 'Lavado', price: 1);
  WorkOrderLine working(int ago, {String who = 'juan', DateTime? askAgainAt, String service = 's1'}) => WorkOrderLine(
      serviceId: service, name: 'Lavado', price: 1, staffIds: [who], status: WorkOrderLine.inProgress, askAgainAt: askAgainAt,
      startedAt: now.subtract(Duration(minutes: ago)));

  ShopService service(String id, {int? minutes, List<String> who = const []}) =>
      ShopService(id: id, businessId: 'b', name: id, price: 1, durationMin: minutes, staffIds: who, createdAt: now, updatedAt: now);
  StaffMember person(String id) => StaffMember(id: id, businessId: 'b', name: id, createdAt: now, updatedAt: now);

  ServiceBoard board(List<WorkOrder> orders,
          {List<String> staff = const ['juan'], List<ShopService>? services, ServiceTimes times = ServiceTimes.none}) =>
      ServiceBoard(
          orders: orders,
          staff: [for (final s in staff) person(s)],
          services: services ?? [service('s1', minutes: 30)],
          times: times,
          attendance: [
            for (final s in staff)
              StaffAttendance(id: 'a$s', businessId: 'b', staffId: s, day: '2026-12-29', status: StaffAttendance.arrived, updatedAt: now),
          ]);

  group('promedio', () {
    test('desde 5 trabajos, separado por tipo de vehículo', () {
      final four = [for (final m in [20, 22, 24, 26]) done(m)];
      expect(ServiceTimes.from(four).of('s1', 'MOTO'), isNull);
      final times = ServiceTimes.from([...four, done(28), for (var i = 0; i < 5; i++) done(50, kind: 'CARRO')]);
      expect(times.of('s1', 'MOTO'), 24);
      expect(times.of('s1', 'CARRO'), 50);
      expect(times.of('s1', 'CAMIONETA'), isNull);
    });

    test('no cuentan los raros, los que se marcaron tarde ni los cancelados', () {
      final usual = [for (var i = 0; i < 5; i++) done(20)];
      final odd = [done(300), done(0), done(40, late: true), order(done(45).lines, status: WorkOrder.cancelled)];
      expect(ServiceTimes.from([...odd, ...usual]).of('s1', 'MOTO'), 20);
    });

    test('solo los últimos 20', () {
      expect(ServiceTimes.from([for (var i = 0; i < 20; i++) done(20), for (var i = 0; i < 20; i++) done(30)]).of('s1', 'MOTO'), 20);
    });

    test('manda sobre la duración puesta a mano, y da un margen antes de decir que va demorado', () {
      final times = ServiceTimes.from([for (var i = 0; i < 5; i++) done(20)]);
      final o = order([working(24)]);
      expect(board([o], times: times).remainingOf(o.lines.first, now, kind: 'MOTO'), ServiceBoard.overtime);
      expect(board([o], times: times).delayOf(o.lines.first, now, kind: 'MOTO'), isNull);
      final late = order([working(27)]);
      expect(board([late], times: times).delayOf(late.lines.first, now, kind: 'MOTO'), 7);
      // En carro no hay promedio: sigue la duración puesta a mano
      expect(board([late], times: times).delayOf(late.lines.first, now, kind: 'CARRO'), isNull);
    });
  });

  group('entre qué horas termina', () {
    test('lo que falta, de 5 en 5 minutos', () {
      final o = order([working(10)]); // faltan 20: 10:22
      final range = board([o]).finishRange(o, now: now)!;
      expect((range.from, range.to), (DateTime(2026, 12, 29, 10, 20), DateTime(2026, 12, 29, 10, 30)));
    });

    test('sus servicios van uno detrás de otro y espera a quien sabe hacerlo', () {
      final services = [service('s1', minutes: 30), service('brillo', minutes: 40, who: ['juan'])];
      final first = order([working(10)], at: now.subtract(const Duration(minutes: 20)));
      final second = order([pending, const WorkOrderLine(serviceId: 'brillo', name: 'Brillo', price: 1)]);
      final b = board([first, second], staff: ['juan', 'pedro'], services: services);
      // Pedro lava de 0 a 30; el brillo solo lo hace Juan, de 30 a 70: 11:12
      expect(b.estimatedWait(second, now: now), 0);
      expect(b.finishRange(second, now: now)!.from, DateTime(2026, 12, 29, 11, 10));
      expect(b.waitForNext(now: now, serviceIds: ['brillo']), 70);
    });

    test('no promete lo que no sabe', () {
      final unknown = order([working(5, service: 'raro')]);
      expect(board([unknown], services: [service('raro')]).finishRange(unknown, now: now), isNull);
      final late = order([working(50)]);
      expect(board([late]).finishRange(late, now: now), isNull);
      final dated = order([pending], extra: OrderExtra(dueAt: now.add(const Duration(days: 2))));
      expect(board([dated]).finishRange(dated, now: now), isNull);
      final nobody = order([pending]);
      expect(board([nobody], services: [service('s1', minutes: 30, who: ['pedro'])]).finishRange(nobody, now: now), isNull);
    });
  });

  group('¿ya terminaste?', () {
    test('pregunta solo si se pasó bastante y se sabe cuánto se demora', () {
      expect(board([order([working(44)])]).overdue(now), isEmpty);
      expect(board([order([working(45)])]).overdue(now), hasLength(1));
      expect(board([order([working(400, service: 'raro')])], services: [service('raro')]).overdue(now), isEmpty);
    });

    test('«Falta un poco» se guarda en el trabajo y vuelve a preguntar después', () {
      final snoozed = working(60, askAgainAt: now.add(const Duration(minutes: 5)));
      final again = WorkOrderLine.fromJson(snoozed.toJson());
      expect(again.askAgainAt, snoozed.askAgainAt);
      final b = board([order([again])]);
      expect(b.overdue(now), isEmpty);
      expect(b.overdue(now.add(const Duration(minutes: 5))), hasLength(1));
    });

    test('lo marcado tarde se recuerda; al volver a la espera se olvida', () {
      final l = WorkOrderLine.fromJson(done(90, late: true).lines.first.toJson());
      expect(l.lateFinish, isTrue);
      expect(l.copyWith(status: WorkOrderLine.pending, clearTimes: true).lateFinish, isFalse);
    });
  });
}
