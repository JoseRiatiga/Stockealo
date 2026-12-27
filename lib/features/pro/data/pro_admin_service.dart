import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';
import 'pro_service.dart' show proKindLabel, proPlanName;
import '../../../core/utils/coupons.dart';

DateTime? _date(Object? v) => v == null ? null : DateTime.tryParse(v as String)?.toLocal();
int _int(Object? v) => (v as num?)?.toInt() ?? 0;

/// Un código Pro visto desde la administración
class ProCode {
  final String code;
  final String kind;

  /// null = permanente
  final int? days;
  final int maxUses;
  final int uses;
  final String? note;
  final DateTime createdAt;

  /// Fecha límite para canjearlo; null = sin vencimiento
  final DateTime? expiresAt;

  /// Correos de quienes lo canjearon
  final String? redeemedBy;

  const ProCode({
    required this.code,
    required this.kind,
    required this.days,
    required this.maxUses,
    required this.uses,
    required this.note,
    required this.createdAt,
    this.expiresAt,
    this.redeemedBy,
  });

  factory ProCode.fromRow(Map<String, dynamic> r) => ProCode(
        code: r['code'] as String,
        kind: r['kind'] as String,
        days: (r['days'] as num?)?.toInt(),
        maxUses: (r['max_uses'] as num?)?.toInt() ?? 1,
        uses: _int(r['uses']),
        note: r['note'] as String?,
        createdAt: _date(r['created_at']) ?? DateTime.now(),
        expiresAt: _date(r['expires_at']),
        redeemedBy: r['redeemed_by'] as String?,
      );

  String get kindLabel => proKindLabel(kind);

  String get durationLabel => switch (days) {
        null => 'Permanente',
        1 => '1 día',
        7 => '1 semana',
        30 => '1 mes',
        _ => '$days días',
      };

  bool get exhausted => uses >= maxUses;

  bool isExpired([DateTime? now]) => expiresAt != null && !expiresAt!.isAfter(now ?? DateTime.now());

  /// 'Usado', 'Vencido', 'n/m usos' o 'Sin usar'
  String statusLabel([DateTime? now]) {
    if (exhausted) return 'Usado';
    if (isExpired(now)) return 'Vencido';
    return uses > 0 ? '$uses/$maxUses usos' : 'Sin usar';
  }

  bool canDisable([DateTime? now]) => !exhausted && !isExpired(now);

  /// «1 mes», «1 semana», «15 días»
  String get _durationText => switch (days) {
        null => 'tiempo sin límite',
        1 => '1 día',
        7 => '1 semana',
        30 => '1 mes',
        90 => '3 meses',
        365 => '1 año',
        _ => '$days días',
      };

  /// Lo que se activa con el plan del código
  List<String> get _benefits => kind == 'services'
      ? const ['Tablero de trabajos y comisiones', 'Agenda y reservas en línea', 'Todo lo de Pro: tienda en línea, precio por mayor y más']
      : const ['Tienda en línea con pedidos por WhatsApp', 'Precio por mayor', 'Cobro automático de fiados'];

  /// Mensaje para mandarle el código al cliente por WhatsApp (0.17.1): uno si lo compró
  /// y otro si es un regalo. Los asteriscos salen en negrita en WhatsApp.
  String shareMessage({bool gift = false, DateTime? now}) {
    final plan = 'Stockealo $kindLabel';
    final until = expiresAt != null && !isExpired(now)
        ? '📅 Úsalo antes del ${expiresAt!.day.toString().padLeft(2, '0')}/${expiresAt!.month.toString().padLeft(2, '0')}/${expiresAt!.year}.\n'
        : '';
    final list = _benefits.map((b) => '• $b').join('\n');
    if (gift) {
      return '¡Hola! 🎁 Te regalo *$_durationText de $plan* para que lo pruebes en tu negocio.\n\n'
          '🎟️ Tu código: *$code*\n\n'
          '✨ *Con $kindLabel tienes:*\n$list\n\n'
          '📲 Actívalo en: Ajustes › Stockealo Pro › «¿Ya tienes un código?»\n\n'
          '$until'
          'Si te sirve, me cuentas y te ayudo a dejarlo listo 🙌';
    }
    return '¡Hola! 👋 Gracias por elegir *$plan*.\n\n'
        '🎟️ Tu código: *$code*\n'
        '⏳ Te da *$_durationText* de $kindLabel\n\n'
        '✨ *Lo que se activa:*\n$list\n\n'
        '📲 *Para activarlo:*\n'
        '1. Abre Stockealo › Ajustes › Stockealo Pro\n'
        '2. Baja a «¿Ya tienes un código?» y escríbelo\n\n'
        '$until'
        '¿Dudas? Escríbeme por aquí y te ayudo 🙌';
  }
}

/// Cifras de la portada del panel
class AdminSummary {
  final int usersTotal;
  final int users7d;
  final int users30d;
  final int businessesTotal;
  final int businessesPro;
  final int subscriptionsActive;
  final int subscriptionsEnding7d;
  final int redemptions30d;
  final int codesUnused;
  final int storesTotal;
  final int storesLive;

  /// Marcados «De prueba»: no cuentan en los demás números (0.18.30)
  final int businessesTest;

  const AdminSummary({
    required this.usersTotal,
    required this.users7d,
    required this.users30d,
    required this.businessesTotal,
    required this.businessesPro,
    required this.subscriptionsActive,
    required this.subscriptionsEnding7d,
    required this.redemptions30d,
    required this.codesUnused,
    required this.storesTotal,
    required this.storesLive,
    this.businessesTest = 0,
  });

  factory AdminSummary.fromJson(Map<String, dynamic> j) => AdminSummary(
        usersTotal: _int(j['users_total']),
        users7d: _int(j['users_7d']),
        users30d: _int(j['users_30d']),
        businessesTotal: _int(j['businesses_total']),
        businessesPro: _int(j['businesses_pro']),
        subscriptionsActive: _int(j['subscriptions_active']),
        subscriptionsEnding7d: _int(j['subscriptions_ending_7d']),
        redemptions30d: _int(j['redemptions_30d']),
        codesUnused: _int(j['codes_unused']),
        storesTotal: _int(j['stores_total']),
        storesLive: _int(j['stores_live']),
        businessesTest: _int(j['businesses_test']),
      );
}

/// Una cuenta registrada
class AdminUser {
  final String email;
  final String? name;
  final String? phone;
  final DateTime? createdAt;
  final DateTime? lastSignInAt;
  final int businesses;
  final bool pro;

  const AdminUser({
    required this.email,
    this.name,
    this.phone,
    this.createdAt,
    this.lastSignInAt,
    this.businesses = 0,
    this.pro = false,
  });

  factory AdminUser.fromRow(Map<String, dynamic> r) => AdminUser(
        email: r['email'] as String? ?? '',
        name: r['name'] as String?,
        phone: r['phone'] as String?,
        createdAt: _date(r['created_at']),
        lastSignInAt: _date(r['last_sign_in_at']),
        businesses: _int(r['businesses']),
        pro: r['pro'] == true,
      );
}

/// Cómo está la tienda en línea de un negocio. Se dice igual en la lista y en la ficha.
String adminStoreLabel({required String? slug, required bool enabled, required bool pro}) =>
    slug == null ? 'No tiene' : (!enabled ? 'Apagada' : (pro ? 'Publicada' : 'Sin Pro (no se ve)'));

/// Un negocio en las listas del panel
class AdminBusiness {
  final String id;
  final String name;
  final String? ownerEmail;
  final String? ownerName;
  final String? country;
  final bool pro;

  /// Plan vigente: 'business', 'services' o 'global'
  final String? kind;

  /// null con [pro] = sin vencimiento
  final DateTime? proUntil;

  /// Sedes extra abiertas
  final int branchesOpen;
  final String? storeSlug;
  final bool storeEnabled;

  /// Marcado «De prueba»: no suma en el panel (0.18.30)
  final bool test;

  const AdminBusiness({
    required this.id,
    required this.name,
    this.ownerEmail,
    this.ownerName,
    this.country,
    this.pro = false,
    this.kind,
    this.proUntil,
    this.branchesOpen = 0,
    this.storeSlug,
    this.storeEnabled = false,
    this.test = false,
  });

  factory AdminBusiness.fromRow(Map<String, dynamic> r) => AdminBusiness(
        id: r['id'] as String,
        name: r['name'] as String? ?? '',
        ownerEmail: r['owner_email'] as String?,
        ownerName: r['owner_name'] as String?,
        country: r['country'] as String?,
        pro: r['pro'] == true,
        kind: r['kind'] as String?,
        proUntil: _date(r['pro_until']),
        branchesOpen: _int(r['branches_open']),
        storeSlug: r['store_slug'] as String?,
        storeEnabled: r['store_enabled'] == true,
        test: r['test'] == true,
      );

  String get planLabel => pro ? proKindLabel(kind ?? 'business') : 'Gratis';
  String get branchesLabel => branchesOpen == 0 ? 'Sin extra' : '$branchesOpen extra';
  String get storeLabel => adminStoreLabel(slug: storeSlug, enabled: storeEnabled, pro: pro);
}

/// Ficha de un negocio (0.18.30): plan, sedes, tienda, dueño y pagos
class AdminBusinessDetail {
  final String id;
  final String name;
  final String? country;
  final DateTime? createdAt;
  final bool test;
  final String? ownerEmail;
  final String? ownerName;
  final bool pro;
  final String? kind;
  final DateTime? proUntil;
  final String? storeSlug;
  final bool storeEnabled;
  final int storeProducts;
  final DateTime? storeUpdatedAt;
  final AdminBranchSlots branches;
  final List<AdminPayment> payments;

  const AdminBusinessDetail({
    required this.id,
    required this.name,
    this.country,
    this.createdAt,
    this.test = false,
    this.ownerEmail,
    this.ownerName,
    this.pro = false,
    this.kind,
    this.proUntil,
    this.storeSlug,
    this.storeEnabled = false,
    this.storeProducts = 0,
    this.storeUpdatedAt,
    this.branches = const AdminBranchSlots(allowance: 0, open: 0),
    this.payments = const [],
  });

  factory AdminBusinessDetail.fromJson(Map<String, dynamic> j) {
    final pro = Map<String, dynamic>.from(j['pro'] as Map? ?? const {});
    final store = Map<String, dynamic>.from(j['store'] as Map? ?? const {});
    return AdminBusinessDetail(
      id: j['id'] as String,
      name: j['name'] as String? ?? '',
      country: j['country'] as String?,
      createdAt: _date(j['created_at']),
      test: j['test'] == true,
      ownerEmail: j['owner_email'] as String?,
      ownerName: j['owner_name'] as String?,
      pro: pro['active'] == true,
      kind: pro['kind'] as String?,
      proUntil: _date(pro['ends_at']),
      storeSlug: store['slug'] as String?,
      storeEnabled: store['enabled'] == true,
      storeProducts: _int(store['products']),
      storeUpdatedAt: _date(store['updated_at']),
      branches: AdminBranchSlots.fromJson(Map<String, dynamic>.from(j['branches'] as Map? ?? const {})),
      payments: [for (final p in _maps(j['payments'])) AdminPayment.fromRow(p)],
    );
  }

  String get planLabel => pro ? proKindLabel(kind ?? 'business') : 'Gratis';
  String get storeLabel => adminStoreLabel(slug: storeSlug, enabled: storeEnabled, pro: pro);
  String? get storeUrl => storeSlug == null ? null : 'https://stockealo.online/tienda/$storeSlug';

  /// El último que sí llegó
  AdminPayment? get lastPayment => payments.where((p) => p.status == 'APPROVED').firstOrNull;

  AdminBusiness get asBusiness =>
      AdminBusiness(id: id, name: name, ownerEmail: ownerEmail, ownerName: ownerName, country: country, pro: pro, kind: kind, proUntil: proUntil, test: test);
}

/// Una suscripción Pro
class AdminSubscription {
  final String id;
  final String kind;
  final String? businessId;
  final String? businessName;
  final String ownerEmail;
  final String source;
  final DateTime? startsAt;

  /// null = permanente
  final DateTime? endsAt;
  final bool active;

  /// Dado como regalo (0.18.29)
  final bool gift;

  /// Lo que pagó por fuera y el día, si ya se anotó (0.18.29)
  final double? manualPaid;
  final DateTime? manualPaidOn;

  /// Desde qué día cubre: los planes que se suman empiezan donde termina el anterior
  final DateTime? coversFrom;

  /// Lo pagado en línea con Wompi y el medio del pago (0.18.30)
  final double? gatewayPaid;
  final String? paymentMethod;

  /// De un negocio marcado «De prueba»
  final bool test;

  const AdminSubscription({
    required this.id,
    required this.kind,
    required this.ownerEmail,
    required this.source,
    this.businessId,
    this.businessName,
    this.startsAt,
    this.endsAt,
    this.active = false,
    this.gift = false,
    this.manualPaid,
    this.manualPaidOn,
    this.coversFrom,
    this.gatewayPaid,
    this.paymentMethod,
    this.test = false,
  });

  factory AdminSubscription.fromRow(Map<String, dynamic> r) => AdminSubscription(
        id: r['id'] as String,
        kind: r['kind'] as String,
        businessId: r['business_id'] as String?,
        businessName: r['business_name'] as String?,
        ownerEmail: r['owner_email'] as String? ?? '',
        source: r['source'] as String? ?? 'code',
        startsAt: _date(r['starts_at']),
        endsAt: _date(r['ends_at']),
        active: r['active'] == true,
        gift: r['gift'] == true,
        manualPaid: r['manual_paid_in_cents'] == null ? null : _int(r['manual_paid_in_cents']) / 100,
        manualPaidOn: _date(r['manual_paid_on']),
        coversFrom: _date(r['covers_from']) ?? _date(r['starts_at']),
        gatewayPaid: r['gateway_paid_in_cents'] == null ? null : _int(r['gateway_paid_in_cents']) / 100,
        paymentMethod: r['payment_method'] as String?,
        test: r['test'] == true,
      );

  /// Cuántos días dio este plan (30, 365…); 0 si es permanente
  int get coveredDays => endsAt == null || coversFrom == null ? 0 : (endsAt!.difference(coversFrom!).inHours / 24).round();

  String get kindLabel => proKindLabel(kind);

  String get sourceLabel => switch (source) {
        'manual' || 'code' when manualPaid != null => 'Pagado por fuera',
        'manual' when gift => 'Regalo',
        'manual' => 'Dado a mano',
        'gateway' => 'Pagado por Wompi',
        _ => 'Código',
      };

  /// Vence en los próximos 7 días
  bool endingSoon([DateTime? now]) {
    final n = now ?? DateTime.now();
    return active && endsAt != null && endsAt!.isBefore(n.add(const Duration(days: 7)));
  }
}

/// Todas las suscripciones de un negocio en un solo renglón (0.18.30): los periodos que
/// se dan uno tras otro son renovaciones, no clientes distintos.
class AdminSubscriptionGroup {
  /// Del más nuevo al más viejo
  final List<AdminSubscription> periods;

  const AdminSubscriptionGroup(this.periods);

  /// El negocio que renovó más hace poco va primero
  static List<AdminSubscriptionGroup> from(List<AdminSubscription> subs) {
    final byOwner = <String, List<AdminSubscription>>{};
    for (final s in subs) {
      byOwner.putIfAbsent(s.businessId ?? 'cuenta:${s.ownerEmail.toLowerCase()}', () => []).add(s);
    }
    int newest(DateTime? a, DateTime? b) => (b ?? DateTime(2000)).compareTo(a ?? DateTime(2000));
    final groups = [
      for (final list in byOwner.values)
        AdminSubscriptionGroup(list
          ..sort((a, b) {
            final byStart = newest(a.startsAt, b.startsAt);
            return byStart != 0 ? byStart : newest(a.coversFrom, b.coversFrom);
          })),
    ];
    return groups..sort((a, b) => newest(a.periods.first.startsAt, b.periods.first.startsAt));
  }

  List<AdminSubscription> get activePeriods => [for (final p in periods) if (p.active) p];
  bool get active => periods.any((p) => p.active);
  bool get test => periods.first.test;
  String get title => periods.first.businessName ?? 'Todos los negocios de ${periods.first.ownerEmail}';
  String get ownerEmail => periods.first.ownerEmail;

  /// Hasta cuándo queda cubierto; null = sin vencimiento
  DateTime? get until {
    final list = active ? activePeriods : periods;
    if (list.any((p) => p.endsAt == null)) return null;
    return list.map((p) => p.endsAt!).reduce((a, b) => a.isAfter(b) ? a : b);
  }

  /// «Pro Servicios», o «Pro Servicios y Pro» si corren los dos
  String get kindLabel {
    final kinds = {for (final p in active ? activePeriods : periods.take(1)) p.kind};
    return [for (final k in const ['services', 'business', 'global']) if (kinds.contains(k)) proKindLabel(k)].join(' y ');
  }

  bool endingSoon([DateTime? now]) {
    final end = until;
    return active && end != null && end.isBefore((now ?? DateTime.now()).add(const Duration(days: 7)));
  }
}

/// Un pago recibido por fuera: valor en pesos, medio ('NEQUI', 'EFECTIVO' o
/// 'TRANSFERENCIA') y el día en que llegó
typedef ManualPayment = ({double amount, String method, DateTime paidOn});

/// Lo recibido este mes y en total, separado en Wompi y por fuera (en pesos)
class AdminPaymentTotals {
  final double monthGateway;
  final double monthManual;
  final double totalGateway;
  final double totalManual;

  /// Cuántos pagos fueron este mes, y lo del mes pasado completo (0.18.30)
  final int monthGatewayCount;
  final int monthManualCount;
  final double prevMonth;

  const AdminPaymentTotals({
    this.monthGateway = 0,
    this.monthManual = 0,
    this.totalGateway = 0,
    this.totalManual = 0,
    this.monthGatewayCount = 0,
    this.monthManualCount = 0,
    this.prevMonth = 0,
  });

  factory AdminPaymentTotals.fromJson(Map<String, dynamic> j) => AdminPaymentTotals(
        monthGateway: _int(j['month_gateway']) / 100,
        monthManual: _int(j['month_manual']) / 100,
        totalGateway: _int(j['total_gateway']) / 100,
        totalManual: _int(j['total_manual']) / 100,
        monthGatewayCount: _int(j['month_gateway_count']),
        monthManualCount: _int(j['month_manual_count']),
        prevMonth: _int(j['prev_month']) / 100,
      );
}

/// Un pago de Stockealo Pro: en línea (Wompi) o registrado por fuera ([manual])
class AdminPayment {
  final String reference;
  final String? businessName;
  final String userEmail;
  final String kind;
  final String period;
  final int amountInCents;
  final String currency;
  final String status;
  final String? paymentMethod;
  final String? transactionId;
  final DateTime? createdAt;

  /// Llegó por fuera y lo anotó el dueño del panel (0.18.29)
  final bool manual;
  final DateTime? paidOn;
  final String? note;
  final String? recordedBy;

  /// Lo registró quien está mirando
  final bool mine;

  /// De un negocio marcado «De prueba» (0.18.30)
  final bool test;

  const AdminPayment({
    required this.reference,
    required this.userEmail,
    required this.kind,
    required this.period,
    required this.amountInCents,
    required this.currency,
    required this.status,
    this.businessName,
    this.paymentMethod,
    this.transactionId,
    this.createdAt,
    this.manual = false,
    this.paidOn,
    this.note,
    this.recordedBy,
    this.mine = false,
    this.test = false,
  });

  factory AdminPayment.fromRow(Map<String, dynamic> r) => AdminPayment(
        reference: r['reference'] as String,
        businessName: r['business_name'] as String?,
        userEmail: r['user_email'] as String? ?? '',
        kind: r['kind'] as String? ?? 'business',
        period: r['period'] as String? ?? 'month',
        amountInCents: _int(r['amount_in_cents']),
        currency: r['currency'] as String? ?? 'COP',
        status: r['status'] as String? ?? 'PENDING',
        paymentMethod: r['payment_method'] as String?,
        transactionId: r['wompi_transaction_id'] as String?,
        createdAt: _date(r['created_at']),
        manual: r['source'] == 'manual',
        paidOn: _date(r['paid_on']),
        note: r['note'] as String?,
        recordedBy: r['recorded_by'] as String?,
        mine: r['mine'] == true,
        test: r['test'] == true,
      );

  double get amount => amountInCents / 100;

  String get planLabel => proPlanName(kind, period);

  String get statusLabel => switch (status) {
        'APPROVED' => 'Aprobado',
        'DECLINED' => 'Rechazado',
        'VOIDED' => 'Anulado',
        'ERROR' => 'Revisar',
        _ => 'Pendiente',
      };

  String get methodLabel => adminMethodLabel(paymentMethod);
}

/// El medio de un pago, como se le dice en el panel
String adminMethodLabel(String? method) => switch (method) {
        'NEQUI' => 'Nequi',
        'PSE' => 'PSE',
        'CARD' => 'Tarjeta',
        'BANCOLOMBIA_TRANSFER' => 'Bancolombia',
        'BANCOLOMBIA_QR' => 'QR Bancolombia',
        'EFECTIVO' => 'Efectivo',
        'TRANSFERENCIA' => 'Transferencia',
        null || '' => '—',
        final other => other,
      };

/// Un plan con su precio, para editarlo
class AdminPlan {
  final String id;
  final String kind;
  final String period;
  final String currency;
  final double price;
  final double? regularPrice;
  final String? label;
  final bool active;

  const AdminPlan({
    required this.id,
    required this.kind,
    required this.period,
    required this.currency,
    required this.price,
    this.regularPrice,
    this.label,
    this.active = true,
  });

  factory AdminPlan.fromJson(Map<String, dynamic> j) => AdminPlan(
        id: j['id'] as String,
        kind: j['kind'] as String,
        period: j['period'] as String,
        currency: j['currency'] as String,
        price: (j['price'] as num).toDouble(),
        regularPrice: (j['regular_price'] as num?)?.toDouble(),
        label: j['label'] as String?,
        active: j['active'] != false,
      );

  String get name => proPlanName(kind, period);
}

/// Datos de pago y precios de Pro
class AdminConfig {
  final Map<String, String?> settings;
  final List<AdminPlan> plans;

  const AdminConfig({required this.settings, required this.plans});

  factory AdminConfig.fromJson(Map<String, dynamic> j) => AdminConfig(
        settings: {
          for (final e in Map<String, dynamic>.from(j['settings'] as Map? ?? const {}).entries) e.key: e.value as String?,
        },
        plans: [for (final p in (j['plans'] as List? ?? const [])) AdminPlan.fromJson(Map<String, dynamic>.from(p as Map))],
      );

  /// Faltan los datos para que los clientes puedan pagar
  bool get missingPaymentData =>
      [settings['nequi_number'], settings['nequi_name'], settings['whatsapp']].any((v) => v == null || v.trim().isEmpty);
}

/// Lo que se sabe de la cuenta que abre el panel
enum AdminAccess { granted, denied, expired, failed }

/// Administración de Stockealo (solo cuentas de app_admins). El servidor
/// comprueba el permiso en cada llamada.
class ProAdminService {
  ProAdminService._();
  static final ProAdminService instance = ProAdminService._();

  SupabaseClient? get _client {
    final client = SupabaseService.instance.client;
    return client?.auth.currentSession == null ? null : client;
  }

  Future<bool> isAdmin() async => await access() == AdminAccess.granted;

  /// ¿La cuenta es administradora? Distingue el «no» de una sesión vencida y de un fallo
  Future<AdminAccess> access() async {
    final client = _client;
    if (client == null) return AdminAccess.expired;
    try {
      // 0.16.0: «está en la lista» (sin pedir todavía el código de dos pasos); si la
      // nube aún no lo tiene, la de siempre
      Object? listed;
      try {
        listed = await client.rpc('is_app_admin_listed');
      } on PostgrestException catch (e) {
        if (e.code != 'PGRST202') rethrow;
        listed = await client.rpc('is_app_admin');
      }
      return listed == true ? AdminAccess.granted : AdminAccess.denied;
    } catch (e) {
      debugPrint('Administración no disponible: $e');
      return accessOnError(e);
    }
  }

  /// La nube solo responde a una sesión viva: «sin permiso» aquí es que se venció
  @visibleForTesting
  static AdminAccess accessOnError(Object e) => switch (e) {
        AuthRetryableFetchException() => AdminAccess.failed,
        AuthException() => AdminAccess.expired,
        PostgrestException(code: '42501' || 'PGRST301' || 'PGRST303') => AdminAccess.expired,
        _ => AdminAccess.failed,
      };

  /// Solo pruebas: responde las llamadas a la nube con datos de ejemplo, para dibujar las
  /// pantallas del panel sin conexión (re-diseño del panel). Solo cuenta en modo de
  /// desarrollo: en la web publicada (release) [kDebugMode] es falso y no se usa nunca.
  @visibleForTesting
  static Future<dynamic> Function(String fn, Map<String, dynamic>? params)? debugRpc;

  Future<dynamic> _rpc(String fn, [Map<String, dynamic>? params]) async {
    if (kDebugMode && debugRpc != null) return debugRpc!(fn, params);
    final client = _client;
    if (client == null) throw const ProAdminException('Necesitas conexión a internet.');
    try {
      return await client.rpc(fn, params: params);
    } on PostgrestException catch (e) {
      throw ProAdminException(errorMessage(e.message));
    }
  }

  /// Archivos que ya no usa nadie (fotos de productos borrados, facturas sin compra).
  /// Con [delete] en false solo cuenta; en true los borra. Devuelve count/deleted y bytes.
  Future<Map<String, dynamic>> orphanFiles({bool delete = false}) async {
    final client = _client;
    if (client == null) throw const ProAdminException('Necesitas conexión a internet.');
    try {
      final res = await client.functions.invoke('storage-cleanup', body: {'action': delete ? 'delete' : 'count'});
      return Map<String, dynamic>.from(res.data as Map);
    } on FunctionException catch (e) {
      debugPrint('Limpieza de archivos: ${e.details}');
      throw const ProAdminException('No se pudo revisar los archivos. Inténtalo de nuevo.');
    }
  }

  List<Map<String, dynamic>> _rows(dynamic data) => [for (final r in data as List) Map<String, dynamic>.from(r as Map)];

  // --- Resumen, usuarios, negocios y tiendas ---------------------------------

  Future<AdminSummary> summary() async =>
      AdminSummary.fromJson(Map<String, dynamic>.from(await _rpc('admin_summary') as Map));

  Future<List<AdminUser>> listUsers({String? search}) async =>
      _rows(await _rpc('admin_list_users', {'p_search': search, 'p_limit': 500})).map(AdminUser.fromRow).toList();

  Future<List<AdminBusiness>> findBusinesses(String search, {int limit = 50}) async =>
      _rows(await _rpc('admin_find_businesses', {'p_search': search, 'p_limit': limit})).map(AdminBusiness.fromRow).toList();

  Future<AdminBusinessDetail> businessDetail(String id) async =>
      AdminBusinessDetail.fromJson(Map<String, dynamic>.from(await _rpc('admin_business_detail', {'p_business_id': id}) as Map));

  /// Marca o desmarca un negocio «De prueba». Solo cambia lo que suma el panel
  Future<void> setTestBusiness(String id, bool test) =>
      _rpc('admin_set_test_business', {'p_business_id': id, 'p_test': test});

  // --- Lo que está sin revisar ------------------------------------------------

  /// Mensajes de los usuarios que nadie ha revisado
  Future<List<Map<String, dynamic>>> feedback({String? status, String? kind}) async =>
      _maps(await _rpc('admin_list_feedback', {'p_status': status, 'p_kind': kind, 'p_limit': 200}));
  Future<List<Map<String, dynamic>>> errorGroups({int days = 7}) async =>
      _maps(await _rpc('admin_error_groups', {'p_days': days}));

  // --- Rol, equipo y registro -------------------------------------------------

  /// Rol de quien usa el panel: 'OWNER', 'SUPPORT' o 'VIEWER'. Se guarda para que
  /// las pantallas oculten lo que no puede hacer (el servidor igual lo impide).
  final role = ValueNotifier<String>('VIEWER');
  bool get isOwner => role.value == 'OWNER';
  bool get canSupport => role.value == 'OWNER' || role.value == 'SUPPORT';

  Future<void> loadMe() async {
    try {
      final me = Map<String, dynamic>.from(await _rpc('admin_me') as Map);
      role.value = me['role'] as String? ?? 'VIEWER';
    } catch (_) {
      // Servidor sin roles todavía: los administradores de antes son dueños
      role.value = 'OWNER';
    }
  }

  Future<List<Map<String, dynamic>>> listAdmins() async => _maps(await _rpc('admin_list_admins'));
  Future<void> setAdmin(String email, String? role) => _rpc('admin_set_admin', {'p_email': email, 'p_role': role});
  Future<List<Map<String, dynamic>>> listActions({int limit = 100}) async =>
      _maps(await _rpc('admin_list_actions', {'p_limit': limit}));

  // --- Notas y contactos ------------------------------------------------------

  Future<Map<String, dynamic>> notes(String email) async =>
      Map<String, dynamic>.from(await _rpc('admin_list_notes', {'p_email': email}) as Map);
  Future<void> addNote(String email, String note) => _rpc('admin_add_note', {'p_email': email, 'p_note': note});
  Future<void> deleteNote(int id) => _rpc('admin_delete_note', {'p_id': id});
  Future<void> setContacted(String email, bool contacted) =>
      _rpc('admin_set_contacted', {'p_email': email, 'p_contacted': contacted});

  /// correo → {at, by}
  Future<Map<String, Map<String, dynamic>>> contacts() async {
    final data = Map<String, dynamic>.from(await _rpc('admin_list_contacts') as Map);
    return {for (final e in data.entries) e.key: Map<String, dynamic>.from(e.value as Map)};
  }

  // --- Búsqueda, embudo, IA y versiones --------------------------------------

  Future<Map<String, dynamic>> search(String query) async =>
      Map<String, dynamic>.from(await _rpc('admin_search', {'p_query': query}) as Map);
  Future<Map<String, dynamic>> funnel() async => Map<String, dynamic>.from(await _rpc('admin_funnel') as Map);
  Future<Map<String, dynamic>> aiUsage() async => Map<String, dynamic>.from(await _rpc('admin_ai_usage') as Map);
  Future<List<Map<String, dynamic>>> appVersions() async => _maps(await _rpc('admin_app_versions'));

  // --- Mantenimiento ----------------------------------------------------------

  Future<Map<String, dynamic>> getMaintenance() async =>
      Map<String, dynamic>.from(await _rpc('admin_get_maintenance') as Map);
  Future<void> setMaintenance({
    required int level,
    required List<String> scopes,
    required DateTime startsAt,
    required DateTime endsAt,
    String? message,
    int noticeHours = 2,
    String? confirm,
  }) =>
      _rpc('admin_set_maintenance', {
        'p_level': level,
        'p_scopes': scopes,
        'p_message': message,
        'p_starts_at': startsAt.toUtc().toIso8601String(),
        'p_ends_at': endsAt.toUtc().toIso8601String(),
        'p_notice_hours': noticeHours,
        'p_confirm': confirm,
      });
  Future<void> endMaintenance() => _rpc('admin_end_maintenance');

  /// Ficha de soporte de una cuenta: cuenta, negocios, Pro, códigos y pagos.
  /// Nunca productos, ventas ni clientes.
  Future<AdminUserDetail> userDetail(String email) async =>
      AdminUserDetail.fromJson(Map<String, dynamic>.from(await _rpc('admin_user_detail', {'p_email': email}) as Map));

  /// A quién conviene escribirle hoy
  Future<AdminHealth> health() async {
    final h = AdminHealth.fromJson(Map<String, dynamic>.from(await _rpc('admin_health') as Map));
    // Negocios con productos y sin primera venta (0.17.0); sin la función en la nube, nada
    try {
      return h.withFirstSalePending(_maps(await _rpc('admin_first_sale_pending')));
    } catch (e) {
      debugPrint('Panel: sin lista de primera venta: $e');
      return h;
    }
  }

  // --- Suscripciones ---------------------------------------------------------

  /// [businessId]: solo los de ese negocio
  Future<List<AdminSubscription>> listSubscriptions({bool onlyActive = true, String? businessId}) async =>
      _rows(await _rpc('admin_list_subscriptions', {
        'p_only_active': onlyActive,
        if (businessId != null) 'p_business_id': businessId,
      }))
          .map(AdminSubscription.fromRow)
          .toList();

  /// Pro o Pro Servicios a mano ([kind] 'business' o 'services'), con su [payment] en la
  /// misma operación o como regalo ([gift]). [requestId] (uuid) identifica la petición:
  /// repetirla no da los días dos veces.
  Future<void> givePro(
    String businessId, {
    required int days,
    required String kind,
    required String requestId,
    bool gift = false,
    ManualPayment? payment,
  }) =>
      _rpc('admin_give_pro', {
        'p_business_id': businessId,
        'p_days': days,
        'p_kind': kind,
        'p_request_id': requestId,
        'p_gift': gift,
        if (payment != null) ..._paymentParams(payment),
      });

  static Map<String, dynamic> _paymentParams(ManualPayment p) => {
        'p_amount': p.amount,
        'p_method': p.method,
        'p_paid_on': p.paidOn.toIso8601String().substring(0, 10),
      };

  /// Cupos de sedes extra (0.18.0), hasta 1 año. Devuelve cuántas sedes extra puede tener
  Future<int> grantBranchSlots(String businessId, int slots, int days) async =>
      ((await _rpc('admin_grant_branch_slots', {'p_business_id': businessId, 'p_slots': slots, 'p_days': days})) as num).toInt();

  /// Termina juntos los periodos vigentes de un negocio
  Future<void> endSubscriptions(List<String> ids) => _rpc('admin_end_subscriptions', {'p_ids': ids});

  // --- Códigos ---------------------------------------------------------------

  /// Crea [count] códigos; [days] null = permanentes; [validDays] = días para canjearlos
  Future<List<String>> createCodes({
    required String kind,
    required int? days,
    int count = 1,
    int maxUses = 1,
    String? note,
    int? validDays,
  }) async {
    final data = await _rpc('admin_create_pro_codes', {
      'p_kind': kind,
      'p_days': days,
      'p_count': count,
      'p_note': note,
      'p_max_uses': maxUses,
      'p_valid_days': validDays,
    });
    return [for (final c in data as List) c as String];
  }

  Future<List<ProCode>> listCodes({int limit = 100, String? search}) async =>
      _rows(await _rpc('admin_list_pro_codes', {'p_limit': limit, 'p_search': search})).map(ProCode.fromRow).toList();

  Future<void> disableCode(String code) => _rpc('admin_disable_code', {'p_code': code});

  // --- Cupones de descuento (0.16.0) ------------------------------------------

  Future<List<Coupon>> listCoupons() async => _rows(await _rpc('admin_list_pro_coupons')).map(Coupon.fromRow).toList();

  Future<String> saveCoupon({
    required String code,
    double? percent,
    double? amount,
    required List<String> kinds,
    int? maxUses,
    bool firstPurchaseOnly = false,
    int? validDays,
    String? note,
  }) async =>
      '${await _rpc('admin_save_pro_coupon', {
        'p_code': code,
        'p_percent': percent,
        'p_amount': amount,
        'p_kinds': kinds,
        'p_max_uses': maxUses,
        'p_first_purchase_only': firstPurchaseOnly,
        'p_valid_days': validDays,
        'p_note': (note ?? '').isEmpty ? null : note,
      })}';

  Future<void> setCouponActive(String code, bool active) =>
      _rpc('admin_set_pro_coupon_active', {'p_code': code, 'p_active': active});

  // --- Pagos -----------------------------------------------------------------

  Future<List<AdminPayment>> listPayments() async =>
      _rows(await _rpc('admin_list_payments', {'p_limit': 200})).map(AdminPayment.fromRow).toList();

  /// Este mes y en total, sumado en la nube; sin los pagos de prueba
  Future<AdminPaymentTotals> paymentTotals() async => AdminPaymentTotals.fromJson(
      Map<String, dynamic>.from(await _rpc('admin_payment_totals', {'p_include_team': false}) as Map));

  /// Anota un pago ya recibido de un plan que ya se dio. No da más días.
  Future<void> recordPayment(String subscriptionId, {required String requestId, required ManualPayment payment, String note = ''}) =>
      _rpc('admin_record_payment', {
        'p_request_id': requestId,
        'p_subscription_id': subscriptionId,
        ..._paymentParams(payment),
        'p_note': note.isEmpty ? null : note,
      });

  /// Deja de sumar; no se borra ni se quita el plan
  Future<void> voidPayment(String reference) => _rpc('admin_void_payment', {'p_reference': reference});

  // --- Configuración ---------------------------------------------------------

  Future<AdminConfig> config() async =>
      AdminConfig.fromJson(Map<String, dynamic>.from(await _rpc('admin_get_config') as Map));

  Future<void> setSetting(String key, String? value) => _rpc('admin_set_setting', {'p_key': key, 'p_value': value});

  Future<void> setPlan(AdminPlan plan, {required double price, double? regularPrice, String? label, required bool active}) =>
      _rpc('admin_set_plan', {
        'p_id': plan.id,
        'p_price': price,
        'p_regular_price': regularPrice,
        'p_label': label,
        'p_active': active,
      });

  @visibleForTesting
  static String errorMessage(String serverMessage) {
    if (serverMessage.contains('admin_only')) return 'Esta cuenta no es administradora.';
    if (serverMessage.contains('user_not_found')) return 'Esa cuenta ya no existe.';
    if (serverMessage.contains('admin_role_forbidden')) return 'Tu rol en el panel no permite hacer esto.';
    if (serverMessage.contains('cannot_demote_self')) return 'No puedes quitarte a ti mismo el rol de dueño.';
    if (serverMessage.contains('last_owner')) return 'El panel debe tener al menos un dueño.';
    if (serverMessage.contains('invalid_email')) return 'Escribe un correo válido.';
    if (serverMessage.contains('invalid_role')) return 'Elige un rol válido.';
    if (serverMessage.contains('empty_note')) return 'Escribe la nota.';
    if (serverMessage.contains('invalid_level')) return 'Elige el nivel del mantenimiento.';
    if (serverMessage.contains('invalid_scopes')) return 'Elige qué partes entran en mantenimiento.';
    if (serverMessage.contains('invalid_end')) return 'La hora de fin debe ser después del inicio y en el futuro.';
    if (serverMessage.contains('too_long')) return 'El mantenimiento puede durar máximo 48 horas.';
    if (serverMessage.contains('confirm_required')) return 'Para el cierre total escribe MANTENIMIENTO.';
    if (RegExp(r'admin_(user_detail|health|me|search|funnel|ai_usage|app_versions|list_notes|list_contacts|'
            r'get_maintenance|list_admins|list_actions|give_pro|record_payment|void_payment|payment_totals|business_detail|set_test_business|end_subscriptions)')
        .hasMatch(serverMessage)) {
      return 'Falta actualizar el servidor para esta función.';
    }
    if (serverMessage.contains('invalid_count')) return 'Puedes crear de 1 a 50 códigos por vez.';
    if (serverMessage.contains('invalid_valid_days')) return 'El plazo para canjear debe ser de 1 a 3650 días.';
    if (serverMessage.contains('invalid_days')) return 'La duración debe ser de 1 a 3650 días.';
    if (serverMessage.contains('invalid_max_uses')) return 'Los usos por código deben ser de 1 a 1000.';
    if (serverMessage.contains('invalid_kind')) return 'Elige un plan válido: Pro o Pro Servicios.';
    if (serverMessage.contains('business_not_found')) return 'Ese negocio no existe o fue eliminado.';
    if (serverMessage.contains('invalid_amount')) return 'Revisa el valor del pago.';
    if (serverMessage.contains('invalid_method')) return 'Elige cómo te pagó.';
    if (serverMessage.contains('invalid_paid_on')) return 'Revisa la fecha del pago.';
    if (serverMessage.contains('invalid_request')) return 'Cierra esta ventana y vuelve a intentarlo.';
    if (serverMessage.contains('payment_not_found')) return 'Ese pago no se puede anular desde aquí.';
    if (serverMessage.contains('subscription_not_found')) return 'A ese plan no se le puede anotar un pago.';
    if (serverMessage.contains('invalid_price')) return 'Revisa el precio.';
    if (serverMessage.contains('invalid_setting')) return 'Ese ajuste no se puede cambiar desde aquí.';
    return 'No se pudo completar. Inténtalo de nuevo.';
  }
}

class ProAdminException implements Exception {
  final String message;

  const ProAdminException(this.message);

  @override
  String toString() => message;
}

List<Map<String, dynamic>> _maps(Object? v) => [for (final r in (v as List? ?? const [])) Map<String, dynamic>.from(r as Map)];

/// "+57 311 769 7927" o "3117697927" → "573117697927" para wa.me; null si no sirve
String? whatsappDigits(String? phone) {
  final d = (phone ?? '').replaceAll(RegExp(r'\D'), '');
  if (d.length < 10) return null;
  return d.length == 10 ? '57$d' : d;
}

/// Ficha de soporte de una cuenta
class AdminUserDetail {
  final String email;
  final String? name;
  final String? phone;
  final DateTime? createdAt;
  final DateTime? lastSignInAt;
  final DateTime? emailConfirmedAt;
  final String provider;
  final List<AdminUserBusiness> businesses;
  final List<Map<String, dynamic>> redemptions;
  final List<Map<String, dynamic>> payments;
  final List<Map<String, dynamic>> subscriptions;

  const AdminUserDetail({
    required this.email,
    this.name,
    this.phone,
    this.createdAt,
    this.lastSignInAt,
    this.emailConfirmedAt,
    this.provider = 'email',
    this.businesses = const [],
    this.redemptions = const [],
    this.payments = const [],
    this.subscriptions = const [],
  });

  String get providerLabel => switch (provider) {
        'google' => 'Google',
        'apple' => 'Apple',
        'facebook' => 'Facebook',
        _ => 'Correo',
      };

  factory AdminUserDetail.fromJson(Map<String, dynamic> j) {
    final a = Map<String, dynamic>.from(j['account'] as Map);
    return AdminUserDetail(
      email: a['email'] as String? ?? '',
      name: a['name'] as String?,
      phone: a['phone'] as String?,
      createdAt: _date(a['created_at']),
      lastSignInAt: _date(a['last_sign_in_at']),
      emailConfirmedAt: _date(a['email_confirmed_at']),
      provider: a['provider'] as String? ?? 'email',
      businesses: [for (final b in _maps(j['businesses'])) AdminUserBusiness.fromJson(b)],
      redemptions: _maps(j['redemptions']),
      payments: _maps(j['payments']),
      subscriptions: _maps(j['subscriptions']),
    );
  }
}

/// Un negocio de la cuenta, visto desde el panel
class AdminUserBusiness {
  final String id;
  final String name;
  final String role;
  final String? country;
  final bool pro;
  final DateTime? proUntil;
  final String? storeSlug;
  final bool storeEnabled;

  const AdminUserBusiness({
    required this.id,
    required this.name,
    required this.role,
    this.country,
    this.pro = false,
    this.proUntil,
    this.storeSlug,
    this.storeEnabled = false,
    this.services = false,
  });

  /// El plan es Pro Servicios (0.18.1: la tarjeta lo dice, no solo «Pro»)
  final bool services;

  String get planLabel => services ? 'Pro Servicios' : 'Pro';

  String get roleLabel => switch (role) {
        'OWNER' => 'Dueño',
        'ADMIN' => 'Administrador',
        _ => 'Cajero',
      };

  factory AdminUserBusiness.fromJson(Map<String, dynamic> j) {
    final pro = j['pro'] is Map ? Map<String, dynamic>.from(j['pro'] as Map) : const <String, dynamic>{};
    return AdminUserBusiness(
      id: j['id'] as String? ?? '',
      name: j['name'] as String? ?? '',
      role: j['role'] as String? ?? 'CASHIER',
      country: j['country'] as String?,
      pro: pro['active'] == true,
      proUntil: _date(pro['ends_at']),
      storeSlug: j['store_slug'] as String?,
      storeEnabled: j['store_enabled'] == true,
      services: pro['kind'] == 'services' || pro['services'] == true,
    );
  }
}

/// Cupos de sede de un negocio, vistos desde el panel (0.18.1)
class AdminBranchSlots {
  /// Sedes extra que puede tener (las de Pro Servicios más los cupos vigentes)
  final int allowance;

  /// Sedes extra abiertas hoy
  final int open;

  /// Cupos vigentes: cuántos y hasta cuándo
  final List<({int slots, DateTime endsAt})> slots;

  const AdminBranchSlots({required this.allowance, required this.open, this.slots = const []});

  factory AdminBranchSlots.fromJson(Map<String, dynamic> j) => AdminBranchSlots(
        allowance: (j['allowance'] as num?)?.toInt() ?? 0,
        open: (j['open'] as num?)?.toInt() ?? 0,
        slots: [
          for (final s in (j['slots'] as List? ?? const []))
            if (s is Map && _date(s['ends_at']) != null) (slots: (s['slots'] as num?)?.toInt() ?? 0, endsAt: _date(s['ends_at'])!),
        ],
      );
}

/// Salud de Stockealo: a quién conviene escribirle hoy
class AdminHealth {
  final List<Map<String, dynamic>> noCloud;
  final List<Map<String, dynamic>> expiring;
  final List<Map<String, dynamic>> failedPayments;
  final int inactive30d;
  final int dbBytes;
  final int dbLimitBytes;
  final int storageBytes;
  final int storageObjects;
  final int storageLimitBytes;

  /// Negocios con productos y sin ventas de verdad (0.17.0, bloque A)
  final List<Map<String, dynamic>> firstSalePending;

  const AdminHealth({
    this.noCloud = const [],
    this.expiring = const [],
    this.failedPayments = const [],
    this.inactive30d = 0,
    this.dbBytes = 0,
    this.dbLimitBytes = 0,
    this.storageBytes = 0,
    this.storageObjects = 0,
    this.storageLimitBytes = 0,
    this.firstSalePending = const [],
  });

  AdminHealth withFirstSalePending(List<Map<String, dynamic>> list) => AdminHealth(
        noCloud: noCloud,
        expiring: expiring,
        failedPayments: failedPayments,
        inactive30d: inactive30d,
        dbBytes: dbBytes,
        dbLimitBytes: dbLimitBytes,
        storageBytes: storageBytes,
        storageObjects: storageObjects,
        storageLimitBytes: storageLimitBytes,
        firstSalePending: list,
      );

  double get dbUse => dbLimitBytes == 0 ? 0 : dbBytes / dbLimitBytes;
  double get storageUse => storageLimitBytes == 0 ? 0 : storageBytes / storageLimitBytes;

  /// "14,2 MB", "2,5 MB", "1 GB"
  static String bytesLabel(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',')} GB';
    if (bytes >= 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',')} MB';
    if (bytes >= 1024) return '${(bytes / 1024).round()} KB';
    return '$bytes B';
  }

  bool get allGood => noCloud.isEmpty && expiring.isEmpty && failedPayments.isEmpty && firstSalePending.isEmpty;

  factory AdminHealth.fromJson(Map<String, dynamic> j) => AdminHealth(
        noCloud: _maps(j['no_cloud']),
        expiring: _maps(j['expiring']),
        failedPayments: _maps(j['failed_payments']),
        inactive30d: (j['inactive_30d'] as num?)?.toInt() ?? 0,
        dbBytes: _int((j['usage'] as Map?)?['db_bytes']),
        dbLimitBytes: _int((j['usage'] as Map?)?['db_limit_bytes']),
        storageBytes: _int((j['usage'] as Map?)?['storage_bytes']),
        storageObjects: _int((j['usage'] as Map?)?['storage_objects']),
        storageLimitBytes: _int((j['usage'] as Map?)?['storage_limit_bytes']),
      );
}
