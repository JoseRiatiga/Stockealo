import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:stockealo/admin/admin_business_detail.dart';
import 'package:stockealo/admin/admin_inbox.dart';
import 'package:stockealo/admin/admin_payment_sheets.dart';
import 'package:stockealo/admin/admin_section.dart';
import 'package:stockealo/admin/admin_shell.dart';
import 'package:stockealo/admin/admin_widgets.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/pro/data/pro_admin_service.dart';

/// El panel en cinco secciones (0.18.30): cada función de las doce de antes tiene su
/// lugar, «Dar Pro» está una sola vez y los negocios de prueba no se mezclan.
void main() {
  final calls = <(String, Map<String, dynamic>)>[];
  final now = DateTime.now();
  String iso(DateTime d) => d.toUtc().toIso8601String();
  DateTime ago(int days) => now.subtract(Duration(days: days));
  DateTime ahead(int days) => now.add(Duration(days: days));
  var testMarked = false;
  final broken = <String>{};

  Map<String, dynamic> business(String id, String name, String owner, {String? kind, int open = 0, String? slug, bool test = false}) => {
        'id': id, 'name': name, 'owner_email': '$owner@ejemplo.com', 'owner_name': owner, 'country': 'CO', 'pro': kind != null, 'kind': kind,
        'pro_until': kind == null ? null : iso(ahead(20)), 'branches_open': open, 'store_slug': slug, 'store_enabled': slug != null,
        'test': test, 'created_at': iso(ago(60)),
      };

  Future<dynamic> fake(String fn, Map<String, dynamic>? params) async {
    calls.add((fn, params ?? const {}));
    if (broken.contains(fn)) throw const ProAdminException('Se cayó la señal');
    return switch (fn) {
      'admin_me' => {'email': 'jose@ejemplo.com', 'role': ProAdminService.instance.role.value},
      'admin_summary' => {
          'users_total': 18, 'users_7d': 3, 'businesses_total': 14, 'businesses_pro': 4, 'businesses_test': 3,
          'stores_total': 5, 'stores_live': 3, 'codes_unused': 2,
        },
      'admin_get_config' => {
          'settings': {'nequi_number': '300', 'nequi_name': 'Jose', 'whatsapp': '300', 'show_pricing': 'on'},
          'plans': [
            {'id': 'business_month_cop', 'kind': 'business', 'period': 'month', 'currency': 'COP', 'price': 39900, 'active': true},
            {'id': 'business_week_cop', 'kind': 'business', 'period': 'week', 'currency': 'COP', 'price': 12900, 'active': false},
          ],
        },
      'admin_payment_totals' => {
          'month_gateway': 3990000, 'month_manual': 12980000, 'month_gateway_count': 1, 'month_manual_count': 2, 'prev_month': 12980000,
          'total_gateway': 3990000, 'total_manual': 25960000,
        },
      'admin_health' => {
          'expiring': [
            {'business': 'Barbería Centro', 'owner_email': 'luis@ejemplo.com', 'phone': '3000000001', 'kind': 'services', 'ends_at': iso(ahead(3))},
            {'business': 'Tienda Ana', 'owner_email': 'ana@ejemplo.com', 'phone': '3000000002', 'kind': 'business', 'ends_at': iso(ahead(5))},
          ],
          'no_cloud': [
            {'email': 'pedro@ejemplo.com', 'name': 'Pedro', 'created_at': iso(ago(6))},
          ],
          'usage': {'db_bytes': 94371840, 'db_limit_bytes': 524288000, 'storage_bytes': 64424509, 'storage_objects': 18, 'storage_limit_bytes': 1073741824},
        },
      'admin_list_contacts' => {
          'ana@ejemplo.com': {'at': iso(now), 'by': 'jose@ejemplo.com'},
          'luis@ejemplo.com': {'at': iso(ago(40)), 'by': 'jose@ejemplo.com'},
        },
      'admin_list_feedback' => [
          {'id': 'f1', 'kind': 'FALLO', 'message': 'No me deja cerrar la caja'},
          {'id': 'f2', 'kind': 'IDEA', 'message': 'Fotos al proveedor'},
        ],
      'admin_error_groups' => [
          {'fingerprint': 'e1', 'message': 'Al abrir Reportes', 'count': 4, 'last_at': iso(now), 'status': 'NUEVO'},
          {'fingerprint': 'e2', 'message': 'Ya visto', 'count': 1, 'last_at': iso(now), 'status': 'EN_PROCESO'},
        ],
      'admin_funnel' => {'accounts': 18, 'with_business': 14, 'businesses': 14, 'with_products': 11, 'with_sales': 9, 'with_pro': 4},
      'admin_ai_usage' => {'days': [], 'users_today': 5},
      'admin_app_versions' => [
          {'platform': 'web', 'version': '0.18.30', 'count': 9},
        ],
      'admin_find_businesses' => [
          business('b1', 'Barbería Centro', 'luis', kind: 'services', open: 1, slug: 'centro'),
          business('b2', 'Moda Lina', 'lina', slug: 'lina'),
          business('b3', 'Prueba Ropa', 'jose', kind: 'business', test: true),
        ],
      'admin_business_detail' => {
          'id': 'b1', 'name': 'Barbería Centro', 'country': 'CO', 'created_at': iso(ago(60)), 'test': testMarked,
          'owner_email': 'luis@ejemplo.com', 'owner_name': 'Luis',
          'pro': {'active': true, 'kind': 'services', 'ends_at': iso(ahead(20))},
          'store': {'slug': 'centro', 'enabled': true, 'products': 12, 'updated_at': iso(ago(2))},
          'branches': {'allowance': 2, 'open': 1, 'slots': []},
          'payments': [
            {'reference': 'x', 'kind': 'services', 'period': 'month', 'amount_in_cents': 8990000, 'currency': 'COP', 'status': 'APPROVED', 'source': 'manual', 'payment_method': 'NEQUI', 'paid_on': '2026-11-29', 'created_at': iso(ago(27))},
          ],
        },
      'admin_set_test_business' => (() {
          testMarked = params!['p_test'] == true;
          return null;
        })(),
      'admin_list_users' => [
          {'email': 'luis@ejemplo.com', 'name': 'Luis', 'phone': '3000000001', 'created_at': iso(ago(60)), 'last_sign_in_at': iso(now), 'businesses': 1, 'pro': true},
          {'email': 'pedro@ejemplo.com', 'created_at': iso(ago(2)), 'businesses': 0},
        ],
      'admin_list_subscriptions' => [
          {'id': 's1', 'kind': 'business', 'business_id': 'b2', 'business_name': 'Moda Lina', 'owner_email': 'lina@ejemplo.com', 'source': 'gateway', 'starts_at': iso(ago(40)), 'ends_at': iso(ago(10)), 'active': false, 'gateway_paid_in_cents': 3990000},
          {'id': 's2', 'kind': 'business', 'business_id': 'b3', 'business_name': 'Prueba Ropa', 'owner_email': 'jose@ejemplo.com', 'source': 'manual', 'starts_at': iso(now), 'ends_at': iso(ahead(30)), 'active': true, 'test': true},
        ],
      'admin_list_admins' => [
          {'email': 'jose@ejemplo.com', 'role': 'OWNER'},
        ],
      'admin_list_actions' => [
          {'action': 'grant_pro', 'admin_email': 'jose@ejemplo.com', 'mine': true, 'business': 'Taller Norte', 'created_at': iso(now), 'detail': {'days': 30, 'kind': 'services', 'amount': 89900}},
        ],
      'admin_list_payments' || 'admin_list_pro_codes' || 'admin_list_coupons' => [],
      'admin_get_maintenance' => {'state': 'off'},
      _ => null,
    };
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
    broken.clear();
    testMarked = false;
    AdminInbox.instance.reset();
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

  Future<void> save(WidgetTester tester, String name) async {
    expect(tester.takeException(), isNull, reason: name);
    final out = Platform.environment['PREVIEW_OUT'];
    if (out == null) return;
    await tester.runAsync(() async {
      final image = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$out/secciones_$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  Future<void> openShell(WidgetTester tester, {Size size = const Size(1440, 1300)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RepaintBoundary(
      key: shot,
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        debugShowCheckedModeBanner: false,
        home: AdminShell(email: 'jose@ejemplo.com', onSignOut: () {}),
      ),
    ));
    await settle(tester);
  }

  /// Entra a una pestaña como lo hace una persona: el menú y después la pestaña
  Future<void> go(WidgetTester tester, AdminTab t) async {
    if (find.byTooltip('Open navigation menu').evaluate().isNotEmpty) {
      await tester.tap(find.byTooltip('Open navigation menu'));
      await settle(tester);
    }
    await tester.tap(find.text(t.section.label).last);
    await settle(tester);
    if (t.section.tabs.length > 1) {
      await tester.tap(find.textContaining(t.label).first);
      await settle(tester);
    }
  }

  /// Lo que hacían las doce secciones, y dónde queda
  const home = <AdminTab, List<String>>{
    AdminTab.home: ['Por atender', 'Plata del mes', 'Números', 'De la cuenta a la primera venta', 'Stocky'],
    AdminTab.businesses: ['Con Pro', 'Con tienda', 'De prueba'],
    AdminTab.people: ['Nuevas esta semana', 'Sin negocio'],
    AdminTab.payments: ['Registrar pago'],
    AdminTab.subscriptions: ['Activas', 'Terminadas', 'Todas'],
    AdminTab.plans: ['Mostrar precios y compra en la app', 'Planes', 'Aviso de precios'],
    AdminTab.codes: ['Crear código', 'Códigos canjeables', 'Cupones de descuento'],
    AdminTab.messages: ['En revisión', 'Preguntas', 'No me deja cerrar la caja'],
    AdminTab.errors: ['Por revisar', 'Corregidos', 'Al abrir Reportes'],
    AdminTab.maintenance: ['Mantenimiento'],
    AdminTab.cloud: ['Espacio en la nube', 'Buscar archivos sin uso', 'Copia diaria', 'Hacer copia ahora'],
    AdminTab.contact: ['Número de Nequi', 'Nombre en Nequi', 'WhatsApp de ventas', 'Llave pública de Wompi'],
    AdminTab.team: ['Agregar', 'Cambiar'],
    AdminTab.log: ['Le diste 1 mes de Pro Servicios a Taller Norte'],
  };

  test('todas las pestañas están en la lista de arriba', () => expect(home.keys, AdminTab.values));

  for (final size in const [Size(1440, 1300), Size(390, 1500)]) {
    testWidgets('cada función tiene su lugar, a ${size.width.toInt()} px y sin desbordes', (tester) async {
      await openShell(tester, size: size);
      for (final e in home.entries) {
        await go(tester, e.key);
        for (final text in e.value) {
          expect(find.textContaining(text), findsWidgets, reason: '${e.key.section.label} › ${e.key.label}: $text');
        }
        await save(tester, '${e.key.name}_${size.width.toInt()}');
      }
    });
  }

  testWidgets('«Dar Pro» no está en ninguna pestaña: solo en la ficha del negocio', (tester) async {
    await openShell(tester);
    for (final t in AdminTab.values) {
      await go(tester, t);
      expect(find.text('Dar Pro'), findsNothing, reason: t.label);
    }
    await go(tester, AdminTab.businesses);
    await tester.tap(find.text('Barbería Centro'));
    await settle(tester);
    expect(find.text('Dar Pro'), findsOneWidget);
    expect(find.text('1 de 2 extra'), findsOneWidget);
    expect(find.text('Publicada'), findsWidgets);
    expect(find.textContaining(adminMoney(89900)), findsOneWidget);
    await save(tester, 'ficha_1440');
  });

  testWidgets('Inicio: lo más urgente arriba, la plata del mes y a quién ya se le escribió', (tester) async {
    await openShell(tester);
    expect(find.text(adminMoney(169700)), findsOneWidget);
    expect(find.text('Por fuera · 2 pagos'), findsOneWidget);
    expect(find.text('sin los de prueba'), findsOneWidget);
    double y(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(y('2 Pro se vencen esta semana'), lessThan(y('2 mensajes sin responder')));
    expect(y('2 mensajes sin responder'), lessThan(y('1 error nuevo')));
    // Ana ya fue contactada hoy; a Luis se le escribió hace 40 días y ya no cuenta
    expect(find.text('Contactado'), findsOneWidget);
    expect(find.text('Ya le escribí'), findsOneWidget);
    await tester.tap(find.text('Ya le escribí'));
    await settle(tester);
    expect(sent('admin_set_contacted').single, {'p_email': 'luis@ejemplo.com', 'p_contacted': true});
    // El número del menú suma mensajes y errores sin revisar
    expect(find.text('3'), findsOneWidget);
    await tester.tap(find.text('1 error nuevo'));
    await settle(tester);
    expect(find.text('Errores · 1'), findsOneWidget);
  });

  testWidgets('Inicio: si una parte falla, el resto se ve', (tester) async {
    broken.addAll(['admin_payment_totals', 'admin_list_feedback', 'admin_health']);
    await openShell(tester);
    expect(find.textContaining('No se pudo sumar'), findsOneWidget);
    expect(find.textContaining('No se pudo revisar a quién escribirle'), findsOneWidget);
    expect(find.textContaining('Todo en orden'), findsNothing, reason: 'no se sabe si está en orden');
    expect(find.text('1 error nuevo'), findsOneWidget);
    expect(find.text('Negocios'), findsOneWidget);
  });

  testWidgets('Negocios: los de prueba van aparte y Suscripciones no los cuenta', (tester) async {
    await openShell(tester);
    await go(tester, AdminTab.businesses);
    expect(find.text('2 negocios · 1 con Pro · 1 de prueba aparte'), findsOneWidget);
    expect(find.text('Prueba Ropa'), findsNothing);
    expect(find.text('Sin Pro (no se ve)'), findsOneWidget);
    await tester.tap(find.text('De prueba'));
    await settle(tester);
    expect(find.text('Prueba Ropa'), findsOneWidget);
    expect(find.text('Barbería Centro'), findsNothing);
    await go(tester, AdminTab.subscriptions);
    await tester.tap(find.text('Todas'));
    await settle(tester);
    expect(find.text('Moda Lina'), findsOneWidget);
    expect(find.text('Prueba Ropa'), findsNothing);
    expect(find.text('0 negocios activos · 1 de prueba aparte'), findsOneWidget);
  });

  Future<void> openPanel(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RepaintBoundary(
      key: shot,
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        home: const Scaffold(body: SingleChildScrollView(padding: EdgeInsets.all(16), child: AdminBusinessPanel(businessId: 'b1'))),
      ),
    ));
    await settle(tester);
  }

  testWidgets('Marcar «De prueba» se confirma y se puede quitar', (tester) async {
    await openPanel(tester);
    await save(tester, 'ficha_390');
    await tester.tap(find.text('Marcar «De prueba»'));
    await settle(tester);
    expect(find.textContaining('En la app no cambia nada'), findsOneWidget);
    expect(sent('admin_set_test_business'), isEmpty);
    await tester.tap(find.text('Sí, marcarlo'));
    await settle(tester);
    expect(sent('admin_set_test_business').single, {'p_business_id': 'b1', 'p_test': true});
    await tester.pump(const Duration(seconds: 6));
    await tester.tap(find.text('Quitar «De prueba»'));
    await settle(tester);
    expect(sent('admin_set_test_business').last['p_test'], false);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('quien no es dueño del panel ve la ficha pero no da Pro ni marca de prueba', (tester) async {
    ProAdminService.instance.role.value = 'SUPPORT';
    await openPanel(tester);
    expect(find.text('Ver sus pagos'), findsOneWidget);
    for (final t in ['Dar Pro', 'Cupos de sede', 'Marcar «De prueba»']) {
      expect(find.text(t), findsNothing, reason: t);
    }
  });

  testWidgets('Crear código abre su ventana y el código creado queda arriba de la lista', (tester) async {
    ProAdminService.debugRpc = (fn, params) async => fn == 'admin_create_pro_codes' ? ['STK-NEW1'] : await fake(fn, params);
    await openShell(tester);
    await go(tester, AdminTab.codes);
    expect(find.text('Duración de Pro'), findsNothing);
    await tester.tap(find.text('Crear código'));
    await settle(tester);
    expect(find.text('Duración de Pro'), findsOneWidget);
    await save(tester, 'crear_codigo');
    await tester.tap(find.text('Crear código').last);
    await settle(tester);
    expect(find.text('Duración de Pro'), findsNothing);
    expect(find.text('STK-NEW1'), findsOneWidget);
  });

  test('un pago de un negocio de prueba se oculta igual que uno del equipo', () {
    expect(adminPaymentHidden('APPROVED', now, 'cliente@ejemplo.com', const {}, test: true), isTrue);
    expect(adminPaymentHidden('APPROVED', now, 'cliente@ejemplo.com', const {}), isFalse);
  });

  test('las suscripciones se agrupan por negocio, la más nueva arriba', () {
    AdminSubscription sub(String id, String? business, String email, DateTime start, DateTime? end, {bool active = true}) =>
        AdminSubscription.fromRow({
          'id': id, 'kind': 'business', 'business_id': business, 'business_name': business, 'owner_email': email, 'source': 'manual',
          'starts_at': iso(start), 'ends_at': end == null ? null : iso(end), 'active': active,
        });
    final groups = AdminSubscriptionGroup.from([
      sub('viejo', 'b1', 'a@x.com', ago(90), ago(60), active: false),
      sub('sin-fin', null, 'G@x.com', ago(50), null),
      sub('nuevo', 'b1', 'a@x.com', ago(1), ahead(40)),
      sub('corto', 'b1', 'a@x.com', ago(5), ahead(3)),
    ]);
    expect([for (final g in groups) g.periods.length], [3, 1]);
    expect(groups.first.periods.first.id, 'nuevo');
    expect(groups.first.activePeriods.map((p) => p.id), ['nuevo', 'corto']);
    expect(groups.first.endingSoon(), isFalse, reason: 'ya renovó: el último periodo termina después');
    expect(groups.last.until, isNull);
  });
}
