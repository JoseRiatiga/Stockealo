import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../../features/business/data/business_repository.dart';
import '../../features/business/models/business.dart';
import '../../features/customers/data/customer_repository.dart';
import '../../features/customers/data/debt_reminder.dart';
import '../../features/customers/data/debt_reminder_schedule.dart';
import '../../features/dashboard/data/dashboard_repository.dart';
import '../../features/products/data/product_repository.dart';
import '../../features/suppliers/data/supplier_repository.dart';
import '../../features/suppliers/models/supplier.dart';
import '../database/app_database.dart';
import '../utils/currency_formatter.dart';
import 'data_events.dart';
import '../../features/pro/data/pro_service.dart';
import '../../features/cash/data/cash_days.dart';
import '../../features/cash/data/cash_register_repository.dart';
import '../../features/cash/models/cash_session.dart';
import '../../features/reports/data/daily_close.dart';
import '../../features/dashboard/data/first_sale.dart';

/// Avisos en la barra del celular, aunque la app esté cerrada:
/// • stock bajo: cuando un producto llega a su mínimo después de una venta
/// • resumen del día: a la hora elegida, con las ventas del día en este celular
/// • día de visita del proveedor (con el de stock bajo): "Hoy pasa X"
/// • cobro de fiados (Pro): "Hoy toca cobrarle a X", con un botón que abre WhatsApp
///   con el mensaje listo (el dueño lo envía; nada sale solo)
///
/// • pedido nuevo de la tienda en línea (0.13.5), con sonido, y su recordatorio
///
/// Desde la 0.13.5 vienen ENCENDIDOS (decisión del dueño): el permiso se pide al abrir
/// la app la primera vez. Todo se calcula con los datos del celular, sin servidor.
class PhoneAlertsService {
  PhoneAlertsService._();
  static final PhoneAlertsService instance = PhoneAlertsService._();

  static const stockKey = 'alerts_stock';
  static const summaryKey = 'alerts_summary';
  static const summaryHourKey = 'alerts_summary_hour';
  static const ordersKey = 'alerts_store_orders';

  /// Recordatorio para cerrar la caja (0.15.0): encendido por defecto, a las 7:00 p. m.
  static const cashKey = 'alerts_cash_close';
  static const cashHourKey = 'alerts_cash_close_hour';
  static const defaultCashHour = 19;
  static const _cashId = 2;
  static const _cashChannel = AndroidNotificationDetails(
    'cash_close',
    'Cerrar la caja',
    channelDescription: 'Si la caja sigue abierta a la hora de cierre',
  );

  /// Ya se mostró la pantalla «Activa los avisos» al abrir la app
  static const promptKey = 'alerts_prompt_shown';
  static const _notifiedKey = 'alerts_stock_notified';
  static const defaultSummaryHour = 20;

  static const _summaryId = 1;
  static const _stockChannel = AndroidNotificationDetails(
    'stock_alerts',
    'Stock bajo',
    channelDescription: 'Cuando un producto llega a su mínimo',
    importance: Importance.high,
    priority: Priority.high,
  );
  static const _summaryChannel = AndroidNotificationDetails(
    'daily_summary',
    'Resumen del día',
    channelDescription: 'Cómo te fue en el día, a la hora que elijas',
  );

  static const _ordersChannel = AndroidNotificationDetails(
    'store_orders',
    'Pedidos de la tienda',
    channelDescription: 'Cuando llega un pedido de tu tienda en línea',
    importance: Importance.max,
    priority: Priority.high,
    playSound: true,
    enableVibration: true,
  );
  static const _openWhatsAppAction = 'open_whatsapp';
  static const _debtChannel = AndroidNotificationDetails(
    'debt_reminders',
    'Cobro de fiados',
    channelDescription: 'Recordatorios programados para cobrarle a tus clientes',
    importance: Importance.high,
    priority: Priority.high,
    actions: [AndroidNotificationAction(_openWhatsAppAction, 'Abrir WhatsApp', showsUserInterface: true)],
  );

  /// Avisos que se dejan programados por cliente; se completan al abrir la app
  static const debtOccurrences = 4;

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  /// Solo Android por ahora (la app no se publica en iOS y en la web no hay avisos del sistema)
  bool get isSupported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  Future<void> init() async {
    if (!isSupported || _ready) return;
    try {
      tz_data.initializeTimeZones();
      await _plugin.initialize(
        const InitializationSettings(android: AndroidInitializationSettings('@drawable/ic_notification')),
        onDidReceiveNotificationResponse: _onNotificationResponse,
      );
      _ready = true;
      DataEvents.instance.salesVersion.addListener(_onSalesChanged);
      // Primera venta (0.17.0): quien crea sus productos y se va también recibe el aviso
      DataEvents.instance.productsVersion.addListener(refreshFirstSaleReminder);
      // La app se abrió tocando un aviso de cobro
      final launch = await _plugin.getNotificationAppLaunchDetails();
      final response = launch?.notificationResponse;
      if (launch?.didNotificationLaunchApp == true && response != null) _onNotificationResponse(response);
    } catch (e) {
      debugPrint('Avisos: no se pudieron preparar: $e');
    }
  }

  void _onSalesChanged() {
    checkLowStock();
    refreshDailySummary();
    refreshCashReminder();
    refreshDebtReminders();
    refreshFirstSaleReminder();
  }

  // ---------------------------------------------------------------------------
  // Preferencias (por cuenta)

  /// Encendido salvo que la persona lo haya apagado (0.13.5: todo viene encendido)
  Future<bool> _flag(String key) async => await AppDatabase.instance.getSetting(key) != '0';

  Future<bool> stockAlertsEnabled() => _flag(stockKey);
  Future<bool> summaryEnabled() => _flag(summaryKey);
  Future<bool> ordersEnabled() => _flag(ordersKey);

  Future<void> setOrders(bool value) async {
    if (value) await ensurePermission();
    await AppDatabase.instance.setSetting(ordersKey, value ? '1' : '0');
  }

  /// Hay permiso del sistema para mostrar avisos
  Future<bool> hasPermission() async {
    await init();
    return _ready && await _android?.areNotificationsEnabled() == true;
  }

  /// Ya se le preguntó a esta persona (al abrir la app la primera vez)
  Future<bool> promptShown() async => await AppDatabase.instance.getSetting(promptKey) == '1';
  Future<void> setPromptShown() => AppDatabase.instance.setSetting(promptKey, '1');

  /// Con los avisos encendidos por defecto, lo que ya estaba bajo de stock no se avisa
  /// de golpe la primera vez: solo lo que baje de aquí en adelante
  Future<void> seedDefaults() async {
    if (await AppDatabase.instance.getSetting(_notifiedKey) == null) {
      await _saveNotified(await _lowStockIds());
    }
  }

  // ---------------------------------------------------------------------------
  // Pedidos de la tienda (0.13.5)

  /// «Nuevo pedido T-0003 de Ana · $45.000»
  Future<void> showStoreOrder({required String id, required String code, String? name, required String total}) async {
    if (!_ready || !await ordersEnabled()) return;
    try {
      await _plugin.show(
        id.hashCode & 0x7fffffff,
        'Nuevo pedido $code${name == null || name.isEmpty ? '' : ' de $name'}',
        '$total · Ábrelo en Pedidos de la tienda',
        const NotificationDetails(android: _ordersChannel),
      );
    } catch (e) {
      debugPrint('Aviso de pedido: $e');
    }
  }

  /// «Nueva reserva de Ana · sáb 15, 3:00 p. m.» (0.14.0)
  Future<void> showBooking(
      {required String id, required String name, required String when, String? services, bool confirmed = false}) async {
    if (!_ready || !await ordersEnabled()) return;
    try {
      await _plugin.show(
        (id.hashCode ^ 0x2b2b) & 0x7fffffff,
        'Nueva reserva de $name',
        '$when${services == null || services.isEmpty ? '' : ' · $services'}. '
            '${confirmed ? 'Ya quedó confirmada.' : 'Confírmala en Servicios › Agenda.'}',
        const NotificationDetails(android: _ordersChannel),
      );
    } catch (e) {
      debugPrint('Aviso de reserva: $e');
    }
  }

  /// «Ana sigue esperando tu respuesta (T-0003)»
  Future<void> showOrderReminder({required String id, required String code, String? name}) async {
    if (!_ready || !await ordersEnabled()) return;
    try {
      await _plugin.show(
        (id.hashCode ^ 0x5a5a) & 0x7fffffff,
        '${name == null || name.isEmpty ? 'Un cliente' : name} sigue esperando tu respuesta',
        'Pedido $code de tu tienda en línea, sin abrir hace más de 2 horas.',
        const NotificationDetails(android: _ordersChannel),
      );
    } catch (e) {
      debugPrint('Recordatorio de pedido: $e');
    }
  }

  Future<int> summaryHour() async =>
      int.tryParse(await AppDatabase.instance.getSetting(summaryHourKey) ?? '') ?? defaultSummaryHour;

  /// Pide el permiso del sistema si hace falta. Devuelve false si el usuario lo negó.
  Future<bool> ensurePermission() async {
    await init();
    if (!_ready) return false;
    if (await _android?.areNotificationsEnabled() == true) return true;
    return await _android?.requestNotificationsPermission() ?? false;
  }

  Future<bool> setStockAlerts(bool value) async {
    if (value && !await ensurePermission()) return false;
    await AppDatabase.instance.setSetting(stockKey, value ? '1' : '0');
    if (value) {
      // Lo que ya está bajo no se avisa de golpe: solo lo que baje de aquí en adelante
      await _saveNotified(await _lowStockIds());
    }
    await refreshVisitReminders();
    return true;
  }

  // ---------------------------------------------------------------------------
  // Primera venta (0.17.0, bloque A): a los 2 días de creado el negocio, si hay
  // productos y ninguna venta, un solo aviso «¿Te ayudamos con tu primera venta?»

  static const firstSaleKey = 'alerts_first_sale';
  static const _firstSaleId = 3;
  static const firstSaleHour = 10;
  static const _firstSaleChannel = AndroidNotificationDetails(
    'first_sale',
    'Primera venta',
    channelDescription: 'Una sola vez, si a los 2 días aún no has hecho tu primera venta',
  );

  static String _firstSaleAtKey(String businessId) => 'alerts_first_sale_at_$businessId';

  Future<bool> firstSaleReminderEnabled() => _flag(firstSaleKey);

  Future<bool> setFirstSaleReminder(bool value) async {
    if (value && !await ensurePermission()) return false;
    await AppDatabase.instance.setSetting(firstSaleKey, value ? '1' : '0');
    await refreshFirstSaleReminder();
    return true;
  }

  /// Cuándo avisar: a los 2 días de creado, a las 10 a. m.; si eso ya pasó, el
  /// siguiente día a esa hora. Null = ya se avisó (la hora guardada ya pasó).
  @visibleForTesting
  static DateTime? firstSaleWhen({required DateTime createdAt, required DateTime now, DateTime? scheduled}) {
    if (scheduled != null) return scheduled.isAfter(now) ? scheduled : null;
    final day = createdAt.add(const Duration(days: 2));
    var when = DateTime(day.year, day.month, day.day, firstSaleHour);
    if (!when.isAfter(now)) {
      when = DateTime(now.year, now.month, now.day, firstSaleHour);
      if (!when.isAfter(now)) when = when.add(const Duration(days: 1));
    }
    return when;
  }

  /// Se llama al abrir la app y después de cada venta (con la primera, se cancela)
  Future<void> refreshFirstSaleReminder({DateTime? now}) async {
    if (!_ready) return;
    try {
      await _plugin.cancel(_firstSaleId);
      final business = _business;
      if (business == null || !await firstSaleReminderEnabled()) return;
      final at = now ?? DateTime.now();
      // Solo para negocios nuevos
      if (at.difference(business.createdAt).inDays > 30) return;
      if (!await FirstSale.pending(business.id)) return;
      final key = _firstSaleAtKey(business.id);
      final saved = DateTime.tryParse(await AppDatabase.instance.getSetting(key) ?? '');
      final when = firstSaleWhen(createdAt: business.createdAt, now: at, scheduled: saved);
      if (when == null) return;
      await AppDatabase.instance.setSetting(key, when.toIso8601String());
      await _plugin.zonedSchedule(
        _firstSaleId,
        '¿Te ayudamos con tu primera venta?',
        'En Inicio tienes «Haz tu primera venta» y una venta de práctica que no guarda nada.',
        tz.TZDateTime.from(when.toUtc(), tz.UTC),
        const NotificationDetails(android: _firstSaleChannel),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    } catch (e) {
      debugPrint('Aviso de la primera venta: $e');
    }
  }

  Future<bool> cashReminderEnabled() => _flag(cashKey);
  Future<int> cashHour() async =>
      int.tryParse(await AppDatabase.instance.getSetting(cashHourKey) ?? '') ?? defaultCashHour;

  Future<bool> setCashReminder(bool value) async {
    if (value && !await ensurePermission()) return false;
    await AppDatabase.instance.setSetting(cashKey, value ? '1' : '0');
    await refreshCashReminder();
    return true;
  }

  Future<void> setCashHour(int hour) async {
    await AppDatabase.instance.setSetting(cashHourKey, '$hour');
    await refreshCashReminder();
  }

  /// Programa el aviso «Cierra la caja» si la caja del negocio activo está abierta: hoy a
  /// la hora de cierre o, si ya pasó, mañana. Se llama al abrir la app, al abrir o cerrar
  /// la caja y al cambiar el ajuste.
  /// Cuándo recordar cerrar la caja: a la hora elegida, hoy o mañana. Con caja semanal
  /// (0.18.16) no antes del séptimo día desde que se abrió; después, cada día
  static DateTime cashReminderAt(CashSession open, DateTime now, int hour, {int closeDays = 1}) {
    var when = DateTime(now.year, now.month, now.day, hour);
    if (closeDays > 1) {
      final day = CashSession.dayOf(open.openedAt);
      final due = DateTime(day.year, day.month, day.day + closeDays, hour);
      if (due.isAfter(when)) when = due;
    }
    if (!when.isAfter(now)) when = when.add(const Duration(days: 1));
    return when;
  }

  Future<void> refreshCashReminder({DateTime? now}) async {
    if (!_ready) return;
    try {
      await _plugin.cancel(_cashId);
      if (!await cashReminderEnabled()) return;
      final business = _business;
      if (business == null || !business.cashRegisterEnabled) return;
      final open = await CashRegisterRepository.instance.getOpenSession(business.id, anyBranch: true);
      if (open == null) return;
      final at = now ?? DateTime.now();
      final closeDays = await CashDays.of(business.id, session: open);
      final when = cashReminderAt(open, at, await cashHour(), closeDays: closeDays);
      await _plugin.zonedSchedule(
        _cashId,
        'Cierra la caja · ${business.name}',
        closeDays == 7
            ? 'La caja sigue abierta. Ciérrala para cuadrar la semana.'
            : 'La caja sigue abierta. Ciérrala para cuadrar el día.',
        tz.TZDateTime.from(when.toUtc(), tz.UTC),
        const NotificationDetails(android: _cashChannel),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    } catch (e) {
      debugPrint('Recordatorio de cerrar la caja: $e');
    }
  }

  Future<bool> setSummary(bool value) async {
    if (value && !await ensurePermission()) return false;
    await AppDatabase.instance.setSetting(summaryKey, value ? '1' : '0');
    await refreshDailySummary();
    return true;
  }

  Future<void> setSummaryHour(int hour) async {
    await AppDatabase.instance.setSetting(summaryHourKey, '$hour');
    await refreshDailySummary();
  }

  // ---------------------------------------------------------------------------
  // Stock bajo

  Business? get _business => BusinessRepository.instance.currentActiveBusiness;

  Future<Map<String, String>> _lowStockIds() async {
    final business = _business;
    if (business == null) return {};
    final products = await ProductRepository.instance.getAllProducts(business.id);
    return {for (final p in products.where((p) => p.needsRestock)) p.id: p.name};
  }

  Future<Set<String>> _loadNotified() async {
    final raw = await AppDatabase.instance.getSetting(_notifiedKey);
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as List).cast<String>().toSet();
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveNotified(Map<String, String> low) =>
      AppDatabase.instance.setSetting(_notifiedKey, jsonEncode(low.keys.toList()));

  /// Avisa de los productos que acaban de llegar a su mínimo. Un producto se vuelve
  /// a avisar solo después de reponerse por encima del mínimo.
  Future<void> checkLowStock() async {
    if (!_ready) return;
    try {
      if (!await stockAlertsEnabled()) return;
      final business = _business;
      if (business == null) return;
      final products = await ProductRepository.instance.getAllProducts(business.id);
      final low = {for (final p in products.where((p) => p.needsRestock)) p.id: p};
      final notified = await _loadNotified();
      final fresh = low.keys.where((id) => !notified.contains(id)).toList();

      if (fresh.length == 1) {
        final p = low[fresh.first]!;
        await _plugin.show(
          p.id.hashCode & 0x7fffffff,
          p.stock <= 0 ? '${p.name} se agotó' : 'Quedan pocas unidades de ${p.name}',
          p.stock <= 0
              ? 'Repónlo para no perder ventas en ${business.name}.'
              : 'Quedan ${p.hasPack ? p.stockText : p.stock} y tu mínimo es ${p.minText}.',
          const NotificationDetails(android: _stockChannel),
        );
      } else if (fresh.length > 1) {
        final names = fresh.take(3).map((id) => low[id]!.name).join(', ');
        await _plugin.show(
          business.id.hashCode & 0x7fffffff,
          '${fresh.length} productos por reponer',
          fresh.length > 3 ? '$names y ${fresh.length - 3} más.' : '$names.',
          const NotificationDetails(android: _stockChannel),
        );
      }
      await _saveNotified({for (final e in low.entries) e.key: e.value.name});
    } catch (e) {
      debugPrint('Avisos de stock: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Resumen del día

  /// Texto del resumen con lo registrado hoy en este celular
  @visibleForTesting
  static String summaryText({
    required int salesCount,
    required double total,
    required double profit,
    required int toRestock,
    required String currency,
  }) {
    String money(num v) => CurrencyFormatter.formatIn(v, currency);
    final sales = salesCount == 0
        ? 'Hoy no registraste ventas.'
        : 'Hoy: $salesCount ${salesCount == 1 ? 'venta' : 'ventas'} por ${money(total)}, ganancia ${money(profit)}.';
    final restock = switch (toRestock) {
      0 => '',
      1 => ' 1 producto por reponer.',
      _ => ' $toRestock productos por reponer.',
    };
    return '$sales$restock';
  }

  /// Programa (o quita) el aviso del resumen. Se vuelve a calcular con cada venta y al
  /// abrir la app, así el aviso de la noche lleva las cifras del día.
  Future<void> refreshDailySummary({DateTime? now}) async {
    if (!_ready) return;
    try {
      await _plugin.cancel(_summaryId);
      if (!await summaryEnabled()) return;
      final business = _business;
      if (business == null) return;

      final at = now ?? DateTime.now();
      final hour = await summaryHour();
      var when = DateTime(at.year, at.month, at.day, hour);
      String title;
      String body;
      if (when.isAfter(at)) {
        final s = await DashboardRepository.instance.getDashboardSummary(business.id, period: 'today');
        title = 'Resumen de hoy · ${business.name}';
        body = summaryText(
          salesCount: (s['periodCount'] as num?)?.toInt() ?? 0,
          total: (s['periodTotal'] as num?)?.toDouble() ?? 0,
          profit: (s['periodProfit'] as num?)?.toDouble() ?? 0,
          toRestock: ((s['outOfStock'] as num?)?.toInt() ?? 0) + ((s['lowStock'] as num?)?.toInt() ?? 0),
          currency: business.currency,
        );
      } else {
        // Ya pasó la hora de hoy: queda uno para mañana, que se completa al usar la app
        when = when.add(const Duration(days: 1));
        title = 'Resumen del día · ${business.name}';
        body = 'Toca para ver cómo te fue hoy.';
      }

      final pro = await ProService.lastKnown(business.id);
      await _plugin.zonedSchedule(
        _summaryId,
        title,
        pro?.active == true ? '$body Toca para enviar el cierre por WhatsApp.' : body,
        tz.TZDateTime.from(when.toUtc(), tz.UTC),
        const NotificationDetails(android: _summaryChannel),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        // Con Pro, tocar el aviso abre WhatsApp con el cierre del día (0.15.0)
        payload: pro?.active == true ? jsonEncode({'type': 'daily_close', 'businessId': business.id}) : null,
      );
    } catch (e) {
      debugPrint('Resumen del día: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Día de visita del proveedor (va con el aviso de stock bajo)

  static const _visitIdsKey = 'alerts_visit_ids';
  static const visitHour = 7;
  static const _visitChannel = AndroidNotificationDetails(
    'supplier_visits',
    'Visita del proveedor',
    channelDescription: 'El día que pasa tu proveedor, para preparar el pedido',
  );

  /// Próxima vez que pasa el proveedor ([weekday] 1 = lunes), a las [hour]
  @visibleForTesting
  static DateTime nextVisit(DateTime now, int weekday, {int hour = visitHour}) {
    var days = (weekday - now.weekday) % 7;
    var when = DateTime(now.year, now.month, now.day + days, hour);
    if (!when.isAfter(now)) when = DateTime(now.year, now.month, now.day + (days == 0 ? 7 : days + 7), hour);
    return when;
  }

  /// Programa un aviso por proveedor con día de visita. Se llama al abrir la app
  /// y al guardar un proveedor; los anteriores se cancelan primero.
  Future<void> refreshVisitReminders({DateTime? now}) async {
    if (!_ready) return;
    try {
      final previous = (await AppDatabase.instance.getSetting(_visitIdsKey) ?? '')
          .split(',')
          .map(int.tryParse)
          .whereType<int>();
      for (final id in previous) {
        await _plugin.cancel(id);
      }
      await AppDatabase.instance.setSetting(_visitIdsKey, null);
      final business = _business;
      // Con los avisos de stock del negocio apagados tampoco hay pedido que preparar (0.18.37)
      if (business == null || !business.stockAlerts || !await stockAlertsEnabled()) return;

      final at = now ?? DateTime.now();
      final ids = <int>[];
      for (final s in await SupplierRepository.instance.getSuppliers(business.id)) {
        final day = Supplier.weekDays.indexOf(s.visitDay ?? '');
        if (day < 0) continue;
        final id = 0x20000000 + (s.id.hashCode & 0x00ffffff);
        final when = nextVisit(at, day + 1);
        await _plugin.zonedSchedule(
          id,
          'Hoy pasa ${s.name}',
          'Revisa qué pedirle en Stock.',
          tz.TZDateTime.from(when.toUtc(), tz.UTC),
          const NotificationDetails(android: _visitChannel),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        );
        ids.add(id);
      }
      if (ids.isNotEmpty) await AppDatabase.instance.setSetting(_visitIdsKey, ids.join(','));
    } catch (e) {
      debugPrint('Visitas de proveedores: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Cobro de fiados (Stockealo Pro)

  /// Ids de los avisos de un cliente: uno por cada próxima fecha
  @visibleForTesting
  static List<int> debtNotificationIds(String customerId) {
    final base = 0x10000000 + ((customerId.hashCode & 0x00ffffff) << 2);
    return [for (var i = 0; i < debtOccurrences; i++) base + i];
  }

  Future<void> _cancelDebt(String customerId) async {
    for (final id in debtNotificationIds(customerId)) {
      await _plugin.cancel(id);
    }
  }

  /// Guarda el recordatorio de un cliente y lo programa. false si no hay permiso.
  Future<bool> setDebtReminder(DebtReminderSchedule schedule) async {
    if (!await ensurePermission()) return false;
    await DebtReminderStore.instance.save(schedule);
    await _scheduleDebt(schedule);
    return true;
  }

  Future<void> removeDebtReminder(String customerId) async {
    await DebtReminderStore.instance.remove(customerId);
    if (_ready) await _cancelDebt(customerId);
  }

  /// Vuelve a programar todos los recordatorios con la deuda de hoy. Se llama al
  /// abrir la app, con cada venta y con cada abono.
  Future<void> refreshDebtReminders() async {
    if (!_ready) return;
    try {
      final all = await DebtReminderStore.instance.load();
      for (final schedule in all.values) {
        await _scheduleDebt(schedule);
      }
    } catch (e) {
      debugPrint('Recordatorios de cobro: $e');
    }
  }

  Future<void> _scheduleDebt(DebtReminderSchedule schedule) async {
    if (!_ready) return;
    await _cancelDebt(schedule.customerId);
    final customer = await CustomerRepository.instance.getCustomerById(schedule.customerId);
    if (customer == null) {
      // El cliente ya no existe
      await DebtReminderStore.instance.remove(schedule.customerId);
      return;
    }
    // Sin deuda no hay nada que cobrar; el recordatorio queda guardado por si vuelve a fiar
    if (!customer.hasDebt) return;
    // Sin Pro el recordatorio queda en pausa (guardado); vuelve solo al renovar (0.15.0)
    final pro = await ProService.lastKnown(schedule.businessId);
    if (pro != null && !pro.active) return;

    final db = await AppDatabase.instance.database;
    final rows = await db.query('businesses', columns: ['currency'], where: 'id = ?', whereArgs: [schedule.businessId]);
    final currency = rows.isEmpty ? 'COP' : (rows.first['currency'] as String? ?? 'COP');
    final payload = jsonEncode({'type': 'debt', 'customerId': customer.id, 'businessId': schedule.businessId});
    final ids = debtNotificationIds(customer.id);
    final dates = schedule.nextOccurrences(DateTime.now(), count: debtOccurrences);
    for (var i = 0; i < dates.length; i++) {
      await _plugin.zonedSchedule(
        ids[i],
        DebtReminderSchedule.notificationTitle(customer.name),
        DebtReminderSchedule.notificationBody(customer.debtBalance, currency),
        tz.TZDateTime.from(dates[i].toUtc(), tz.UTC),
        const NotificationDetails(android: _debtChannel),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: payload,
      );
    }
  }

  /// Al tocar el aviso (o su botón) se abre WhatsApp con el recordatorio escrito
  Future<void> _onNotificationResponse(NotificationResponse response) async {
    try {
      final raw = response.payload;
      if (raw == null || raw.isEmpty) return;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['type'] == 'daily_close') {
        final db = await AppDatabase.instance.database;
        final rows = await db.query('businesses', where: 'id = ?', whereArgs: [data['businessId']], limit: 1);
        if (rows.isNotEmpty) await DailyClose.send(Business.fromMap(rows.first));
        return;
      }
      if (data['type'] != 'debt') return;
      final customer = await CustomerRepository.instance.getCustomerById(data['customerId'] as String);
      if (customer == null || !customer.hasDebt) return;
      final db = await AppDatabase.instance.database;
      final rows = await db.query('businesses', columns: ['name'], where: 'id = ?', whereArgs: [customer.businessId]);
      await DebtReminder.send(
        customerName: customer.name,
        debtAmount: customer.debtBalance,
        businessName: rows.isEmpty ? (_business?.name ?? 'Mi negocio') : rows.first['name'] as String,
        phone: customer.phone,
      );
    } catch (e) {
      debugPrint('Aviso de cobro: $e');
    }
  }
}
