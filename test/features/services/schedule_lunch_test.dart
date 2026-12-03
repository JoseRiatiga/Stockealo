import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/services/models/work_schedule.dart';
import 'package:stockealo/features/services/presentation/widgets/schedule_editor.dart';

/// 0.18.15 (Fase 3): el almuerzo en el horario del empleado (no en el de acceso)
void main() {
  group('ShiftTime', () {
    const lunch = ShiftTime(480, 1080, breakStart: 720, breakEnd: 780);

    test('mover la entrada o la salida conserva el almuerzo', () {
      expect(lunch.moved(start: 540), const ShiftTime(540, 1080, breakStart: 720, breakEnd: 780));
      expect(lunch.moved(end: 1020)!.hasBreak, isTrue);
    });

    test('no deja que el almuerzo quede fuera del turno ni la salida antes de la entrada', () {
      expect(lunch.moved(start: 750), isNull);
      expect(lunch.moved(end: 760), isNull);
      expect(const ShiftTime(480, 1080).moved(end: 480), isNull);
    });

    test('el almuerzo va dentro del turno y termina después de empezar', () {
      const day = ShiftTime(480, 1080);
      expect(day.withLunch(720, 780), lunch);
      expect(day.withLunch(780, 720), isNull);
      expect(day.withLunch(420, 500), isNull);
      expect(day.withLunch(1050, 1110), isNull);
      expect(lunch.withLunch(null, null), day, reason: 'quitar el almuerzo');
    });

    test('el almuerzo sugerido es de 12 a 1, o lo que quepa', () {
      expect(const ShiftTime(480, 1080).suggestedLunch, const ShiftTime(480, 1080, breakStart: 720, breakEnd: 780));
      expect(const ShiftTime(780, 1200).suggestedLunch, const ShiftTime(780, 1200, breakStart: 780, breakEnd: 840));
      expect(const ShiftTime(480, 520).suggestedLunch, isNull, reason: 'turno muy corto');
    });
  });

  Future<WorkSchedule?> open(WidgetTester tester, {required bool lunch, WorkSchedule? initial}) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    WorkSchedule? result;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => result = await ScheduleEditor.show(context, title: 'Horario', initial: initial, lunch: lunch),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('sin almuerzo (horario de acceso) no ofrece almuerzo', (tester) async {
    await open(tester, lunch: false);
    expect(find.textContaining('Almuerzo'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('con almuerzo se agrega de 12 a 1 y se guarda', (tester) async {
    WorkSchedule? saved;
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => saved = await ScheduleEditor.show(context,
                title: 'Horario', initial: const WorkSchedule({1: ShiftTime(480, 1080)}), lunch: true),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Almuerzo'));
    await tester.pumpAndSettle();
    expect(find.text('12:00 p. m.'), findsOneWidget);
    await tester.tap(find.text('Guardar horario'));
    await tester.pumpAndSettle();
    expect(saved!.days[1], const ShiftTime(480, 1080, breakStart: 720, breakEnd: 780));
    expect(tester.takeException(), isNull);
  });

  testWidgets('un almuerzo guardado se ve y se puede quitar', (tester) async {
    WorkSchedule? saved;
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => saved = await ScheduleEditor.show(context,
                title: 'Horario',
                initial: const WorkSchedule({1: ShiftTime(480, 1080, breakStart: 720, breakEnd: 780)}),
                lunch: true),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(find.text('1:00 p. m.'), findsOneWidget);
    await tester.tap(find.byTooltip('Quitar el almuerzo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar horario'));
    await tester.pumpAndSettle();
    expect(saved!.days[1]!.hasBreak, isFalse);
  });
}
