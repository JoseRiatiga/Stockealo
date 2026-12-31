import 'dart:convert';

import '../database/app_database.dart';

/// Columnas de la 0.18.37 (paquetes, insumos y avisos del negocio) que la nube puede no
/// tener todavía. Si un producto o un negocio sube sin ellas, se anota aquí: cuando la
/// nube ya las tenga, bajar no borra lo de este equipo y se vuelve a subir.
abstract final class LateColumns {
  static const product = ['pack_units', 'pack_price', 'pack_code', 'alert_in_packs', 'is_supply'];
  static const business = ['stock_alerts'];
  static const _key = 'late_columns_0_18_37';

  /// Las columnas del producto para la nube. Un cambio en cola de una versión vieja no las
  /// trae y la nube conserva lo suyo
  static Map<String, dynamic> productToCloud(Map<String, dynamic> p) => {
        if (p.containsKey('pack_units')) 'pack_units': p['pack_units'],
        if (p.containsKey('pack_price')) 'pack_price': p['pack_price'],
        if (p.containsKey('pack_code')) 'pack_code': p['pack_code'],
        if (p.containsKey('alert_in_packs')) 'alert_in_packs': p['alert_in_packs'] == 1 || p['alert_in_packs'] == true,
        if (p.containsKey('is_supply')) 'is_supply': p['is_supply'] == 1 || p['is_supply'] == true,
      };

  /// Las columnas del producto al bajar. [keepLocal]: subió sin ellas, manda lo de aquí
  static Map<String, Object?> productToLocal(Map<String, dynamic> cloud, Map<String, Object?>? local, {bool keepLocal = false}) {
    int flag(String k) =>
        keepLocal || !cloud.containsKey(k) ? ((local?[k] as num?)?.toInt() ?? 0) : (cloud[k] == true ? 1 : 0);
    Object? value(String k) => keepLocal || !cloud.containsKey(k) ? (local ?? const {})[k] : cloud[k];
    return {
      'pack_units': (value('pack_units') as num?)?.toInt(),
      'pack_price': (value('pack_price') as num?)?.toDouble(),
      'pack_code': value('pack_code'),
      'alert_in_packs': flag('alert_in_packs'),
      'is_supply': flag('is_supply'),
    };
  }

  /// El error dice que la nube no tiene alguna de [columns]
  static bool missing(Object error, List<String> columns) => columns.any(error.toString().contains);

  static Future<Map<String, Set<String>>> _read() async {
    final raw = await AppDatabase.instance.getSetting(_key);
    if (raw == null) return {};
    return {for (final e in (jsonDecode(raw) as Map).entries) e.key as String: {...(e.value as List).cast<String>()}};
  }

  static Future<void> _save(Map<String, Set<String>> all) => AppDatabase.instance.setSetting(
      _key, all.values.every((s) => s.isEmpty) ? null : jsonEncode({for (final e in all.entries) e.key: e.value.toList()}));

  /// Los de [table] que subieron sin las columnas nuevas
  static Future<Set<String>> waiting(String table) async => (await _read())[table] ?? {};

  static Future<void> add(String table, Iterable<String> ids) async {
    if (ids.isEmpty) return;
    final all = await _read();
    (all[table] ??= {}).addAll(ids);
    await _save(all);
  }

  static Future<void> done(String table, Iterable<String> ids) async {
    final all = await _read();
    if (all[table] == null || !ids.any(all[table]!.contains)) return;
    all[table]!.removeAll(ids);
    await _save(all);
  }
}
