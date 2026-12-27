import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:stockealo/admin/admin_business_detail.dart';
import 'package:stockealo/admin/admin_payment_sheets.dart';
import 'package:stockealo/admin/admin_payments_page.dart';
import 'package:stockealo/admin/admin_subscriptions_page.dart';
import 'package:stockealo/admin/admin_log_page.dart';
import 'package:stockealo/admin/admin_user_detail.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/pro/data/pro_admin_service.dart';

/// Pagos por fuera en el panel (0.18.29): dar Pro con su pago o de regalo, registrar uno
/// que ya llegó, anularlo y las sumas de la página Pagos.
void main() {
  final calls = <(String, Map<String, dynamic>)>[];
  final now = DateTime.now();
  String day(DateTime d) => d.toIso8601String().substring(0, 10);
  String iso(DateTime d) => d.toUtc().toIso8601String();
  Completer<void>? hold;
  Object? giveError;
  var voided = false;

  Map<String, dynamic> sub(String id, DateTime from, DateTime to, {bool gift = false, int? paid, String kind = 'business'}) => {
        'id': id,
        'kind': kind,
        'business_id': 'b1',
        'business_name': 'Prueba Ropa',
        'owner_email': 'cliente@ejemplo.com',
        'source': 'manual',
        // Los dos se dieron el mismo día: el segundo cubre desde donde termina el primero
        'starts_at': iso(DateTime(2026, 11, 26)),
        'ends_at': iso(to),
        'covers_from': iso(from),
        'active': to.isAfter(now),
        'gift': gift,
        'manual_paid_in_cents': paid,
        'manual_paid_on': paid == null ? null : '2026-11-26',
      };

  Future<dynamic> fake(String fn, Map<String, dynamic>? params) async {
    calls.add((fn, params ?? const {}));
    switch (fn) {
      case 'admin_get_config':
        return {
          'settings': <String, dynamic>{},
          'plans': [
            for (final (id, kind, period, price, active) in [
              ('business_month_cop', 'business', 'month', 39900, true),
              ('business_year_cop', 'business', 'year', 399000, true),
              ('business_week_cop', 'business', 'week', 12900, false),
              ('services_month_cop', 'services', 'month', 89900, true),
            ])
              {'id': id, 'kind': kind, 'period': period, 'currency': 'COP', 'price': price, 'active': active},
          ],
        };
      case 'admin_user_detail':
        return {
          'account': {'email': 'cliente@ejemplo.com', 'name': 'Cliente'},
          'businesses': [
            {'id': 'b1', 'name': 'Prueba Ropa', 'role': 'OWNER', 'country': 'CO', 'pro': {'active': true, 'kind': 'business', 'ends_at': iso(DateTime(2027, 12, 26))}},
          ],
          'subscriptions': [
            {'kind': 'business', 'source': 'manual', 'manual_paid': true, 'starts_at': iso(now), 'ends_at': iso(DateTime(2027, 12, 26)), 'active': true, 'business': 'Prueba Ropa'},
            {'kind': 'business', 'source': 'manual', 'gift': true, 'starts_at': iso(now), 'ends_at': iso(DateTime(2027, 12, 26)), 'active': true, 'business': 'Prueba Ropa'},
          ],
        };
      case 'admin_business_detail':
        return {
          'id': 'b1', 'name': 'Prueba Ropa', 'country': 'CO', 'owner_email': 'cliente@ejemplo.com',
          'pro': {'active': true, 'kind': 'business', 'ends_at': iso(DateTime(2027, 12, 26))},
          'branches': {'allowance': 0, 'open': 0, 'slots': []},
          'payments': [],
        };
      case 'admin_list_notes':
        return {'notes': [], 'contacted': null};
      case 'admin_find_businesses':
        return [
          {'id': 'b1', 'name': 'Prueba Ropa', 'owner_email': 'cliente@ejemplo.com', 'pro': true},
        ];
      case 'admin_list_subscriptions':
        return [
          sub('s1', DateTime(2026, 11, 26), DateTime(2026, 12, 26), paid: 3990000),
          sub('s2', DateTime(2027, 11, 26), DateTime(2027, 12, 26)),
          if (params?['p_business_id'] == null) sub('s3', DateTime(2027, 1, 1), DateTime(2027, 1, 8), gift: true, kind: 'services'),
        ];
      case 'admin_give_pro':
        await hold?.future;
        if (giveError != null) throw giveError!;
        return {'active': true};
      case 'admin_list_admins':
        return [
          {'email': 'jose@ejemplo.com', 'role': 'OWNER'},
        ];
      case 'admin_payment_totals':
        return params?['p_include_team'] == true
            ? {'month_gateway': 4190000, 'month_manual': 3990000, 'total_gateway': 4190000, 'total_manual': 16970000}
            : {'month_gateway': 3990000, 'month_manual': 3990000, 'total_gateway': 3990000, 'total_manual': 16970000};
      case 'admin_void_payment':
        voided = true;
        return null;
      case 'admin_list_payments':
        return [
          {
            'reference': 'EXT-1', 'business_name': 'Prueba Ropa', 'user_email': 'cliente@ejemplo.com', 'kind': 'business', 'period': 'month',
            'amount_in_cents': 3990000, 'currency': 'COP', 'status': voided ? 'VOIDED' : 'APPROVED', 'payment_method': 'NEQUI',
            'created_at': iso(now), 'source': 'manual', 'paid_on': day(now), 'recorded_by': 'jose@ejemplo.com', 'mine': true,
          },
          {
            'reference': 'EXT-2', 'business_name': 'Prueba Ropa', 'user_email': 'cliente@ejemplo.com', 'kind': 'business', 'period': 'quarter',
            'amount_in_cents': 11970000, 'currency': 'COP', 'status': 'APPROVED', 'payment_method': 'EFECTIVO',
            'created_at': iso(now), 'source': 'manual', 'paid_on': '2026-11-20', 'recorded_by': 'otro@ejemplo.com', 'mine': false,
          },
          {
            'reference': 'STK-1', 'business_name': 'Otro negocio', 'user_email': 'otro@ejemplo.com', 'kind': 'business', 'period': 'month',
            'amount_in_cents': 3990000, 'currency': 'COP', 'status': 'APPROVED', 'payment_method': 'NEQUI', 'created_at': iso(now), 'source': 'gateway',
          },
          {
            'reference': 'STK-2', 'business_name': 'Prueba', 'user_email': 'jose@ejemplo.com', 'kind': 'business', 'period': 'month',
            'amount_in_cents': 200000, 'currency': 'COP', 'status': 'APPROVED', 'payment_method': 'NEQUI', 'created_at': iso(now), 'source': 'gateway',
          },
        ];
    }
    return null;
  }

  setUpAll(() async {
    await initializeDateFormatting('es_CO');
    final loader = FontLoader('Inter');
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/inter/Inter-$w.ttf'));
    }
    await loader.load();
    await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  setUp(() {
    calls.clear();
    hold = null;
    giveError = null;
    voided = false;
    ProAdminService.debugRpc = fake;
    ProAdminService.instance.role.value = 'OWNER';
  });
  tearDown(() {
    ProAdminService.debugRpc = null;
    ProAdminService.instance.role.value = 'VIEWER';
  });

  List<Map<String, dynamic>> sent(String fn) => [for (final c in calls) if (c.$1 == fn) c.$2];

  final shot = GlobalKey();
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> open(WidgetTester tester, Widget page, {Size size = const Size(390, 1100)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RepaintBoundary(
      key: shot,
      child: MaterialApp(theme: AppTheme.lightTheme, debugShowCheckedModeBanner: false, home: Scaffold(body: page)),
    ));
    await settle(tester);
  }

  Future<void> save(WidgetTester tester, String name) async {
    expect(tester.takeException(), isNull);
    final out = Platform.environment['PREVIEW_OUT'];
    if (out == null) return;
    await tester.runAsync(() async {
      final image = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$out/pago_$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  Future<void> openGive(WidgetTester tester) async {
    await open(tester, const SingleChildScrollView(child: AdminBusinessPanel(businessId: 'b1')));
    await tester.tap(find.text('Dar Pro'));
    await settle(tester);
  }

  testWidgets('Dar Pro con pago: sugiere el precio y manda el plan y el pago juntos, en pesos', (tester) async {
    await openGive(tester);
    expect(find.text('Los días se suman a lo que ya tenga.'), findsOneWidget);
    expect(find.textContaining('Pro · hasta el 26 dic'), findsOneWidget);
    await save(tester, 'dar');
    await tester.tap(find.text('1 año'));
    await settle(tester);
    expect(find.textContaining('399.000'), findsWidgets);
    await tester.tap(find.text('1 semana'));
    await settle(tester);
    expect(find.text('Escribe cuánto te pagó'), findsOneWidget, reason: 'la semana no tiene precio a la venta');
    await tester.tap(find.text('3 meses'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), '100000');
    await tester.tap(find.text('1 mes'));
    await tester.tap(find.text('Efectivo'));
    await settle(tester);
    await tester.tap(find.textContaining('Dar Pro y guardar'));
    await settle(tester);

    final p = sent('admin_give_pro').single;
    expect(p['p_business_id'], 'b1');
    expect(p['p_days'], 30);
    expect(p['p_kind'], 'business');
    expect(p['p_gift'], false);
    expect(p['p_amount'], 100000, reason: 'lo escrito a mano no lo cambia la duración, y va en pesos');
    expect(p['p_method'], 'EFECTIVO');
    expect(p['p_paid_on'], day(now));
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('Dar Pro de regalo: no manda valor', (tester) async {
    await openGive(tester);
    await tester.tap(find.text('Es un regalo'));
    await settle(tester);
    expect(find.textContaining('no suma en tus ingresos', findRichText: true), findsOneWidget);
    expect(find.text('¿Cómo te pagó?'), findsNothing);
    await save(tester, 'regalo');
    await tester.tap(find.text('Dar Pro de regalo'));
    await settle(tester);
    final p = sent('admin_give_pro').single;
    expect(p['p_gift'], true);
    expect(p.containsKey('p_amount'), isFalse);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('doble toque: una sola petición, y al reintentar va la misma clave', (tester) async {
    hold = Completer<void>();
    giveError = const ProAdminException('Se cayó la señal');
    await openGive(tester);
    final button = find.textContaining('Dar Pro y guardar');
    await tester.tap(button);
    await tester.tap(button);
    await tester.pump();
    expect(sent('admin_give_pro'), hasLength(1));
    hold!.complete();
    await settle(tester);
    await tester.pump(const Duration(seconds: 6));
    giveError = null;
    await tester.tap(button);
    await settle(tester);
    final both = sent('admin_give_pro');
    expect(both, hasLength(2));
    expect(both[0]['p_request_id'], both[1]['p_request_id']);
    expect('${both[0]['p_request_id']}', hasLength(36));
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('Registrar pago: escoge el plan sin pago, avisa si ya tiene uno y guarda', (tester) async {
    await open(tester, const AdminPaymentsPage());
    await tester.tap(find.text('Registrar pago'));
    await settle(tester);
    await tester.tap(find.widgetWithText(ListTile, 'Prueba Ropa'));
    await settle(tester);
    expect(find.textContaining('ya tiene un pago'), findsNothing);
    await tester.tap(find.text('Pro · ${adminShortDate(DateTime(2026, 11, 26))} al ${adminShortDate(DateTime(2026, 12, 26))}'));
    await settle(tester);
    expect(find.textContaining('Este plan ya tiene un pago de'), findsOneWidget);
    await save(tester, 'registrar');
    await tester.tap(find.text('Pro · ${adminShortDate(DateTime(2027, 11, 26))} al ${adminShortDate(DateTime(2027, 12, 26))}'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, 'Me envió el comprobante');
    await tester.tap(find.text('Guardar pago'));
    await settle(tester);
    final p = sent('admin_record_payment').single;
    expect(p['p_subscription_id'], 's2');
    expect(p['p_amount'], 39900);
    expect(p['p_method'], 'NEQUI');
    expect(p['p_note'], 'Me envió el comprobante');
    expect(sent('admin_give_pro'), isEmpty);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('Pagos: sumas de la nube, separadas, y siempre sin los pagos de prueba', (tester) async {
    await open(tester, const AdminPaymentsPage(), size: const Size(1200, 900));
    expect(find.textContaining('79.800'), findsOneWidget);
    expect(find.textContaining('209.600'), findsOneWidget);
    expect(find.textContaining('Pro · 3 meses · Prueba Ropa · Efectivo'), findsOneWidget);
    expect(find.textContaining('Pagado hoy · lo registraste tú'), findsOneWidget);
    expect(find.textContaining('lo registró otro@ejemplo.com'), findsOneWidget);
    expect(find.text('Anular pago'), findsNWidgets(2), reason: 'los de Wompi no se anulan aquí');
    await save(tester, 'pagos_1200');
    await tester.tap(find.byType(FilterChip));
    await settle(tester);
    expect(find.textContaining('79.800'), findsOneWidget, reason: 'mostrar los de prueba no cambia las sumas');
    expect(find.textContaining('209.600'), findsOneWidget);
    expect(find.text('De prueba, no suma'), findsOneWidget, reason: 'solo el pago hecho por el equipo');
    await save(tester, 'pagos_prueba_1200');
  });

  testWidgets('Pagos en el celular, sin desbordes', (tester) async {
    await open(tester, const AdminPaymentsPage());
    await save(tester, 'pagos_390');
    await tester.tap(find.byType(FilterChip));
    await settle(tester);
    await save(tester, 'pagos_prueba_390');
  });

  testWidgets('Anular pago: confirma, y queda tachado sin sumar', (tester) async {
    await open(tester, const AdminPaymentsPage(), size: const Size(1200, 900));
    await tester.tap(find.text('Anular pago').first);
    await settle(tester);
    expect(find.textContaining('Prueba Ropa sigue con su Pro.'), findsOneWidget);
    expect(sent('admin_void_payment'), isEmpty);
    await tester.tap(find.text('Anular pago').last);
    await settle(tester);
    expect(sent('admin_void_payment').single, {'p_reference': 'EXT-1'});
    expect(find.text('Anulado'), findsOneWidget);
    expect(find.textContaining('no suma'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('quien no es dueño del panel ve los pagos pero no los registra ni los anula', (tester) async {
    ProAdminService.instance.role.value = 'SUPPORT';
    await open(tester, const AdminPaymentsPage(), size: const Size(1200, 900));
    expect(find.textContaining('solo el dueño del panel'), findsOneWidget);
    expect(find.text('Registrar pago'), findsNothing);
    expect(find.text('Anular pago'), findsNothing);
    expect(find.textContaining('79.800'), findsOneWidget);
  });

  testWidgets('la ficha de la persona lleva a la del negocio, y ahí se da Pro', (tester) async {
    await open(tester, const SingleChildScrollView(child: AdminUserDetailDialog(email: 'cliente@ejemplo.com')), size: const Size(1200, 1000));
    expect(find.textContaining('pagado por fuera'), findsOneWidget);
    expect(find.textContaining('de regalo'), findsOneWidget);
    expect(find.text('Dar Pro'), findsNothing, reason: 'solo está en la ficha del negocio');
    await tester.tap(find.text('Ver ficha'));
    await settle(tester);
    await tester.tap(find.text('Dar Pro'));
    await settle(tester);
    expect(find.text('Los días se suman a lo que ya tenga.'), findsOneWidget);
    expect(find.text('Cambiar'), findsNothing);
    expect(sent('admin_give_pro'), isEmpty, reason: 'nada se da hasta el botón final');
    await save(tester, 'ficha_1200');
    await tester.tap(find.textContaining('Dar Pro y guardar'));
    await settle(tester);
    expect(sent('admin_give_pro').single['p_business_id'], 'b1');
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('Suscripciones: un renglón por negocio, con sus periodos adentro', (tester) async {
    await open(tester, const AdminSubscriptionsPage());
    expect(find.text('Prueba Ropa'), findsOneWidget);
    expect(find.text('3 periodos'), findsOneWidget);
    expect(find.text('Dar Pro'), findsNothing);
    await tester.tap(find.text('Prueba Ropa'));
    await settle(tester);
    expect(find.text('No suma'), findsOneWidget);
    expect(find.text('Sin pago anotado'), findsOneWidget);
    expect(find.text(adminMoney(39900)), findsOneWidget);
    await save(tester, 'suscripciones');
    // Terminar cierra juntos todos los vigentes: si queda uno, el negocio sigue con Pro
    await tester.tap(find.text('Terminar suscripción'));
    await settle(tester);
    expect(sent('admin_end_subscriptions'), isEmpty);
    await tester.tap(find.text('Terminar'));
    await settle(tester);
    expect(sent('admin_end_subscriptions').single['p_ids'], unorderedEquals([
      if (DateTime(2026, 12, 26).isAfter(now)) 's1',
      's2',
      's3',
    ]));
    await tester.pump(const Duration(seconds: 6));
  });

  test('la actividad del panel cuenta los pagos', () {
    String label(String action, Map<String, dynamic> detail) => adminActionLabel({'action': action, 'detail': detail, 'business': 'Prueba Ropa'});
    expect(label('grant_pro', {'days': 30, 'kind': 'business'}), 'Le dio 1 mes de Pro a Prueba Ropa');
    expect(label('grant_pro', {'days': 7, 'kind': 'business', 'gift': true}), 'Le dio 1 semana de Pro a Prueba Ropa, de regalo');
    expect(label('grant_pro', {'days': 30, 'kind': 'business', 'amount': 39900}), contains('y anotó un pago de ${adminMoney(39900)}'));
    expect(label('record_payment', {'amount': 39900}), 'Anotó un pago de ${adminMoney(39900)} de Prueba Ropa');
    expect(label('void_payment', {'amount': 39900}), 'Anuló un pago de ${adminMoney(39900)} de Prueba Ropa');
  });
}
