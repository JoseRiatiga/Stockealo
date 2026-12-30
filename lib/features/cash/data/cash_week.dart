import 'package:intl/intl.dart';

import '../../../core/database/app_database.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../business/data/branch_repository.dart';
import '../../sales/models/payment_method.dart';
import '../../sales/models/transfer_info.dart';
import '../models/cash_session.dart';
import 'cash_register_repository.dart';

/// El resumen de la semana (0.18.28, Pro): la suma de los cierres de caja guardados. No
/// calcula la plata por otro camino, para que dé lo mismo que ellos.
///
/// Un cierre cuenta en la semana (de lunes a domingo) en que se ABRIÓ la caja: la del
/// domingo que se cerró el lunes temprano es del domingo.
class CashWeek {
  /// El lunes de la semana
  final DateTime monday;
  final List<CashSession> closings;
  final List<CashSummary> _summaries;

  const CashWeek({required this.monday, required this.closings, required List<CashSummary> summaries}) : _summaries = summaries;

  static DateTime mondayOf(DateTime d) {
    final day = CashSession.dayOf(d);
    return DateTime(day.year, day.month, day.day - (day.weekday - 1));
  }

  /// La semana [weeks] más adelante (negativo: atrás)
  static DateTime shift(DateTime monday, int weeks) => DateTime(monday.year, monday.month, monday.day + 7 * weeks);

  bool get isEmpty => closings.isEmpty;

  double _sum(double Function(CashSummary) f) => _summaries.fold(0.0, (s, x) => s + f(x));

  double get sold => _sum((s) => s.soldTotal);
  double get entries => _sum((s) => s.entries);
  double get exits => _sum((s) => s.exits);
  double get purchases => _sum((s) => s.cashPurchases);

  /// Lo pagado a empleados por Nequi, otro banco… (0.18.35): lo de efectivo va en [exits]
  double get staffPaid => _sum((s) => s.staffPaid.values.fold(0.0, (t, v) => t + v));

  /// Lo que faltó y lo que sobró al contar, cada uno aparte: que un día sobre no tapa
  /// lo que faltó otro día
  double get missing => closings.fold(0.0, (s, x) => (x.difference ?? 0) <= -1 ? s - x.difference! : s);
  double get extra => closings.fold(0.0, (s, x) => (x.difference ?? 0) >= 1 ? s + x.difference! : s);

  /// Abonos de fiados que entraron en la semana: no son venta, pero sí plata que llegó
  double get debtPayments => _sum((s) => s.byMethod.entries.where((e) => e.key.startsWith('ABONO_')).fold(0.0, (t, e) => t + e.value));

  /// Lo que entró por cada medio, ventas y abonos juntos, sin lo fiado. Las transferencias
  /// van por banco si el cierre lo guardó (desde la 0.18.28). De más a menos.
  List<MapEntry<String, double>> get byMethod {
    final out = <String, double>{};
    void add(String label, double v) => out[label] = (out[label] ?? 0) + v;
    for (final s in _summaries) {
      for (final e in s.byMethod.entries) {
        if (e.key == PaymentMethod.credit) continue;
        final code = e.key.startsWith('ABONO_') ? e.key.substring(6) : e.key;
        if (code == PaymentMethod.transfer && s.byBank.isNotEmpty) continue;
        add(PaymentMethod.label(code), e.value);
      }
      for (final e in s.byBank.entries) {
        add(e.key == TransferInfo.noBank ? PaymentMethod.label(PaymentMethod.transfer) : e.key, e.value);
      }
    }
    return out.entries.where((e) => e.value.abs() >= 0.5).toList()..sort((a, b) => b.value.compareTo(a.value));
  }

  /// «14 al 20 de diciembre» o «28 de diciembre al 3 de enero»
  String get label {
    final last = DateTime(monday.year, monday.month, monday.day + 6);
    String long(DateTime d) => DateFormat("d 'de' MMMM", 'es_CO').format(d);
    return monday.month == last.month ? '${monday.day} al ${long(last)}' : '${long(monday)} al ${long(last)}';
  }

  /// «$ 240.000 más que la semana anterior»; null si no hay con qué comparar
  ({String text, double diff})? comparedTo(CashWeek previous) {
    if (previous.isEmpty || isEmpty) return null;
    final diff = sold - previous.sold;
    if (diff.abs() < 1) return (text: 'Lo mismo que la semana anterior', diff: 0);
    return (text: '${CurrencyFormatter.format(diff.abs())} ${diff > 0 ? 'más' : 'menos'} que la semana anterior', diff: diff);
  }

  /// El texto para WhatsApp
  String message(String businessName) {
    const money = CurrencyFormatter.format;
    return [
      '*Resumen de caja · $businessName*',
      label,
      '',
      'Vendido: ${money(sold)}',
      for (final e in byMethod) '${e.key}: ${money(e.value)}',
      if (debtPayments >= 0.5) 'Incluye abonos de fiados: ${money(debtPayments)}',
      '',
      if (entries >= 0.5) 'Entradas: ${money(entries)}',
      if (exits >= 0.5) 'Salidas y gastos: ${money(exits)}',
      if (staffPaid >= 0.5) 'Pagado a empleados sin efectivo: ${money(staffPaid)}',
      if (purchases >= 0.5) 'Mercancía de contado: ${money(purchases)}',
      if (missing >= 1) 'Faltó al contar: ${money(missing)}',
      if (extra >= 1) 'Sobró al contar: ${money(extra)}',
      if (missing < 1 && extra < 1) 'La caja cuadró',
    ].join('\n');
  }

  /// La semana de [monday] en la sede a la vista
  static Future<CashWeek> load(String businessId, DateTime monday) async {
    final from = DateTime(monday.year, monday.month, monday.day, CashSession.dayStartsAt);
    final to = shift(from, 1);
    final end = DateTime(to.year, to.month, to.day, CashSession.dayStartsAt);
    final closings = await _closed(businessId, extra: 'AND opened_at >= ? AND opened_at < ?',
        args: [from.toIso8601String(), end.toIso8601String()], order: 'opened_at');
    return CashWeek(monday: DateTime(monday.year, monday.month, monday.day), closings: closings, summaries: [
      for (final s in closings)
        // Un cierre muy viejo sin resumen guardado se saca como lo saca su tiquete
        s.summary['by_method'] is Map ? CashSummary.fromJson(s.summary) : await CashRegisterRepository.instance.summarize(s),
    ]);
  }

  /// El lunes de la última semana con cierres; null si nunca se ha cerrado la caja
  static Future<DateTime?> latest(String businessId) async {
    final last = await _closed(businessId, order: 'opened_at DESC', limit: 1);
    return last.isEmpty ? null : mondayOf(last.first.openedAt);
  }

  static Future<List<CashSession>> _closed(String businessId, {String extra = '', List<Object?> args = const [], required String order, int? limit}) async {
    final db = await AppDatabase.instance.database;
    final branch = BranchRepository.active;
    final rows = await db.query(
      'cash_sessions',
      where: 'business_id = ? AND closed_at IS NOT NULL AND ${branch == null ? 'branch_id IS NULL' : 'branch_id = ?'} $extra',
      whereArgs: [businessId, if (branch != null) branch, ...args],
      orderBy: order,
      limit: limit,
    );
    return rows.map(CashSession.fromMap).toList();
  }
}
