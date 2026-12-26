import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;

/// Quién tiene apartado un pedido: la marca de su equipo, su correo y desde cuándo (los
/// dos últimos, null si la nube no los sabe)
typedef OrderHold = ({String mark, String? by, DateTime? at});

/// Cómo está un pedido en la nube. Con [hold] lo apartó otro equipo: todavía no es venta.
typedef CloudOrder = ({String status, OrderHold? hold});

/// Apartar un pedido de la tienda en la nube para venderlo, y soltarlo (0.18.25).
///
/// Cada intento deja su marca, `equipo:intento`. Así, si la respuesta se pierde, el mismo
/// equipo reconoce lo que apartó, y al soltar nunca se tapa la venta de otro.
abstract final class StoreOrderClaims {
  /// Estados del pedido en la nube
  static const pending = 'PENDIENTE';
  static const sold = 'CONFIRMADO';
  static const rejected = 'RECHAZADO';

  /// Lo apartó [device], en cualquiera de sus intentos
  static bool isFrom(Object? claimedBy, String device) => claimedBy is String && claimedBy.startsWith('$device:');

  /// Cómo está el pedido visto desde [device] (0.18.27). Apartado y vendido se guardan los
  /// dos como [sold]; los distingue la marca. Lo que apartó [device] aquí sigue por vender.
  static CloudOrder stateOf(Map<String, dynamic> row, String device) {
    final status = row['status'] as String;
    final mark = row['claimed_by'];
    if (status != sold || mark is! String) return (status: status, hold: null);
    if (isFrom(mark, device)) return (status: pending, hold: null);
    return (
      status: sold,
      hold: (mark: mark, by: row['claimed_email'] as String?, at: DateTime.tryParse('${row['claimed_at'] ?? ''}')),
    );
  }

  static const CloudOrder _free = (status: pending, hold: null);
  static const CloudOrder _gone = (status: rejected, hold: null);

  /// Cómo estaba el pedido: [pending] si queda apartado por este equipo; null si no se
  /// sabe. [abandoned]: nadie espera ya este intento, así que no le quita el pedido
  /// al siguiente.
  static Future<CloudOrder?> claim(SupabaseClient client, String id, String mark, {bool Function()? abandoned}) async {
    final device = mark.split(':').first;
    // Dos vueltas: puede soltarse justo mientras se retoma
    for (var i = 0; i < 2; i++) {
      if (await _change(client, id, {'status': sold, 'claimed_by': mark}, {'status': pending})) return _free;
      final row = await _read(client, id);
      if (row == null) return null;
      final status = row['status'] as String?;
      if (status == pending) continue;
      if (status != sold || !isFrom(row['claimed_by'], device)) return stateOf(row, device);
      if (abandoned?.call() ?? false) return null;
      if (await _change(client, id, {'claimed_by': mark}, {'status': sold, 'claimed_by': row['claimed_by'] as String})) return _free;
    }
    return null;
  }

  /// Ya es una venta. Se le quita la marca: desde aquí ningún equipo lo puede retomar, ni
  /// el mismo si restaura una copia de antes de venderlo.
  static Future<void> confirm(SupabaseClient client, String id) => _change(client, id, {'status': sold, 'claimed_by': null}, const {});

  /// Vuelve a quedar por vender, solo si sigue con alguna de estas [marks]
  static Future<void> release(SupabaseClient client, String id, List<String> marks) async {
    for (final mark in marks) {
      await _change(client, id, {'status': pending, 'claimed_by': null}, {'status': sold, 'claimed_by': mark});
    }
  }

  /// Suelta lo que apartó otro equipo, si sigue con esa [mark] (0.18.27). La nube revisa
  /// quién lo pide y cuánto lleva apartado, y responde qué pasó.
  static Future<String> releaseHeld(SupabaseClient client, String id, String mark) async =>
      await client.rpc('release_held_order', params: {'p_id': id, 'p_mark': mark}) as String;

  /// Lo elimina si nadie lo ha vendido, o si solo lo había apartado este equipo. Devuelve
  /// cómo quedó; null si no se sabe.
  static Future<CloudOrder?> reject(SupabaseClient client, String id, String device) async {
    if (await _change(client, id, {'status': rejected}, {'status': pending})) return _gone;
    final row = await _read(client, id);
    final status = row?['status'] as String?;
    if (status == sold && isFrom(row?['claimed_by'], device)) {
      final done = await _change(client, id, {'status': rejected}, {'status': sold, 'claimed_by': row!['claimed_by'] as String});
      return done ? _gone : null;
    }
    return row == null || status == pending ? null : stateOf(row, device);
  }

  /// Cambia el pedido solo si sigue como dice [when]
  static Future<bool> _change(SupabaseClient client, String id, Map<String, Object?> values, Map<String, String> when) async {
    var query = client.from('store_orders').update(values).eq('id', id);
    for (final e in when.entries) {
      query = query.eq(e.key, e.value);
    }
    return (await query.select('id')).isNotEmpty;
  }

  static Future<Map<String, dynamic>?> _read(SupabaseClient client, String id) async =>
      (await client.from('store_orders').select().eq('id', id).limit(1)).firstOrNull;
}
