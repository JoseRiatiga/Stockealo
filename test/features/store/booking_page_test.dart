import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/store/data/booking_service.dart';
import 'package:stockealo/features/store/data/online_store_service.dart';
import 'package:stockealo/store_web/booking_page.dart';

/// 0.18.15: la reserva nueva de la tienda (página propia, calendario y horas)
const _store = PublicStore(
  slug: 'barberia',
  whatsapp: '573001234567',
  businessName: 'Barbería Prueba',
  currency: 'COP',
  products: [],
);

// Martes 1 de diciembre de 2026, 7:00 a. m.
final _now = DateTime(2026, 12, 1, 7);
String _iso(DateTime d) => d.toUtc().toIso8601String();

PublicBooking _booking({bool autoConfirm = false, List<Map<String, dynamic>> busy = const []}) => PublicBooking.fromJson({
      'rules': {'on': true, 'lead_min': 60, 'max_days': 30, 'auto_confirm': autoConfirm, 'open_min': 30},
      'services': [
        {'id': 'corte', 'name': 'Corte', 'price': 20000, 'duration_min': 30},
        {'id': 'tinte', 'name': 'Tinte', 'price': 0, 'from_price': 60000, 'duration_min': 60},
      ],
      'staff': [
        {'id': 'carlos', 'name': 'Carlos Pérez', 'schedule': '{"2":[540,660]}'},
      ],
      'busy': busy,
    });

void main() {
  setUpAll(() => initializeDateFormatting('es_CO'));

  Future<List<({List<String> services, String? staffId, DateTime start, String name, String phone})>> pump(
    WidgetTester tester, {
    PublicBooking? booking,
    PublicBooking? reloaded,
    bool confirmed = false,
    Size size = const Size(420, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sent = <({List<String> services, String? staffId, DateTime start, String name, String phone})>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: BookingPage(
        store: _store,
        booking: booking ?? _booking(),
        now: _now,
        reload: () async => reloaded ?? booking ?? _booking(),
        submit: (services, staffId, start, name, phone) async {
          sent.add((services: services, staffId: staffId, start: start, name: name, phone: phone));
          return confirmed;
        },
      ),
    ));
    await tester.pumpAndSettle();
    return sent;
  }

  testWidgets('«Lo antes posible» elige la próxima hora y activa «Continuar»', (tester) async {
    await pump(tester);
    expect(find.text('Lo antes posible'), findsOneWidget);
    expect(find.textContaining('9:00'), findsWidgets);
    await tester.tap(find.text('Lo antes posible'));
    await tester.pumpAndSettle();
    final go = find.widgetWithText(FilledButton, 'Continuar: tus datos');
    expect(tester.widget<FilledButton>(go).onPressed, isNotNull);
  });

  testWidgets('sin hora elegida, «Continuar» está apagado', (tester) async {
    await pump(tester);
    final go = find.widgetWithText(FilledButton, 'Continuar: tus datos');
    expect(tester.widget<FilledButton>(go).onPressed, isNull);
  });

  testWidgets('una hora reservada sale tachada y no se puede tocar', (tester) async {
    await pump(tester, size: const Size(420, 2400), booking: _booking(busy: [
      {'staff_id': 'carlos', 'starts_at': _iso(DateTime(2026, 12, 1, 10)), 'ends_at': _iso(DateTime(2026, 12, 1, 10, 30))},
    ]));
    expect(find.text('Reservada'), findsOneWidget);
  });

  testWidgets('«desde \$X» para un servicio que cambia de precio', (tester) async {
    await pump(tester);
    expect(find.textContaining('desde'), findsWidgets);
  });

  testWidgets('«Lo decido en el local»: precio en el local y se pide sin servicios', (tester) async {
    final sent = await pump(tester);
    await tester.tap(find.text('Lo decido en el local').first);
    await tester.pumpAndSettle();
    expect(find.text('Precio: se acuerda en el local'), findsOneWidget);
    await tester.tap(find.text('Lo antes posible'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Continuar: tus datos'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Tu nombre'), 'Ana');
    await tester.enterText(find.widgetWithText(TextField, 'Tu celular'), '3001234567');
    await tester.tap(find.widgetWithText(FilledButton, 'Pedir cita'));
    await tester.pumpAndSettle();
    expect(sent.single.services, isEmpty);
    expect(sent.single.start, DateTime(2026, 12, 1, 9));
    expect(find.text('Tu cita queda por confirmar; te avisamos por WhatsApp'), findsOneWidget);
    expect(find.text('Agregar a mi calendario'), findsOneWidget);
  });

  testWidgets('con «Confirmar solo» el cliente ve la cita confirmada', (tester) async {
    await pump(tester, booking: _booking(autoConfirm: true), confirmed: true);
    await tester.tap(find.text('Corte'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lo antes posible'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Continuar: tus datos'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Tu nombre'), 'Ana');
    await tester.enterText(find.widgetWithText(TextField, 'Tu celular'), '3001234567');
    await tester.tap(find.widgetWithText(FilledButton, 'Pedir cita'));
    await tester.pumpAndSettle();
    expect(find.text('¡Listo! Tu cita está confirmada'), findsOneWidget);
  });

  testWidgets('si la hora se ocupó mientras tanto, avisa y no la pide', (tester) async {
    final sent = await pump(tester,
        reloaded: _booking(busy: [
          {'staff_id': 'carlos', 'starts_at': _iso(DateTime(2026, 12, 1, 9)), 'ends_at': _iso(DateTime(2026, 12, 1, 9, 30))},
        ]));
    await tester.tap(find.text('Corte'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lo antes posible'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Continuar: tus datos'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Tu nombre'), 'Ana');
    await tester.enterText(find.widgetWithText(TextField, 'Tu celular'), '3001234567');
    await tester.tap(find.widgetWithText(FilledButton, 'Pedir cita'));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(find.text('Esa hora la acaban de tomar, elige otra.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('en el computador, la reserva y los datos van lado a lado', (tester) async {
    await pump(tester, size: const Size(1280, 900));
    expect(find.text('Tu reserva'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Tu nombre'), findsOneWidget);
  });
}
