import 'dart:convert';
import '../../../core/utils/business_clock.dart';
import '../../sales/models/payment_method.dart';
import '../../sales/models/transfer_info.dart';

/// Turno de caja: se abre con una base en efectivo y se cierra contando el dinero.
class CashSession {
  final String id;
  final String businessId;
  final String openedBy;

  /// Sede de la caja (0.18.0); null = Principal
  final String? branchId;
  final DateTime openedAt;
  final double openingAmount;
  final DateTime? closedAt;
  final String? closedBy;
  final double? expectedAmount;
  final double? countedAmount;
  final String? notes;

  /// Resumen guardado al cerrar: por forma de pago, conteo por billetes, propinas…
  final Map<String, dynamic> summary;
  final DateTime? updatedAt;

  const CashSession({
    required this.id,
    required this.businessId,
    required this.openedBy,
    this.branchId,
    required this.openedAt,
    required this.openingAmount,
    this.closedAt,
    this.closedBy,
    this.expectedAmount,
    this.countedAmount,
    this.notes,
    this.summary = const {},
    this.updatedAt,
  });

  bool get isOpen => closedAt == null;

  /// Positivo: sobra dinero. Negativo: falta.
  double? get difference =>
      (countedAmount != null && expectedAmount != null) ? countedAmount! - expectedAmount! : null;

  /// El día de la caja empieza a las 5 a. m. (0.18.28): quien vende hasta tarde no se
  /// frena a medianoche
  static const dayStartsAt = 5;

  /// El día de caja al que pertenece una hora: a las 2 a. m. todavía es el día anterior
  static DateTime dayOf(DateTime d) => d.hour < dayStartsAt ? DateTime(d.year, d.month, d.day - 1) : DateTime(d.year, d.month, d.day);

  /// Días de caja que lleva abierta (0 = se abrió hoy)
  int daysOpen([DateTime? now]) {
    final n = dayOf(now ?? appNow()), o = dayOf(openedAt);
    return DateTime.utc(n.year, n.month, n.day).difference(DateTime.utc(o.year, o.month, o.day)).inDays;
  }

  /// Ya tocaba cerrarla: con caja diaria ([closeDays] 1), desde el día siguiente; con
  /// caja semanal (7, 0.18.16), desde el séptimo día
  bool isStale([DateTime? now, int closeDays = 1]) => isOpen && daysOpen(now) >= closeDays;

  CashSession copyWith({
    DateTime? closedAt,
    String? closedBy,
    double? expectedAmount,
    double? countedAmount,
    String? notes,
    Map<String, dynamic>? summary,
    DateTime? updatedAt,
  }) =>
      CashSession(
        id: id,
        businessId: businessId,
        openedBy: openedBy,
        branchId: branchId,
        openedAt: openedAt,
        openingAmount: openingAmount,
        closedAt: closedAt ?? this.closedAt,
        closedBy: closedBy ?? this.closedBy,
        expectedAmount: expectedAmount ?? this.expectedAmount,
        countedAmount: countedAmount ?? this.countedAmount,
        notes: notes ?? this.notes,
        summary: summary ?? this.summary,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'business_id': businessId,
        'opened_by': openedBy,
        'branch_id': branchId,
        'opened_at': openedAt.toIso8601String(),
        'opening_amount': openingAmount,
        'closed_at': closedAt?.toIso8601String(),
        'closed_by': closedBy,
        'expected_amount': expectedAmount,
        'counted_amount': countedAmount,
        'notes': notes,
        'summary': jsonEncode(summary),
        'updated_at': (updatedAt ?? closedAt ?? openedAt).toIso8601String(),
      };

  factory CashSession.fromMap(Map<String, dynamic> map) {
    final raw = map['summary'];
    Map<String, dynamic> summary = const {};
    if (raw is Map) {
      summary = Map<String, dynamic>.from(raw);
    } else if (raw is String && raw.trim().isNotEmpty) {
      try {
        summary = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      } catch (_) {}
    }
    return CashSession(
      id: map['id'] as String,
      businessId: map['business_id'] as String,
      openedBy: map['opened_by'] as String,
      branchId: map['branch_id'] as String?,
      openedAt: DateTime.parse(map['opened_at'] as String).toLocal(),
      openingAmount: (map['opening_amount'] as num).toDouble(),
      closedAt: map['closed_at'] != null ? DateTime.parse(map['closed_at'] as String).toLocal() : null,
      closedBy: map['closed_by'] as String?,
      expectedAmount: (map['expected_amount'] as num?)?.toDouble(),
      countedAmount: (map['counted_amount'] as num?)?.toDouble(),
      notes: map['notes'] as String?,
      summary: summary,
      updatedAt: DateTime.tryParse('${map['updated_at']}')?.toLocal(),
    );
  }
}

/// Entrada o salida de efectivo hecha a mano durante el turno
class CashMovement {
  static const entry = 'ENTRADA';
  static const exit = 'SALIDA';

  /// Motivos de salida y entrada
  static const reasons = <String, String>{
    'GASTO': 'Gasto',
    'RETIRO': 'Retiro',
    'PROVEEDOR': 'Pago a proveedor',
    'PROPINA': 'Propina entregada',
    staffPayReason: 'Pago a empleado',
    'BASE': 'Más base',
    'OTRO': 'Otro',
    voidReason: 'Anulación',
  };

  /// Anulación de un movimiento equivocado (0.16.4): es el movimiento contrario,
  /// por el mismo valor; la nota guarda cuál anula ([voidNotePrefix] + id).
  /// No se borra nada: queda quién lo anuló y cuándo.
  static const voidReason = 'ANULA';
  static const voidNotePrefix = 'anula:';

  /// Lo que se le pagó a un empleado en Comisiones (0.18.32). No se ofrece a mano en Caja,
  /// para no anotarlo dos veces, y no es «Gasto»: la ganancia ya descontó esa comisión.
  static const staffPayReason = 'COMISION';

  static const exitReasons = ['GASTO', 'RETIRO', 'PROVEEDOR', 'PROPINA', 'OTRO'];
  static const entryReasons = ['BASE', 'OTRO'];

  final String id;
  final String businessId;
  final String sessionId;
  final String kind;
  final String reason;
  final double amount;
  final String? note;
  final String? createdBy;
  final DateTime date;

  const CashMovement({
    required this.id,
    required this.businessId,
    required this.sessionId,
    required this.kind,
    required this.reason,
    required this.amount,
    this.note,
    this.createdBy,
    required this.date,
  });

  bool get isExit => kind == exit;
  String get reasonLabel => reasons[reason] ?? reason;

  /// Si es una anulación, el id del movimiento que anula
  String? get voidsId =>
      reason == voidReason && (note ?? '').startsWith(voidNotePrefix) ? note!.substring(voidNotePrefix.length) : null;

  /// La nota que se muestra (la de una anulación es interna)
  String? get visibleNote => reason == voidReason ? null : note;

  /// Positivo si entra, negativo si sale
  double get signed => isExit ? -amount : amount;

  Map<String, dynamic> toMap() => {
        'id': id,
        'business_id': businessId,
        'session_id': sessionId,
        'kind': kind,
        'reason': reason,
        'amount': amount,
        'note': note,
        'created_by': createdBy,
        'date': date.toIso8601String(),
      };

  factory CashMovement.fromMap(Map<String, dynamic> m) => CashMovement(
        id: m['id'] as String,
        businessId: m['business_id'] as String,
        sessionId: m['session_id'] as String,
        kind: m['kind'] as String? ?? exit,
        reason: m['reason'] as String? ?? 'OTRO',
        amount: (m['amount'] as num?)?.toDouble() ?? 0,
        note: m['note'] as String?,
        createdBy: m['created_by'] as String?,
        date: DateTime.tryParse('${m['date']}')?.toLocal() ?? DateTime.now(),
      );
}

/// Una venta, devolución o abono de fiado del turno, para la lista de Movimientos
/// (0.18.20). Una venta de varios productos es una sola fila.
class CashShiftSale {
  final String id;
  final DateTime date;

  /// Lo que se vendió («Aceite», «3 productos»), o el cliente del abono
  final String title;
  final double total;

  /// Cuánto entró por cada medio (mixto repartido), como en el resumen del turno
  final Map<String, double> byMethod;
  final String? seller;
  final bool isPayment;
  final bool isReturn;

  /// Una de sus líneas, para abrir el recibo (0.18.22); null en un abono
  final String? saleId;

  const CashShiftSale({
    required this.id,
    required this.date,
    required this.title,
    required this.total,
    required this.byMethod,
    this.seller,
    this.isPayment = false,
    this.isReturn = false,
    this.saleId,
  });

  /// Todo fiado: esa plata no entró a la caja
  bool get isCredit => byMethod.isNotEmpty && byMethod.keys.every((k) => k == PaymentMethod.credit);

  /// «Efectivo», «Transferencia», «Efectivo + Fiado»…
  String get methodLabel => byMethod.keys.map(PaymentMethod.label).join(' + ');
}

/// Lo que pasó en el turno y el efectivo que debería haber en caja
class CashSummary {
  final double openingAmount;
  final double cashSales;
  final int cashSalesCount;
  final double cashPayments;

  /// Propinas cobradas en efectivo (son de quienes atendieron)
  final double tipsIn;

  /// Propinas ya entregadas (salidas con motivo «Propina entregada»)
  final double tipsOut;

  /// Propinas que entraron por otros medios (Nequi, transferencia…), por medio
  /// (0.18.21): se muestran para que cada medio cuadre, pero no son venta
  final Map<String, double> tipsByMethod;

  /// Lo devuelto en el turno (en positivo), sin lo fiado (0.18.21). Ya está restado
  /// de [soldTotal]; se muestra para que el total se entienda
  final double returns;

  /// La parte de [returns] que salió en efectivo (ya restada de [cashSales])
  final double cashReturns;

  /// Entradas y salidas a mano (sin contar las propinas entregadas)
  final double entries;
  final double exits;

  /// Mercancía pagada de contado en el turno
  final double cashPurchases;

  /// Ventas y abonos por forma de pago (EFECTIVO, TRANSFERENCIA, FIADO…)
  final Map<String, double> byMethod;

  /// Transferencias (ventas y abonos) por banco (0.18.12); «Sin banco» si no se dijo
  final Map<String, double> byBank;

  /// Domicilios que el cliente le pagó al negocio, por medio (0.18.22). Son del
  /// domiciliario: se muestran para que el medio cuadre, no suman a nada
  final Map<String, double> deliveryFees;

  /// Lo pagado a empleados por un medio que no es efectivo (0.18.35): se resta de lo que
  /// entró por ese medio, no de lo vendido ni del efectivo esperado
  final Map<String, double> staffPaid;

  /// Lo que queda de lo que entró en el turno por un medio que no es efectivo: ventas,
  /// abonos, propinas y domicilios, menos lo pagado a empleados
  double inMethod(String code) =>
      (byMethod[code] ?? 0) +
      (byMethod['ABONO_$code'] ?? 0) +
      (tipsByMethod[code] ?? 0) +
      (deliveryFees[code] ?? 0) -
      (staffPaid[code] ?? 0);

  /// El desglose para mostrar: solo si al menos una transferencia dijo su banco.
  /// Del banco con más plata al de menos; «Sin banco» al final
  List<MapEntry<String, double>> get bankBreakdown {
    if (!byBank.keys.any((k) => k != TransferInfo.noBank)) return const [];
    final named = byBank.entries.where((e) => e.key != TransferInfo.noBank && e.value.abs() >= 0.5).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final none = byBank[TransferInfo.noBank] ?? 0;
    return [...named, if (none.abs() >= 0.5) MapEntry(TransferInfo.noBank, none)];
  }

  const CashSummary({
    required this.openingAmount,
    required this.cashSales,
    required this.cashSalesCount,
    required this.cashPayments,
    this.tipsIn = 0,
    this.tipsOut = 0,
    this.tipsByMethod = const {},
    this.returns = 0,
    this.cashReturns = 0,
    this.entries = 0,
    this.exits = 0,
    this.cashPurchases = 0,
    this.byMethod = const {},
    this.byBank = const {},
    this.deliveryFees = const {},
    this.staffPaid = const {},
  });

  double get tipsToDeliver => tipsIn - tipsOut;

  /// Lo vendido en el turno por todos los medios: efectivo, transferencia y los demás
  /// (0.18.19). Sin lo fiado, que no es plata que haya llegado, y sin los abonos de
  /// fiados, que son cobros de ventas viejas
  double get soldTotal => byMethod.entries
      .where((e) => e.key != PaymentMethod.credit && !e.key.startsWith('ABONO_'))
      .fold(0.0, (sum, e) => sum + e.value);

  /// Lo vendido antes de las devoluciones: «Ventas $70.000 · Devoluciones −$35.000»
  double get soldGross => soldTotal + returns;

  double get expected =>
      openingAmount + cashSales + cashPayments + tipsIn - tipsOut + entries - exits - cashPurchases;

  /// Lo guardado al cerrar ([toJson]); lo que un cierre viejo no traía queda en 0
  factory CashSummary.fromJson(Map<String, dynamic> m) {
    double n(String key) => (m[key] as num?)?.toDouble() ?? 0;
    Map<String, double> map(String key) =>
        m[key] is Map ? {for (final e in (m[key] as Map).entries) if (e.value is num) '${e.key}': (e.value as num).toDouble()} : const {};
    return CashSummary(
      openingAmount: n('opening'),
      cashSales: n('cash_sales'),
      cashSalesCount: n('cash_sales_count').toInt(),
      cashPayments: n('cash_payments'),
      tipsIn: n('tips_in'),
      tipsOut: n('tips_out'),
      tipsByMethod: map('tips_by_method'),
      returns: n('returns'),
      cashReturns: n('cash_returns'),
      entries: n('entries'),
      exits: n('exits'),
      cashPurchases: n('cash_purchases'),
      byMethod: map('by_method'),
      byBank: map('by_bank'),
      deliveryFees: map('delivery_fees'),
      staffPaid: map('staff_paid'),
    );
  }

  Map<String, dynamic> toJson() => {
        'opening': openingAmount,
        'cash_sales': cashSales,
        'cash_sales_count': cashSalesCount,
        'cash_payments': cashPayments,
        'tips_in': tipsIn,
        'tips_out': tipsOut,
        if (tipsByMethod.isNotEmpty) 'tips_by_method': tipsByMethod,
        'returns': returns,
        'cash_returns': cashReturns,
        'entries': entries,
        'exits': exits,
        'cash_purchases': cashPurchases,
        'by_method': byMethod,
        // Por banco (0.18.28), para el resumen de la semana
        if (byBank.isNotEmpty) 'by_bank': byBank,
        if (deliveryFees.isNotEmpty) 'delivery_fees': deliveryFees,
        if (staffPaid.isNotEmpty) 'staff_paid': staffPaid,
        'expected': expected,
      };
}

/// Billetes y monedas para contar la caja (pesos colombianos)
const kCopDenominations = <int>[100000, 50000, 20000, 10000, 5000, 2000, 1000, 500, 200, 100, 50];
