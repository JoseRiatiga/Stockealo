import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/store/data/online_store_service.dart';
import 'package:stockealo/features/store/presentation/widgets/store_map.dart';
import 'package:stockealo/store_web/store_page.dart';

/// 0.18.10 (docs/plan-0.18.9.md, puntos 6 y 7)
void main() {
  setUpAll(() => StoreMap.showTiles = false);

  group('ubicación de la tienda (OpenStreetMap)', () {
    test('se guarda y se lee la ubicación; la que no tiene sentido se descarta', () {
      const look = StoreLook(lat: 4.60971, lng: -74.08175);
      final json = look.toJson();
      expect(json['lat'], 4.60971);
      expect(StoreLook.fromJson(json).hasLocation, isTrue);
      expect(StoreLook.fromJson({'lat': 0, 'lng': 0}).hasLocation, isFalse, reason: '0,0 no es un local');
      expect(StoreLook.fromJson({'lat': 120, 'lng': 10}).hasLocation, isFalse);
      expect(StoreLook.fromJson({'lat': 'hola'}).hasLocation, isFalse);
      expect(look.copyWith(clearLocation: true).hasLocation, isFalse);
      // Sin mapa va null (para quitarlo); las apps viejas no lo mandan y la nube conserva el que había
      expect(const StoreLook().toJson()['lat'], isNull);
      expect(const StoreLook().toJson().containsKey('lat'), isTrue);
    });

    test('«Cómo llegar» abre Google Maps por enlace en el punto exacto', () {
      final uri = StoreMap.directions(4.60971, -74.08175);
      expect(uri.host, 'www.google.com');
      expect(uri.queryParameters['destination'], '4.60971,-74.08175');
    });

    test('buscar una dirección usa OpenStreetMap (Nominatim) y devuelve el punto', () async {
      Uri? asked;
      final client = MockClient((req) async {
        asked = req.url;
        return http.Response(jsonEncode([
          {'lat': '4.6097102', 'lon': '-74.0817500'},
        ]), 200);
      });
      final p = await StoreMap.search('Cra. 7 # 12-34, Bogotá', countryCode: 'CO', client: client);
      expect(asked?.host, 'nominatim.openstreetmap.org');
      expect(asked?.queryParameters['countrycodes'], 'co');
      expect(p?.latitude, closeTo(4.60971, 0.0001));
      final none = await StoreMap.search('nada', client: MockClient((_) async => http.Response('[]', 200)));
      expect(none, isNull);
    });

    test('el mapa es OpenStreetMap, sin claves ni servicios que cobren', () {
      final src = File('lib/features/store/presentation/widgets/store_map.dart').readAsStringSync();
      expect(src, contains('tile.openstreetmap.org'));
      expect(src, contains("'© OpenStreetMap'"));
      expect(src.toLowerCase(), isNot(contains('maps.googleapis.com')));
      expect(src.toLowerCase(), isNot(contains('apikey')));
    });

    testWidgets('la tienda muestra «Visítanos» con el mapa y «Cómo llegar»', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      const store = PublicStore(
        slug: 'isap',
        whatsapp: '573001234567',
        businessName: 'ISAP BOUTIQUE',
        currency: 'COP',
        address: 'Cra. 7 # 12-34',
        look: StoreLook(lat: 4.60971, lng: -74.08175),
        products: [StoreProduct(id: '1', name: 'Blusa', category: 'Blusas', price: 50000)],
      );
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: StorePage(slug: 'isap', loader: (_) async => store),
      ));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Visítanos'), 300, scrollable: find.byType(Scrollable).first);
      expect(find.text('Visítanos'), findsOneWidget);
      expect(find.byType(FlutterMap), findsOneWidget);
      expect(find.text('Cómo llegar'), findsOneWidget);
    });

    testWidgets('sin ubicación, la tienda muestra la dirección como antes (sin mapa)', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      const store = PublicStore(
        slug: 'isap',
        whatsapp: '573001234567',
        businessName: 'ISAP BOUTIQUE',
        currency: 'COP',
        address: 'Cra. 7 # 12-34',
        products: [StoreProduct(id: '1', name: 'Blusa', category: 'Blusas', price: 50000)],
      );
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: StorePage(slug: 'isap', loader: (_) async => store),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(FlutterMap), findsNothing);
      expect(find.text('Visítanos'), findsNothing);
    });

    test('la nube guarda la ubicación solo si es válida', () {
      final sql = File('supabase/migrations/20261218000000_store_location.sql').readAsStringSync();
      expect(sql, contains('<= 90'));
      expect(sql, contains('<= 180'));
      // Una app vieja (sin 'lat') no borra la ubicación guardada
      expect(sql, contains("p_look ? ''lat''"));
    });
  });

  group('pantalla Pro', () {
    test('más ancha en el computador, carrusel en el celular y corona en los planes', () {
      final src = File('lib/features/pro/presentation/screens/pro_screen.dart').readAsStringSync();
      expect(src, contains('maxWidth: _wideMax'));
      expect(src, contains('_PlanCarousel('));
      expect(src, contains('crown: true'));
      expect(src, contains('¿No sabes cuál elegir? Te ayudamos'));
      expect(src, contains('¿Ya tienes un código? Canjéalo aquí'));
    });
  });

  group('Tienda en línea en secciones', () {
    test('las 5 secciones y la barra fija', () {
      final src = File('lib/features/store/presentation/screens/online_store_screen.dart').readAsStringSync();
      for (final t in ["'Lo básico'", "'Cómo se ve'", "'Productos'", "'Horario y pedidos'", "'Instagram'"]) {
        expect(src, contains('title: $t'));
      }
      expect(src, contains('bottomNavigationBar:'));
      expect(src, contains('_sidePreview(c)'));
    });
  });
}
