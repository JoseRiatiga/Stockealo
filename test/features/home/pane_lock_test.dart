import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/home/navigation/app_pane.dart';
import 'package:stockealo/features/suppliers/presentation/screens/supplier_form_screen.dart';

/// 0.18.11, candado: en el computador ninguna pantalla se abre aparte tapando el menú.
/// Todo se abre con [AppPane] (en el celular, sin panel, se abre como siempre).
///
/// Si esta prueba falla en una pantalla nueva: ábrela con `AppPane.push`/`AppPane.open`.
/// Solo si de verdad es un paso guiado o no tiene menú, agrégala abajo con su razón.
void main() {
  /// Las únicas que pueden abrir una pantalla completa directo, cada una con su razón
  const allowed = {
    // El panel decide: adentro si hay panel, aparte si no (celular)
    'lib/features/home/navigation/app_pane.dart',
    // Importar productos: paso guiado, ocupa toda la pantalla para no perderse
    'lib/features/reports/presentation/screens/guided_import_screen.dart',
    // El lector de códigos (cámara): se abre, lee y se cierra solo
    'lib/core/codes/code_reader.dart',
  };
  // La tienda pública que ven los clientes: no tiene el menú del negocio
  const allowedFolders = ['lib/store_web/'];

  final push = RegExp(r'Navigator\s*\.\s*(of\([^)]*\)\s*\.\s*)?(push|pushReplacement|pushAndRemoveUntil)\s*(<[^>(]*>)?\s*\(');

  test('ninguna pantalla se abre aparte con Navigator.push', () {
    final found = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      final path = f.path.replaceAll('\\', '/');
      if (!path.endsWith('.dart') || allowed.contains(path) || allowedFolders.any(path.startsWith)) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (push.hasMatch(lines[i])) found.add('$path:${i + 1}  ${lines[i].trim()}');
      }
    }
    expect(found, isEmpty,
        reason: 'Estas pantallas se abren aparte y tapan el menú en el computador. '
            'Ábrelas con AppPane.push o AppPane.open:\n${found.join('\n')}');
  });

  test('las excepciones siguen existiendo (si se borra una, se quita de la lista)', () {
    for (final path in allowed) {
      expect(File(path).existsSync(), isTrue, reason: path);
    }
  });

  testWidgets('Proveedores › Nuevo proveedor se abre en el panel y el menú sigue a la vista', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var menuTaps = 0;
    late BuildContext place;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: Row(
          children: [
            SizedBox(width: 240, child: TextButton(onPressed: () => menuTaps++, child: const Text('Menú Vender'))),
            Expanded(
              child: AppPaneHost(
                home: Builder(builder: (c) {
                  place = c;
                  return const Text('Clientes y proveedores');
                }),
              ),
            ),
          ],
        ),
      ),
    ));

    SupplierFormScreen.open(place, businessId: 'b');
    await tester.pumpAndSettle();
    expect(AppPane.depth.value, 1, reason: 'se abrió en el panel');
    expect(find.text('Menú Vender'), findsOneWidget);
    await tester.tap(find.text('Menú Vender'));
    expect(menuTaps, 1, reason: 'el menú sigue a la vista y se puede tocar');
    AppPane.clear();
    await tester.pumpAndSettle();
  });
}
