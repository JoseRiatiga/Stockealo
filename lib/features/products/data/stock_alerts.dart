/// LA regla de los avisos de stock (0.18.12, docs/plan-0.18.12.md parte 2).
///
/// Un producto avisa si su interruptor «Avisar cuando quede poco» y el de su
/// categoría están encendidos. Avisa cuando queda en su stock mínimo o menos (con
/// mínimo 0, solo al agotarse). En Dart: [Product.needsRestock] y
/// [Product.isLowStock]. En SQL: lo de aquí. Nadie más escribe la regla
/// (test/features/products/stock_alerts_lock_test.dart lo revisa).
abstract final class StockAlerts {
  /// Columna extra para leer productos: el interruptor de su categoría (null = sin
  /// categoría guardada = encendido). Para `db.query('products', columns: ...)`.
  static const categoryColumn = '(SELECT MIN(c.stock_alert) FROM categories c '
      'WHERE c.business_id = products.business_id AND c.name = products.category) AS category_stock_alert';

  /// Columnas para leer productos con el interruptor de su categoría
  static const productColumns = ['*', categoryColumn];

  /// SQL: los avisos del producto están encendidos. [p] = la tabla o su alias
  static String sqlOn(String p) => 'COALESCE($p.stock_alert, 1) = 1 AND NOT EXISTS (SELECT 1 FROM categories sa_c '
      'WHERE sa_c.business_id = $p.business_id AND sa_c.name = $p.category AND sa_c.stock_alert = 0)';

  /// SQL: hay que reponer (agotado o en su mínimo) y el aviso está encendido
  static String sqlNeedsRestock(String p) => '$p.stock <= $p.min_stock AND ${sqlOn(p)}';

  /// SQL: queda poco pero no se agotó, y el aviso está encendido
  static String sqlLow(String p) => '$p.stock > 0 AND $p.stock <= $p.min_stock AND ${sqlOn(p)}';
}
