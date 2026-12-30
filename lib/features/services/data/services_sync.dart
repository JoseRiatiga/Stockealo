import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart' show DatabaseExecutor;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/data_events.dart';
import '../../../core/services/maintenance_service.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/services/sync_queue.dart';
import '../../../core/utils/business_clock.dart';
import '../models/service_models.dart';

/// Servicios al día entre equipos (0.18.33): cuando otro equipo recibe, empieza, termina
/// o marca la llegada de alguien, aquí se ve solo.
///
/// Usa su propio canal: si falla, no se lleva por delante el de las ventas y los pedidos.
/// Baja solo lo que se ve en Hoy, no todo el negocio.
class ServicesSync {
  static final ServicesSync instance = ServicesSync._();
  ServicesSync._();

  /// Las pruebas ponen aquí su nube
  @visibleForTesting
  static SupabaseClient? debugClient;

  RealtimeChannel? _channel;
  String? _businessId;
  Timer? _timer;

  SupabaseClient? get _client => client;

  /// La nube con la cuenta abierta; null si no hay
  static SupabaseClient? get client {
    if (debugClient != null) return debugClient;
    final client = SupabaseService.instance.client;
    return client?.auth.currentSession == null ? null : client;
  }

  /// Empieza a escuchar los cambios de ese negocio (una sola vez)
  void listen(String businessId) {
    if (_businessId == businessId && _channel != null) return;
    stop();
    final client = _client;
    if (client == null || debugClient != null) return;
    _businessId = businessId;
    try {
      var channel = client.channel('services-board-$businessId');
      for (final table in const ['work_orders', 'staff_attendance']) {
        channel = channel.onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: table,
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'business_id', value: businessId),
          callback: (_) => _schedule(businessId),
        );
      }
      // También al volver la conexión: lo que pasó mientras tanto no llega por el canal
      _channel = channel.subscribe((status, _) {
        if (status == RealtimeSubscribeStatus.subscribed) _schedule(businessId);
      });
    } catch (e) {
      debugPrint('Servicios al día: $e');
    }
  }

  void stop() {
    _timer?.cancel();
    final channel = _channel;
    _channel = null;
    _businessId = null;
    if (channel != null) SupabaseService.instance.client?.removeChannel(channel);
  }

  /// Varios cambios seguidos se bajan una sola vez
  void _schedule(String businessId) {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 800), () => pull(businessId));
  }

  /// Trae lo de hoy. false = no se pudo (sin conexión, sin cuenta): se sigue con lo de aquí
  Future<bool> pull(String businessId) async {
    final client = _client;
    if (client == null || MaintenanceService.instance.cloudPaused) return false;
    try {
      final now = appNow();
      final day = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      final db = await AppDatabase.instance.database;
      final before = await _versions(db, businessId);
      final queued = await SyncQueue.instance.queuedRecords();
      final results = await Future.wait<List<Map<String, dynamic>>>([
        client.from('staff').select().eq('business_id', businessId),
        client.from('services').select().eq('business_id', businessId),
        client
            .from('work_orders')
            .select()
            .eq('business_id', businessId)
            .or('status.not.in.(${WorkOrder.delivered},${WorkOrder.cancelled}),updated_at.gte.${day}T00:00:00')
            .order('updated_at', ascending: false),
        client.from('staff_attendance').select().eq('business_id', businessId).eq('day', day),
      ]).timeout(const Duration(seconds: 10));
      // Lo que se cambió aquí mientras bajaba, o que no ha subido, no se pisa
      queued.addAll(await SyncQueue.instance.queuedRecords());
      var changed = false;
      await db.transaction((txn) async {
        final current = await _versions(txn, businessId);
        for (final (i, table) in _tables.indexed) {
          for (final row in results[i]) {
            final key = '$table:${row['id']}';
            if (queued.contains(key) || before[key] != current[key]) continue;
            final local = switch (table) {
              'work_orders' => SupabaseService.workOrderLocalRow(row),
              'services' => SupabaseService.serviceLocalRow(row),
              'staff_attendance' => SupabaseService.attendanceLocalRow(row),
              _ => SupabaseService.intRow(row, const ['is_active']),
            };
            if (_sameTime(current[key], row['updated_at'])) continue;
            await _save(txn, table, local);
            changed = true;
          }
        }
      });
      if (changed) DataEvents.instance.servicesChanged();
      return true;
    } catch (e) {
      debugPrint('Servicios al día: $e');
      return false;
    }
  }

  static const _tables = ['staff', 'services', 'work_orders', 'staff_attendance'];

  static bool _sameTime(String? here, Object? there) {
    final a = BusinessClock.parseWall(here), b = BusinessClock.parseWall(there);
    return a != null && b != null && a.isAtSameMomentAs(b);
  }

  /// La última modificación de cada registro de este equipo
  static Future<Map<String, String?>> _versions(DatabaseExecutor db, String businessId) async => {
        for (final table in _tables)
          for (final r in await db.query(table, columns: ['id', 'updated_at'], where: 'business_id = ?', whereArgs: [businessId]))
            '$table:${r['id']}': r['updated_at'] as String?,
      };

  /// Actualiza sin borrar: reemplazar a una persona se llevaría su asistencia
  static Future<void> _save(DatabaseExecutor txn, String table, Map<String, dynamic> row) async {
    final known = {for (final c in await txn.rawQuery('PRAGMA table_info($table)')) c['name'] as String};
    final values = {for (final e in row.entries) if (known.contains(e.key)) e.key: e.value};
    if (await txn.update(table, values, where: 'id = ?', whereArgs: [row['id']]) == 0) {
      await txn.insert(table, values);
    }
  }
}
