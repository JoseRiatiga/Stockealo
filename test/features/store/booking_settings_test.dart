import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/services/models/work_schedule.dart';
import 'package:stockealo/features/store/data/booking_service.dart';
import 'package:stockealo/features/store/presentation/widgets/booking_settings_sheet.dart';

/// 0.18.15 (Fase 3): los ajustes de las reservas en la tienda (app del dueño)
void main() {
  group('BookingRules', () {
    test('el resumen dice margen, límite y quién confirma', () {
      expect(const BookingRules().summary, 'Con 1 h de anticipación · hasta 30 días · las confirmas tú');
      expect(const BookingRules(leadMin: 30, maxDays: 7, autoConfirm: true).summary,
          'Con 30 min de anticipación · hasta 7 días · se confirman solas');
      expect(const BookingRules(leadMin: 1440).summary, startsWith('Con 1 día de anticipación'));
    });

    test('el texto del interruptor explica cada caso', () {
      expect(BookingRules.autoConfirmHelp(true), contains('queda confirmada de una'));
      expect(BookingRules.autoConfirmHelp(false), contains('«Por confirmar»'));
    });

    test('los datos para guardar van con los nombres de la nube', () {
      const r = BookingRules(leadMin: 120, maxDays: 15, autoConfirm: true, openMin: 45);
      expect(r.toParams('b1'), {
        'p_business_id': 'b1',
        'p_lead_min': 120,
        'p_max_days': 15,
        'p_auto_confirm': true,
        'p_open_min': 45,
      });
    });

    test('hay horario si lo tiene el negocio o algún empleado', () {
      const week = WorkSchedule({1: ShiftTime(480, 1080)});
      expect(BookingRules.anySchedule(null, const []), isFalse);
      expect(BookingRules.anySchedule(const WorkSchedule({}), [null, const WorkSchedule({})]), isFalse);
      expect(BookingRules.anySchedule(week, const []), isTrue);
      expect(BookingRules.anySchedule(null, [null, week]), isTrue);
    });
  });

  Future<BookingRules?> open(WidgetTester tester, {required bool hasSchedule, double width = 420}) async {
    tester.view.physicalSize = Size(width, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    BookingRules? result;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async =>
                result = await BookingSettingsSheet.show(context, initial: const BookingRules(), hasSchedule: hasSchedule),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('el interruptor cambia su explicación y se guarda', (tester) async {
    BookingRules? saved;
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async =>
                saved = await BookingSettingsSheet.show(context, initial: const BookingRules(), hasSchedule: true),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(find.text('Confirmar las reservas automáticamente'), findsOneWidget);
    expect(find.text(BookingRules.autoConfirmHelp(false)), findsOneWidget);
    expect(find.textContaining('no tiene horario'), findsNothing);
    await tester.tap(find.text('Confirmar las reservas automáticamente'));
    await tester.pumpAndSettle();
    expect(find.text(BookingRules.autoConfirmHelp(true)), findsOneWidget);
    await tester.tap(find.text('Guardar reservas'));
    await tester.pumpAndSettle();
    expect(saved!.autoConfirm, isTrue);
    expect(saved!.leadMin, 60);
    expect(saved!.maxDays, 30);
    expect(saved!.openMin, 30);
  });

  testWidgets('sin ningún horario avisa que la tienda no ofrecerá horas', (tester) async {
    await open(tester, hasSchedule: false);
    expect(find.textContaining('no tiene horario'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('se ve bien en el computador', (tester) async {
    await open(tester, hasSchedule: false, width: 1280);
    expect(find.text('Guardar reservas'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
