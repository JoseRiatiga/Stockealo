import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/core/design/app_dialog.dart';
import 'package:stockealo/core/design/danger_button.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/core/theme/app_tokens.dart';

/// 0.18.26, Fase 1: lo delicado se distingue por la forma, no solo por el color
void main() {
  testWidgets('confirmar algo delicado usa el botón con borde, y responde que sí', (tester) async {
    bool? answer;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => answer =
                await AppDialog.confirm(context: context, title: 't', message: 'm', confirmText: 'Eliminar', destructive: true),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(DangerButton, 'Eliminar'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    await tester.tap(find.text('Eliminar'));
    await tester.pumpAndSettle();
    expect(answer, isTrue);
  });

  testWidgets('confirmar algo normal sigue con el botón relleno', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => AppDialog.confirm(context: context, title: 't', message: 'm', confirmText: 'Guardar'),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'Guardar'), findsOneWidget);
    expect(find.byType(DangerButton), findsNothing);
  });

  for (final brightness in Brightness.values) {
    testWidgets('con la app en rojo, rosa o terracota no se parece a «Cobrar» y se lee (${brightness.name})', (tester) async {
      for (final name in ['rojo', 'rosa', 'terracota', 'verde']) {
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.build(brightness, accent: AppPalette.businessColors[name]!),
          home: Scaffold(
            body: Column(children: [
              FilledButton(onPressed: () {}, child: const Text('Cobrar')),
              DangerButton(label: 'Anular venta', icon: Icons.block_outlined, onPressed: () {}),
            ]),
          ),
        ));
        await tester.pumpAndSettle();
        final colors = tester.element(find.byType(DangerButton)).colors;
        final style = tester
            .widget<ButtonStyleButton>(find.descendant(of: find.byType(DangerButton), matching: find.bySubtype<OutlinedButton>()))
            .style!;
        final background = style.backgroundColor!.resolve({})!;
        final text = style.foregroundColor!.resolve({})!;
        expect(background, colors.dangerSoft, reason: name);
        expect(background, isNot(colors.accent), reason: name);
        expect(style.side!.resolve({})!.color, colors.danger, reason: name);
        expect(AppPalette.contrast(text, background), greaterThanOrEqualTo(4.5), reason: name);
        expect(find.byIcon(Icons.block_outlined), findsOneWidget);
      }
    });
  }

  testWidgets('apagado no responde y se ve gris', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: const Scaffold(body: DangerButton(label: 'Vaciar', onPressed: null, busy: true)),
    ));
    final button =
        tester.widget<ButtonStyleButton>(find.descendant(of: find.byType(DangerButton), matching: find.bySubtype<OutlinedButton>()));
    expect(button.onPressed, isNull);
    expect(button.style!.backgroundColor!.resolve({WidgetState.disabled}), isNot(AppPalette.dangerSoft));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });
}
