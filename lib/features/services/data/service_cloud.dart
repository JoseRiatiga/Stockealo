import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException, SupabaseClient;
import 'package:uuid/uuid.dart';

import '../../../core/database/app_database.dart';
import '../../../core/utils/business_clock.dart';
import '../../business/data/branch_repository.dart';
import '../../business/models/business.dart';
import '../../pro/data/pro_service.dart';
import '../models/service_models.dart';
import 'service_board.dart';
import 'services_sync.dart';

/// Un televisor conectado al negocio (0.18.34)
typedef ServiceScreen = ({String id, String? branchId, bool on});

/// Lo de Servicios que pasa por la nube (0.18.34): el enlace para el cliente, el televisor
/// del local y apartar un trabajo mientras se cobra.
class ServiceCloud {
  static final ServiceCloud instance = ServiceCloud._();
  ServiceCloud._();

  static const _site = 'https://stockealo.online';

  /// Lo que se escribe en el navegador del televisor
  static const screenAddress = 'stockealo.online/tv';

  SupabaseClient? get _client => ServicesSync.client;

  /// El enlace y el televisor son del lavadero, con Pro Servicios
  static bool availableFor(Business business) =>
      business.serviceType == ServiceTemplate.lavadero.code && ProService.instance.status.value.services;

  /// Donde el cliente mira cómo va su vehículo. Lo que va después de «#» no sale del navegador
  static String linkOf(WorkOrder order) => '$_site/v/#${order.id}';

  // ---------------------------------------------------------------------------
  // Horas aproximadas para el enlace y el televisor
  // ---------------------------------------------------------------------------

  final Map<String, String> _sent = {};

  /// Las mismas horas que se ven en Hoy: `s` empieza, `f` y `t` entre qué horas termina,
  /// `l` se está demorando más de lo normal
  static Map<String, dynamic> timesOf(ServiceBoard board, DateTime now) {
    String text(DateTime d) => d.toIso8601String().substring(0, 19);
    final out = <String, dynamic>{};
    for (final o in board.orders) {
      if (o.status != WorkOrder.waiting && o.status != WorkOrder.inProgress) continue;
      final late = o.lines.any((l) => board.delayOf(l, now, kind: o.vehicleKind) != null);
      final range = late ? null : board.finishRange(o, now: now);
      final wait = o.status == WorkOrder.waiting ? board.estimatedWait(o, now: now) : null;
      final entry = {
        if (wait != null) 's': text(DateTime(now.year, now.month, now.day, now.hour, now.minute + wait)),
        if (range != null) 'f': text(range.from),
        if (range != null) 't': text(range.to),
        if (late) 'l': 1,
      };
      if (entry.isNotEmpty) out[o.id] = entry;
    }
    return out;
  }

  /// Sube las horas de la sede si cambiaron. Si no se puede, se intenta en el próximo cambio
  Future<void> publishTimes(Business business, ServiceBoard board, {required String? branchId, DateTime? now}) async {
    final client = _client;
    if (client == null || !availableFor(business)) return;
    final times = timesOf(board, now ?? appNow());
    final key = '${business.id}|${branchId ?? ''}', body = jsonEncode(times);
    if (_sent[key] == body) return;
    _sent[key] = body;
    try {
      await client.rpc('publish_service_times', params: {
        'p_business_id': business.id,
        'p_branch_id': branchId,
        'p_times': times,
      }).timeout(const Duration(seconds: 10));
    } catch (e) {
      if (_sent[key] == body) _sent.remove(key);
      debugPrint('Horas para el cliente: $e');
    }
  }

  @visibleForTesting
  void resetForTest() => _sent.clear();

  // ---------------------------------------------------------------------------
  // Televisor
  // ---------------------------------------------------------------------------

  Future<List<ServiceScreen>> screens(String businessId) async {
    final data = await _need().rpc('list_service_screens', params: {'p_business_id': businessId}).timeout(const Duration(seconds: 10));
    return [
      for (final s in (data as List).cast<Map<String, dynamic>>())
        (id: '${s['id']}', branchId: s['branch_id'] as String?, on: s['on'] == true),
    ];
  }

  /// Conecta el televisor que muestra ese código con la sede elegida
  Future<void> linkScreen(String businessId, String code) => _need().rpc('link_service_screen', params: {
        'p_business_id': businessId,
        'p_branch_id': BranchRepository.active,
        'p_code': code,
      }).timeout(const Duration(seconds: 10));

  Future<void> unlinkScreen(String businessId, String id) => _need()
      .rpc('unlink_service_screen', params: {'p_business_id': businessId, 'p_id': id}).timeout(const Duration(seconds: 10));

  SupabaseClient _need() => _client ?? (throw StateError('Necesitas internet y tu cuenta abierta.'));

  static String messageFor(Object e) {
    if (e is StateError) return e.message;
    if (e is PostgrestException) {
      final m = e.message;
      if (m.contains('code_not_found')) return 'Ese código no es o ya cambió. Mira el que muestra el televisor.';
      if (m.contains('too_many_screens')) return 'Ya tienes 10 televisores. Desconecta uno primero.';
      if (m.contains('pro_required')) return 'El televisor viene con Pro Servicios.';
      if (m.contains('perm_denied')) return 'Tu rol no puede cambiar esto.';
    }
    return 'No se pudo. Revisa el internet e intenta de nuevo.';
  }

  // ---------------------------------------------------------------------------
  // Un trabajo, un solo cobro
  // ---------------------------------------------------------------------------

  /// Este equipo, mientras la app está abierta: puede volver a cobrar lo que él mismo apartó
  static final String _device = const Uuid().v4();

  /// Aparta el trabajo antes de cobrarlo. Lanza un aviso si otro equipo ya lo cobró o lo está
  /// cobrando. Sin internet se sigue: si terminan siendo dos cobros, Inicio lo avisa
  Future<void> claimCharge(WorkOrder order) async {
    final client = _client;
    if (client == null) return;
    final Object? data;
    try {
      data = await client.rpc('claim_service_charge', params: {
        'p_business_id': order.businessId,
        'p_order_id': order.id,
        'p_claim': _device,
      }).timeout(const Duration(seconds: 4));
    } catch (e) {
      debugPrint('Apartar el cobro: $e');
      return;
    }
    if (data is! Map) return;
    if (data['state'] == 'busy') throw Exception('Otro equipo está cobrando este trabajo. Espera un momento.');
    if (data['state'] != 'charged') return;
    final ids = [for (final id in data['sales'] as List? ?? const []) '$id'];
    if (await _voidedHere(ids)) return;
    unawaited(ServicesSync.instance.pull(order.businessId));
    throw Exception('Este trabajo ya se cobró en otro equipo.');
  }

  /// Ese cobro ya se anuló aquí y la nube todavía no lo sabe
  static Future<bool> _voidedHere(List<String> ids) async {
    if (ids.isEmpty) return false;
    final rows = await (await AppDatabase.instance.database).query('sales',
        columns: ['id'],
        where: 'voided_at IS NOT NULL AND id IN (${List.filled(ids.length, '?').join(',')})',
        whereArgs: ids);
    return rows.length == ids.length;
  }

  /// No se cobró al fin, o se anuló: otro equipo lo puede cobrar de una vez
  void releaseCharge(WorkOrder order) {
    final client = _client;
    if (client == null) return;
    unawaited(() async {
      try {
        await client.rpc('release_service_charge', params: {
          'p_business_id': order.businessId,
          'p_order_id': order.id,
          'p_claim': _device,
        }).timeout(const Duration(seconds: 10));
      } catch (e) {
        debugPrint('Soltar el cobro: $e');
      }
    }());
  }
}
