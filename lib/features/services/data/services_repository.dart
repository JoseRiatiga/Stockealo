import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;
import 'package:uuid/uuid.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/data_events.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../auth/data/auth_repository.dart';
import '../../business/data/branch_prices.dart';
import '../../business/data/branch_repository.dart';
import '../../business/data/business_repository.dart';
import '../../sales/data/sales_repository.dart';
import '../../team/data/activity_repository.dart';
import '../models/appointment.dart';
import '../models/commission_models.dart';
import '../models/service_models.dart';
import 'commissions_repository.dart';
import 'service_cloud.dart';
import 'service_board.dart';
import 'service_times.dart';
import '../models/work_schedule.dart';
import '../models/order_extra.dart';
import '../../../core/utils/business_clock.dart';

/// Qué personas de Servicios se leen (0.18.13, Servicios por sede)
enum StaffWhere {
  /// Las de la sede elegida: donde se trabaja (tablero, agenda)
  here,

  /// Las de la sede elegida, o todas con «Todas las sedes» (listas para mirar)
  viewed,

  /// Todas las del negocio (nombres, catálogo)
  all,
}

/// Lo que hay que saber antes de trasladar a una persona de Servicios
typedef StaffTransferCheck = ({bool working, int appointments, double unpaid});

/// Catálogo de servicios, empleados y tablero de órdenes. Todo se guarda primero
/// en el equipo y sube a la nube con la cola, como el resto de la app.
///
/// Servicios por sede (0.18.13, docs/plan-0.18.13.md): trabajos, asistencia, citas y
/// personas tienen sede (branch_id vacío = Principal). El tablero, la cola, la agenda y
/// la asistencia son siempre de la sede elegida ([BranchRepository.here]); el historial
/// de un cliente o una placa es del negocio.
class ServicesRepository {
  ServicesRepository._();
  static final ServicesRepository instance = ServicesRepository._();

  final AppDatabase _dbProvider = AppDatabase.instance;
  final _cloud = SupabaseService.instance;

  // ---------------------------------------------------------------------------
  // Catálogo de servicios
  // ---------------------------------------------------------------------------

  Future<List<ShopService>> getServices(String businessId, {bool includeInactive = false}) async {
    final db = await _dbProvider.database;
    final rows = await db.query(
      'services',
      where: includeInactive ? 'business_id = ?' : 'business_id = ? AND is_active = 1',
      whereArgs: [businessId],
      orderBy: 'is_active DESC, sort_order ASC, name COLLATE NOCASE ASC',
    );
    return rows.map(ShopService.fromMap).toList();
  }

  /// Los servicios como se ofrecen en la sede elegida: con su precio propio y sin
  /// los que esa sede no ofrece. En la Principal, el catálogo tal cual.
  Future<List<ShopService>> servicesHere(String businessId, {bool includeInactive = false}) async {
    final all = await getServices(businessId, includeInactive: includeInactive);
    final branch = BranchRepository.active;
    if (branch == null) return all;
    final own = await BranchPrices.servicesIn(branch);
    return [
      for (final s in all)
        if (own[s.id]?.offered ?? true) s.inBranch(own[s.id]),
    ];
  }

  ShopService newService(String businessId, {String name = '', double price = 0, int? durationMin, double commissionPct = 0}) {
    final now = appNow();
    return ShopService(
      id: const Uuid().v4(),
      businessId: businessId,
      name: name,
      price: price,
      durationMin: durationMin,
      commissionPct: commissionPct,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<void> saveService(ShopService service) async {
    final db = await _dbProvider.database;
    final row = service.copyWith(updatedAt: appNow()).toMap();
    final updated = await db.update('services', row, where: 'id = ?', whereArgs: [service.id]);
    if (updated == 0) await db.insert('services', row);
    _cloud.upsertServiceToCloud(row);
  }

  /// Servicios de ejemplo de la plantilla, solo si el catálogo está vacío
  Future<int> seedTemplate(String businessId, ServiceTemplate template) async {
    if ((await getServices(businessId, includeInactive: true)).isNotEmpty) return 0;
    var order = 0;
    for (final e in template.examples) {
      // Con precios por vehículo, el precio base es el más bajo (el de la moto)
      final base = e.prices.isEmpty ? e.price : e.prices.values.reduce((a, b) => a < b ? a : b);
      await saveService(newService(businessId, name: e.name, price: base, durationMin: e.minutes, commissionPct: e.commissionPct)
          .copyWith(sortOrder: order++, prices: e.prices));
    }
    return template.examples.length;
  }

  /// Primera vez en Servicios: el negocio elige su tipo y recibe la plantilla
  Future<int> setupTemplate(String businessId, ServiceTemplate template) async {
    await BusinessRepository.instance.updateBusiness(
      id: businessId,
      servicesEnabled: true,
      serviceType: template.code,
    );
    return seedTemplate(businessId, template);
  }

  /// Los lavaderos de la 0.11.0 tenían un solo precio por servicio: pasa a ser el de la moto
  Future<void> migrateLegacyLavadero(String businessId, String? serviceType) async {
    if (serviceType != 'LAVADERO_MOTOS') return;
    for (final s in await getServices(businessId, includeInactive: true)) {
      if (s.prices.isEmpty) await saveService(s.copyWith(prices: {'MOTO': s.price}));
    }
    await BusinessRepository.instance.updateBusiness(id: businessId, serviceType: ServiceTemplate.lavadero.code);
  }

  // ---------------------------------------------------------------------------
  // Empleados
  // ---------------------------------------------------------------------------

  Future<List<StaffMember>> getStaff(String businessId,
      {bool includeInactive = false, StaffWhere where = StaffWhere.here}) async {
    final db = await _dbProvider.database;
    final (branchSql, branchArgs) = switch (where) {
      StaffWhere.here => (BranchRepository.here(), BranchRepository.hereArgs()),
      StaffWhere.viewed => (BranchRepository.scope(), BranchRepository.scopeArgs()),
      StaffWhere.all => ('', const <Object?>[]),
    };
    final rows = await db.query(
      'staff',
      where: '${includeInactive ? 'business_id = ?' : 'business_id = ? AND is_active = 1'}$branchSql',
      whereArgs: [businessId, ...branchArgs],
      orderBy: 'is_active DESC, name COLLATE NOCASE ASC',
    );
    return rows.map(StaffMember.fromMap).toList();
  }

  /// Persona nueva: trabaja en la sede elegida
  StaffMember newStaff(String businessId, String name) {
    final now = appNow();
    return StaffMember(
        id: const Uuid().v4(),
        businessId: businessId,
        name: name.trim(),
        branchId: BranchRepository.active,
        createdAt: now,
        updatedAt: now);
  }

  // ---------------------------------------------------------------------------
  // Trasladar a una persona de Servicios (0.18.13)
  // ---------------------------------------------------------------------------

  /// Antes de trasladar: si está haciendo un servicio, cuántas citas futuras tiene
  /// en su sede y cuánto se le debe allá (se le paga en esa sede)
  Future<StaffTransferCheck> checkTransfer(StaffMember staff, {DateTime? now}) async {
    final db = await _dbProvider.database;
    final at = now ?? appNow();
    final open = await db.query('work_orders',
        where: "business_id = ? AND status NOT IN ('${WorkOrder.delivered}', '${WorkOrder.cancelled}')",
        whereArgs: [staff.businessId]);
    final working = open
        .map(WorkOrder.fromMap)
        .any((o) => o.lines.any((l) => l.isInProgress && l.staffIds.contains(staff.id)));
    final appointments = await _futureAppointments(staff, at);
    final unpaid = await db.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) AS t FROM commissions WHERE staff_id = ? AND payout_id IS NULL'
      '${staff.branchId == null ? ' AND branch_id IS NULL' : ' AND branch_id = ?'}',
      [staff.id, if (staff.branchId != null) staff.branchId],
    );
    return (working: working, appointments: appointments.length, unpaid: (unpaid.first['t'] as num).toDouble());
  }

  /// [s] con o sin esa persona (0.18.32). Un servicio que «lo hace cualquiera», al
  /// quitárselo a uno, queda para los demás ([everyone]). null = nadie más lo hace: no se
  /// quita, porque quedaría para cualquiera sin haberlo dicho.
  static ShopService? withStaff(ShopService s, String staffId, bool does, List<StaffMember> everyone) {
    if (s.doneBy(staffId) == does) return s;
    if (does) return s.copyWith(staffIds: [...s.staffIds, staffId]);
    final active = {for (final p in everyone) if (p.isActive && p.id != staffId) p.id};
    final rest = s.staffIds.isEmpty ? active.toList() : [for (final id in s.staffIds) if (id != staffId) id];
    return rest.any(active.contains) ? s.copyWith(staffIds: rest) : null;
  }

  /// Guarda qué servicios hace una persona desde su ficha (0.18.32): solo los que se
  /// tocaron ([choices]), sobre el catálogo del negocio (no el precio de una sede).
  Future<void> setStaffServices(String businessId, String staffId, Map<String, bool> choices) async {
    if (choices.isEmpty) return;
    final everyone = await getStaff(businessId, where: StaffWhere.all);
    final next = <ShopService>[];
    for (final s in await getServices(businessId, includeInactive: true)) {
      final does = choices[s.id];
      if (does == null || s.doneBy(staffId) == does) continue;
      final changed = withStaff(s, staffId, does, everyone);
      if (changed == null) throw StateError('Nadie más hace ${s.name}. Elige primero a otra persona en Precios.');
      next.add(changed);
    }
    for (final s in next) {
      await saveService(s);
    }
  }

  Future<List<Appointment>> _futureAppointments(StaffMember staff, DateTime at) async {
    final db = await _dbProvider.database;
    final rows = await db.query('appointments',
        where: 'staff_id = ? AND status IN (?, ?) AND starts_at >= ?'
            '${staff.branchId == null ? ' AND branch_id IS NULL' : ' AND branch_id = ?'}',
        whereArgs: [
          staff.id,
          Appointment.pending,
          Appointment.confirmed,
          BusinessClock.instantOf(at).toIso8601String(),
          if (staff.branchId != null) staff.branchId,
        ]);
    return rows.map(Appointment.fromMap).toList();
  }

  /// Pasa a una persona a otra sede ([to] null = Principal). Su asistencia de hoy se va
  /// con ella; sus citas futuras en la sede vieja quedan para «cualquiera»; sus
  /// comisiones se quedan donde se ganaron. Si tiene cuenta en la app, la cuenta se
  /// traslada con ella ([moveAccount]). No se puede si está haciendo un servicio.
  Future<StaffMember> transferStaff(StaffMember staff, String? to, {bool moveAccount = true, DateTime? now}) async {
    if (staff.branchId == to) return staff;
    final at = now ?? appNow();
    if ((await checkTransfer(staff, now: at)).working) {
      throw StateError('${staff.name} está haciendo un servicio: termínalo o pásaselo a otra persona primero.');
    }
    final db = await _dbProvider.database;
    final freed = [for (final a in await _futureAppointments(staff, at)) a.copyWith(clearStaff: true, updatedAt: at).toMap()];
    final today = await _todayOf(staff.businessId, staff.id, at);
    final attendance = today?.copyWith(branchId: to, mainBranch: to == null, updatedAt: at).toMap();
    final moved = staff.copyWith(branchId: to, mainBranch: to == null, updatedAt: at);
    final row = moved.toMap();
    final memberIds = <String>[];
    // Todo junto en el celular: o se traslada completo o no cambia nada
    await db.transaction((txn) async {
      for (final a in freed) {
        await txn.update('appointments', a, where: 'id = ?', whereArgs: [a['id']]);
      }
      if (attendance != null) {
        await txn.insert('staff_attendance', attendance, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await txn.update('staff', row, where: 'id = ?', whereArgs: [staff.id]);
      if (moveAccount && (staff.memberEmail ?? '').isNotEmpty) {
        final members = await txn.query('business_members',
            columns: ['id'],
            where: 'business_id = ? AND LOWER(email) = ?',
            whereArgs: [staff.businessId, staff.memberEmail!.toLowerCase()]);
        for (final m in members) {
          memberIds.add(m['id'] as String);
          await txn.update('business_members', {'branch_id': to}, where: 'id = ?', whereArgs: [m['id']]);
        }
      }
    });
    // A la nube por la cola (cada cambio se reintenta solo hasta que sube)
    for (final a in freed) {
      _cloud.upsertAppointmentToCloud(a);
    }
    if (attendance != null) _cloud.upsertAttendanceToCloud(attendance);
    _cloud.upsertStaffToCloud(row);
    for (final id in memberIds) {
      _cloud.setMemberBranchInCloud(id, to);
    }
    ActivityRepository.instance.log(
      businessId: staff.businessId,
      action: ActivityAction.staffChange,
      summary: 'Pasó a ${staff.name} a la sede ${BranchRepository.instance.nameOf(to)}',
      data: {'staff_id': staff.id, 'branch_id': to},
    );
    return moved;
  }

  /// Desde Equipo: al trasladar una cuenta, la persona de Servicios vinculada va con ella
  /// (y la cuenta, en la misma transacción)
  Future<void> transferLinkedStaff(String businessId, String email, String? to) async {
    for (final s in await _linkedTo(businessId, email)) {
      await transferStaff(s, to);
    }
  }

  /// Nombre de la persona vinculada a esta cuenta si está haciendo un servicio
  Future<String?> linkedStaffWorking(String businessId, String email) async {
    for (final s in await _linkedTo(businessId, email)) {
      if ((await checkTransfer(s)).working) return s.name;
    }
    return null;
  }

  Future<List<StaffMember>> _linkedTo(String businessId, String email) async {
    final db = await _dbProvider.database;
    final rows = await db.query('staff',
        where: 'business_id = ? AND LOWER(member_email) = ?', whereArgs: [businessId, email.toLowerCase()]);
    return rows.map(StaffMember.fromMap).toList();
  }

  Future<void> saveStaff(StaffMember staff) async {
    final db = await _dbProvider.database;
    final row = staff.copyWith(updatedAt: appNow()).toMap();
    final updated = await db.update('staff', row, where: 'id = ?', whereArgs: [staff.id]);
    if (updated == 0) await db.insert('staff', row);
    _cloud.upsertStaffToCloud(row);
    DataEvents.instance.servicesChanged();
    ActivityRepository.instance.log(
      businessId: staff.businessId,
      action: ActivityAction.staffChange,
      summary: updated == 0
          ? 'Agregó al empleado ${staff.name}'
          : (staff.isActive ? 'Editó al empleado ${staff.name}' : 'Desactivó al empleado ${staff.name}'),
      data: {'staff_id': staff.id},
    );
  }

  // ---------------------------------------------------------------------------
  // Tablero de órdenes
  // ---------------------------------------------------------------------------

  /// Órdenes abiertas y las que se entregaron o cancelaron hoy
  /// [allBranches] (0.18.14): el resumen de Inicio con «Todas las sedes» cuenta todas
  Future<List<WorkOrder>> getBoard(String businessId, {DateTime? now, bool allBranches = false}) async {
    final db = await _dbProvider.database;
    final today = now ?? appNow();
    final start = DateTime(today.year, today.month, today.day).toIso8601String();
    final rows = await db.query(
      'work_orders',
      where: "business_id = ? AND (status NOT IN ('${WorkOrder.delivered}', '${WorkOrder.cancelled}') OR updated_at >= ?)"
          '${allBranches ? '' : BranchRepository.here()}',
      whereArgs: [businessId, start, if (!allBranches) ...BranchRepository.hereArgs()],
      orderBy: 'created_at ASC',
    );
    return rows.map(WorkOrder.fromMap).toList();
  }

  /// Varios trabajos de una vez, por su id (0.18.31)
  Future<Map<String, WorkOrder>> ordersByIds(Set<String> ids) async {
    final db = await _dbProvider.database;
    final all = ids.toList();
    return {
      // De a 500: la base no acepta más parámetros en una consulta
      for (var i = 0; i < all.length; i += 500)
        for (final r in await db.query('work_orders',
            where: 'id IN (${List.filled(all.skip(i).take(500).length, '?').join(',')})', whereArgs: all.skip(i).take(500).toList()))
          r['id'] as String: WorkOrder.fromMap(r),
    };
  }

  Future<WorkOrder?> getOrder(String id) async {
    final db = await _dbProvider.database;
    final rows = await db.query('work_orders', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : WorkOrder.fromMap(rows.first);
  }

  /// Historial de una placa, la visita más nueva primero
  Future<List<WorkOrder>> ordersByPlate(String businessId, String plate) async {
    final clean = WorkOrder.normalizePlate(plate);
    if (clean.isEmpty) return const [];
    final db = await _dbProvider.database;
    final rows = await db.query(
      'work_orders',
      where: 'business_id = ? AND plate = ?',
      whereArgs: [businessId, clean],
      orderBy: 'created_at DESC',
    );
    return rows.map(WorkOrder.fromMap).toList();
  }

  /// Placas que empiezan por [prefix] (para autocompletar), con su última visita
  Future<List<WorkOrder>> platesStartingWith(String businessId, String prefix) async {
    final clean = WorkOrder.normalizePlate(prefix);
    if (clean.length < 2) return const [];
    final db = await _dbProvider.database;
    final rows = await db.query(
      'work_orders',
      where: 'business_id = ? AND plate LIKE ?',
      whereArgs: [businessId, '$clean%'],
      orderBy: 'created_at DESC',
      limit: 40,
    );
    final seen = <String>{};
    return [
      for (final r in rows.map(WorkOrder.fromMap))
        if (seen.add(r.plate ?? '')) r,
    ].take(6).toList();
  }

  /// Número del día: la primera orden de hoy es la 1. Cada sede cuenta las suyas (0.18.13).
  Future<String> _nextNumber(String businessId, DateTime now) async {
    final db = await _dbProvider.database;
    final start = DateTime(now.year, now.month, now.day).toIso8601String();
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS n FROM work_orders WHERE business_id = ? AND created_at >= ?${BranchRepository.here()}',
      [businessId, start, ...BranchRepository.hereArgs()],
    );
    return '${((rows.first['n'] as num?)?.toInt() ?? 0) + 1}';
  }

  Future<WorkOrder> createOrder({
    required String businessId,
    required List<WorkOrderLine> lines,
    String? plate,
    String? vehicle,
    String? vehicleKind,
    String? customerName,
    String? customerPhone,
    String? notes,
    DateTime? now,
  }) async {
    final at = now ?? appNow();
    final cleanPlate = plate == null ? null : WorkOrder.normalizePlate(plate);
    final order = WorkOrder(
      id: const Uuid().v4(),
      businessId: businessId,
      number: await _nextNumber(businessId, at),
      plate: (cleanPlate ?? '').isEmpty ? null : cleanPlate,
      vehicle: _clean(vehicle),
      vehicleKind: _clean(vehicleKind),
      customerName: _clean(customerName),
      customerPhone: _clean(customerPhone),
      lines: lines,
      notes: _clean(notes),
      statusTimes: {WorkOrder.waiting: at},
      total: lines.fold(0.0, (s, l) => s + l.price),
      createdBy: AuthRepository.instance.currentUser?.email,
      branchId: BranchRepository.active,
      createdAt: at,
      updatedAt: at,
    );
    await _store(order, insert: true);
    return order;
  }

  static String? _clean(String? v) => (v ?? '').trim().isEmpty ? null : v!.trim();

  Future<void> _store(WorkOrder order, {bool insert = false}) async {
    final db = await _dbProvider.database;
    final row = order.toMap();
    if (insert) {
      await db.insert('work_orders', row);
    } else {
      await db.update('work_orders', row, where: 'id = ?', whereArgs: [order.id]);
    }
    _cloud.upsertWorkOrderToCloud(row);
    DataEvents.instance.servicesChanged();
  }

  /// Cambia los datos extra de la orden (0.14.0): estado propio, presupuesto, entrega…
  Future<WorkOrder> setExtra(WorkOrder order, OrderExtra extra, {String? note}) async {
    final at = appNow();
    final notes = note == null
        ? order.notes
        : [if ((order.notes ?? '').trim().isNotEmpty) order.notes!.trim(), note].join('\n');
    final updated = order.copyWith(extra: extra, notes: notes, updatedAt: at);
    await _store(updated);
    return updated;
  }

  /// Guarda cambios de la orden (servicios, empleados, datos del cliente): recalcula el
  /// total y el estado que toca por sus servicios (0.18.15: un servicio nuevo en un
  /// trabajo «Listo» lo devuelve a «En espera»)
  Future<WorkOrder> updateOrder(WorkOrder order, {DateTime? now}) =>
      _saveDerived(order.copyWith(total: order.lines.fold<double>(0, (s, l) => s + l.price)), now ?? appNow());

  /// Precio de un servicio para el tipo de vehículo o el largo del cabello [kind]
  /// (lo mismo al recibir que al cambiar servicios)
  static double linePrice(ShopService s, String? kind) => s.priceFor(kind) ?? s.price;

  /// La línea con el precio de ese tipo. Por cantidad (kilos) el precio ya es el total:
  /// no se toca
  static WorkOrderLine repriced(WorkOrderLine l, ShopService s, String? kind) =>
      l.unit == null ? l.copyWith(price: linePrice(s, kind)) : l;

  /// Los servicios de [order] si fuera de tipo [kind] (0.18.32). [missing]: los que no se
  /// hacen en ese tipo; [kept]: los que ya no están en Precios y siguen con su precio.
  /// La hoja «Corregir datos» lo muestra antes de guardar y [correctData] guarda lo mismo.
  static ({List<WorkOrderLine> lines, List<String> missing, List<String> kept}) linesForKind(
      WorkOrder order, String? kind, List<ShopService> services) {
    if (kind == null || kind == order.vehicleKind) return (lines: order.lines, missing: const [], kept: const []);
    final byId = {for (final s in services) s.id: s};
    final lines = <WorkOrderLine>[];
    final missing = <String>[], kept = <String>[];
    for (final l in order.lines) {
      final s = byId[l.serviceId];
      if (s == null) {
        kept.add(l.name);
      } else if (!s.offeredFor(kind)) {
        missing.add(l.name);
      }
      lines.add(s == null ? l : repriced(l, s, kind));
    }
    return (lines: lines, missing: missing, kept: kept);
  }

  /// Cómo cambiar un servicio que no se hace en ese tipo: si ya empezó, antes hay que
  /// devolverlo a la espera
  static String howToChange(WorkOrder order, List<String> missing) =>
      order.lines.any((l) => !l.isPending && missing.contains(l.name))
          ? 'Como ya empezó, devuélvelo a la espera en «Retroceder un servicio» y luego quítalo en «Cambiar servicios».'
          : 'Cámbialo primero en «Cambiar servicios».';

  /// Corrige la placa, el tipo, el nombre y el WhatsApp de un trabajo que ya se recibió
  /// (0.18.32); vacío = quitarlo. Con otro tipo cambian los precios. Lo que cambió queda
  /// en Actividad. Lanza [StateError] si ya se cobró o si un servicio no se hace en ese tipo.
  Future<WorkOrder> correctData(
    WorkOrder order, {
    required String plate,
    String? kind,
    required String name,
    required String phone,
    required ServiceTemplate template,
    DateTime? now,
  }) async {
    // Lo último guardado: mientras se corregía pudo terminar un servicio
    final o = await getOrder(order.id) ?? order;
    if (o.isPaid) throw StateError('Ya se cobró: primero anula el cobro.');
    if (!o.isOpen) throw StateError('Ese trabajo ya no está en Hoy.');
    final next = linesForKind(o, kind, await servicesHere(o.businessId));
    if (template.kindsRequired && next.missing.isNotEmpty) {
      throw StateError('${next.missing.join(' y ')}: no se hace en ${template.vehicleLabel(kind)}. ${howToChange(o, next.missing)}');
    }
    final cleanPlate = WorkOrder.normalizePlate(plate);
    final cleanName = _clean(name), cleanPhone = _clean(phone);
    final changed = o.copyWith(
      plate: cleanPlate,
      clearPlate: cleanPlate.isEmpty,
      vehicleKind: kind,
      customerName: cleanName,
      clearName: cleanName == null,
      customerPhone: cleanPhone,
      clearPhone: cleanPhone == null,
      lines: next.lines,
    );
    final what = [
      if ((o.plate ?? '') != cleanPlate)
        '${(template.identifierLabel ?? 'placa').toLowerCase()} ${o.plate ?? 'vacía'} → ${cleanPlate.isEmpty ? 'vacía' : cleanPlate}',
      if (kind != null && kind != o.vehicleKind)
        '${o.vehicleKind == null ? 'sin tipo' : template.vehicleLabel(o.vehicleKind)} → ${template.vehicleLabel(kind)}',
      if (changed.subtotal != o.subtotal)
        'precio ${CurrencyFormatter.format(o.subtotal)} → ${CurrencyFormatter.format(changed.subtotal)}',
      if (cleanName != _clean(o.customerName)) 'nombre',
      if (cleanPhone != _clean(o.customerPhone)) 'WhatsApp',
    ];
    if (what.isEmpty) return o;
    final saved = await updateOrder(changed, now: now);
    ActivityRepository.instance.log(
      businessId: o.businessId,
      action: 'service_edit',
      summary: _short('Corrigió los datos de ${o.title}: ${what.join(', ')}'),
      data: {'work_order_id': o.id},
    );
    return saved;
  }

  /// La nube acepta hasta 300 letras en Actividad
  static String _short(String text) => text.length <= 300 ? text : '${text.substring(0, 299)}…';

  /// Cambia los servicios de un trabajo del tablero (0.18.15): lo que ya empezó o terminó
  /// se queda igual; se quitan los pendientes que no están en [chosen] y se agregan los
  /// nuevos como pendientes. Con otro [kind] (largo del salón, tipo de vehículo) se
  /// recalculan los precios. Lanza [StateError] si se quita algo que ya empezó o si el
  /// trabajo queda sin servicios. Un servicio que ya no está en el catálogo de la sede
  /// (desactivado o borrado) no se ve en la hoja: su línea se queda como está.
  Future<WorkOrder> changeServices(WorkOrder order, List<ShopService> chosen, {String? kind, DateTime? now}) async {
    final ids = {for (final s in chosen) s.id};
    final known = {for (final s in await servicesHere(order.businessId)) s.id};
    final nextKind = kind ?? order.vehicleKind;
    final byId = {for (final s in chosen) s.id: s};
    final lines = <WorkOrderLine>[];
    for (final l in order.lines) {
      if (!known.contains(l.serviceId) && !ids.contains(l.serviceId)) {
        lines.add(l);
        continue;
      }
      if (!ids.contains(l.serviceId)) {
        if (!l.isPending) throw StateError('${l.name} ya empezó: no se puede quitar.');
        continue;
      }
      lines.add(nextKind != order.vehicleKind ? repriced(l, byId[l.serviceId]!, nextKind) : l);
    }
    final present = {for (final l in lines) l.serviceId};
    for (final s in chosen) {
      if (present.contains(s.id)) continue;
      lines.add(WorkOrderLine(serviceId: s.id, name: s.name, price: linePrice(s, nextKind), commissionPct: s.commissionPct));
    }
    if (lines.isEmpty) throw StateError('El trabajo debe tener al menos un servicio. Para no hacerlo, cancélalo.');
    return updateOrder(order.copyWith(lines: lines, vehicleKind: nextKind), now: now);
  }

  /// Pasa la orden a otra columna y anota la hora
  Future<WorkOrder> moveTo(WorkOrder order, String status, {DateTime? now}) async {
    final at = now ?? appNow();
    final updated = order.copyWith(
      status: status,
      statusTimes: {...order.statusTimes, status: at},
      updatedAt: at,
    );
    await _store(updated);
    return updated;
  }

  /// Cancelar no cobra nada; una orden ya cobrada no se cancela (se anula la venta). Si ya
  /// hay algo hecho hay que decir por qué (0.18.32): queda en Historial y en Actividad con
  /// el nombre de quien canceló.
  Future<WorkOrder> cancel(WorkOrder order, {String? reason, DateTime? now}) async {
    // Lo último guardado: otro equipo pudo terminarlo o cobrarlo mientras tanto
    final o = await getOrder(order.id) ?? order;
    if (o.isPaid) throw StateError('La orden ya se cobró: anula la venta en Ventas.');
    if (!o.isOpen) throw StateError('Ese trabajo ya no está en Hoy.');
    if (o.lines.any((l) => l.isInProgress)) {
      throw StateError('Hay un servicio en proceso: termínalo o retrocédelo primero.');
    }
    final why = _clean(reason);
    final done = [for (final l in o.lines) if (l.isDone) l.name];
    if (done.isNotEmpty && why == null) throw StateError('Escribe por qué se cancela: ya se hizo ${done.join(' y ')}.');
    final who = AuthRepository.instance.currentUser?.displayName.trim() ?? '';
    final note = 'Se canceló${who.isEmpty ? '' : ' ($who)'}${why == null ? '' : ': $why'}';
    final cancelled = await moveTo(
      o.copyWith(notes: [if ((o.notes ?? '').trim().isNotEmpty) o.notes!.trim(), note].join('\n')),
      WorkOrder.cancelled,
      now: now,
    );
    ActivityRepository.instance.log(
      businessId: o.businessId,
      action: 'service_cancel',
      summary: _short('Canceló ${o.title} (${CurrencyFormatter.format(o.subtotal)})'
          '${done.isEmpty ? '' : ' con ${done.join(' y ')} ya hecho'}${why == null ? '' : ': $why'}'),
      data: {'work_order_id': o.id},
    );
    return cancelled;
  }

  /// Después de cobrar: guarda la venta, el descuento y la propina, y la entrega
  Future<WorkOrder> markPaid(
    WorkOrder order, {
    required List<String> saleIds,
    required String paymentMethod,
    required double total,
    double discount = 0,
    double tip = 0,
    DateTime? now,
  }) async {
    final updated = paidOrder(order,
        saleIds: saleIds, paymentMethod: paymentMethod, total: total, discount: discount, tip: tip, at: now ?? appNow());
    await _store(updated);
    return updated;
  }

  /// El trabajo ya cobrado y entregado. No guarda nada: [SalesRepository.recordServiceSale]
  /// lo guarda en la misma operación de la venta (0.18.30)
  static WorkOrder paidOrder(
    WorkOrder order, {
    required List<String> saleIds,
    required String paymentMethod,
    required double total,
    required DateTime at,
    double discount = 0,
    double tip = 0,
  }) =>
      order.copyWith(
        saleIds: saleIds,
        paymentMethod: paymentMethod,
        total: total,
        discount: discount,
        tip: tip,
        status: WorkOrder.delivered,
        statusTimes: {...order.statusTimes, WorkOrder.delivered: at},
        updatedAt: at,
      );

  /// Un trabajo «por cobrar» que en realidad ya se cobró: pasaba si la app se cerraba entre
  /// la venta y el trabajo (antes de la 0.18.30). Lo deja pagado con esa venta; null si de
  /// verdad está por cobrar.
  Future<WorkOrder?> settleIfCharged(WorkOrder order) async {
    if (order.isPaid) return null;
    final sold = await SalesRepository.instance.serviceSalesOf(order.id);
    if (sold.isEmpty) return null;
    final db = await _dbProvider.database;
    double sum(List<Map<String, Object?>> rows) => (rows.single['t'] as num?)?.toDouble() ?? 0;
    final discount = sum(await db.rawQuery(
        'SELECT SUM(discount_amount) AS t FROM sales WHERE id IN (${List.filled(sold.length, '?').join(',')})', [for (final s in sold) s.id]));
    final tip = sum(await db.rawQuery(
        'SELECT SUM(amount) AS t FROM commissions WHERE work_order_id = ? AND kind = ?', [order.id, Commission.kindTip]));
    return markPaid(order,
        saleIds: [for (final s in sold) s.id],
        paymentMethod: sold.first.paymentMethod,
        total: sold.fold(0.0, (t, s) => t + s.totalAmount),
        discount: discount,
        tip: tip,
        now: sold.first.date);
  }

  // ---------------------------------------------------------------------------
  // Servicios dentro de cada trabajo (0.12.0)
  // ---------------------------------------------------------------------------

  /// Guarda la orden con el estado que corresponde a sus servicios y anota la hora del cambio
  Future<WorkOrder> _saveDerived(WorkOrder order, DateTime at, {String? note}) async {
    final next = order.derivedStatus;
    final notes = note == null || note.trim().isEmpty
        ? order.notes
        : [if ((order.notes ?? '').trim().isNotEmpty) order.notes!.trim(), note.trim()].join('\n');
    final updated = order.copyWith(
      status: next,
      statusTimes: next == order.status ? order.statusTimes : {...order.statusTimes, next: at},
      notes: notes,
      updatedAt: at,
    );
    await _store(updated);
    return updated;
  }

  /// Empieza un servicio con uno o varios empleados. Revisa las reglas: cada uno
  /// vino hoy, está libre y hace ese servicio. Lanza [StateError] con el motivo.
  Future<WorkOrder> startLine(
    WorkOrder order,
    int index,
    List<String> staffIds, {
    required ServiceBoard board,
    DateTime? now,
  }) async {
    if (staffIds.isEmpty) throw StateError('Elige quién hace el servicio.');
    for (final id in staffIds) {
      final why = board.whyNotStart(order, index, id);
      if (why != null) throw StateError(why);
    }
    final at = now ?? appNow();
    final lines = [...order.lines];
    lines[index] = lines[index].copyWith(staffIds: staffIds, status: WorkOrderLine.inProgress, startedAt: at);
    return _saveDerived(order.copyWith(lines: lines), at);
  }

  /// Termina un servicio: quien lo hacía queda libre en ese momento
  /// [late]: se marcó después de la pregunta «¿Ya terminaste?» (0.18.33)
  Future<WorkOrder> finishLine(WorkOrder order, int index, {DateTime? now, bool late = false}) async {
    final line = order.lines[index];
    if (!line.isInProgress) throw StateError('Ese servicio no está en proceso.');
    final at = now ?? appNow();
    final lines = [...order.lines];
    lines[index] = line.copyWith(status: WorkOrderLine.done, finishedAt: at, lateFinish: late);
    return _saveDerived(order.copyWith(lines: lines), at);
  }

  /// «Falta un poco» (0.18.33): queda en el trabajo, así tampoco preguntan los otros equipos
  Future<WorkOrder> askLater(WorkOrder order, int index, {DateTime? now}) async {
    final line = order.lines[index];
    if (!line.isInProgress) throw StateError('Ese servicio no está en proceso.');
    final at = now ?? appNow();
    final lines = [...order.lines];
    lines[index] = line.copyWith(askAgainAt: at.add(ServiceBoard.askEvery));
    return _saveDerived(order.copyWith(lines: lines), at);
  }

  /// Lo que se demora cada servicio en esta sede, con los trabajos de los últimos dos meses
  Future<ServiceTimes> serviceTimes(String businessId, {DateTime? now}) async {
    final db = await _dbProvider.database;
    final rows = await db.query(
      'work_orders',
      where: "business_id = ? AND status <> '${WorkOrder.cancelled}' AND created_at >= ?${BranchRepository.here()}",
      whereArgs: [businessId, (now ?? appNow()).subtract(const Duration(days: 60)).toIso8601String(), ...BranchRepository.hereArgs()],
      orderBy: 'created_at DESC',
      limit: 400,
    );
    return ServiceTimes.from(rows.map(WorkOrder.fromMap));
  }

  /// Retrocede un servicio un paso (Terminado → En proceso → Pendiente) con una nota. Con
  /// [toPending], uno terminado vuelve de una vez a la espera, así quien lo hizo esté
  /// ocupado (0.18.32). No se puede si el trabajo ya se cobró: primero hay que anular el cobro.
  Future<WorkOrder> revertLine(
    WorkOrder order,
    int index, {
    required ServiceBoard board,
    String? note,
    bool toPending = false,
    DateTime? now,
  }) async {
    if (order.isPaid) throw StateError('Ya se cobró: primero anula el cobro.');
    final line = order.lines[index];
    final at = now ?? appNow();
    final lines = [...order.lines];
    final String step;
    if (line.isDone && !toPending) {
      // Vuelve a quien lo hacía, si le cabe
      for (final id in line.staffIds) {
        if (!board.hasRoom(id)) {
          throw StateError('${board.staffOf(id)?.name ?? 'Quien lo hizo'} ya está ocupado. '
              'Devuélvelo a la espera.');
        }
      }
      lines[index] = WorkOrderLine(
        serviceId: line.serviceId,
        name: line.name,
        price: line.price,
        commissionPct: line.commissionPct,
        staffIds: line.staffIds,
        status: WorkOrderLine.inProgress,
        startedAt: line.startedAt ?? at,
        // Antes se perdían los kilos de la lavandería (0.18.32)
        quantity: line.quantity,
        unit: line.unit,
      );
      step = 'de Terminado a En proceso';
    } else if (line.isInProgress || line.isDone) {
      lines[index] = line.copyWith(staffIds: const [], status: WorkOrderLine.pending, clearTimes: true);
      step = 'de ${line.isDone ? 'Terminado' : 'En proceso'} a Pendiente';
    } else {
      throw StateError('Ese servicio todavía no ha empezado.');
    }
    final clean = (note ?? '').trim();
    final updated = await _saveDerived(
      order.copyWith(lines: lines),
      at,
      note: 'Se retrocedió ${line.name} $step${clean.isEmpty ? '' : ': $clean'}',
    );
    ActivityRepository.instance.log(
      businessId: order.businessId,
      action: 'service_revert',
      summary: 'Retrocedió ${line.name} de ${order.title} $step${clean.isEmpty ? '' : ' ($clean)'}',
      data: {'work_order_id': order.id},
    );
    return updated;
  }

  /// Anula el cobro de un trabajo (sus ventas y el fiado) y lo deja otra vez listo
  /// [onHandBack] recibe lo que hay que entregarle al cliente, por cada venta anulada (0.18.38)
  Future<WorkOrder> reopenPaid(WorkOrder order, {String? note, DateTime? now, void Function(double amount)? onHandBack}) async {
    if (!order.isPaid) return order;
    final sales = SalesRepository.instance;
    // También los productos que se cobraron con él (0.18.30). Si a alguno le cambiaron la
    // talla no se puede anular: se dice antes de anular nada
    final products = await sales.productSalesOf(order.id);
    for (final p in products) {
      if (await sales.liveExchangeOf(p) != null) {
        throw StateError('A ${p.listName} le hicieron un cambio de talla. Devuélvelo primero en Ventas y después anula el cobro.');
      }
    }
    // Se cobró en otro equipo y la venta no ha bajado: anular aquí la dejaría viva (0.18.33)
    final charged = [for (final id in order.saleIds) await sales.getSaleById(id)];
    if (charged.contains(null)) throw StateError('Ese cobro todavía no llega a este equipo. Intenta en un momento.');
    // Y si quedó con dos cobros, los dos (0.18.34)
    for (final sale in {for (final s in [...charged.nonNulls, ...await sales.serviceSalesOf(order.id)]) s.id: s}.values) {
      await sales.voidSale(sale, reason: note, waitForCloud: false, onHandBack: onHandBack);
    }
    for (final p in products) {
      await sales.voidSale(p, reason: note, waitForCloud: false, onHandBack: onHandBack);
    }
    ServiceCloud.instance.releaseCharge(order);
    await CommissionsRepository.instance.onOrderReopened(order.id, now: now);
    final at = now ?? appNow();
    final clean = (note ?? '').trim();
    final reopened = WorkOrder(
      id: order.id,
      businessId: order.businessId,
      number: order.number,
      plate: order.plate,
      vehicle: order.vehicle,
      vehicleKind: order.vehicleKind,
      customerName: order.customerName,
      customerPhone: order.customerPhone,
      status: WorkOrder.ready,
      lines: order.lines,
      notes: [
        if ((order.notes ?? '').trim().isNotEmpty) order.notes!.trim(),
        'Se anuló el cobro${clean.isEmpty ? '' : ': $clean'}',
      ].join('\n'),
      statusTimes: {...order.statusTimes, WorkOrder.ready: at},
      total: order.subtotal,
      createdBy: order.createdBy,
      branchId: order.branchId,
      createdAt: order.createdAt,
      updatedAt: at,
      // Las fotos, la garantía y lo que dejó el cliente siguen siendo del trabajo (0.18.30)
      extra: order.extra,
    );
    await _store(reopened);
    ActivityRepository.instance.log(
      businessId: order.businessId,
      action: 'service_revert',
      summary: 'Anuló el cobro de ${order.title}${clean.isEmpty ? '' : ' ($clean)'}',
      data: {'work_order_id': order.id},
    );
    return reopened;
  }

  // ---------------------------------------------------------------------------
  // Historial: búsqueda en vivo por placa o serial, nombre o teléfono
  // ---------------------------------------------------------------------------

  Future<List<WorkOrder>> searchHistory(String businessId, String query, {int limit = 60}) async {
    final db = await _dbProvider.database;
    final text = query.trim();
    if (text.isEmpty) {
      final rows = await db.query('work_orders',
          where: 'business_id = ?', whereArgs: [businessId], orderBy: 'created_at DESC', limit: limit);
      return rows.map(WorkOrder.fromMap).toList();
    }
    final plate = WorkOrder.normalizePlate(text);
    final digits = text.replaceAll(RegExp(r'[^0-9]'), '');
    final rows = await db.query(
      'work_orders',
      where: 'business_id = ? AND ('
          '${plate.isEmpty ? '0' : 'plate LIKE ?'} OR LOWER(customer_name) LIKE ? '
          'OR ${digits.length < 3 ? '0' : "REPLACE(REPLACE(customer_phone, ' ', ''), '+', '') LIKE ?"})',
      whereArgs: [
        businessId,
        if (plate.isNotEmpty) '%$plate%',
        '%${text.toLowerCase()}%',
        if (digits.length >= 3) '%$digits%',
      ],
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return rows.map(WorkOrder.fromMap).toList();
  }

  /// Lo cobrado y lo cancelado de [from] a [to] (sin incluir), por el día en que se cerró y
  /// lo más nuevo primero (0.18.31). Es de la sede elegida; con «Todas las sedes», de todas.
  Future<List<WorkOrder>> finishedBetween(String businessId, DateTime from, DateTime to) async {
    final db = await _dbProvider.database;
    // Lo que se recibió antes y se cobró en esos días también cuenta: la base descarta lo
    // que no cambió desde [from] y el día exacto se mira aquí
    final rows = await db.query('work_orders',
        where: "business_id = ? AND status IN ('${WorkOrder.delivered}', '${WorkOrder.cancelled}') "
            'AND created_at < ? AND updated_at >= ?${BranchRepository.scope()}',
        whereArgs: [businessId, to.toIso8601String(), from.toIso8601String(), ...BranchRepository.scopeArgs()]);
    return [
      for (final o in rows.map(WorkOrder.fromMap))
        if (!o.closedAt.isBefore(from) && o.closedAt.isBefore(to)) o,
    ]..sort((a, b) => b.closedAt.compareTo(a.closedAt));
  }

  /// Todo lo de un cliente (por placa, teléfono o nombre): sus visitas, cuánto ha
  /// gastado, cada cuánto viene, lo que más pide y con quién (0.14.0)
  Future<CustomerProfile> customerProfile(String businessId, WorkOrder o) async {
    // Completos, no por pedazos: «Ana» traía también lo de «Mariana» (0.18.31)
    final phone = samePhone(o.customerPhone ?? '').length >= 7;
    var visits = await exactVisits(businessId, plate: o.plate, phone: o.customerPhone, name: phone ? null : o.customerName);
    if (visits.isEmpty) visits = [o];
    final done = visits.where((v) => v.status != WorkOrder.cancelled).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    int? everyDays;
    if (done.length >= 2) {
      final span = done.first.createdAt.difference(done.last.createdAt).inDays;
      everyDays = (span / (done.length - 1)).round();
    }
    final services = <String, int>{};
    final staff = <String, int>{};
    for (final v in done) {
      for (final l in v.lines) {
        services[l.name] = (services[l.name] ?? 0) + 1;
        for (final s in l.staffIds) {
          staff[s] = (staff[s] ?? 0) + 1;
        }
      }
    }
    List<String> top(Map<String, int> m) => (m.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).map((e) => e.key).take(3).toList();
    return CustomerProfile(
      visits: done,
      spent: done.where((v) => v.isPaid).fold(0.0, (s, v) => s + v.total),
      everyDays: everyDays,
      topServices: top(services),
      topStaffIds: top(staff),
    );
  }

  /// Las visitas de ESA placa, ese nombre o ese teléfono, completos (0.18.31). Con un
  /// pedazo se traían los datos de otro cliente que empezaba igual.
  Future<List<WorkOrder>> exactVisits(String businessId, {String? plate, String? name, String? phone}) async {
    final db = await _dbProvider.database;
    final code = WorkOrder.normalizePlate(plate ?? '');
    if (code.isNotEmpty) {
      final rows = await db.query('work_orders',
          where: 'business_id = ? AND plate = ?', whereArgs: [businessId, code], orderBy: 'created_at DESC', limit: 200);
      return rows.map(WorkOrder.fromMap).toList();
    }
    final who = sameName(name ?? '');
    final digits = samePhone(phone ?? '');
    if (who.isEmpty && digits.length < 7) return const [];
    // La base solo descarta lo que seguro no es (no compara tildes en mayúscula ni
    // espacios de más); la comparación completa se hace aquí
    final loose = (who.isNotEmpty ? who : digits.split('').join(' ')).replaceAll(RegExp('[^a-z0-9]+'), '%');
    final rows = await db.query('work_orders',
        where: 'business_id = ? AND ${who.isNotEmpty ? 'customer_name' : 'customer_phone'} LIKE ?',
        whereArgs: [businessId, '%$loose%'],
        orderBy: 'created_at DESC',
        limit: 500);
    return [
      for (final o in rows.map(WorkOrder.fromMap))
        if (who.isNotEmpty ? sameName(o.customerName ?? '') == who : samePhone(o.customerPhone ?? '') == digits) o,
    ];
  }

  /// Un nombre sin mayúsculas ni espacios de más, para comparar
  static String sameName(String raw) => raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  /// Los números de un teléfono, sin el indicativo del país
  static String samePhone(String raw) {
    final d = raw.replaceAll(RegExp(r'[^0-9]'), '');
    return d.length > 10 ? d.substring(d.length - 10) : d;
  }

  // ---------------------------------------------------------------------------
  // Asistencia del día
  // ---------------------------------------------------------------------------

  Future<List<StaffAttendance>> getAttendance(String businessId, {DateTime? day}) async {
    final db = await _dbProvider.database;
    final rows = await db.query('staff_attendance',
        where: 'business_id = ? AND day = ?${BranchRepository.here()}',
        whereArgs: [businessId, StaffAttendance.dayOf(day ?? appNow()), ...BranchRepository.hereArgs()]);
    return rows.map(StaffAttendance.fromMap).toList();
  }

  /// Asistencia de un empleado en un rango de días (para su perfil)
  Future<List<StaffAttendance>> attendanceOf(String staffId, {required DateTime from, required DateTime to}) async {
    final db = await _dbProvider.database;
    final rows = await db.query('staff_attendance',
        where: 'staff_id = ? AND day >= ? AND day <= ?',
        whereArgs: [staffId, StaffAttendance.dayOf(from), StaffAttendance.dayOf(to)],
        orderBy: 'day DESC');
    return rows.map(StaffAttendance.fromMap).toList();
  }

  /// Lo que se marca en el tablero queda en la sede elegida (una sola fila por día)
  static StaffAttendance _here(StaffAttendance a) =>
      a.copyWith(branchId: BranchRepository.active, mainBranch: BranchRepository.active == null);

  Future<StaffAttendance> _saveAttendance(StaffAttendance a) async {
    final db = await _dbProvider.database;
    final row = a.toMap();
    await db.insert('staff_attendance', row, conflictAlgorithm: ConflictAlgorithm.replace);
    _cloud.upsertAttendanceToCloud(row);
    return a;
  }

  Future<StaffAttendance?> _todayOf(String businessId, String staffId, DateTime at) async {
    final db = await _dbProvider.database;
    final rows = await db.query('staff_attendance',
        where: 'business_id = ? AND staff_id = ? AND day = ?',
        whereArgs: [businessId, staffId, StaffAttendance.dayOf(at)],
        limit: 1);
    return rows.isEmpty ? null : StaffAttendance.fromMap(rows.first);
  }

  /// Marca que llegó (también corrige un «No vino» o una salida marcada por error)
  Future<StaffAttendance> markArrived(String businessId, String staffId, {DateTime? now}) async {
    final at = now ?? appNow();
    final current = await _todayOf(businessId, staffId, at);
    return _saveAttendance(_here(current == null
        ? StaffAttendance(
            id: const Uuid().v4(),
            businessId: businessId,
            staffId: staffId,
            day: StaffAttendance.dayOf(at),
            status: StaffAttendance.arrived,
            arrivedAt: at,
            updatedAt: at,
          )
        : current.copyWith(
            status: StaffAttendance.arrived,
            arrivedAt: current.arrivedAt ?? at,
            clearLeft: true,
            updatedAt: at,
          )));
  }

  /// Marca que no vino: no se le puede asignar trabajo hoy
  Future<StaffAttendance> markAbsent(String businessId, String staffId, {ServiceBoard? board, DateTime? now}) async {
    if (board?.activeLineOf(staffId) != null) {
      throw StateError('Está haciendo un servicio: termínalo o retrocédelo primero.');
    }
    final at = now ?? appNow();
    final current = await _todayOf(businessId, staffId, at);
    return _saveAttendance(StaffAttendance(
      id: current?.id ?? const Uuid().v4(),
      businessId: businessId,
      staffId: staffId,
      day: StaffAttendance.dayOf(at),
      status: StaffAttendance.absent,
      branchId: BranchRepository.active,
      updatedAt: at,
    ));
  }

  /// Marca la salida: deja de recibir trabajo
  Future<StaffAttendance> markLeft(String businessId, String staffId, {ServiceBoard? board, DateTime? now}) async {
    if (board?.activeLineOf(staffId) != null) {
      throw StateError('Está haciendo un servicio: termínalo antes de marcar la salida.');
    }
    final at = now ?? appNow();
    final current = await _todayOf(businessId, staffId, at);
    if (current == null || current.status != StaffAttendance.arrived) {
      throw StateError('Primero marca su llegada.');
    }
    // Una pausa abierta se cierra con la salida
    final pauses = [for (final (start, end) in current.pauses) (start, end ?? at)];
    return _saveAttendance(current.copyWith(leftAt: at, pauses: pauses, updatedAt: at));
  }

  /// Empieza o termina una pausa
  Future<StaffAttendance> togglePause(String businessId, String staffId, {ServiceBoard? board, DateTime? now}) async {
    final at = now ?? appNow();
    final current = await _todayOf(businessId, staffId, at);
    if (current == null || current.status != StaffAttendance.arrived || current.hasLeft) {
      throw StateError('Solo puede pausar quien llegó y no se ha ido.');
    }
    if (current.onPause) {
      final pauses = [...current.pauses];
      pauses[pauses.length - 1] = (pauses.last.$1, at);
      return _saveAttendance(current.copyWith(pauses: pauses, updatedAt: at));
    }
    if (board?.activeLineOf(staffId) != null) {
      throw StateError('Está haciendo un servicio: termínalo antes de la pausa.');
    }
    return _saveAttendance(current.copyWith(pauses: [...current.pauses, (at, null)], updatedAt: at));
  }

  /// Todo lo del tablero de hoy, listo para las reglas
  /// «Habilitar múltiples servicios»: sin límite de servicios a la vez por empleado
  /// (por defecto, hasta [ServiceBoard.defaultMax]). Se guarda en este equipo.
  static String _multiKey(String businessId) => 'services_multi_$businessId';

  /// Horario del negocio para los empleados (null si no tiene)
  Future<WorkSchedule?> globalSchedule(String businessId) async {
    final db = await _dbProvider.database;
    final rows = await db.query('businesses', columns: ['services_schedule'], where: 'id = ?', whereArgs: [businessId], limit: 1);
    return rows.isEmpty ? null : WorkSchedule.decode(rows.first['services_schedule'] as String?);
  }

  /// «Habilitar múltiples servicios» (0.14.0: en el negocio y en la nube, para todo el
  /// equipo). Lo que había quedado guardado solo en el aparato se pasa una vez.
  Future<bool> multipleServices(String businessId) async {
    final db = await _dbProvider.database;
    final rows = await db.query('businesses', columns: ['services_multi'], where: 'id = ?', whereArgs: [businessId], limit: 1);
    if (rows.isNotEmpty && rows.first['services_multi'] == 1) return true;
    if (await _dbProvider.getSetting(_multiKey(businessId)) == '1') {
      await setMultipleServices(businessId, true);
      return true;
    }
    return false;
  }

  Future<void> setMultipleServices(String businessId, bool on) async {
    await _dbProvider.setSetting(_multiKey(businessId), null);
    await BusinessRepository.instance.updateBusiness(id: businessId, servicesMulti: on);
  }

  Future<ServiceBoard> loadBoard(String businessId, {DateTime? now}) async {
    final results = await Future.wait([
      getBoard(businessId, now: now),
      getStaff(businessId),
      servicesHere(businessId, includeInactive: true),
      getAttendance(businessId, day: now),
      multipleServices(businessId),
      globalSchedule(businessId),
      serviceTimes(businessId, now: now),
    ]);
    return ServiceBoard(
      orders: results[0] as List<WorkOrder>,
      staff: results[1] as List<StaffMember>,
      services: results[2] as List<ShopService>,
      attendance: results[3] as List<StaffAttendance>,
      maxPerStaff: (results[4] as bool) ? null : ServiceBoard.defaultMax,
      globalSchedule: results[5] as WorkSchedule?,
      times: results[6] as ServiceTimes,
    );
  }
}

/// Historial de un cliente de servicios
class CustomerProfile {
  /// Visitas, la más reciente primero (sin las canceladas)
  final List<WorkOrder> visits;
  final double spent;

  /// Cada cuántos días viene, en promedio (null con una sola visita)
  final int? everyDays;
  final List<String> topServices;
  final List<String> topStaffIds;

  const CustomerProfile({
    required this.visits,
    required this.spent,
    this.everyDays,
    this.topServices = const [],
    this.topStaffIds = const [],
  });
}
