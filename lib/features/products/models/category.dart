class Category {
  final String id;
  final String businessId;
  final String name;
  final String? colorHex;

  /// Clave del ícono (0.16.8, ver category_icons.dart); null = sin elegir
  final String? icon;

  /// «Avisar cuando quede poco» para todos sus productos (0.18.12). Encendido por defecto
  final bool stockAlert;

  Category({
    required this.id,
    this.businessId = 'default_business',
    required this.name,
    this.colorHex,
    this.icon,
    this.stockAlert = true,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'business_id': businessId,
      'name': name,
      'color_hex': colorHex,
      'icon': icon,
      'stock_alert': stockAlert ? 1 : 0,
    };
  }

  factory Category.fromMap(Map<String, dynamic> map) {
    return Category(
      id: map['id'] as String,
      businessId: map['business_id'] as String? ?? 'default_business',
      name: map['name'] as String,
      colorHex: map['color_hex'] as String?,
      icon: map['icon'] as String?,
      stockAlert: map['stock_alert'] != 0 && map['stock_alert'] != false,
    );
  }
}
