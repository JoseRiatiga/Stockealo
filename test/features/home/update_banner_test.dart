import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/theme/app_tokens.dart';
import 'package:stockealo/features/home/presentation/screens/main_navigation_screen.dart';

/// 0.18.15: el aviso de versión nueva en la web salía con los botones abajo, al borde
/// derecho, y en el color del negocio (rojo sobre azul)
void main() {
  testWidgets('aviso de versión nueva: botones al lado del texto y en el azul del aviso', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var later = 0, update = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light, accent: const Color(0xFFB71C1C)),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => ScaffoldMessenger.of(context).showMaterialBanner(
                UpdateBanner.build(context, version: '0.18.15', onLater: () => later++, onUpdate: () => update++),
              ),
              child: const Text('mostrar'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('mostrar'));
    await tester.pumpAndSettle();

    final text = find.text('Hay una versión nueva de Stockealo (0.18.15). Toca Actualizar para usarla.');
    expect(text, findsOneWidget);
    final row = tester.getCenter(text).dy;
    expect((tester.getCenter(find.text('Actualizar')).dy - row).abs(), lessThan(8), reason: 'en la misma línea');
    expect((tester.getCenter(find.text('Más tarde')).dy - row).abs(), lessThan(8));

    final context = tester.element(text);
    final info = context.colors.info;
    final filled = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Actualizar'));
    expect(filled.style!.backgroundColor!.resolve({}), info, reason: 'no el color del negocio');
    final textButton = tester.widget<TextButton>(find.widgetWithText(TextButton, 'Más tarde'));
    expect(textButton.style!.foregroundColor!.resolve({}), info);

    await tester.tap(find.text('Actualizar'));
    await tester.tap(find.text('Más tarde'));
    expect((update, later), (1, 1));
  });
}
