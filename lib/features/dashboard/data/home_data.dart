import 'package:sqflite/sqflite.dart';

import '../../products/models/pack.dart';
import '../../../core/database/app_database.dart';
import '../../business/data/branch_repository.dart';
import '../../cash/data/cash_days.dart';
import '../../cash/data/cash_register_repository.dart';
import '../../customers/data/branch_debts.dart';
import '../../sales/data/sales_repository.dart';
import '../../store/data/store_orders_repository.dart';
import '../../services/data/appointments_repository.dart';
import 'sold_out_prefs.dart';
import '../../../core/utils/business_clock.dart';
import '../../products/data/stock_alerts.dart';

/// Rango del gráfico de ventas del Inicio
enum HomeRange { days14, month, year }

/// Una barra del gráfico: un día (14 días o mes) o un mes (año)
class HomeBar {
  final DateTime start;
  final double total;
  final int count;

  /// Es hoy (o este mes): va en el color del negocio
  final bool current;

  const HomeBar({required this.start, required this.total, required this.count, this.current = false});
}

/// Qué pide atención en el Inicio, de lo más urgente a lo menos
enum AttentionKind { outOfStock, cashLeftOpen, overdueDebt, lowStock, storeOrders, toDeliver, bookings, unpaidServices, chargedTwice }

/// Un aviso de «Necesita atención». Trae lo necesario para explicar por qué pasó
/// y para resolverlo desde su panel, sin volver a consultar.
class AttentionItem {
  final AttentionKind kind;

  /// Producto, cliente o turno de caja
  final String refId;
  final String name;

  // Producto
  final int stock;
  final int minStock;

  /// El mínimo como se escribió en el producto: «2 paquetes» o «20» (0.18.37)
  final String? _minText;
  String get minText => _minText ?? '$minStock';

  /// Unidades del paquete si el aviso va en paquetes
  final int? alertPackUnits;
  final int soldThisWeek;
  final DateTime? lastEntry;
  final String? supplierId;

  /// Pidió que le recordaran y ya pasaron los días: no ha llegado (0.16.0)
  final int? waitingDays;

  /// Ya contestó «Sí, avísame» (0.18.12): no se le vuelve a preguntar
  final bool reminded;

  // Cliente
  final double amount;
  final String? phone;
  final int days;
  final bool neverPaid;

  // Caja
  final DateTime? since;

  /// Pedidos de la tienda por confirmar, ventas por entregar (0.13.4) o trabajos sin cobrar
  final int count;

  const AttentionItem({
    this.waitingDays,
    this.reminded = false,
    required this.kind,
    required this.refId,
    required this.name,
    this.stock = 0,
    this.minStock = 0,
    String? minText,
    this.alertPackUnits,
    this.soldThisWeek = 0,
    this.lastEntry,
    this.supplierId,
    this.amount = 0,
    this.phone,
    this.days = 0,
    this.neverPaid = false,
    this.since,
    this.count = 0,
  }) : _minText = minText;
}

/// Todo lo que muestra el Inicio, en una sola lectura de la base del dispositivo
class HomeData {
  final double todayTotal;
  final int todayCount;

  /// Lo vendido el mismo día de la semana pasada (null si ese día no hubo ventas)
  final double? lastWeekSameDay;

  /// Ventas de hoy por hora, de 8 a. m. a 7 p. m. (12 barras)
  final List<double> todayByHour;

  final double monthProfit;

  /// Ganancia del mes anterior en los mismos días (null si no hubo)
  final double? prevMonthProfit;

  final double debtTotal;
  final int debtCustomers;
  final int overdueCustomers;

  final int restockCount;
  final int outOfStockCount;

  final List<HomeBar> bars;
  final List<({String name, int units})> topWeek;

  /// Avisos en orden de urgencia (todos; el Inicio muestra los primeros)
  final List<AttentionItem> attention;

  const HomeData({
    this.todayTotal = 0,
    this.todayCount = 0,
    this.lastWeekSameDay,
    this.todayByHour = const [],
    this.monthProfit = 0,
    this.prevMonthProfit,
    this.debtTotal = 0,
    this.debtCustomers = 0,
    this.overdueCustomers = 0,
    this.restockCount = 0,
    this.outOfStockCount = 0,
    this.bars = const [],
    this.topWeek = const [],
    this.attention = const [],
  });

  /// Cambio en % frente a una referencia; null si no hay con qué comparar
  static double? change(double now, double? before) => before == null || before <= 0 ? null : (now - before) / before * 100;

  double? get todayChange => change(todayTotal, lastWeekSameDay);
  double? get profitChange => change(monthProfit, prevMonthProfit);
}

/// Lee los datos del Inicio. Un fiado se considera vencido después de [overdueDays].
class HomeRepository {
  HomeRepository._();
  static final HomeRepository instance = HomeRepository._();

  static const overdueDays = 30;

  /// Una venta = un número de factura (cada producto vendido es una fila)
  static const _salesCount = SalesRepository.salesCountSql;

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<HomeData> load(String businessId, {HomeRange range = HomeRange.days14, DateTime? now}) async {
    final db = await AppDatabase.instance.database;
    final at = now ?? appNow();
    final today = DateTime(at.year, at.month, at.day);
    final tomorrow = today.add(const Duration(days: 1));

    // Hoy y el mismo día de la semana pasada
    final todayRow = (await db.rawQuery(
      'SELECT COALESCE(SUM(total), 0) AS t, $_salesCount AS n FROM sales_here WHERE business_id = ? AND date >= ? AND date < ?',
      [businessId, today.toIso8601String(), tomorrow.toIso8601String()],
    ))
        .first;
    final lastWeek = today.subtract(const Duration(days: 7));
    final lastWeekTotal = await _sum(db, 'total', businessId, lastWeek, lastWeek.add(const Duration(days: 1)));

    // Hoy por hora (8 a. m. a 7 p. m.)
    final hours = await db.rawQuery(
      "SELECT CAST(substr(date, 12, 2) AS INTEGER) AS h, SUM(total) AS t FROM sales_here WHERE business_id = ? AND date >= ? AND date < ? GROUP BY h",
      [businessId, today.toIso8601String(), tomorrow.toIso8601String()],
    );
    final byHour = List<double>.filled(12, 0);
    for (final r in hours) {
      final h = (r['h'] as int?) ?? 0;
      byHour[(h - 8).clamp(0, 11)] += (r['t'] as num?)?.toDouble() ?? 0;
    }

    // Ganancia del mes frente a los mismos días del mes anterior
    final monthStart = DateTime(at.year, at.month);
    final prevStart = DateTime(at.year, at.month - 1);
    final prevEnd = DateTime(prevStart.year, prevStart.month, at.day).add(const Duration(days: 1));
    final prevMonthEnd = DateTime(at.year, at.month);
    final monthProfit = await _sum(db, 'net_profit', businessId, monthStart, tomorrow);
    final prevProfit = await _sum(db, 'net_profit', businessId, prevStart, prevEnd.isAfter(prevMonthEnd) ? prevMonthEnd : prevEnd);

    // Fiados: quién debe y desde cuándo no abona
    final debtRows = await db.rawQuery('''
      SELECT c.id, c.name, c.phone, c.debt_balance, c.created_at,
        (SELECT MAX(p.date) FROM customer_payments p WHERE p.customer_id = c.id) AS last_payment,
        (SELECT MIN(s.date) FROM sales_ok s WHERE s.customer_id = c.id AND s.payment_method = 'FIADO') AS first_credit
      FROM customers c
      WHERE c.business_id = ? AND c.debt_balance > 0
      ORDER BY c.debt_balance DESC
    ''', [businessId]);
    // 0.18.13: lo que se debe en la sede elegida, como Clientes y fiados; con «Todas
    // las sedes», el total del negocio
    final extras = BranchRepository.instance.viewAll.value ? null : await BranchDebts.extrasOf(businessId);
    var debtTotal = 0.0;
    var debtCustomers = 0;
    final overdue = <AttentionItem>[];
    for (final r in debtRows) {
      final total = (r['debt_balance'] as num?)?.toDouble() ?? 0;
      final amount = extras == null
          ? total
          : BranchDebts.split(total, extras['${r['id']}'] ?? const {})[BranchRepository.active] ?? 0;
      if (amount <= 0) continue;
      debtTotal += amount;
      debtCustomers++;
      final lastPayment = DateTime.tryParse('${r['last_payment']}');
      final since = lastPayment ?? DateTime.tryParse('${r['first_credit']}') ?? DateTime.tryParse('${r['created_at']}');
      if (since == null) continue;
      final days = today.difference(DateTime(since.year, since.month, since.day)).inDays;
      if (days > overdueDays) {
        overdue.add(AttentionItem(
          kind: AttentionKind.overdueDebt,
          refId: '${r['id']}',
          name: '${r['name']}',
          amount: amount,
          phone: r['phone'] as String?,
          days: days,
          neverPaid: lastPayment == null,
        ));
      }
    }
    overdue.sort((a, b) => b.days.compareTo(a.days));

    // Stock: agotados (los que más se venden primero) y los que están por acabarse
    final weekAgo = today.subtract(const Duration(days: 6));
    // 0.18.14: el stock de la sede elegida (o la suma de todas); antes era siempre el de
    // la Principal, y en Norte no salía el Aceite con 2 de mínimo 5
    final branchScope = BranchRepository.instance;
    final perBranch = branchScope.viewAll.value && branchScope.hasBranches
        ? [for (final b in branchScope.branches) await BranchRepository.stockIn(b.id)]
        : null;
    final hereStock = perBranch == null && BranchRepository.active != null ? await BranchRepository.stockIn(BranchRepository.active!) : null;
    final candidates = await db.rawQuery('''
      SELECT p.id, p.name, p.stock, p.min_stock, p.supplier_id,
        CASE WHEN p.alert_in_packs = 1 AND COALESCE(p.has_variants, 0) = 0 THEN p.pack_units END AS alert_pack_units,
        (SELECT COALESCE(SUM(s.quantity), 0) FROM sales_here s WHERE s.product_id = p.id AND s.date >= ?) AS sold_week,
        (SELECT MAX(m.date) FROM stock_movements m WHERE m.product_id = p.id AND m.type LIKE 'ENTRADA%') AS last_entry
      FROM products p
      WHERE p.business_id = ? AND p.is_active = 1 AND ${perBranch == null && hereStock == null ? StockAlerts.sqlNeedsRestock('p') : StockAlerts.sqlOn('p')}
    ''', [weekAgo.toIso8601String(), businessId]);
    final stockRows = <Map<String, Object?>>[];
    for (final r in candidates) {
      final id = '${r['id']}';
      var units = (r['stock'] as num?)?.toInt() ?? 0;
      var min = (r['min_stock'] as num?)?.toInt() ?? 0;
      if (perBranch != null) {
        units = perBranch.fold<int>(units, (t, m) => t + (m[id]?.stock ?? 0));
      } else if (hereStock != null) {
        units = hereStock[id]?.stock ?? 0;
        min = hereStock[id]?.minStock ?? min;
      }
      if (units > min) continue;
      // Solo para el aviso (no escribe stock): las unidades de la sede que se mira
      stockRows.add({...r, 'stock': units, 'min_stock': min});
    }
    stockRows.sort((a, b) {
      final sa = a['stock'] as int, sb = b['stock'] as int;
      if ((sa <= 0) != (sb <= 0)) return sa <= 0 ? -1 : 1;
      final w = ((b['sold_week'] as num?) ?? 0).compareTo((a['sold_week'] as num?) ?? 0);
      return w != 0 ? w : sa.compareTo(sb);
    });
    final out = <AttentionItem>[];
    final low = <AttentionItem>[];
    final reminders = await SoldOutPrefs.reminders(businessId);
    for (final r in stockRows) {
      final item = AttentionItem(
        kind: ((r['stock'] as num?) ?? 0) <= 0 ? AttentionKind.outOfStock : AttentionKind.lowStock,
        refId: '${r['id']}',
        name: '${r['name']}',
        stock: (r['stock'] as num?)?.toInt() ?? 0,
        minStock: (r['min_stock'] as num?)?.toInt() ?? 0,
        minText: Pack.minText((r['min_stock'] as num?)?.toInt() ?? 0, packUnits: (r['alert_pack_units'] as num?)?.toInt(), inPacks: true),
        alertPackUnits: (r['alert_pack_units'] as num?)?.toInt(),
        soldThisWeek: (r['sold_week'] as num?)?.toInt() ?? 0,
        lastEntry: DateTime.tryParse('${r['last_entry']}'),
        supplierId: r['supplier_id'] as String?,
        waitingDays: ((r['stock'] as num?) ?? 0) <= 0 ? SoldOutPrefs.overdueDays(reminders['${r['id']}']) : null,
        reminded: reminders.containsKey('${r['id']}'),
      );
      (item.kind == AttentionKind.outOfStock ? out : low).add(item);
    }

    // Caja que quedó abierta de un día anterior
    final cash = <AttentionItem>[];
    try {
      // Con «Todas las sedes», las cajas de todas (0.18.14); antes solo la de la última sede
      final branches = BranchRepository.instance;
      final here = branches.viewAll.value ? null : await CashRegisterRepository.instance.getOpenSession(businessId);
      final sessions = branches.viewAll.value
          ? await CashRegisterRepository.instance.openSessions(businessId)
          : [if (here != null) here];
      for (final session in sessions) {
        // La misma regla de Vender y Caja (0.18.28): con la semanal no avisa a los dos días
        if (!session.isStale(at, await CashDays.of(businessId, session: session))) continue;
        final name = branches.hasBranches ? 'Caja · ${branches.nameOf(session.branchId)}' : 'Caja';
        cash.add(AttentionItem(kind: AttentionKind.cashLeftOpen, refId: session.id, name: name, since: session.openedAt));
      }
    } catch (_) {}

    // Un trabajo cobrado en dos equipos sin internet (0.18.34)
    final twice = <AttentionItem>[];
    try {
      for (final o in await SalesRepository.instance.servicesChargedTwice(businessId)) {
        final last = o.sales.last;
        twice.add(AttentionItem(
          kind: AttentionKind.chargedTwice,
          refId: last.first.workOrderId!,
          name: o.code,
          count: o.sales.length,
          amount: last.fold(0.0, (t, s) => t + s.totalAmount),
          since: last.first.date,
        ));
      }
    } catch (_) {}

    // Pedidos de la tienda por confirmar y lo cobrado que falta entregar (0.13.4)
    final orders = <AttentionItem>[];
    try {
      await StoreOrdersRepository.instance.pull(businessId);
      final pendingOrders = await StoreOrdersRepository.instance.pendingCount(businessId);
      if (pendingOrders > 0) {
        orders.add(AttentionItem(kind: AttentionKind.storeOrders, refId: 'store', name: 'Pedidos', count: pendingOrders));
      }
      final bookings = await AppointmentsRepository.instance.pendingCount(businessId);
      if (bookings > 0) {
        orders.add(AttentionItem(kind: AttentionKind.bookings, refId: 'bookings', name: 'Reservas', count: bookings));
      }
      final deliveries = await SalesRepository.instance.pendingDeliveries(businessId);
      if (deliveries.isNotEmpty) {
        orders.add(AttentionItem(kind: AttentionKind.toDeliver, refId: 'deliver', name: 'Entregas', count: deliveries.length));
      }
    } catch (_) {}

    // Lo más vendido en los últimos 7 días
    final top = await db.rawQuery(
      // Con el nombre de hoy: un producto renombrado no sale dos veces (0.16.8, D1)
      'SELECT COALESCE(MAX(p.name), MAX(s.product_name)) AS name, SUM(s.quantity) AS u '
      'FROM sales_here s LEFT JOIN products p ON p.id = s.product_id '
      'WHERE s.business_id = ? AND s.date >= ? '
      "GROUP BY CASE WHEN s.product_id IS NULL OR s.product_id = '' THEN 'n:' || s.product_name ELSE s.product_id END "
      'ORDER BY u DESC LIMIT 5',
      [businessId, weekAgo.toIso8601String()],
    );

    return HomeData(
      todayTotal: (todayRow['t'] as num?)?.toDouble() ?? 0,
      todayCount: (todayRow['n'] as num?)?.toInt() ?? 0,
      lastWeekSameDay: lastWeekTotal > 0 ? lastWeekTotal : null,
      todayByHour: byHour,
      monthProfit: monthProfit,
      prevMonthProfit: prevProfit > 0 ? prevProfit : null,
      debtTotal: debtTotal,
      debtCustomers: debtCustomers,
      overdueCustomers: overdue.length,
      restockCount: stockRows.length,
      outOfStockCount: out.length,
      bars: await bars(businessId, range, now: at),
      topWeek: [for (final r in top) (name: '${r['name']}', units: (r['u'] as num?)?.toInt() ?? 0)],
      attention: [...twice, ...out, ...cash, ...orders, ...overdue, ...low],
    );
  }

  /// Barras del gráfico: 14 días, los días del mes o los 12 meses del año
  Future<List<HomeBar>> bars(String businessId, HomeRange range, {DateTime? now}) async {
    final db = await AppDatabase.instance.database;
    final at = now ?? appNow();
    final today = DateTime(at.year, at.month, at.day);
    final byMonth = range == HomeRange.year;
    final starts = switch (range) {
      HomeRange.days14 => [for (var i = 13; i >= 0; i--) today.subtract(Duration(days: i))],
      HomeRange.month => [for (var d = 1; d <= at.day; d++) DateTime(at.year, at.month, d)],
      HomeRange.year => [for (var m = 11; m >= 0; m--) DateTime(at.year, at.month - m)],
    };
    final keyLen = byMonth ? 7 : 10;
    final rows = await db.rawQuery(
      'SELECT substr(date, 1, $keyLen) AS k, SUM(total) AS t, $_salesCount AS n FROM sales_here WHERE business_id = ? AND date >= ? GROUP BY k',
      [businessId, starts.first.toIso8601String()],
    );
    final map = {for (final r in rows) '${r['k']}': r};
    return [
      for (final s in starts)
        () {
          final r = map[_day(s).substring(0, keyLen)];
          return HomeBar(
            start: s,
            total: (r?['t'] as num?)?.toDouble() ?? 0,
            count: (r?['n'] as num?)?.toInt() ?? 0,
            current: byMonth ? (s.year == at.year && s.month == at.month) : s == today,
          );
        }(),
    ];
  }

  static Future<double> _sum(Database db, String column, String businessId, DateTime from, DateTime to) async {
    final r = await db.rawQuery(
      'SELECT COALESCE(SUM($column), 0) AS v FROM sales_here WHERE business_id = ? AND date >= ? AND date < ?',
      [businessId, from.toIso8601String(), to.toIso8601String()],
    );
    return (r.first['v'] as num?)?.toDouble() ?? 0;
  }
}
