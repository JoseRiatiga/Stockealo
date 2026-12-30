import 'package:flutter/foundation.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm, DatabaseExecutor;
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/data_events.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/utils/countries.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../auth/data/auth_repository.dart';
import '../../business/data/branch_repository.dart';
import '../../business/models/business.dart';
import '../../cash/data/cash_register_repository.dart';
import '../../cash/models/cash_session.dart';
import '../../customers/data/debt_reminder.dart';
import '../../sales/models/payment_method.dart';
import '../../team/data/activity_repository.dart';
import '../models/commission_models.dart';
import '../models/service_models.dart';
import 'services_repository.dart';
import '../../../core/utils/business_clock.dart';

/// Un servicio cobrado: su venta, lo cobrado después del descuento y la línea del trabajo
typedef ChargedLine = ({String saleId, double total, WorkOrderLine line});

/// Lo de una persona al pagarle: lo pendiente, y lo que de verdad sale ([amount]; null =
/// todo) si la propina ya se le había dado
typedef StaffPayment = ({StaffEarnings earnings, String? staffName, double? amount, String? authRequestId});

/// Cómo va una persona en un periodo: ganó, ya se le pagó y falta (negativo: te debe)
typedef StaffDay = ({int services, double earned, double paid, double missing});

/// Comisiones y liquidaciones (0.12.0):
///   • Cada servicio cobrado deja una comisión por persona: % del servicio sobre lo
///     cobrado (después del descuento), repartida si lo hicieron varios.
///   • La propina va completa a quienes atendieron, repartida en partes iguales.
///   • Se liquida al final del día, la semana o el mes: lo pendiente se marca pagado.
///   • Anular un cobro borra sus comisiones pendientes; si ya se habían pagado,
///     deja un ajuste negativo para la próxima liquidación.
class CommissionsRepository {
  CommissionsRepository._();
  static final CommissionsRepository instance = CommissionsRepository._();

  final AppDatabase _dbProvider = AppDatabase.instance;
  final _cloud = SupabaseService.instance;

  static double _round(double v) => (v * 100).roundToDouble() / 100;

  /// Comisión de cada persona por un servicio cobrado
  ///
  /// Quien alquila la silla ([renters]) se queda con todo lo suyo (0.14.0)
  static List<({String staffId, double base, double amount})> split(double total, double pct, List<String> staffIds,
      {Set<String> renters = const {}}) {
    if (staffIds.isEmpty) return const [];
    final base = total / staffIds.length;
    return [
      for (final id in staffIds)
        (staffId: id, base: _round(base), amount: _round(renters.contains(id) ? base : base * pct / 100)),
    ];
  }

  /// Total de comisiones de un servicio cobrado (se descuenta como costo de la venta).
  /// Para quien alquila la silla es el 100 % (0.18.21): antes salía ganancia de un
  /// corte que es todo suyo
  static double commissionOf(double total, double pct, List<String> staffIds, {Set<String> renters = const {}}) =>
      split(total, pct, staffIds, renters: renters).fold(0.0, (s, c) => s + c.amount);

  /// Quienes alquilan la silla en el negocio (también los inactivos y de otras sedes)
  static Future<Set<String>> rentersOf(String businessId) async => {
        for (final s in await ServicesRepository.instance.getStaff(businessId, includeInactive: true, where: StaffWhere.all))
          if (s.rentsChair) s.id,
      };

  Future<void> _insert(Commission c) async {
    final db = await _dbProvider.database;
    final row = c.toMap();
    await db.insert('commissions', row, conflictAlgorithm: ConflictAlgorithm.replace);
    _cloud.upsertCommissionToCloud(row);
  }

  Future<void> _delete(String id) async {
    final db = await _dbProvider.database;
    await db.delete('commissions', where: 'id = ?', whereArgs: [id]);
    _cloud.deleteCommissionFromCloud(id);
  }

  /// Al cobrar un trabajo: comisiones por servicio y la propina repartida
  /// ([renters]: quien alquila la silla se queda con todo lo de sus servicios, 0.14.0).
  /// No guarda nada: se guardan en la misma operación del cobro (0.18.30)
  static List<Commission> forOrder({
    required WorkOrder order,
    required List<ChargedLine> charged,
    required Set<String> renters,
    required DateTime at,
    double tip = 0,
  }) {
    final created = <Commission>[];
    for (final ch in charged) {
      for (final part in split(ch.total, ch.line.commissionPct, ch.line.staffIds, renters: renters)) {
        final rents = renters.contains(part.staffId);
        created.add(Commission(
          id: const Uuid().v4(),
          businessId: order.businessId,
          staffId: part.staffId,
          workOrderId: order.id,
          saleId: ch.saleId,
          label: ch.line.name,
          base: part.base,
          pct: rents ? 100 : ch.line.commissionPct,
          amount: part.amount,
          date: at,
          branchId: order.branchId,
          updatedAt: at,
        ));
      }
    }
    final people = order.staffIds.toList();
    if (tip > 0 && people.isNotEmpty) {
      final share = _round(tip / people.length);
      for (final id in people) {
        created.add(Commission(
          id: const Uuid().v4(),
          businessId: order.businessId,
          staffId: id,
          workOrderId: order.id,
          kind: Commission.kindTip,
          label: 'Propina',
          amount: share,
          date: at,
          branchId: order.branchId,
          updatedAt: at,
        ));
      }
    }
    return created;
  }

  /// Sube las comisiones que ya quedaron guardadas en el equipo
  static void upload(List<Commission> created) {
    for (final c in created) {
      SupabaseService.instance.upsertCommissionToCloud(c.toMap());
    }
  }

  /// Se anuló una venta de servicio: fuera sus comisiones pendientes; las pagadas
  /// dejan un ajuste negativo
  Future<void> onSaleCancelled(String saleId, {DateTime? now}) async {
    final db = await _dbProvider.database;
    final rows = await db.query('commissions', where: 'sale_id = ?', whereArgs: [saleId]);
    final at = now ?? appNow();
    for (final c in rows.map(Commission.fromMap)) {
      if (!c.isPaid) {
        await _delete(c.id);
      } else if (c.amount != 0) {
        await _insert(Commission(
          id: const Uuid().v4(),
          businessId: c.businessId,
          staffId: c.staffId,
          workOrderId: c.workOrderId,
          kind: Commission.kindAdjustment,
          label: 'Anulación: ${c.label}',
          amount: -c.amount,
          date: at,
          branchId: c.branchId,
          updatedAt: at,
        ));
      }
    }
  }

  /// Se anuló el cobro de un trabajo: fuera sus propinas pendientes (las pagadas, ajuste)
  /// Con [charge], solo las de ese cobro: el trabajo tenía dos (0.18.34)
  Future<void> onOrderReopened(String workOrderId, {DateTime? now, DateTime? charge}) async {
    final db = await _dbProvider.database;
    final rows = await db.query('commissions',
        where: 'work_order_id = ? AND kind = ?', whereArgs: [workOrderId, Commission.kindTip]);
    final at = now ?? appNow();
    for (final c in rows.map(Commission.fromMap)) {
      if (charge != null && c.date.difference(charge).abs() >= const Duration(seconds: 1)) continue;
      if (!c.isPaid) {
        await _delete(c.id);
      } else {
        await _insert(Commission(
          id: const Uuid().v4(),
          businessId: c.businessId,
          staffId: c.staffId,
          workOrderId: c.workOrderId,
          kind: Commission.kindAdjustment,
          label: 'Anulación: propina',
          amount: -c.amount,
          date: at,
          branchId: c.branchId,
          updatedAt: at,
        ));
      }
    }
  }

  /// Lo pendiente de cada persona entre [from] y [to] (incluidos). Sin fechas: todo lo pendiente.
  /// Servicios por sede (0.18.13): lo de la sede elegida; con «Todas las sedes», todo
  /// (solo para mirar: se paga dentro de cada sede).
  Future<List<StaffEarnings>> pending(String businessId, {DateTime? from, DateTime? to}) async {
    final db = await _dbProvider.database;
    final where = StringBuffer('business_id = ? AND payout_id IS NULL${BranchRepository.scope()}');
    final args = <Object?>[businessId, ...BranchRepository.scopeArgs()];
    if (from != null) {
      where.write(' AND date >= ?');
      args.add(from.toIso8601String());
    }
    if (to != null) {
      where.write(' AND date < ?');
      args.add(to.toIso8601String());
    }
    final rows = await db.query('commissions', where: where.toString(), whereArgs: args, orderBy: 'date ASC');
    final byStaff = <String, List<Commission>>{};
    for (final c in rows.map(Commission.fromMap)) {
      byStaff.putIfAbsent(c.staffId, () => []).add(c);
    }
    final charged = byStaff.isEmpty ? const <String, List<DateTime>>{} : await _rentCharged(businessId);
    return [
      for (final e in byStaff.entries) StaffEarnings(e.key, e.value, rentCharged: charged[e.key] ?? const []),
    ];
  }

  /// Los servicios que ya se pagaron con el alquiler de la silla descontado, por persona.
  /// De todas las sedes: el alquiler es uno solo (0.18.35)
  Future<Map<String, List<DateTime>>> _rentCharged(String businessId) async {
    final db = await _dbProvider.database;
    final rows = await db.rawQuery('''
      SELECT staff_id, date FROM commissions
      WHERE business_id = ? AND kind = ? AND payout_id IN (
        SELECT payout_id FROM commissions
        WHERE business_id = ? AND kind = ? AND label LIKE ? AND payout_id IS NOT NULL)
    ''', [businessId, Commission.kindService, businessId, Commission.kindAdjustment, '${Commission.rentLabel}%']);
    final out = <String, List<DateTime>>{};
    for (final r in rows) {
      final date = BusinessClock.parseWall(r['date']);
      if (date != null) out.putIfAbsent('${r['staff_id']}', () => []).add(date);
    }
    return out;
  }

  /// Cómo va cada persona en un periodo (0.18.35): lo que ganó, lo que ya se le pagó de eso
  /// y lo que falta, con el alquiler de la silla descontado. Es de la sede a la vista.
  /// [pending]: lo que devuelve [pending], para no pedirlo dos veces.
  Future<Map<String, StaffDay>> summaryBetween(String businessId, DateTime from, DateTime to,
      {required Map<String, StaffMember> staff, required List<StaffEarnings> pending}) async {
    final db = await _dbProvider.database;
    final rows = await db.query('commissions',
        where: 'business_id = ? AND date >= ? AND date < ?${BranchRepository.scope()}',
        whereArgs: [businessId, from.toIso8601String(), to.toIso8601String(), ...BranchRepository.scopeArgs()]);
    bool inside(DateTime d) => !d.isBefore(from) && d.isBefore(to);
    final byStaff = <String, List<Commission>>{};
    for (final c in rows.map(Commission.fromMap)) {
      byStaff.putIfAbsent(c.staffId, () => []).add(c);
    }
    final due = {for (final e in pending) e.staffId: e.only((c) => inside(c.date))};
    return {
      for (final e in byStaff.entries)
        e.key: () {
          final paidItems = e.value.where((c) => c.isPaid);
          // El alquiler lleva la hora del pago: cuenta aquí solo si pagó algo de estos días
          final payouts = {for (final c in paidItems) if (!c.isChairRent) c.payoutId};
          final paid = _round(paidItems
              .where((c) => !c.isChairRent || payouts.contains(c.payoutId))
              .fold(0.0, (s, c) => s + c.amount));
          final missing = balanceFor(staff[e.key], due[e.key] ?? StaffEarnings(e.key, const [])).balance;
          return (
            services: e.value.where((c) => c.kind == Commission.kindService).length,
            earned: _round(paid + missing),
            paid: paid,
            missing: missing,
          );
        }(),
    };
  }

  /// Lo que hizo cada persona en un periodo (pagado o no), para el cierre del día.
  /// Es de una sede: la elegida, o [branch] (la de la caja que se cierra).
  Future<List<StaffEarnings>> earnedBetween(String businessId, DateTime from, DateTime to,
      {({String? id})? branch}) async {
    final db = await _dbProvider.database;
    final branchId = branch == null ? BranchRepository.active : branch.id;
    final rows = await db.query('commissions',
        where: 'business_id = ? AND date >= ? AND date < ?${branchId == null ? ' AND branch_id IS NULL' : ' AND branch_id = ?'}',
        whereArgs: [businessId, from.toIso8601String(), to.toIso8601String(), if (branchId != null) branchId],
        orderBy: 'date ASC');
    final byStaff = <String, List<Commission>>{};
    for (final c in rows.map(Commission.fromMap)) {
      byStaff.putIfAbsent(c.staffId, () => []).add(c);
    }
    return [for (final e in byStaff.entries) StaffEarnings(e.key, e.value)];
  }

  /// Alquiler de silla: cuántos periodos (días, semanas o meses) trabajó en lo que se
  /// le va a pagar, y el valor a descontar. Un periodo se descuenta una sola vez, aunque
  /// se le pague todos los días (0.18.35)
  static ({int periods, double amount}) chairRentFor(StaffMember staff, StaffEarnings earnings) {
    if (!staff.rentsChair) return (periods: 0, amount: 0);
    String keyOf(DateTime d) => switch (staff.rentPeriod) {
          'DIA' => '${d.year}-${d.month}-${d.day}',
          'MES' => '${d.year}-${d.month}',
          // Semana: el lunes de esa semana
          _ => () {
              final monday = DateTime(d.year, d.month, d.day).subtract(Duration(days: d.weekday - 1));
              return '${monday.year}-${monday.month}-${monday.day}';
            }(),
        };
    final periods = {for (final c in earnings.items.where((c) => c.kind == Commission.kindService)) keyOf(c.date)}
        .difference({for (final d in earnings.rentCharged) keyOf(d)})
        .length;
    return (periods: periods, amount: _round(periods * staff.chairRent!));
  }

  /// Lo que le toca a quien alquila la silla, con el alquiler ya descontado (0.18.21):
  /// la lista, el total y el botón de Comisiones lo muestran antes de pagar. Si vendió
  /// menos que el alquiler, [owes]: te debe la diferencia y no se le paga nada. El
  /// alquiler se descuenta solo en la sede donde trabaja ahora (0.18.13)
  static ({double earned, int periods, double rent, double balance, bool owes}) balanceFor(
      StaffMember? staff, StaffEarnings earnings) {
    final applies = staff != null && staff.rentsChair && staff.branchId == BranchRepository.active;
    final rent = applies ? chairRentFor(staff, earnings) : (periods: 0, amount: 0.0);
    final balance = _round(earnings.total - rent.amount);
    return (earned: earnings.total, periods: rent.periods, rent: rent.amount, balance: balance, owes: balance < 0);
  }

  /// «Alquiler de la semana», «Alquiler del día», «Alquiler · 2 semanas»
  static String rentLabel(StaffMember staff, int periods) {
    final unit = staff.rentPeriodLabel;
    if (periods <= 1) return 'Alquiler ${unit == 'semana' ? 'de la' : 'del'} $unit';
    return 'Alquiler · $periods $unit${staff.rentPeriod == 'MES' ? 'es' : 's'}';
  }

  /// Descuenta el alquiler de la silla antes de pagar: queda como un ajuste negativo
  /// («Alquiler de silla · 2 semanas») dentro de lo que se paga. Se guarda al pagar (0.18.32)
  ///
  /// Servicios por sede (0.18.13): el alquiler se descuenta una sola vez, en la sede
  /// donde la persona trabaja ahora. Lo que se le paga en otra sede va sin descuento.
  Future<StaffEarnings> withChairRent(String businessId, StaffEarnings earnings, StaffMember staff, {DateTime? now}) async {
    if (staff.branchId != BranchRepository.active) return earnings;
    final rent = chairRentFor(staff, earnings);
    if (rent.amount <= 0) return earnings;
    final at = now ?? appNow();
    final adj = Commission(
      id: const Uuid().v4(),
      businessId: businessId,
      staffId: staff.id,
      kind: Commission.kindAdjustment,
      label: '${Commission.rentLabel} · ${rent.periods} ${staff.rentPeriodLabel}${rent.periods == 1 ? '' : (staff.rentPeriod == 'MES' ? 'es' : 's')}',
      amount: -rent.amount,
      date: at,
      branchId: BranchRepository.active,
      updatedAt: at,
    );
    return StaffEarnings(earnings.staffId, [...earnings.items, adj], rentCharged: earnings.rentCharged);
  }

  /// Paga lo pendiente. Con [fromCash] (0.18.32) la plata salió de esa caja: queda UNA
  /// salida «Pago a empleado» para que el cuadre dé. [cashAmount]: lo que de verdad salió,
  /// si la propina ya se la habían entregado antes. Si no alcanza, no se paga nada.
  Future<StaffPayout> pay(String businessId, StaffEarnings earnings,
          {String? staffName, CashSession? fromCash, String? method, double? cashAmount, String? authRequestId, DateTime? now}) async =>
      (await payAll(
        businessId,
        [(earnings: earnings, staffName: staffName, amount: cashAmount, authRequestId: authRequestId)],
        fromCash: fromCash,
        method: method,
        now: now,
      ))
          .single;

  /// Paga a varias personas de una vez (0.18.35): cada una con su pago y, si salió del
  /// efectivo, su propia salida de caja. O quedan todos pagados, o no queda ninguno.
  /// [method]: con qué se pagó cuando no fue de la caja (Nequi, otro banco…).
  Future<List<StaffPayout>> payAll(String businessId, List<StaffPayment> people,
      {CashSession? fromCash, String? method, DateTime? now}) async {
    if (people.isEmpty || people.any((p) => p.earnings.items.isEmpty)) throw StateError('No hay nada pendiente por pagar.');
    // Cada sede paga lo que se ganó allá (0.18.13)
    final branch = BranchRepository.active;
    if (BranchRepository.instance.viewAll.value || people.any((p) => p.earnings.items.any((c) => c.branchId != branch))) {
      throw StateError('Se paga dentro de cada sede: elige la sede donde se ganó.');
    }
    final at = now ?? appNow();
    final paidWith = fromCash != null ? PaymentMethod.cash : method;
    final done = <StaffPayout>[];
    final paid = <Map<String, dynamic>>[];
    final exits = <CashMoveItem>[];
    for (final p in people) {
      final dates = p.earnings.items.map((c) => c.date).toList()..sort();
      final out = _round(p.amount ?? p.earnings.total);
      final payout = StaffPayout(
        id: const Uuid().v4(),
        businessId: businessId,
        staffId: p.earnings.staffId,
        fromDate: dates.first,
        toDate: dates.last,
        commissions: _round(p.earnings.commissions),
        tips: _round(p.earnings.tips),
        paidAt: at,
        paidBy: AuthRepository.instance.currentUser?.email,
        branchId: branch,
        paymentMethod: paidWith,
        paidAmount: paidWith == null ? null : out,
      );
      done.add(payout);
      paid.addAll([for (final c in p.earnings.items) c.copyWith(payoutId: payout.id, updatedAt: at).toMap()]);
      if (fromCash != null && out > 0) exits.add((amount: out, note: p.staffName, authRequestId: p.authRequestId));
    }
    // El pago, sus comisiones y la salida de la caja quedan juntos, o no queda nada
    Future<void> save(DatabaseExecutor txn) async {
      for (final p in done) {
        await txn.insert('staff_payouts', p.toMap());
      }
      for (final c in paid) {
        final n = await txn.update('commissions', c, where: 'id = ? AND payout_id IS NULL', whereArgs: [c['id']]);
        if (n > 0) continue;
        // El alquiler de silla se guarda aquí, ya pagado; lo demás tenía que estar pendiente
        final exists = await txn.query('commissions', columns: ['id'], where: 'id = ?', whereArgs: [c['id']]);
        if (c['kind'] != Commission.kindAdjustment || exists.isNotEmpty) {
          throw StateError('Lo pendiente cambió. Revísalo y vuelve a pagar.');
        }
        await txn.insert('commissions', c);
      }
    }

    if (exits.isNotEmpty) {
      await CashRegisterRepository.instance.addMovements(
        session: fromCash!,
        kind: CashMovement.exit,
        reason: CashMovement.staffPayReason,
        items: exits,
        together: save,
        now: now,
      );
    } else {
      await (await _dbProvider.database).transaction(save);
    }
    for (final p in done) {
      _cloud.upsertPayoutToCloud(p.toMap());
    }
    paid.forEach(_cloud.upsertCommissionToCloud);
    for (final (i, p) in done.indexed) {
      final services = people[i].earnings.services;
      ActivityRepository.instance.log(
        businessId: businessId,
        action: 'staff_payout',
        summary: 'Pagó ${CurrencyFormatter.format(p.total)} a ${people[i].staffName ?? 'un empleado'} '
            '($services ${services == 1 ? 'servicio' : 'servicios'})',
        data: {'payout_id': p.id, 'staff_id': p.staffId, 'total': p.total},
      );
    }
    // Lo pagado por Nequi u otro banco también se ve en Caja
    if (exits.isEmpty && paidWith != null) DataEvents.instance.cashChanged();
    return done;
  }

  Future<List<StaffPayout>> payouts(String businessId, {String? staffId, int limit = 50}) async {
    final db = await _dbProvider.database;
    final rows = await db.query('staff_payouts',
        where: '${staffId == null ? 'business_id = ?' : 'business_id = ? AND staff_id = ?'}${BranchRepository.scope()}',
        whereArgs: [businessId, if (staffId != null) staffId, ...BranchRepository.scopeArgs()],
        orderBy: 'paid_at DESC',
        limit: limit);
    return rows.map(StaffPayout.fromMap).toList();
  }

  /// Detalle para enviarle a la persona por WhatsApp
  static String detailMessage({
    required String staffName,
    required String businessName,
    required StaffEarnings earnings,
    bool paid = false,
  }) {
    String day(DateTime d) => '${d.day}/${d.month}';
    final lines = [
      for (final c in earnings.items)
        '• ${day(c.date)} ${c.label}: ${CurrencyFormatter.format(c.amount)}',
    ];
    return [
      'Hola ${staffName.split(' ').first}, este es el detalle de $businessName:',
      ...lines,
      'Servicios: ${earnings.services} · Comisiones: ${CurrencyFormatter.format(earnings.commissions)}'
          '${earnings.tips != 0 ? ' · Propinas: ${CurrencyFormatter.format(earnings.tips)}' : ''}',
      '${paid ? 'Pagado' : 'Total'}: ${CurrencyFormatter.format(earnings.total)}',
    ].join('\n');
  }

  /// Abre WhatsApp con el detalle (o compartir, si la persona no tiene celular)
  static Future<void> sendDetail({
    required StaffMember staff,
    required Business business,
    required StaffEarnings earnings,
    bool paid = false,
  }) async {
    final text = detailMessage(staffName: staff.name, businessName: business.name, earnings: earnings, paid: paid);
    final number = DebtReminder.normalizePhone(staff.phone, country: countryByCode(business.country));
    if (number != null) {
      try {
        final uri = Uri.parse('https://wa.me/$number?text=${Uri.encodeComponent(text)}');
        if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
      } catch (e) {
        debugPrint('No se pudo abrir WhatsApp: $e');
      }
    }
    await Share.share(text);
  }
}
