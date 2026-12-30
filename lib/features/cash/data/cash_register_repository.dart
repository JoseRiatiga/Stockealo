import '../../team/data/person_names.dart';
import 'package:sqflite/sqflite.dart' show DatabaseException, DatabaseExecutor;
import '../../sales/data/sales_repository.dart';
import 'package:uuid/uuid.dart';
import '../../business/data/branch_repository.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/data_events.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../auth/data/auth_repository.dart';
import '../../team/data/activity_repository.dart';
import '../../business/models/business.dart';
import '../models/cash_session.dart';
import '../../sales/models/payment_method.dart';
import '../../sales/models/sale.dart';
import '../../sales/models/transfer_info.dart';
import '../../../core/services/phone_alerts_service.dart';
import '../../../core/utils/business_clock.dart';

/// Una entrada o salida por guardar: cuánto, la nota y la autorización usada
typedef CashMoveItem = ({double amount, String? note, String? authRequestId});

/// Arqueo de caja por negocio (0.12.0: con movimientos, propinas, cierre por forma
/// de pago y en la nube).
///
/// El efectivo esperado es: base + ventas y abonos en efectivo + propinas cobradas
/// en efectivo − propinas entregadas + entradas − salidas − mercancía de contado.
/// Las ventas anuladas ya no existen en la tabla, así que no se cuentan.
class CashRegisterRepository {
  static final CashRegisterRepository instance = CashRegisterRepository();
  final AppDatabase _dbProvider = AppDatabase.instance;
  final _cloud = SupabaseService.instance;

  static const String _cash = 'EFECTIVO';

  /// Lanza [CashClosedException] si el negocio usa caja y no hay una abierta.
  /// Lo llaman todas las formas de registrar una venta.
  Future<void> requireOpen(String businessId) async {
    final db = await _dbProvider.database;
    final rows = await db.query('businesses', columns: ['cash_register_enabled'], where: 'id = ?', whereArgs: [businessId], limit: 1);
    if (rows.isEmpty || (rows.first['cash_register_enabled'] as int? ?? 0) != 1) return;
    if (await getOpenSession(businessId) == null) throw const CashClosedException();
  }

  /// La caja abierta de la sede elegida (0.18.0: una caja por sede; null = Principal)
  Future<CashSession?> getOpenSession(String businessId, {String? branchId, bool anyBranch = false}) async {
    final db = await _dbProvider.database;
    final branch = anyBranch ? null : (branchId ?? BranchRepository.active);
    final rows = await db.query(
      'cash_sessions',
      where: anyBranch
          ? 'business_id = ? AND closed_at IS NULL'
          : 'business_id = ? AND closed_at IS NULL AND ${branch == null ? 'branch_id IS NULL' : 'branch_id = ?'}',
      whereArgs: [businessId, if (!anyBranch && branch != null) branch],
      orderBy: 'opened_at DESC',
      limit: 1,
    );
    return rows.isEmpty ? null : CashSession.fromMap(rows.first);
  }

  /// Las cajas abiertas de todas las sedes (0.18.14), para «Todas las sedes»
  Future<List<CashSession>> openSessions(String businessId) async {
    final db = await _dbProvider.database;
    final rows = await db.query('cash_sessions',
        where: 'business_id = ? AND closed_at IS NULL', whereArgs: [businessId], orderBy: 'opened_at');
    return rows.map(CashSession.fromMap).toList();
  }

  Future<void> _store(CashSession s, {bool insert = false}) async {
    final db = await _dbProvider.database;
    final row = s.toMap();
    if (insert) {
      await db.insert('cash_sessions', row);
    } else {
      await db.update('cash_sessions', row, where: 'id = ?', whereArgs: [s.id]);
    }
    _cloud.upsertCashSessionToCloud(row);
  }

  Future<CashSession> openSession({
    required String businessId,
    required double openingAmount,
    required String openedBy,
    DateTime? now,
  }) async {
    if (openingAmount < 0) {
      throw Exception('La base inicial no puede ser negativa.');
    }
    // «Todas las sedes» es solo para mirar (0.18.1): la caja se abre en una sede elegida
    if (BranchRepository.instance.viewAll.value) {
      throw Exception('Estás viendo todas las sedes. Elige una sede para abrir su caja.');
    }
    if (await getOpenSession(businessId) != null) {
      throw Exception('Ya hay una caja abierta. Ciérrala antes de abrir otra.');
    }
    final at = now ?? appNow();
    final session = CashSession(
      id: const Uuid().v4(),
      businessId: businessId,
      branchId: BranchRepository.active,
      openedBy: openedBy,
      openedAt: at,
      openingAmount: openingAmount,
      updatedAt: at,
    );
    await _store(session, insert: true);
    ActivityRepository.instance.log(
      businessId: businessId,
      action: ActivityAction.cashOpen,
      summary: 'Abrió la caja con ${CurrencyFormatter.format(openingAmount)} de base',
      data: {'session_id': session.id},
    );
    DataEvents.instance.cashChanged();
    PhoneAlertsService.instance.refreshCashReminder();
    return session;
  }

  // ---------------------------------------------------------------------------
  // Movimientos
  // ---------------------------------------------------------------------------

  /// Valor más alto que acepta una entrada o salida: protege de ceros de más
  static const double maxMovement = 1000000000;

  /// Por qué no se puede registrar ese movimiento, o null si se puede (0.16.4).
  /// Una salida no puede pasar del efectivo que debería haber en la caja: antes
  /// la caja quedaba en negativo («$-872.699»).
  Future<String?> movementProblem({
    required CashSession session,
    required String kind,
    required double amount,
    String? reason,
  }) async {
    if (amount <= 0) return 'Escribe un valor mayor que cero.';
    // Una anulación devuelve lo que se registró, aunque haya sido con ceros de más
    if (amount > maxMovement && reason != CashMovement.voidReason) return 'Ese valor es demasiado alto. Revisa los ceros.';
    if (kind == CashMovement.exit) {
      final available = (await summarize(session)).expected;
      if (amount > available + 0.5) {
        return available <= 0
            ? 'No hay efectivo en la caja para sacar.'
            : 'En la caja hay ${CurrencyFormatter.format(available)}. No puedes sacar más que eso.';
      }
    }
    return null;
  }

  Future<CashMovement> addMovement({
    required CashSession session,
    required String kind,
    required String reason,
    required double amount,
    String? note,

    /// Autorización usada (0.15.0): la nube la exige si pasa el límite del rol
    String? authRequestId,

    /// Lo que se guarda en el mismo paso (0.18.32): si algo falla, no queda ni eso ni la salida
    Future<void> Function(DatabaseExecutor txn)? together,
    DateTime? now,
  }) async {
    return (await addMovements(
      session: session,
      kind: kind,
      reason: reason,
      items: [(amount: amount, note: note, authRequestId: authRequestId)],
      together: together,
      now: now,
    ))
        .single;
  }

  /// Varias entradas o salidas de una vez (0.18.35): se revisa que alcance para todas y
  /// quedan todas, o no queda ninguna
  Future<List<CashMovement>> addMovements({
    required CashSession session,
    required String kind,
    required String reason,
    required List<CashMoveItem> items,
    Future<void> Function(DatabaseExecutor txn)? together,
    DateTime? now,
  }) async {
    if (!session.isOpen) throw StateError('La caja ya está cerrada.');
    final problem = items.any((i) => i.amount <= 0)
        ? 'Escribe un valor mayor que cero.'
        : await movementProblem(session: session, kind: kind, amount: items.fold(0.0, (s, i) => s + i.amount), reason: reason);
    if (problem != null) throw StateError(problem);
    final moves = [
      for (final i in items)
        CashMovement(
          id: const Uuid().v4(),
          businessId: session.businessId,
          sessionId: session.id,
          kind: kind,
          reason: reason,
          amount: i.amount,
          note: (i.note ?? '').trim().isEmpty ? null : i.note!.trim(),
          createdBy: AuthRepository.instance.currentUser?.email,
          date: now ?? appNow(),
        ),
    ];
    final db = await _dbProvider.database;
    final rows = [for (final m in moves) {...m.toMap(), 'branch_id': session.branchId}];
    await db.transaction((txn) async {
      // Pudo cerrarse mientras tanto en otra pantalla
      final closed = await txn.query('cash_sessions',
          columns: ['id'], where: 'id = ? AND closed_at IS NOT NULL', whereArgs: [session.id]);
      if (closed.isNotEmpty) throw StateError('La caja ya está cerrada.');
      for (final row in rows) {
        await txn.insert('cash_movements', row);
      }
      await together?.call(txn);
    });
    for (final (n, m) in moves.indexed) {
      final auth = items[n].authRequestId;
      _cloud.upsertCashMovementToCloud({...rows[n], if (auth != null) 'auth_request_id': auth});
      ActivityRepository.instance.log(
        businessId: session.businessId,
        action: 'cash_movement',
        summary: '${m.isExit ? 'Sacó' : 'Metió'} ${CurrencyFormatter.format(m.amount)} ${m.isExit ? 'de' : 'a'} la caja: '
            '${m.reasonLabel.toLowerCase()}${m.visibleNote == null ? '' : ' (${m.visibleNote})'}',
        data: {'session_id': session.id, 'movement_id': m.id},
      );
    }
    DataEvents.instance.cashChanged();
    return moves;
  }

  /// Ids de los movimientos anulados y de sus anulaciones: no cuentan en los totales
  static Set<String> voidedIds(List<CashMovement> moves) => {
        for (final m in moves)
          if (m.voidsId != null) ...[m.id, m.voidsId!],
      };

  /// Por qué no se puede anular ese movimiento, o null si se puede
  String? voidProblem(CashSession session, CashMovement movement, List<CashMovement> moves) {
    if (!session.isOpen) return 'La caja ya está cerrada.';
    if (movement.reason == CashMovement.voidReason) return 'Una anulación no se puede anular.';
    if (moves.any((m) => m.voidsId == movement.id)) return 'Ese movimiento ya está anulado.';
    return null;
  }

  /// Anula un movimiento equivocado con el movimiento contrario (0.16.4).
  /// Anular una entrada saca la plata: si ya no está en la caja, no se deja.
  Future<CashMovement> voidMovement({
    required CashSession session,
    required CashMovement movement,
    String? authRequestId,
  }) async {
    final problem = voidProblem(session, movement, await movements(session));
    if (problem != null) throw StateError(problem);
    return addMovement(
      session: session,
      kind: movement.isExit ? CashMovement.entry : CashMovement.exit,
      reason: CashMovement.voidReason,
      amount: movement.amount,
      note: '${CashMovement.voidNotePrefix}${movement.id}',
      authRequestId: authRequestId,
    );
  }

  Future<List<CashMovement>> movements(CashSession session) async {
    final db = await _dbProvider.database;
    final rows = await db.query('cash_movements', where: 'session_id = ?', whereArgs: [session.id], orderBy: 'date ASC');
    return rows.map(CashMovement.fromMap).toList();
  }

  // ---------------------------------------------------------------------------
  // Resumen
  // ---------------------------------------------------------------------------

  /// ¿Esta venta entró en efectivo en un turno que ya no es el de la caja abierta de su
  /// sede (0.18.15)? Anularla no saca esa plata de la caja de hoy: para devolverle la
  /// plata al cliente se usa «Devolución».
  Future<bool> cashFromAnotherShift(Sale sale) async {
    final parts = PaymentMethod.amounts(sale.paymentMethod, sale.totalAmount, sale.paymentSplit);
    if ((parts[_cash] ?? 0) <= 0) return false;
    final db = await _dbProvider.database;
    final rows = await db.query('businesses', columns: ['cash_register_enabled'], where: 'id = ?', whereArgs: [sale.businessId], limit: 1);
    if (rows.isEmpty || (rows.first['cash_register_enabled'] as int? ?? 0) != 1) return false;
    final open = await getOpenSession(sale.businessId, branchId: sale.branchId);
    if (open == null) return true;
    // Un «Paga al recibir» entró a la caja el día que se cobró (0.18.22)
    return (sale.paidAt ?? sale.date).isBefore(open.openedAt);
  }

  /// El turno para el resumen y para la lista de Movimientos (0.18.20): mismo negocio,
  /// de la apertura al cierre (o ahora) y misma sede, para que las dos cuadren
  ({String where, List<Object> args}) _shiftFilter(CashSession session, {DateTime? until}) {
    final to = (session.closedAt ?? until ?? appNow()).toIso8601String();
    final branch = session.branchId;
    return (
      where: 'business_id = ? AND date >= ? AND date <= ? AND ${branch == null ? 'branch_id IS NULL' : 'branch_id = ?'}',
      args: [session.businessId, session.openedAt.toIso8601String(), to, if (branch != null) branch],
    );
  }

  /// Las ventas del turno: como [_shiftFilter], pero un «Paga al recibir» cuenta en el
  /// turno en que se cobró y, sin cobrar, en ninguno (0.18.22)
  ({String where, List<Object> args}) _shiftSalesFilter(CashSession session, {DateTime? until}) {
    final f = _shiftFilter(session, until: until);
    return (
      where: "payment_method <> '${PaymentMethod.onDelivery}' AND ${f.where.replaceAll('date ', 'COALESCE(paid_at, date) ')}",
      args: f.args,
    );
  }

  /// Las ventas, devoluciones y abonos de fiado del turno, lo más reciente primero
  /// (0.18.20). Salen de las mismas filas que [summarize]: una venta de varios
  /// productos es una fila, y una devolución va aparte aunque tenga el mismo número.
  Future<List<CashShiftSale>> shiftSales(CashSession session, {DateTime? until}) async {
    final db = await _dbProvider.database;
    final shift = _shiftFilter(session, until: until);
    final sold = _shiftSalesFilter(session, until: until);
    final rows = await db.rawQuery('''
      SELECT id, product_name, variant_name, payment_method AS method, total, payment_split, seller_name,
        COALESCE(paid_at, date) AS date, return_of,
        ${SalesRepository.saleKey} AS invoice FROM sales_ok
      WHERE ${sold.where} ORDER BY COALESCE(paid_at, date) ASC
    ''', sold.args);
    final groups = <String, List<Map<String, Object?>>>{};
    for (final r in rows) {
      final key = r['return_of'] != null ? 'R|${r['invoice']}|${r['date']}' : 'V|${r['invoice']}';
      groups.putIfAbsent(key, () => []).add(r);
    }
    final out = <CashShiftSale>[];
    for (final e in groups.entries) {
      final lines = e.value;
      final first = lines.first;
      final byMethod = <String, double>{};
      var total = 0.0;
      for (final r in lines) {
        final amount = (r['total'] as num).toDouble();
        total += amount;
        final parts = PaymentMethod.amounts('${r['method'] ?? 'OTRO'}', amount, r['payment_split'] as String?);
        for (final p in parts.entries) {
          byMethod[p.key] = (byMethod[p.key] ?? 0) + p.value;
        }
      }
      final name = '${first['product_name'] ?? ''}'.trim();
      final variant = '${first['variant_name'] ?? ''}'.trim();
      out.add(CashShiftSale(
        id: e.key,
        date: BusinessClock.parseWall(first['date'])!,
        // El nombre guardado ya trae la talla y el color (0.18.21): no se repiten
        title: lines.length > 1 ? '${lines.length} productos' : (variant.isEmpty || name.contains(variant) ? name : '$name · $variant'),
        total: total,
        byMethod: byMethod,
        seller: first['seller_name'] as String?,
        isReturn: e.key.startsWith('R|'),
        saleId: first['id'] as String?,
      ));
    }
    final payments = await db.rawQuery('''
      SELECT id, amount, payment_method AS method, date,
        (SELECT name FROM customers c WHERE c.id = customer_payments.customer_id) AS customer
      FROM customer_payments WHERE ${shift.where}
    ''', shift.args);
    for (final r in payments) {
      final amount = (r['amount'] as num).toDouble();
      out.add(CashShiftSale(
        id: 'A|${r['id']}',
        date: BusinessClock.parseWall(r['date'])!,
        title: '${r['customer'] ?? ''}'.trim(),
        total: amount,
        byMethod: {'${r['method'] ?? 'OTRO'}'.toUpperCase(): amount},
        isPayment: true,
      ));
    }
    out.sort((a, b) => b.date.compareTo(a.date));
    return out;
  }

  /// Lo que pasó entre la apertura y el cierre (o ahora)
  Future<CashSummary> summarize(CashSession session, {DateTime? until}) async {
    final db = await _dbProvider.database;
    final fromAt = session.openedAt;
    final toAt = session.closedAt ?? until ?? appNow();
    final from = fromAt.toIso8601String();
    final to = toAt.toIso8601String();
    final biz = session.businessId;

    // Ventas y abonos por forma de pago
    final byMethod = <String, double>{};
    // Transferencias por banco (0.18.12): «Sin banco» si no se dijo
    final byBank = <String, double>{};
    void addBank(Object? bank, double amount) {
      final name = '${bank ?? ''}'.trim().isEmpty ? TransferInfo.noBank : '$bank'.trim();
      byBank[name] = (byBank[name] ?? 0) + amount;
    }
    var cashSales = 0.0;
    var cashSalesCount = 0;
    // Lo devuelto en el turno (0.18.21), sin lo fiado: ya resta, pero se muestra
    var returns = 0.0, cashReturns = 0.0;
    // Un pago mixto suma a cada medio lo que entró por él; una venta es un número
    final cashInvoices = <String>{};
    final branch = session.branchId;
    final branchWhere = branch == null ? 'branch_id IS NULL' : 'branch_id = ?';
    final shift = _shiftFilter(session, until: until);
    final sold = _shiftSalesFilter(session, until: until);
    // Domicilios que el cliente le pagó al negocio (0.18.22): son del domiciliario
    final deliveryFees = <String, double>{};
    final sales = await db.rawQuery('''
      SELECT payment_method AS method, total, payment_split, transfer_bank, return_of, delivery_fee, paid_at,
        ${SalesRepository.saleKey} AS invoice FROM sales_ok
      WHERE ${sold.where}
    ''', sold.args);
    for (final r in sales) {
      final fee = (r['delivery_fee'] as num?)?.toDouble() ?? 0;
      final feeMethod = '${r['method'] ?? 'OTRO'}'.toUpperCase();
      // En efectivo al recibir, el domiciliario ya se quedó con su parte
      if (fee > 0 && !(r['paid_at'] != null && feeMethod == _cash)) {
        deliveryFees[feeMethod] = (deliveryFees[feeMethod] ?? 0) + fee;
      }
      final parts = PaymentMethod.amounts('${r['method'] ?? 'OTRO'}', (r['total'] as num).toDouble(), r['payment_split'] as String?);
      final isReturn = r['return_of'] != null;
      for (final e in parts.entries) {
        byMethod[e.key] = (byMethod[e.key] ?? 0) + e.value;
        if (isReturn && e.key != PaymentMethod.credit) {
          returns -= e.value;
          if (e.key == _cash) cashReturns -= e.value;
        }
        if (e.key == PaymentMethod.transfer) addBank(r['transfer_bank'], e.value);
        // Las devoluciones en efectivo (en negativo, 0.15.0) restan, pero no cuentan como venta
        if (e.key == _cash) {
          cashSales += e.value;
          if (e.value > 0) cashInvoices.add('${r['invoice']}');
        }
      }
    }
    cashSalesCount = cashInvoices.length;
    var cashPayments = 0.0;
    // Abonos de la sede de esta caja (0.18.12: antes solo los contaba la Principal)
    for (final p in await SalesRepository.paymentsBy(db, shift.where, shift.args)) {
      byMethod['ABONO_${p.method}'] = (byMethod['ABONO_${p.method}'] ?? 0) + p.amount;
      if (p.method == PaymentMethod.transfer) addBank(p.bank, p.amount);
      if (p.method == _cash) cashPayments += p.amount;
    }

    // Propinas de los trabajos de servicios entregados en el turno, de la sede de esta
    // caja (Servicios por sede, 0.18.13). Las de efectivo entran a la caja; las de
    // otros medios se muestran aparte para que cada medio cuadre (0.18.21)
    final tips = await SalesRepository.tipsBy(db, 'business_id = ? AND updated_at >= ? AND updated_at <= ? AND $branchWhere',
        [biz, from, to, if (branch != null) branch]);
    final tipsIn = tips.remove(_cash) ?? 0.0;

    // Entradas y salidas a mano
    var entries = 0.0, exits = 0.0, tipsOut = 0.0;
    final moves = await movements(session);
    // Un movimiento anulado y su anulación se cancelan: no suman a ningún lado (0.16.4)
    final voided = voidedIds(moves);
    for (final m in moves) {
      if (voided.contains(m.id)) continue;
      if (!m.isExit) {
        entries += m.amount;
      } else if (m.reason == 'PROPINA') {
        tipsOut += m.amount;
      } else {
        exits += m.amount;
      }
    }

    // Mercancía que llegó pagada de contado
    var cashPurchases = 0.0;
    try {
      final purchases = await db.rawQuery('''
        SELECT COALESCE(SUM(total), 0) AS amount FROM purchases
        WHERE business_id = ? AND payment_terms = 'CONTADO' AND date >= ? AND date <= ? AND $branchWhere
      ''', [biz, from, to, if (branch != null) branch]);
      cashPurchases = (purchases.first['amount'] as num).toDouble();
    } on DatabaseException {
      cashPurchases = 0;
    }

    // Lo que se les pagó a los empleados por Nequi, otro banco… (0.18.35). Lo de efectivo
    // ya va en las salidas
    final staffPaid = <String, double>{};
    final payouts = await db.query('staff_payouts',
        columns: ['payment_method', 'paid_amount'],
        where: 'business_id = ? AND payment_method IS NOT NULL AND payment_method <> ? AND paid_at >= ? AND paid_at <= ? AND $branchWhere',
        whereArgs: [biz, _cash, from, to, if (branch != null) branch]);
    for (final p in payouts) {
      final amount = (p['paid_amount'] as num?)?.toDouble() ?? 0;
      if (amount > 0) staffPaid['${p['payment_method']}'] = (staffPaid['${p['payment_method']}'] ?? 0) + amount;
    }

    return CashSummary(
      openingAmount: session.openingAmount,
      cashSales: cashSales,
      cashSalesCount: cashSalesCount,
      cashPayments: cashPayments,
      tipsIn: tipsIn,
      tipsOut: tipsOut,
      tipsByMethod: {for (final e in tips.entries) if (e.value.abs() >= 0.5) e.key: e.value},
      returns: returns,
      cashReturns: cashReturns,
      entries: entries,
      exits: exits,
      cashPurchases: cashPurchases,
      byMethod: byMethod,
      byBank: byBank,
      deliveryFees: deliveryFees,
      staffPaid: staffPaid,
    );
  }

  /// Quien cierra, por su nombre (el de su perfil o lo que va antes de la @)
  static String? _whoName() {
    return AuthRepository.instance.currentUser?.displayName;
  }

  /// «Cerró la caja que abrió Rosa» (0.18.28): en Actividad queda quién cerró la de otro
  static String? _closedOther(CashSession s) {
    final opener = PersonNames.display(s.openedBy);
    final me = _whoName()?.trim().toLowerCase();
    if (opener.isEmpty || me == null || s.openedBy.trim().toLowerCase() == me) return null;
    return 'Cerró la caja que abrió $opener';
  }

  /// Cierra el turno. Si el conteo no cuadra con lo esperado, la nota es obligatoria,
  /// salvo en el arqueo ciego ([blind]): quien cuenta no sabe cuánto debía haber.
  Future<CashSession> closeSession({
    required CashSession session,
    required double countedAmount,
    String? notes,
    bool blind = false,
    Map<int, int> denominations = const {},
    Map<String, dynamic> extra = const {},
    DateTime? now,
  }) async {
    if (countedAmount < 0) {
      throw Exception('El efectivo contado no puede ser negativo.');
    }
    final closedAt = now ?? appNow();
    final summary = await summarize(session.copyWith(closedAt: closedAt));
    final difference = countedAmount - summary.expected;
    final cleanNotes = (notes ?? '').trim();
    if (difference.abs() >= 1 && cleanNotes.isEmpty && !blind) {
      throw StateError('La caja no cuadra: escribe una nota que explique la diferencia.');
    }
    final closed = session.copyWith(
      closedAt: closedAt,
      // El nombre, como al abrir (0.18.1); antes quedaba el correo
      closedBy: _whoName(),
      expectedAmount: summary.expected,
      countedAmount: countedAmount,
      notes: cleanNotes.isEmpty ? null : cleanNotes,
      summary: {
        ...summary.toJson(),
        if (denominations.isNotEmpty) 'denominations': {for (final e in denominations.entries) '${e.key}': e.value},
        ...extra,
      },
      updatedAt: closedAt,
    );
    await _store(closed);
    ActivityRepository.instance.log(
      businessId: session.businessId,
      action: ActivityAction.cashClose,
      summary: '${_closedOther(session) ?? 'Cerró la caja'}: contó ${CurrencyFormatter.format(countedAmount)} y se esperaban '
          '${CurrencyFormatter.format(summary.expected)}'
          '${difference.abs() < 1 ? ' (cuadró)' : difference > 0 ? ' (sobran ${CurrencyFormatter.format(difference)})' : ' (faltan ${CurrencyFormatter.format(-difference)})'}',
      data: {'session_id': session.id, 'difference': difference},
    );
    DataEvents.instance.cashChanged();
    PhoneAlertsService.instance.refreshCashReminder();
    return closed;
  }

  Future<List<CashSession>> getClosedSessions(String businessId, {int limit = 30}) async {
    final db = await _dbProvider.database;
    final branch = BranchRepository.active;
    final rows = await db.query(
      'cash_sessions',
      where: 'business_id = ? AND closed_at IS NOT NULL AND ${branch == null ? 'branch_id IS NULL' : 'branch_id = ?'}',
      whereArgs: [businessId, if (branch != null) branch],
      orderBy: 'closed_at DESC',
      limit: limit,
    );
    return rows.map(CashSession.fromMap).toList();
  }

  /// Nombre de cada forma de pago en el resumen
  static String methodLabel(String code) => switch (code) {
        'ABONO_EFECTIVO' => 'Abonos en efectivo',
        _ when code.startsWith('ABONO_') => 'Abonos (${PaymentMethod.label(code.substring(6))})',
        _ => PaymentMethod.label(code),
      };

  /// «Propinas (Nequi)»: propinas que entraron por un medio que no es efectivo
  static String tipsLabel(String code) => 'Propinas (${PaymentMethod.label(code)})';

  /// «Domicilios cobrados (Nequi)»: plata del domiciliario que entró al negocio
  static String deliveryFeesLabel(String code) => 'Domicilios cobrados (${PaymentMethod.label(code)})';

  /// «Pagado a empleados (Nequi)»: plata que salió por ese medio (0.18.35)
  static String staffPaidLabel(String code) => 'Pagado a empleados (${PaymentMethod.label(code)})';

  /// Comprobante del cierre para enviar por WhatsApp
  static String receipt({
    required String businessName,
    required CashSession session,
    required CashSummary summary,
    List<String> servicesLines = const [],
  }) {
    String hour(DateTime d) {
      final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
      return '${d.day}/${d.month} $h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'a. m.' : 'p. m.'}';
    }

    final diff = session.difference ?? 0;
    return [
      'Cierre de caja · $businessName',
      'Abrió: ${hour(session.openedAt)}${session.closedAt == null ? '' : ' · Cerró: ${hour(session.closedAt!)}'}',
      '',
      if (summary.returns >= 0.5) ...[
        'Ventas: ${CurrencyFormatter.format(summary.soldGross)}',
        'Devoluciones: -${CurrencyFormatter.format(summary.returns)}',
      ],
      'Total vendido: ${CurrencyFormatter.format(summary.soldTotal)}',
      'Base: ${CurrencyFormatter.format(summary.openingAmount)}',
      for (final e in summary.byMethod.entries) '${methodLabel(e.key)}: ${CurrencyFormatter.format(e.value)}',
      if (summary.tipsIn > 0) 'Propinas en efectivo: ${CurrencyFormatter.format(summary.tipsIn)}',
      for (final e in summary.tipsByMethod.entries) '${tipsLabel(e.key)}: ${CurrencyFormatter.format(e.value)}',
      for (final e in summary.deliveryFees.entries)
        '${deliveryFeesLabel(e.key)}, son del domiciliario: ${CurrencyFormatter.format(e.value)}',
      for (final e in summary.staffPaid.entries) '${staffPaidLabel(e.key)}: -${CurrencyFormatter.format(e.value)}',
      if (summary.tipsOut > 0) 'Propinas entregadas: ${CurrencyFormatter.format(summary.tipsOut)}',
      if (summary.entries > 0) 'Entradas: ${CurrencyFormatter.format(summary.entries)}',
      if (summary.exits > 0) 'Salidas: ${CurrencyFormatter.format(summary.exits)}',
      if (summary.cashPurchases > 0) 'Mercancía de contado: ${CurrencyFormatter.format(summary.cashPurchases)}',
      '',
      'Efectivo esperado: ${CurrencyFormatter.format(summary.expected)}',
      if (session.countedAmount != null) 'Efectivo contado: ${CurrencyFormatter.format(session.countedAmount!)}',
      if (session.countedAmount != null)
        diff.abs() < 1
            ? 'Cuadró'
            : diff > 0
                ? 'Sobran ${CurrencyFormatter.format(diff)}'
                : 'Faltan ${CurrencyFormatter.format(-diff)}',
      if ((session.notes ?? '').isNotEmpty) 'Nota: ${session.notes}',
      if (servicesLines.isNotEmpty) ...['', ...servicesLines],
    ].join('\n');
  }
}

/// El negocio usa caja y no hay una abierta: no se puede vender (decisión del
/// dueño, 10 nov). La pantalla ofrece «Abrir caja» ahí mismo.
class CashClosedException implements Exception {
  const CashClosedException();

  @override
  String toString() => 'Exception: Abre la caja para vender. Tu negocio usa caja y está cerrada.';
}

/// ¿El negocio usa caja y está cerrada? (antes de mostrar Vender o cobrar)
Future<bool> isCashClosedFor(Business? business) async {
  if (business == null || !business.cashRegisterEnabled) return false;
  return await CashRegisterRepository.instance.getOpenSession(business.id) == null;
}
