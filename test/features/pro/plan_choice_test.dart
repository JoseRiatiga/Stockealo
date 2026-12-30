import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/features/auth/presentation/screens/login_screen.dart';
import 'package:stockealo/features/auth/data/auth_repository.dart';
import 'package:stockealo/features/auth/models/app_user.dart';
import 'package:stockealo/features/business/data/business_repository.dart';
import 'package:stockealo/features/business/models/business.dart';
import 'package:stockealo/features/home/presentation/screens/main_navigation_screen.dart';
import 'package:stockealo/features/pro/data/plan_choice.dart';
import 'package:stockealo/features/pro/presentation/screens/pro_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;

/// 0.18.35: el plan escogido en la página principal se recuerda hasta tener el negocio
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final now = DateTime(2026, 12, 30, 10);
  Uri link(String query) => Uri.parse('https://stockealo.online/app/?$query');

  setUpAll(() async {
    await initializeDateFormatting('es_CO', null);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    dir = await Directory.systemTemp.createTemp('stockealo_plan_');
    await databaseFactory.setDatabasesPath(dir.path);
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() => AppDatabase.instance.useAccount(null));

  test('los botones de planes de la página principal abren el registro y la app entiende su plan', () {
    final page = File('web_site/index.html').readAsStringSync().replaceAll('&amp;', '&');
    final links = [
      for (final m in RegExp(r'href="(/app/\?[^"]*plan=[^"]*)"').allMatches(page)) Uri.parse(m.group(1)!),
    ];
    expect([for (final l in links) PlanChoice.fromUri(l)], const [PlanChoice('business'), PlanChoice('services')]);
    expect(links.every(LoginScreen.opensOnRegister), isTrue);
    // «Anual» le agrega esto al enlace
    expect(page, contains("'&pago=anual'"));
    expect(PlanChoice.fromUri(link('crear=1&plan=servicios&pago=anual')), const PlanChoice('services', yearly: true));
  });

  test('sin plan, o con uno que no existe, no guarda nada', () async {
    expect(PlanChoice.fromUri(link('crear=1')), isNull);
    expect(PlanChoice.fromUri(link('crear=1&plan=vip')), isNull);
    await PlanChoice.remember(link('crear=1'), now: now);
    expect(await PlanChoice.take(now: now), isNull);
  });

  test('se quita de la dirección el plan, y nada más', () {
    expect('${PlanChoice.withoutPlan(link('crear=1&plan=pro&pago=anual'))}', 'https://stockealo.online/app/?crear=1');
    expect('${PlanChoice.withoutPlan(Uri.parse('http://localhost:8080/app/?plan=pro#/x'))}', 'http://localhost:8080/app/#/x');
  });

  test('se guarda antes de tener cuenta, sirve con la cuenta nueva y una sola vez', () async {
    // El archivo compartido ya es de otra cuenta: la nueva usa el suyo
    await AppDatabase.instance.useAccount('cuenta-vieja', 'vieja@x.co');
    await AppDatabase.instance.useAccount(null);
    await PlanChoice.remember(link('crear=1&plan=servicios&pago=anual'), now: now);
    await AppDatabase.instance.useAccount('cuenta-nueva', 'nueva@x.co');
    expect(AppDatabase.instance.openFile, contains('cuenta-nueva'));

    expect(await PlanChoice.take(now: now.add(const Duration(days: 1))), const PlanChoice('services', yearly: true));
    expect(await PlanChoice.take(now: now.add(const Duration(days: 1))), isNull);
  });

  test('a los 7 días se olvida', () async {
    await PlanChoice.remember(link('plan=pro'), now: now);
    expect(await PlanChoice.take(now: now.add(const Duration(days: 8))), isNull);
  });

  for (final (who, opens) in [('la dueña', true), ('un cajero', false)]) {
    testWidgets('con el negocio listo se abre Pro, si es $who: $opens', (tester) async {
      tester.view
        ..physicalSize = const Size(1300, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final owner = opens ? 'u1' : 'otra';
      await tester.runAsync(() async {
        final db = await AppDatabase.instance.database;
        await db.delete('business_members');
        await db.delete('businesses');
        BusinessRepository.instance.setActiveBusiness(null);
        for (final u in ['u1', 'otra']) {
          await db.insert('users', {'id': u, 'email': '$u@x.co', 'password': '', 'name': u, 'created_at': now.toIso8601String()},
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await db.insert('businesses',
            {'id': 'b1', 'user_id': owner, 'name': 'Prueba', 'currency': 'COP', 'created_at': now.toIso8601String()});
        await db.insert('business_members', {
          'id': 'm1', 'business_id': 'b1', 'user_id': 'u1', 'email': 'ana@x.co', 'role': opens ? 'OWNER' : 'CASHIER',
          'status': 'ACTIVE', 'created_at': now.toIso8601String(),
        });
        await PlanChoice.remember(link('crear=1&plan=servicios'));
      });
      AuthRepository.debugCurrentUser = AppUser(id: 'u1', email: 'ana@x.co', name: 'Ana', createdAt: now);
      addTearDown(() => AuthRepository.debugCurrentUser = null);
      await tester.pumpWidget(MaterialApp(home: MainNavigationScreen(userId: 'u1', onLogout: () {})));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(ProScreen), opens ? findsOneWidget : findsNothing);
      if (opens) expect(tester.widget<ProScreen>(find.byType(ProScreen)).choice, const PlanChoice('services'));
      await tester.runAsync(() async => expect(await PlanChoice.take(), isNull, reason: 'una sola vez'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    });
  }

  group('Pro abre con el plan marcado', () {
    final business = Business(id: 'b1', name: 'Prueba', userId: 'u1', createdAt: now);

    setUp(() async {
      String part(Object o) => base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
      final exp = DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/ 1000;
      final client = SupabaseClient('https://nube.test', 'llave', httpClient: MockClient((r) async {
        final body = switch (r.url.pathSegments.last) {
          'pro_plans' => [
              for (final (id, kind, period, price) in const [
                ('pm', 'business', 'month', 39900),
                ('py', 'business', 'year', 399000),
                ('sm', 'services', 'month', 89900),
                ('sy', 'services', 'year', 899000),
              ])
                {'id': id, 'kind': kind, 'period': period, 'currency': 'COP', 'price': price},
            ],
          'pro_settings' => [
              {'key': 'show_pricing', 'value': 'on'},
            ],
          _ => null,
        };
        return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
            request: r, headers: {'content-type': 'application/json; charset=utf-8'});
      }));
      await client.auth.recoverSession(jsonEncode({
        'access_token': '${part({'alg': 'HS256', 'typ': 'JWT'})}.${part({'exp': exp, 'sub': 'u1'})}.firma',
        'token_type': 'bearer',
        'expires_in': 7200,
        'expires_at': exp,
        'refresh_token': 'r',
        'user': {'id': 'u1', 'aud': 'authenticated', 'created_at': '2026-01-01T00:00:00Z', 'app_metadata': {}, 'user_metadata': {}},
      }));
      SupabaseService.debugClient = client;
    });
    tearDown(() => SupabaseService.debugClient = null);

    Future<void> open(WidgetTester tester, Size size, PlanChoice? choice) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: ProScreen(business: business, choice: choice)));
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
    }

    testWidgets('en el celular: lo dice arriba y «Ver el pago» abre ese plan', (tester) async {
      await open(tester, const Size(390, 844), const PlanChoice('services', yearly: true));
      expect(find.text('Escogiste Pro Servicios anual'), findsOneWidget);
      expect(tester.widget<SegmentedButton<bool>>(find.byType(SegmentedButton<bool>)).selected, {true});
      expect(find.text('Ver el pago'), findsOneWidget);
      await tester.tap(find.text('Ver el pago'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.textContaining('899.000'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('en el computador, Pro mensual', (tester) async {
      await open(tester, const Size(1300, 900), const PlanChoice('business'));
      expect(find.text('Escogiste Pro mensual'), findsOneWidget);
      // Cambia de periodo: ya no es lo que escogió
      await tester.tap(find.text('Anual'));
      await tester.pump();
      expect(find.text('Escogiste Pro mensual'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('sin plan escogido no cambia nada', (tester) async {
      await open(tester, const Size(1300, 900), null);
      expect(find.textContaining('Escogiste'), findsNothing);
      expect(find.text('Elige tu plan'), findsOneWidget);
    });
  });
}
