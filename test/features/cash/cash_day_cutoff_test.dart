import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/features/cash/models/cash_session.dart';

/// 0.18.28: el día de la caja cambia a las 5 a. m., no a medianoche
void main() {
  CashSession at(DateTime opened) => CashSession(id: 'x', businessId: 'b', openedBy: 'Ana', openedAt: opened, openingAmount: 0);

  test('diaria: a las 4:59 a. m. sigue siendo la caja de anoche y a las 5:00 ya toca cerrarla', () {
    final s = at(DateTime(2026, 12, 25, 8, 5));
    expect(s.isStale(DateTime(2026, 12, 26, 0, 1)), isFalse);
    expect(s.isStale(DateTime(2026, 12, 26, 4, 59)), isFalse);
    expect(s.isStale(DateTime(2026, 12, 26, 5)), isTrue);
  });

  test('diaria: la que se abre después de medianoche es del día anterior', () {
    final s = at(DateTime(2026, 12, 26, 1));
    expect(s.isStale(DateTime(2026, 12, 26, 4, 59)), isFalse);
    expect(s.isStale(DateTime(2026, 12, 26, 5)), isTrue);
  });

  test('semanal: el día 7 se puede vender y al cumplir la semana, a las 5 a. m., toca cerrarla', () {
    final s = at(DateTime(2026, 12, 21, 8));
    expect(s.isStale(DateTime(2026, 12, 27, 23), 7), isFalse);
    expect(s.isStale(DateTime(2026, 12, 28, 4, 59), 7), isFalse);
    expect(s.isStale(DateTime(2026, 12, 28, 5), 7), isTrue);
  });
}
