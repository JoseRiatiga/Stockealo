import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/core/services/web_update_service.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/home/presentation/screens/main_navigation_screen.dart';

/// 0.18.28: el aviso de versión nueva es una tarjeta que flota arriba, sin número de versión
void main() {
  Future<(int, int)> show(WidgetTester tester, {required double width, required bool compact}) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var later = 0, update = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light, accent: const Color(0xFFB71C1C)),
      home: Scaffold(
        body: Stack(children: [
          Positioned(
            top: 12,
            left: compact ? 12 : null,
            right: 12,
            child: UpdateNotice(compact: compact, onLater: () => later++, onUpdate: () => update++),
          ),
        ]),
      ),
    ));
    expect(find.text('Stockealo tiene novedades'), findsOneWidget);
    expect(find.text('Actualiza para usarlas. Tarda unos segundos.'), findsOneWidget);
    expect(find.textContaining('0.18'), findsNothing);
    await tester.tap(find.text('Actualizar'));
    await tester.tap(find.text('Más tarde'));
    return (update, later);
  }

  testWidgets('computador: compacta, a la derecha y con los botones al lado del texto', (tester) async {
    expect(await show(tester, width: 1280, compact: false), (1, 1));
    final card = tester.getRect(find.byType(UpdateNotice));
    expect(card.width, lessThan(620));
    expect(card.left, greaterThan(640));
    expect((tester.getCenter(find.text('Actualizar')).dy - card.center.dy).abs(), lessThan(4));
  });

  testWidgets('celular: a lo ancho y con los botones debajo', (tester) async {
    expect(await show(tester, width: 360, compact: true), (1, 1));
    expect(tester.getSize(find.byType(UpdateNotice)).width, 336);
    expect(tester.getTopLeft(find.text('Actualizar')).dy, greaterThan(tester.getBottomLeft(find.textContaining('Actualiza para')).dy));
    expect(tester.takeException(), isNull);
  });

  test('si después de actualizar sigue la vieja, el aviso no se repite enseguida', () {
    final now = DateTime(2026, 12, 26, 10);
    final last = {'build': 88, 'at': DateTime(2026, 12, 26, 9, 58).toIso8601String()};
    bool tried(Map<String, dynamic>? l, int build, DateTime at) => WebUpdateService.triedRecently(l, build: build, now: at);
    expect(tried(last, 88, now), isTrue);
    expect(tried(last, 89, now), isFalse, reason: 'salió otra más nueva');
    expect(tried(last, 88, DateTime(2026, 12, 26, 11)), isFalse, reason: 'vuelve a ofrecerse después');
    expect(tried(null, 88, now), isFalse);
  });
}
