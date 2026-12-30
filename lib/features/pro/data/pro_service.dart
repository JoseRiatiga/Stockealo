import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import '../../../core/services/error_reporter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';
import '../../../core/database/app_database.dart';
import 'dart:convert';
import '../../../core/utils/coupons.dart';
import '../../../core/utils/business_clock.dart';

/// Estado Pro de un negocio
class ProStatus {
  final bool active;

  /// 'business' (Pro) o 'services' (Pro Servicios). 'global' ya no se vende (0.15.0)
  final String? kind;

  /// null con Pro activo = permanente
  final DateTime? endsAt;

  /// Tiene Pro Servicios: se ve la pestaña Servicios (incluye todo lo de Pro)
  final bool services;

  /// Hasta cuándo va Pro Servicios (null = permanente o sin Pro Servicios). Con Pro y
  /// Pro Servicios a la vez, [endsAt] es la fecha más lejana de los dos (24 nov).
  final DateTime? servicesEndsAt;

  /// Lo dijo la nube, ahora o antes (0.18.36). false = todavía no se ha podido preguntar
  final bool known;

  const ProStatus({required this.active, this.kind, this.endsAt, this.services = false, this.servicesEndsAt, this.known = true});

  static const none = ProStatus(active: false, known: false);

  /// Se sabe que no tiene Pro Servicios: el módulo Servicios queda solo para ver y cobrar
  bool get servicesLocked => known && !services;

  bool get lifetime => active && endsAt == null;

  String get kindLabel => proKindLabel(kind);

  /// Cuándo vence el plan que se ve ([kindLabel]): con Pro Servicios, el suyo; null = permanente
  DateTime? get planEndsAt => services ? servicesEndsAt : endsAt;

  /// Con Pro Servicios y además Pro que sigue después (pagado aparte), hasta cuándo va
  /// ese Pro. null = no queda Pro después de Pro Servicios.
  DateTime? get proAfterServices {
    final s = servicesEndsAt;
    final e = endsAt;
    if (!active || !services || s == null || e == null) return null;
    return e.isAfter(s) ? e : null;
  }
}

/// «Pro Servicios hasta el 11 de diciembre · después Pro hasta el 10 de enero de 2027»
/// (24 nov): el plan que se ve con su propia fecha, y el Pro que sigue después si lo hay.
/// La fecha en palabras (0.18.18): «11/12/2026» se confundía. El año solo si no es este,
/// para que quepa en Ajustes sin cortarse
String proUntilText(ProStatus s, {DateTime? now}) {
  final year = (now ?? appNow()).year;
  String d(DateTime t) => DateFormat(t.year == year ? "d 'de' MMMM" : "d 'de' MMMM 'de' y", 'es_CO').format(t);
  final ends = s.planEndsAt;
  final head = ends == null ? '${s.kindLabel} permanente' : '${s.kindLabel} hasta el ${d(ends)}';
  final after = s.proAfterServices;
  if (after != null) return '$head · después Pro hasta el ${d(after)}';
  if (s.services && ends != null && s.endsAt == null) return '$head · después Pro permanente';
  return head;
}

/// Nombre de cada plan para mostrar
String proKindLabel(String? kind) => switch (kind) {
      'global' => 'Pro Global',
      'services' => 'Pro Servicios',
      _ => 'Pro',
    };

/// «Mensual», «Anual»… de un periodo de plan
String proPeriodLabel(String? period) => switch (period) {
      'week' => 'Semanal',
      'month' => 'Mensual',
      'quarter' => '3 meses',
      'year' => 'Anual',
      _ => 'Permanente',
    };

/// «Pro · Mensual»: el plan y su periodo
/// ('other': un plan dado por otra duración, se nombra solo)
String proPlanName(String? kind, String? period) =>
    period == 'other' ? proKindLabel(kind) : '${proKindLabel(kind)} · ${proPeriodLabel(period)}';

/// El nombre legible de un id de plan («business_month_cop» → «Pro · Mensual»)
String proPlanIdLabel(String? planId) {
  // Pago de solo cupos de sede (0.18.3)
  if (planId == branchSlotsPlanId) return 'Sedes extra';
  final parts = (planId ?? '').split('_');
  if (parts.length < 2) return planId ?? 'Pro';
  return proPlanName(parts[0], parts[1]);
}

/// plan_id de un pago que compra solo cupos de sede, sin plan (0.18.3)
const branchSlotsPlanId = 'branch_slots';

/// Precio de Pro Servicios con el descuento por lo que le queda de Pro pagado,
/// calculado en la nube (pro_upgrade_quote, 0.18.3). Con descuento, ese Pro termina el
/// día que se aprueba el pago.
class UpgradeQuote {
  /// null = se puede pagar; si no, el motivo ('upgrade_choose_year'…)
  final String? error;
  final double price;
  final double credit;
  final double amount;

  const UpgradeQuote({this.error, this.price = 0, this.credit = 0, this.amount = 0});

  bool get ok => error == null;

  factory UpgradeQuote.fromMap(Map<String, dynamic> m) {
    num n(String k) => (m[k] as num?) ?? 0;
    return UpgradeQuote(
      error: m['ok'] == true ? null : (m['error'] as String? ?? 'server_error'),
      price: n('price').toDouble(),
      credit: n('credit').toDouble(),
      amount: n('amount').toDouble(),
    );
  }
}

/// Precio de una sede extra para un plan (0.18.7: se muestra en la comparación de
/// planes). Sale de la misma tabla que usa la portada; desde [bulkFrom] sedes, cada
/// una cuesta el precio por cantidad.
class SlotPrice {
  final double month;
  final double year;
  final double bulkMonth;
  final double bulkYear;
  final int bulkFrom;

  const SlotPrice({required this.month, required this.year, required this.bulkMonth, required this.bulkYear, required this.bulkFrom});

  factory SlotPrice.fromMap(Map<String, dynamic> m) {
    double n(String k) => ((m[k] as num?) ?? 0).toDouble();
    return SlotPrice(
      month: n('month'),
      year: n('year'),
      bulkMonth: n('bulk_month'),
      bulkYear: n('bulk_year'),
      bulkFrom: (m['bulk_from'] as num?)?.toInt() ?? 0,
    );
  }

  double price({required bool yearly}) => yearly ? year : month;
  double bulk({required bool yearly}) => yearly ? bulkYear : bulkMonth;
}

/// Lo que cuestan unos cupos de sede, calculado en la nube (branch_slot_quote, 0.18.3).
/// La app solo lo muestra: pro-checkout cobra con la misma cuenta.
class BranchSlotQuote {
  /// null = se puede comprar; si no, el motivo ('renew_with_plan', 'no_plan'…)
  final String? error;
  final int slots;

  /// Cupos vigentes hoy
  final int held;

  /// Total de los cupos en pesos (sin el plan)
  final double amount;

  /// Precio de un cupo por el periodo completo
  final double unit;

  /// Solo cupos: días que faltan del plan. Con plan: días hasta el periodo nuevo en los
  /// que se dan [gap] cupos desde hoy.
  final int days;
  final int gap;
  final double gapAmount;
  final DateTime? endsAt;

  const BranchSlotQuote({
    this.error,
    this.slots = 0,
    this.held = 0,
    this.amount = 0,
    this.unit = 0,
    this.days = 0,
    this.gap = 0,
    this.gapAmount = 0,
    this.endsAt,
  });

  bool get ok => error == null;

  factory BranchSlotQuote.fromMap(Map<String, dynamic> m) {
    num n(String k) => (m[k] as num?) ?? 0;
    return BranchSlotQuote(
      error: m['ok'] == true ? null : (m['error'] as String? ?? 'slots_not_allowed'),
      slots: n('slots').toInt(),
      held: n('held').toInt(),
      amount: n('amount').toDouble(),
      unit: n('unit').toDouble(),
      days: ((m['days'] ?? m['gap_days']) as num? ?? 0).toInt(),
      gap: n('gap').toInt(),
      gapAmount: n('gap_amount').toDouble(),
      endsAt: DateTime.tryParse('${m['ends_at'] ?? ''}')?.toLocal(),
    );
  }
}

/// Un plan con su precio en una moneda
class ProPlan {
  final String id;
  final String kind;
  final String period;
  final String currency;
  final double price;
  final double? regularPrice;
  final String? label;

  const ProPlan({
    required this.id,
    required this.kind,
    required this.period,
    required this.currency,
    required this.price,
    this.regularPrice,
    this.label,
  });

  factory ProPlan.fromRow(Map<String, dynamic> r) => ProPlan(
        id: r['id'] as String,
        kind: r['kind'] as String,
        period: r['period'] as String,
        currency: r['currency'] as String,
        price: (r['price'] as num).toDouble(),
        regularPrice: (r['regular_price'] as num?)?.toDouble(),
        label: r['label'] as String?,
      );

  String get kindLabel => proKindLabel(kind);

  String get periodLabel => switch (period) {
        'week' => 'Semanal',
        'month' => 'Mensual',
        'year' => 'Anual',
        _ => 'Permanente',
      };

  String get perLabel => switch (period) {
        'week' => '/ semana',
        'month' => '/ mes',
        'year' => '/ año',
        _ => 'un solo pago',
      };
}

/// Un pago en línea con Wompi recién iniciado
class ProCheckout {
  final String reference;
  final String url;

  const ProCheckout(this.reference, this.url);
}

/// No se pudo iniciar el pago en línea; [message] se muestra tal cual
class ProCheckoutException implements Exception {
  final String message;

  const ProCheckoutException(this.message);

  @override
  String toString() => message;
}

/// Estado de un pago en línea: PENDING, APPROVED, DECLINED, VOIDED o ERROR
enum ProPaymentState { pending, approved, declined, error }

/// Resultado de canjear un código
class RedeemResult {
  final bool ok;
  final String message;

  const RedeemResult(this.ok, this.message);
}

/// Stockealo Pro: estado del negocio, planes y canje de códigos.
/// La verdad está en el servidor (subscriptions); aquí solo se consulta.
class ProService {
  ProService._();
  static final ProService instance = ProService._();

  /// Estado del negocio activo, para que las pantallas se actualicen al canjear
  final status = ValueNotifier<ProStatus>(ProStatus.none);
  String? _statusBusinessId;

  SupabaseClient? get _client {
    final client = SupabaseService.instance.client;
    return client?.auth.currentSession == null ? null : client;
  }

  /// El estado Pro de cualquier negocio (activo o no) sin cambiar el que ven las
  /// pantallas: lo usa la papelera para avisar si se pierde un Pro pagado (24 nov).
  /// Sin conexión, el último guardado; null si no se sabe.
  Future<ProStatus?> statusOf(String businessId) async {
    final client = _client;
    if (client != null) {
      try {
        final data = await client.rpc('pro_status', params: {'p_business_id': businessId});
        final result = _fromMap(Map<String, dynamic>.from(data as Map));
        await _remember(businessId, result);
        return result;
      } catch (e) {
        if (!isNotMember(e)) debugPrint('Estado Pro no disponible: $e');
      }
    }
    return cached(businessId);
  }

  static ProStatus _fromMap(Map<String, dynamic> map) => ProStatus(
        active: map['active'] == true,
        kind: map['kind'] as String?,
        endsAt: map['ends_at'] == null ? null : DateTime.tryParse(map['ends_at'] as String)?.toLocal(),
        services: map['services'] == true,
        servicesEndsAt: map['services_ends_at'] == null ? null : DateTime.tryParse('${map['services_ends_at']}')?.toLocal(),
      );

  /// Pruebas: el próximo [refresh] empieza como al abrir la app
  @visibleForTesting
  void debugForgetBusiness() => _statusBusinessId = null;

  /// Consulta el estado Pro del negocio. Sin conexión deja el último conocido.
  Future<ProStatus> refresh(String businessId) async {
    if (_statusBusinessId != businessId) {
      _statusBusinessId = businessId;
      // 0.18.0: sin conexión vale el último estado conocido (si no ha vencido), para que
      // las sedes y lo de Pro no se bloqueen al abrir la app sin internet
      status.value = await cached(businessId) ?? ProStatus(active: false, known: await lastKnown(businessId) != null);
    }
    final client = _client;
    if (client == null) return status.value;
    // Un negocio recién creado sube a la nube sin esperar: se pregunta cuando ya llegó
    // (si no, la nube responde «not_member»). Sin conexión no se espera más de 10 s.
    await SupabaseService.instance.waitForPendingWrites().timeout(const Duration(seconds: 10), onTimeout: () {});
    await SupabaseService.instance.ensureFreshSession();
    try {
      final data = await client.rpc('pro_status', params: {'p_business_id': businessId});
      final result = _fromMap(Map<String, dynamic>.from(data as Map));
      // Se recuerda por negocio: avisa cuándo vence y pausa los recordatorios sin Pro (0.15.0).
      // Antes de avisar, para que quien escucha ya lea lo nuevo (la caja semanal, 0.18.28)
      await _remember(businessId, result);
      if (_statusBusinessId == businessId) status.value = result;
      return result;
    } catch (e) {
      // Todavía no es miembro en la nube (el negocio sigue subiendo): sin Pro por ahora
      if (!isNotMember(e)) debugPrint('Estado Pro no disponible: $e');
      return status.value;
    }
  }

  /// La nube dice que la persona no es miembro del negocio (aún no subió)
  @visibleForTesting
  static bool isNotMember(Object e) => e is PostgrestException && e.message.contains('not_member');

  static String _key(String businessId) => 'pro_last_$businessId';

  Future<void> _remember(String businessId, ProStatus s) async {
    try {
      final before = await lastKnown(businessId);
      await AppDatabase.instance.setSetting(
        _key(businessId),
        jsonEncode({
          'active': s.active,
          'kind': s.kind,
          'ends_at': s.endsAt?.toIso8601String(),
          'services': s.services,
          'services_ends_at': s.servicesEndsAt?.toIso8601String(),
          // Cuándo venció la última vez (para «Tu Pro venció el…»)
          'ended_at': s.active ? null : (before?.active == true ? before?.endsAt?.toIso8601String() : before?.endedAt?.toIso8601String()),
        }),
      );
    } catch (e) {
      debugPrint('Estado Pro sin guardar: $e');
    }
  }

  /// El estado guardado [m], si sigue vigente en [now]; si no, null
  @visibleForTesting
  static ProStatus? decodeCached(Map<String, dynamic> m, {DateTime? now}) {
    if (m['active'] != true) return null;
    final ends = DateTime.tryParse('${m['ends_at']}')?.toLocal();
    if (ends != null && !ends.isAfter(now ?? DateTime.now())) return null;
    // Pro Servicios con fecha propia ya vencida y un Pro que sigue: sin conexión
    // queda solo Pro (hallazgo de Codex, 24 nov)
    final servicesEnds = DateTime.tryParse('${m['services_ends_at']}')?.toLocal();
    final servicesOver = servicesEnds != null && !servicesEnds.isAfter(now ?? DateTime.now());
    final services = m['services'] == true && !servicesOver;
    return ProStatus(
      active: true,
      kind: services ? m['kind'] as String? : (m['kind'] == 'services' ? 'business' : m['kind'] as String?),
      endsAt: ends,
      services: services,
      servicesEndsAt: services ? servicesEnds : null,
    );
  }

  /// El último estado Pro guardado, si sigue vigente (no venció); si no, null
  static Future<ProStatus?> cached(String businessId, {DateTime? now}) async {
    try {
      final raw = await AppDatabase.instance.getSetting(_key(businessId));
      if (raw == null) return null;
      return decodeCached(jsonDecode(raw) as Map<String, dynamic>, now: now);
    } catch (_) {
      return null;
    }
  }

  /// El último estado Pro conocido del negocio (sirve sin conexión); null = nunca se consultó
  static Future<({bool active, DateTime? endsAt, DateTime? endedAt})?> lastKnown(String businessId) async {
    try {
      final raw = await AppDatabase.instance.getSetting(_key(businessId));
      if (raw == null) return null;
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return (
        active: m['active'] == true,
        endsAt: DateTime.tryParse('${m['ends_at']}')?.toLocal(),
        endedAt: DateTime.tryParse('${m['ended_at']}')?.toLocal(),
      );
    } catch (_) {
      return null;
    }
  }

  Future<List<ProPlan>> plans(String currency) async {
    final client = _client;
    if (client == null) return const [];
    final rows = await client.from('pro_plans').select().eq('currency', currency).order('sort');
    return [for (final r in rows) ProPlan.fromRow(r)];
  }

  /// Precios y compra se muestran solo si el panel encendió «Mostrar precios y compra»
  static bool pricingVisible(Map<String, String> settings) => settings['show_pricing'] == 'on';

  /// Número de Nequi, WhatsApp, aviso legal…
  Future<Map<String, String>> settings() async {
    final client = _client;
    if (client == null) return const {};
    final rows = await client.from('pro_settings').select();
    return {
      for (final r in rows)
        if (r['value'] != null && (r['value'] as String).trim().isNotEmpty) r['key'] as String: (r['value'] as String).trim(),
    };
  }

  Future<RedeemResult> redeem(String code, String businessId) async {
    final client = _client;
    if (client == null) return const RedeemResult(false, 'Necesitas conexión a internet para canjear el código.');
    final clean = normalizeCode(code);
    if (clean.isEmpty) return const RedeemResult(false, 'Escribe el código que te enviamos.');
    // El servidor busca al dueño en la nube: un negocio que solo vive en este
    // equipo respondería "Solo el dueño…" aunque quien canjea sí sea el dueño
    if (!await SupabaseService.instance.ensureBusinessInCloud(businessId)) {
      return const RedeemResult(false, notInCloudMessage);
    }
    try {
      final data = await client.rpc('redeem_pro_code', params: {'p_code': clean, 'p_business_id': businessId});
      final map = Map<String, dynamic>.from(data as Map);
      await refresh(businessId);
      final kind = proKindLabel(map['kind'] as String?);
      final days = map['days'] as int?;
      return RedeemResult(true, days == null ? '¡Listo! Tienes $kind para siempre.' : '¡Listo! Sumaste $days días de $kind.');
    } on PostgrestException catch (e) {
      return RedeemResult(false, redeemErrorMessage(e.message));
    } catch (e) {
      debugPrint('Canje de código: $e');
      return const RedeemResult(false, 'No se pudo canjear el código. Inténtalo de nuevo.');
    }
  }

  /// Inicia el pago de un plan con Wompi: el servidor fija el precio y firma el enlace
  /// Cotiza [slots] cupos de sede en la nube: con [planId] van con ese plan; con
  /// [branchSlotsPlanId], solo cupos con el plan vigente. null si no hay conexión.
  Future<BranchSlotQuote?> quoteSlots(String businessId, String planId, int slots) async {
    final client = _client;
    if (client == null) return null;
    try {
      final data = await client.rpc('branch_slot_quote', params: {
        'p_business_id': businessId,
        'p_plan_id': planId == branchSlotsPlanId ? null : planId,
        'p_slots': slots,
      });
      return BranchSlotQuote.fromMap(Map<String, dynamic>.from(data as Map));
    } catch (e) {
      debugPrint('Cupos de sede: $e');
      return null;
    }
  }

  /// Precio de una sede extra por plan ('business', 'services'). Vacío si los precios
  /// están ocultos o no hay conexión. Lo lee de public_landing (la misma de la portada)
  Future<Map<String, SlotPrice>> slotPrices() async {
    final client = _client;
    if (client == null) return const {};
    try {
      final data = await client.rpc('public_landing');
      final list = (data is Map ? data['slot_prices'] : null) as List? ?? const [];
      return {
        for (final row in list)
          if (row is Map && row['kind'] is String) row['kind'] as String: SlotPrice.fromMap(Map<String, dynamic>.from(row)),
      };
    } catch (e) {
      debugPrint('Precios de sedes: $e');
      return const {};
    }
  }

  /// Precio de [planId] (Pro Servicios) con el descuento por el Pro que le queda.
  /// null si no hay conexión.
  Future<UpgradeQuote?> quoteUpgrade(String businessId, String planId) async {
    final client = _client;
    if (client == null) return null;
    try {
      final data = await client.rpc('pro_upgrade_quote', params: {'p_business_id': businessId, 'p_plan_id': planId});
      return UpgradeQuote.fromMap(Map<String, dynamic>.from(data as Map));
    } catch (e) {
      debugPrint('Descuento por Pro: $e');
      return null;
    }
  }

  Future<ProCheckout> startCheckout(String businessId, String planId,
      {String? coupon, int branchSlots = 0, bool upgrade = false}) async {
    final client = _client;
    if (client == null) throw const ProCheckoutException('Necesitas conexión a internet para pagar.');
    // Antes de cobrar: el pago se aplica a un negocio que debe existir en la nube
    if (!await SupabaseService.instance.ensureBusinessInCloud(businessId)) {
      throw const ProCheckoutException(notInCloudMessage);
    }
    try {
      // En la web, Wompi devuelve a una página que dice "vuelve a la pestaña de Stockealo"
      final res = await client.functions.invoke('pro-checkout',
          body: {
            'business_id': businessId,
            'plan_id': planId,
            'platform': kIsWeb ? 'web' : 'app',
            if (coupon != null && coupon.isNotEmpty) 'coupon': CouponText.normalize(coupon),
            // Solo si compra sedes: la nube vieja no lo conoce (0.18.3)
            if (branchSlots > 0) 'branch_slots': branchSlots,
            // Pro Servicios con el descuento por su Pro, que se corta al aprobarse
            if (upgrade) 'upgrade': true,
          });
      final data = Map<String, dynamic>.from(res.data as Map);
      return ProCheckout(data['reference'] as String, data['url'] as String);
    } on FunctionException catch (e, st) {
      final code = e.details is Map ? (e.details as Map)['error']?.toString() ?? '' : '${e.details}';
      // Fallas del servidor (no las del cliente, como un cupón vencido) van al panel
      if (e.status >= 500 && !code.contains('maintenance') && !code.contains('pricing_off')) {
        unawaited(ErrorReporter.instance.report('pro-checkout ${e.status}: $code', st, kind: 'payment'));
      }
      throw ProCheckoutException(checkoutErrorMessage(code));
    } on ProCheckoutException {
      rethrow;
    } catch (e, st) {
      // Sin respuesta del servidor (así se vio el bloqueo de CORS del 24 nov): al panel
      debugPrint('Pago en línea: $e');
      unawaited(ErrorReporter.instance.report(e, st, kind: 'payment'));
      throw const ProCheckoutException('No se pudo iniciar el pago. Inténtalo de nuevo.');
    }
  }

  /// El precio de un plan con un cupón (0.16.0). Lanza [ProCheckoutException] con el
  /// motivo si el cupón no sirve.
  Future<({String code, double price, double regular})> quoteCoupon(String coupon, String planId) async {
    final client = _client;
    if (client == null) throw const ProCheckoutException('Necesitas conexión a internet para usar el cupón.');
    try {
      final data = Map<String, dynamic>.from(
          await client.rpc('pro_coupon_quote', params: {'p_code': CouponText.normalize(coupon), 'p_plan_id': planId}) as Map);
      return (
        code: data['code'] as String,
        price: (data['price'] as num).toDouble(),
        regular: (data['regular'] as num).toDouble(),
      );
    } on PostgrestException catch (e) {
      throw ProCheckoutException(CouponText.error(e.message));
    } catch (e) {
      debugPrint('Cupón Pro: $e');
      throw ProCheckoutException(CouponText.error(''));
    }
  }

  /// Estado de un pago iniciado desde este celular; null si no se encuentra
  Future<ProPaymentState?> paymentState(String reference) async {
    final client = _client;
    if (client == null) return null;
    try {
      final data = await client.rpc('pro_payment_status', params: {'p_reference': reference});
      if (data == null) return null;
      return paymentStateFrom((data as Map)['status'] as String?);
    } catch (e) {
      debugPrint('Estado del pago: $e');
      return null;
    }
  }

  @visibleForTesting
  static ProPaymentState paymentStateFrom(String? status) => switch (status) {
        'APPROVED' => ProPaymentState.approved,
        'DECLINED' || 'VOIDED' => ProPaymentState.declined,
        'ERROR' => ProPaymentState.error,
        _ => ProPaymentState.pending,
      };

  @visibleForTesting
  static String checkoutErrorMessage(String code) {
    if (code.contains('maintenance')) return 'Los pagos están en pausa por mantenimiento. Inténtalo en un rato.';
    // 0.18.7: con los precios ocultos la nube no cobra
    if (code.contains('pricing_off')) return 'Por ahora no se puede comprar Pro en línea.';
    if (code.contains('not_allowed')) return 'Solo el dueño o un administrador del negocio puede comprar Pro.';
    if (code.contains('currency_not_supported')) return 'El pago en línea por ahora es solo en pesos colombianos.';
    if (code.contains('payments_not_configured')) return 'El pago en línea no está disponible ahora. Usa Nequi.';
    if (code.contains('plan_not_found')) return 'Ese plan ya no está disponible.';
    if (code.contains('included_in_plan')) return 'Tu Pro Servicios ya incluye todo lo de Pro.';
    if (code.contains('coupon_')) return CouponText.error(code);
    final upgrade = upgradeErrorMessage(code);
    if (upgrade != null) return upgrade;
    final slots = slotErrorMessage(code);
    if (slots != null) return slots;
    return 'No se pudo iniciar el pago. Inténtalo de nuevo.';
  }

  /// Por qué no se puede subir a Pro Servicios con descuento (0.18.3); null si no es eso
  static String? upgradeErrorMessage(String code) {
    if (code.contains('upgrade_choose_year')) {
      return 'Te queda mucho de Pro. Elige Pro Servicios anual y se descuenta todo lo que te queda.';
    }
    if (code.contains('upgrade_no_coupon')) return 'El cupón no se suma al descuento por tu Pro.';
    return null;
  }

  /// Por qué no se pueden comprar sedes extra ahora (0.18.3); null si no es de cupos
  static String? slotErrorMessage(String code) {
    if (code.contains('renew_with_plan')) {
      return 'A tu plan le quedan menos de 7 días. Renuévalo y agrega las sedes en el mismo pago.';
    }
    if (code.contains('no_plan')) return 'Las sedes extra van con un plan. Elige Pro o Pro Servicios.';
    if (code.contains('slots_not_allowed')) return 'Las sedes extra van con Pro o Pro Servicios mensual o anual.';
    if (code.contains('bad_slots')) return 'Elige entre 1 y 50 sedes extra.';
    return null;
  }

  static const notInCloudMessage =
      'Tu negocio todavía no está en la nube y Pro lo necesita. Revisa tu conexión, '
      've a Ajustes › Nube y respaldo, toca "Sincronizar ahora" e inténtalo de nuevo.';

  /// Mayúsculas y sin espacios; si escribieron el código sin guiones
  /// (STKJA4YFVFV) se le ponen, porque así se guardan (STK-JA4Y-FVFV).
  @visibleForTesting
  static String normalizeCode(String code) {
    final clean = code.replaceAll(RegExp(r'\s'), '').toUpperCase();
    final bare = RegExp(r'^STK([A-Z0-9]{4})([A-Z0-9]{4})$').firstMatch(clean);
    return bare == null ? clean : 'STK-${bare[1]}-${bare[2]}';
  }

  /// Mensaje para cada error del servidor al canjear
  @visibleForTesting
  static String redeemErrorMessage(String serverMessage) {
    if (serverMessage.contains('not_member')) return notInCloudMessage;
    if (serverMessage.contains('code_not_found')) return 'Ese código no existe. Revisa que esté bien escrito.';
    if (serverMessage.contains('code_expired')) return 'Ese código ya venció.';
    if (serverMessage.contains('code_already_redeemed')) return 'Ya canjeaste ese código.';
    if (serverMessage.contains('code_used')) return 'Ese código ya fue usado.';
    if (serverMessage.contains('owner_only')) return 'Solo el dueño del negocio puede activar Pro.';
    return 'No se pudo canjear el código. Inténtalo de nuevo.';
  }
}
