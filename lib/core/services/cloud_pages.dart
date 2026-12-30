import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:supabase_flutter/supabase_flutter.dart';

/// Baja TODAS las filas de una tabla (0.18.35). La nube entrega máximo 1.000 por consulta
/// y no avisa que falta el resto: sin esto, un negocio grande bajaba incompleto en un
/// equipo nuevo. Es la única forma de bajar una tabla completa.
///
/// Si una página falla, falla todo: quien llama no guarda nada a medias (con media lista
/// borraría lo que no llegó).
abstract final class CloudPages {
  /// Menos que el tope de la nube: una página corta quiere decir que se acabó
  static const size = 500;

  /// [key]: la llave de la tabla, una o varias columnas. Siempre se pide «después de la
  /// última»: si a mitad de camino entra o se borra una fila, no se salta ninguna otra.
  static Future<List<Map<String, dynamic>>> all(
    SupabaseClient client,
    String table, {
    Map<String, Object> eq = const {},
    String? since,
    String sinceColumn = 'deleted_at',
    List<String> key = const ['id'],
  }) async {
    final rows = <String, Map<String, dynamic>>{};
    Map<String, dynamic>? last;
    while (true) {
      var query = client.from(table).select();
      for (final e in eq.entries) {
        query = query.eq(e.key, e.value);
      }
      if (since != null) query = query.gte(sinceColumn, since);
      if (last != null) query = query.or(after(key, last));
      var sorted = query.order(key.first, ascending: true);
      for (final k in key.skip(1)) {
        sorted = sorted.order(k, ascending: true);
      }
      final page = await sorted.limit(size);
      final before = rows.length;
      for (final row in page) {
        rows[[for (final k in key) '${row[k]}'].join('\u0000')] = row;
      }
      if (page.length < size) return rows.values.toList();
      if (rows.length == before) throw StateError('$table: la nube repitió la misma página');
      last = page.last;
    }
  }

  /// Lo que va después de [last] en el orden de [key]: con a y b,
  /// `a > última, o (a = última y b > última)`
  @visibleForTesting
  static String after(List<String> key, Map<String, dynamic> last) {
    String value(String k) => '"${'${last[k]}'.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
    return [
      for (var i = 0; i < key.length; i++)
        if (i == 0)
          '${key[0]}.gt.${value(key[0])}'
        else
          'and(${[for (final k in key.take(i)) '$k.eq.${value(k)}'].join(',')},${key[i]}.gt.${value(key[i])})',
    ].join(',');
  }
}
