import '../../../core/database/app_database.dart';
import '../../../core/permissions/permissions.dart';
import '../../../core/utils/business_clock.dart';
import '../../pro/data/pro_service.dart';
import '../models/cash_session.dart';
import 'cash_register_repository.dart';

/// Cada cuántos días se cierra la caja (0.18.28). Es LA función que lo decide: la usan
/// Vender, Caja, Inicio y el recordatorio, para que no digan cosas distintas.
abstract final class CashDays {
  /// 7 si el negocio eligió la caja semanal y tiene Pro (o Pro Servicios); si no, 1.
  ///
  /// Con [session], una caja abierta antes de que se venciera el Pro termina su semana.
  /// Sin internet vale el último Pro que se supo; si nunca se supo, se respeta lo elegido.
  static Future<int> of(String businessId, {CashSession? session, DateTime? now}) async {
    if (!await choseWeekly(businessId)) return 1;
    final pro = await ProService.lastKnown(businessId);
    if (pro == null) return 7;
    final at = now ?? DateTime.now();
    if (pro.active && (pro.endsAt == null || pro.endsAt!.isAfter(at))) return 7;
    return _finishesWeek(session, pro.endsAt ?? pro.endedAt) ? 7 : 1;
  }

  /// El ajuste guardado, tenga o no Pro: al renovar, la semanal vuelve sola
  static Future<bool> choseWeekly(String businessId) async {
    final db = await AppDatabase.instance.database;
    final rows = await db.query('businesses', columns: ['cash_close_days'], where: 'id = ?', whereArgs: [businessId], limit: 1);
    return rows.isNotEmpty && (rows.first['cash_close_days'] as num?)?.toInt() == 7;
  }

  /// Cuándo se venció el Pro, si esta caja semanal sigue abierta solo para terminar su
  /// semana; null si no es el caso
  static Future<DateTime?> finishingSince(String businessId, CashSession session, {DateTime? now}) async {
    if (!await choseWeekly(businessId)) return null;
    final pro = await ProService.lastKnown(businessId);
    if (pro == null) return null;
    final at = now ?? DateTime.now();
    if (pro.active && (pro.endsAt == null || pro.endsAt!.isAfter(at))) return null;
    final ended = pro.endsAt ?? pro.endedAt;
    return _finishesWeek(session, ended) ? ended : null;
  }

  static bool _finishesWeek(CashSession? session, DateTime? ended) =>
      session != null && ended != null && session.openedAt.isBefore(ended);
}

/// Qué falta para poder cobrar (0.18.28)
enum CashGateState {
  /// El negocio no usa caja, o la de hoy está abierta
  ok,

  /// No hay caja abierta
  closed,

  /// Quedó abierta de antes: hay que contarla y cerrarla primero
  overdue,
}

CashGateState cashGateFor({required bool usesCash, required CashSession? open, required int closeDays, required DateTime now}) {
  if (!usesCash) return CashGateState.ok;
  if (open == null) return CashGateState.closed;
  return open.isStale(now, closeDays) ? CashGateState.overdue : CashGateState.ok;
}

/// Con qué permiso se cierra una caja y si se cuenta a ciegas. Una caja vencida la cierra
/// quien maneje su propia caja aunque la abriera otra persona, para que nadie se quede sin
/// vender; en ese caso no ve cuánto debía haber (0.18.28)
({Perm perm, bool blind}) cashCloseRule(CashSession session, String userName, {required bool overdue, required bool seesExpected, required bool closesOthers}) {
  final mine = session.openedBy.trim().toLowerCase() == userName.trim().toLowerCase();
  if (mine || closesOthers) return (perm: mine ? Perm.cashOwn : Perm.cashOthers, blind: !seesExpected);
  return overdue ? (perm: Perm.cashOwn, blind: true) : (perm: Perm.cashOthers, blind: !seesExpected);
}

/// La caja abierta de la sede y si ya tocaba cerrarla
Future<({CashSession? open, CashGateState state, int closeDays})> cashGateNow(String businessId, {required bool usesCash, DateTime? now}) async {
  if (!usesCash) return (open: null, state: CashGateState.ok, closeDays: 1);
  final open = await CashRegisterRepository.instance.getOpenSession(businessId);
  final days = await CashDays.of(businessId, session: open);
  return (open: open, state: cashGateFor(usesCash: true, open: open, closeDays: days, now: now ?? appNow()), closeDays: days);
}
