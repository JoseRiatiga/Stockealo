import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 0.18.12: la regla «tiene poco stock» vive en un solo lugar (Product.needsRestock,
/// Product.isLowStock y StockAlerts para SQL). Si alguien la vuelve a escribir por su
/// cuenta, el interruptor «Avisar cuando quede poco» se escapa en ese lugar.
void main() {
  // Lugares permitidos, cada uno con su razón
  const allowed = {
    'lib/features/products/models/product.dart': 'la regla en Dart',
    'lib/features/products/data/stock_alerts.dart': 'la regla en SQL',
    'lib/features/reports/data/report_export_service.dart': 'el Excel dice el estado como dato, no como aviso',
  };
  final rule = RegExp(r'stock\s*<=\s*(\w+\.)?min_?[sS]tock', caseSensitive: true);

  test('nadie escribe la regla de stock bajo por fuera de StockAlerts y Product', () {
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final path = f.path.replaceAll(r'\', '/');
      if (allowed.containsKey(path)) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (rule.hasMatch(lines[i])) offenders.add('$path:${i + 1}: ${lines[i].trim()}');
      }
    }
    expect(offenders, isEmpty, reason: 'Usa Product.needsRestock / isLowStock o StockAlerts.sql*');
  });
}
