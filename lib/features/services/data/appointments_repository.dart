import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/supabase_service.dart';
import '../../business/data/branch_repository.dart';
import '../models/appointment.dart';
import '../models/service_models.dart';
import 'services_repository.dart';
import '../../../core/utils/business_clock.dart';

/// La agenda de citas (0.14.0). Se guarda en el equipo y se sube a la nube
/// (tabla `appointments`). Cuando el cliente llega, la cita pasa al tablero.
/// Servicios por sede (0.18.13): cada sede tiene su agenda (branch_id vacío = Principal).
class AppointmentsRepository {
  AppointmentsRepository._();
  static final AppointmentsRepository instance = AppointmentsRepository._();

  final _db = AppDatabase.instance;

  /// Quién avisa de una reserva nueva (la conecta la navegación de la app)
  static void Function(Appointment booking)? onNewBooking;

  /// Estados con que llega una reserva de la tienda: «Por confirmar» o, con «Confirmar las
  /// reservas automáticamente» (0.18.15), «Confirmada»
  static const onlineStatuses = [Appointment.pending, Appointment.confirmed];

  /// ¿Se avisa de esta reserva al bajarla? Las por confirmar siempre (hay que hacer algo);
  /// las confirmadas solo si todavía no pasan
  static bool alertsFor(Appointment a, {DateTime? now}) =>
      a.status == Appointment.pending || (a.status == Appointment.confirmed && a.startsAt.isAfter(now ?? appNow()));

  /// Baja las reservas en línea nuevas y avisa de cada una. Sin conexión no hace nada.
  /// Solo las de un día atrás en adelante: las confirmadas viejas no se acumulan.
  Future<int> pullOnline(String businessId) async {
    final client = SupabaseService.instance.client;
    if (client == null || client.auth.currentSession == null) return 0;
    try {
      final rows = await client
          .from('appointments')
          .select()
          .eq('business_id', businessId)
          .eq('source', Appointment.sourceOnline)
          .inFilter('status', onlineStatuses)
          .gte('starts_at', DateTime.now().toUtc().subtract(const Duration(days: 1)).toIso8601String());
      final db = await _db.database;
      var added = 0;
      for (final raw in rows) {
        final a = Appointment.fromMap(Map<String, dynamic>.from(raw as Map));
        final exists = await db.query('appointments', columns: ['id'], where: 'id = ?', whereArgs: [a.id], limit: 1);
        if (exists.isNotEmpty) continue;
        await db.insert('appointments', a.toMap(), conflictAlgorithm: ConflictAlgorithm.ignore);
        // Avisa solo de las reservas de la sede elegida (o de todas con «Todas las sedes»)
        if (alertsFor(a) && (BranchRepository.instance.viewAll.value || a.branchId == BranchRepository.active)) {
          onNewBooking?.call(a);
          added++;
        }
      }
      return added;
    } catch (_) {
      return 0;
    }
  }

  Appointment newAppointment(String businessId, {required DateTime startsAt}) {
    final now = appNow();
    return Appointment(
      id: const Uuid().v4(),
      businessId: businessId,
      customerName: '',
      startsAt: startsAt,
      branchId: BranchRepository.active,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Las citas de un día, por hora
  Future<List<Appointment>> forDay(String businessId, DateTime day) =>
      between(businessId, DateTime(day.year, day.month, day.day), DateTime(day.year, day.month, day.day + 1));

  /// Las citas de [from] a [to] (sin incluir), por hora
  Future<List<Appointment>> between(String businessId, DateTime from, DateTime to) async {
    final db = await _db.database;
    final rows = await db.query(
      'appointments',
      where: 'business_id = ? AND starts_at >= ? AND starts_at < ?${BranchRepository.here()}',
      // El día del negocio, en hora real (0.16.9)
      whereArgs: [
        businessId,
        BusinessClock.instantOf(from).toIso8601String(),
        BusinessClock.instantOf(to).toIso8601String(),
        ...BranchRepository.hereArgs(),
      ],
      orderBy: 'starts_at ASC',
    );
    return [for (final r in rows) Appointment.fromMap(r)];
  }

  /// Reservas en línea que esperan que el negocio las confirme (de la sede elegida, o
  /// de todas con «Todas las sedes»)
  Future<int> pendingCount(String businessId) async {
    final db = await _db.database;
    return Sqflite.firstIntValue(await db.rawQuery(
          'SELECT COUNT(*) FROM appointments WHERE business_id = ? AND status = ? AND starts_at >= ?${BranchRepository.scope()}',
          [businessId, Appointment.pending, DateTime.now().toUtc().toIso8601String(), ...BranchRepository.scopeArgs()],
        )) ??
        0;
  }

  /// Otra cita del mismo empleado que se cruza (para avisar antes de guardar)
  Future<Appointment?> conflictWith(Appointment a) async {
    for (final other in await forDay(a.businessId, a.startsAt)) {
      if (a.overlaps(other)) return other;
    }
    return null;
  }

  Future<void> save(Appointment a) async {
    final db = await _db.database;
    final row = a.copyWith(updatedAt: appNow()).toMap();
    await db.insert('appointments', row, conflictAlgorithm: ConflictAlgorithm.replace);
    await SupabaseService.instance.upsertAppointmentToCloud(row);
  }

  Future<Appointment> setStatus(Appointment a, String status) async {
    final updated = a.copyWith(status: status);
    await save(updated);
    return updated;
  }

  /// La cita con otros servicios (0.18.15): nombres y duración recalculados. Sin
  /// servicios queda «Sin definir» y conserva el tiempo apartado.
  static Appointment withServices(Appointment a, List<ShopService> chosen) => chosen.isEmpty
      ? a.copyWith(serviceIds: const [], serviceNames: '')
      : a.copyWith(
          serviceIds: [for (final s in chosen) s.id],
          serviceNames: chosen.map((s) => s.name).join(', '),
          durationMin: chosen.fold<int>(0, (t, s) => t + (s.durationMin ?? 30)),
        );

  /// Los servicios de la cita que siguen en el catálogo de esta sede
  Future<List<ShopService>> servicesOf(Appointment a) async {
    final all = await ServicesRepository.instance.servicesHere(a.businessId);
    return [
      for (final id in a.serviceIds)
        for (final s in all.where((s) => s.id == id)) s,
    ];
  }

  /// Llegó el cliente: la cita se vuelve una orden en el tablero, con sus servicios.
  /// [services] y [kind] (0.18.15): los que se eligen en el local al llegar (una cita
  /// «Sin definir», o el largo del cabello en el salón). [plate]: la placa o el serial.
  Future<WorkOrder> arrive(Appointment a, {List<ShopService>? services, String? kind, String? plate, DateTime? now}) async {
    final repo = ServicesRepository.instance;
    final chosen = services ?? await servicesOf(a);
    final lines = [
      for (final s in chosen)
        WorkOrderLine(serviceId: s.id, name: s.name, price: ServicesRepository.linePrice(s, kind), commissionPct: s.commissionPct),
    ];
    if (lines.isEmpty) throw StateError('La cita no tiene servicios del catálogo. Elígelos para pasarla a Hoy.');
    final arrived = services == null ? a : withServices(a, services);
    final order = await repo.createOrder(
      businessId: a.businessId,
      plate: plate,
      vehicleKind: kind,
      lines: lines,
      customerName: a.customerName,
      customerPhone: a.customerPhone,
      notes: 'Cita de las ${a.startsAt.hour}:${a.startsAt.minute.toString().padLeft(2, '0')}'
          '${(a.notes ?? '').isEmpty ? '' : ' · ${a.notes}'}',
      now: now,
    );
    await save(arrived.copyWith(status: Appointment.arrived, workOrderId: order.id));
    return order;
  }

  Future<void> delete(Appointment a) async {
    final db = await _db.database;
    await db.delete('appointments', where: 'id = ?', whereArgs: [a.id]);
    await SupabaseService.instance.deleteAppointmentFromCloud(a.id);
  }
}
