import 'dart:convert';

import '../../../core/utils/countries.dart';

class Business {
  final String id;
  final String userId;
  final String name;
  final String currency;

  /// Código ISO del país (prefijo telefónico, medios de pago, consejos de Stocky)
  final String country;

  /// Zona horaria elegida (0.16.6): solo en países con varias; null = la del país.
  /// La que manda es [zone].
  final String? timeZone;

  /// Ícono elegido al crear el negocio (clave de BusinessIcons) y color "#RRGGBB"
  final String? icon;
  final String? color;

  /// Logo propio en Supabase Storage (opcional)
  final String? logoUrl;

  /// Arqueo de caja activado (opcional; apagado por defecto)
  final bool cashRegisterEnabled;

  /// El negocio ofrece servicios (lavadero, barbería, taller): tablero y empleados
  final bool servicesEnabled;

  /// Plantilla de servicios del negocio: ver ServiceTemplate
  final String? serviceType;

  /// Mensajes por fase de Servicios (JSON); null = los de la plantilla
  final String? serviceMessages;

  /// Horario de trabajo de los empleados (JSON de [WorkSchedule]); null = sin horario
  final String? servicesSchedule;
  final String? description;

  /// Datos del tiquete (0.15.0): JSON de TicketInfo; null = el tiquete de siempre
  final String? ticketInfo;

  /// Cada cuántos días cierra la caja (0.18.16): 1 = cada día, 7 = cada semana
  final int cashCloseDays;

  /// «Avisos de stock» en todo el negocio (0.18.37). La regla está en [StockAlerts]
  final bool stockAlerts;
  final DateTime createdAt;
  final bool isSynced;
  final bool isDeleted;
  final DateTime? deletedAt;

  Business({
    required this.id,
    required this.userId,
    required this.name,
    this.currency = 'COP',
    this.country = 'CO',
    this.timeZone,
    this.icon,
    this.color,
    this.logoUrl,
    this.cashRegisterEnabled = false,
    this.servicesEnabled = false,
    this.serviceType,
    this.serviceMessages,
    this.servicesSchedule,
    this.description,
    this.ticketInfo,
    this.cashCloseDays = 1,
    this.stockAlerts = true,
    required this.createdAt,
    this.isSynced = false,
    this.isDeleted = false,
    this.deletedAt,
  });

  /// Días restantes en la papelera antes de la eliminación definitiva (máximo 7 días)
  int get daysRemainingInTrash {
    if (deletedAt == null) return 7;
    final diff = DateTime.now().difference(deletedAt!);
    final remaining = 7 - diff.inDays;
    return remaining < 0 ? 0 : remaining;
  }

  /// Código de invitación corto de 8 caracteres para vincular colaboradores (ej. '6CC1-4831')
  String get inviteCode {
    final clean = id.replaceAll('-', '').toUpperCase();
    if (clean.length >= 8) {
      return '${clean.substring(0, 4)}-${clean.substring(4, 8)}';
    }
    return clean;
  }

  /// La zona horaria del negocio: la elegida o la de su país (0.16.6)
  String get zone => countryByCode(country).timeZone(timeZone);

  Business copyWith({
    String? id,
    String? userId,
    String? name,
    String? currency,
    String? country,
    String? timeZone,
    String? icon,
    String? color,
    String? logoUrl,
    bool? cashRegisterEnabled,
    bool? servicesEnabled,
    String? serviceType,
    String? serviceMessages,
    String? servicesSchedule,
    String? description,
    String? ticketInfo,
    int? cashCloseDays,
    bool? stockAlerts,
    DateTime? createdAt,
    bool? isSynced,
    bool? isDeleted,
    DateTime? deletedAt,
  }) {
    return Business(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      name: name ?? this.name,
      currency: currency ?? this.currency,
      country: country ?? this.country,
      timeZone: timeZone ?? this.timeZone,
      icon: icon ?? this.icon,
      color: color ?? this.color,
      logoUrl: logoUrl ?? this.logoUrl,
      cashRegisterEnabled: cashRegisterEnabled ?? this.cashRegisterEnabled,
      servicesEnabled: servicesEnabled ?? this.servicesEnabled,
      serviceType: serviceType ?? this.serviceType,
      serviceMessages: serviceMessages ?? this.serviceMessages,
      servicesSchedule: servicesSchedule ?? this.servicesSchedule,
      description: description ?? this.description,
      ticketInfo: ticketInfo ?? this.ticketInfo,
      cashCloseDays: cashCloseDays ?? this.cashCloseDays,
      stockAlerts: stockAlerts ?? this.stockAlerts,
      createdAt: createdAt ?? this.createdAt,
      isSynced: isSynced ?? this.isSynced,
      isDeleted: isDeleted ?? this.isDeleted,
      deletedAt: deletedAt ?? this.deletedAt,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'user_id': userId,
      'name': name,
      'currency': currency,
      'country': country,
      'time_zone': timeZone,
      'icon': icon,
      'color': color,
      'logo_url': logoUrl,
      'cash_register_enabled': cashRegisterEnabled ? 1 : 0,
      'services_enabled': servicesEnabled ? 1 : 0,
      'service_type': serviceType,
      'service_messages': serviceMessages,
      'services_schedule': servicesSchedule,
      'description': description,
      'ticket_info': ticketInfo,
      'cash_close_days': cashCloseDays,
      'stock_alerts': stockAlerts ? 1 : 0,
      'created_at': createdAt.toIso8601String(),
      'is_synced': isSynced ? 1 : 0,
      'is_deleted': isDeleted ? 1 : 0,
      'deleted_at': deletedAt?.toIso8601String(),
    };
  }

  factory Business.fromMap(Map<String, dynamic> map) {
    return Business(
      id: map['id'] as String,
      userId: map['user_id'] as String? ?? 'default_user',
      name: map['name'] as String,
      currency: map['currency'] as String? ?? 'COP',
      country: map['country'] as String? ?? 'CO',
      timeZone: map['time_zone'] as String?,
      icon: map['icon'] as String?,
      color: map['color'] as String?,
      logoUrl: map['logo_url'] as String?,
      // En SQLite es 0/1; en la nube, booleano
      cashRegisterEnabled: map['cash_register_enabled'] == true || map['cash_register_enabled'] == 1,
      servicesEnabled: map['services_enabled'] == true || map['services_enabled'] == 1,
      serviceType: map['service_type'] as String?,
      serviceMessages: map['service_messages'] is String || map['service_messages'] == null
          ? map['service_messages'] as String?
          : jsonEncode(map['service_messages']),
      servicesSchedule: map['services_schedule'] as String?,
      description: map['description'] as String?,
      ticketInfo: map['ticket_info'] as String?,
      cashCloseDays: (map['cash_close_days'] as num?)?.toInt() == 7 ? 7 : 1,
      stockAlerts: map['stock_alerts'] != 0 && map['stock_alerts'] != false,
      createdAt: DateTime.parse(map['created_at'] as String),
      isSynced: (map['is_synced'] as int?) == 1,
      isDeleted: (map['is_deleted'] as int? ?? 0) == 1,
      deletedAt: map['deleted_at'] != null ? DateTime.tryParse(map['deleted_at'] as String) : null,
    );
  }
}
