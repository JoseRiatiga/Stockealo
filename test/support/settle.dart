import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Database? _turn;

/// Avanza paso a paso lo que se está guardando o leyendo. Espera a que cada paso termine de
/// verdad, no solo un tiempo fijo: en un equipo lento (GitHub) no alcanzaba (0.18.35).
/// [wait] es la pausa de cada vuelta en milisegundos, para lo que no pasa por la base (red
/// de mentira, imágenes). [pump] es cuánto se mueve el reloj en cada vuelta; null = no se mueve.
Future<void> settleWork(WidgetTester tester, {int rounds = 12, int wait = 25, Duration? pump = const Duration(milliseconds: 100)}) async {
  for (var i = 0; i < rounds; i++) {
    for (var step = 0; step < 4; step++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration(milliseconds: step == 0 ? wait : 0));
        // La base atiende en orden: cuando responde esta consulta, lo anterior ya terminó
        final turn = _turn ??= await databaseFactory.openDatabase(inMemoryDatabasePath);
        await turn.rawQuery('SELECT 1');
      });
      // El último paso mueve el reloj; los demás no, para que los avisos no se cierren
      await tester.pump(step == 3 ? pump : null);
    }
  }
}
