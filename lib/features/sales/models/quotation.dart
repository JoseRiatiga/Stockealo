import '../../products/models/pack.dart';

class QuotationItem {
  final String id;
  final String quotationId;
  final String productId;
  final String productName;
  final int quantity;
  final double unitPrice;
  final double subtotal;
  final String? variantId;
  final String? variantName;

  /// Se cotizó por paquete (0.18.37): cuántas unidades trae. [quantity] va en unidades
  final int? packUnits;

  QuotationItem({
    required this.id,
    required this.quotationId,
    required this.productId,
    required this.productName,
    required this.quantity,
    required this.unitPrice,
    required this.subtotal,
    this.variantId,
    this.variantName,
    this.packUnits,
  });

  /// La línea como se le dice al cliente: «2 × Jabón · paquete de 10»
  ({int count, String name, double unitPrice}) asSold(String name) =>
      Pack.line(quantity: quantity, name: name, unitPrice: unitPrice, packUnits: packUnits);

  Map<String, dynamic> toMap() => {
    'id': id,
    'quotation_id': quotationId,
    'product_id': productId,
    'product_name': productName,
    'quantity': quantity,
    'unit_price': unitPrice,
    'subtotal': subtotal,
    'variant_id': variantId,
    'variant_name': variantName,
    'pack_units': packUnits,
  };

  factory QuotationItem.fromMap(Map<String, dynamic> map) => QuotationItem(
    id: map['id'] as String,
    quotationId: map['quotation_id'] as String,
    productId: map['product_id'] as String,
    productName: map['product_name'] as String,
    quantity: (map['quantity'] as num).toInt(),
    unitPrice: (map['unit_price'] as num).toDouble(),
    subtotal: (map['subtotal'] as num).toDouble(),
    variantId: map['variant_id'] as String?,
    variantName: map['variant_name'] as String?,
    packUnits: (map['pack_units'] as num?)?.toInt(),
  );
}

class Quotation {
  final String id;
  final String businessId;
  final String quotationNumber;
  final String? customerName;
  final String? customerPhone;
  final double totalAmount;
  final double discountAmount;
  final String? notes;
  final String status; // 'PENDIENTE' | 'FACTURADA' | 'VENCIDA'
  final DateTime? validUntil;
  final DateTime createdAt;
  final String? sellerName;
  final List<QuotationItem> items;

  /// De dónde vino el pedido (0.13.4): [sourceLocal], [sourceWhatsApp] o [sourceStore]
  final String source;

  static const sourceLocal = 'LOCAL';
  static const sourceWhatsApp = 'WHATSAPP';
  static const sourceStore = 'TIENDA';

  bool get fromStore => source == sourceStore;

  /// Cuándo se abrió (pedidos de la tienda): sin abrir lleva la marca «Nuevo»
  final DateTime? openedAt;

  /// Entrega que eligió el cliente en la tienda (0.18.22): [pickup], [shipping] o null
  final String? deliveryMethod;
  final String? deliveryAddress;

  /// Costo del domicilio del pedido; null = se acuerda por WhatsApp
  final double? deliveryFee;

  static const pickup = 'RECOGE';
  static const shipping = 'ENVIO';
  bool get isShipping => deliveryMethod == shipping;

  /// Lo tiene apartado otro equipo (0.18.27): su marca, el correo de quién y desde cuándo.
  /// Correo y hora son null si no se sabe.
  final String? heldMark;
  final String? heldBy;
  final DateTime? heldAt;

  bool get isHeld => fromStore && heldMark != null && status == 'PENDIENTE';

  bool get isNew => fromStore && openedAt == null && status == 'PENDIENTE' && !isHeld;

  /// Ya pasó la fecha y nadie la confirmó (los pedidos de la tienda vencen a los 7 días)
  bool get isExpired => status == 'PENDIENTE' && validUntil != null && DateTime.now().isAfter(validUntil!);

  Quotation({
    required this.id,
    required this.businessId,
    required this.quotationNumber,
    this.customerName,
    this.customerPhone,
    required this.totalAmount,
    this.discountAmount = 0.0,
    this.notes,
    this.status = 'PENDIENTE',
    this.validUntil,
    required this.createdAt,
    this.sellerName,
    this.items = const [],
    this.source = sourceLocal,
    this.openedAt,
    this.deliveryMethod,
    this.deliveryAddress,
    this.deliveryFee,
    this.heldMark,
    this.heldBy,
    this.heldAt,
  });

  Map<String, dynamic> toMap() => {
    'id': id,
    'business_id': businessId,
    'quotation_number': quotationNumber,
    'customer_name': customerName,
    'customer_phone': customerPhone,
    'total_amount': totalAmount,
    'discount_amount': discountAmount,
    'notes': notes,
    'status': status,
    'valid_until': validUntil?.toIso8601String(),
    'created_at': createdAt.toIso8601String(),
    'seller_name': sellerName,
    'source': source,
    'delivery_method': deliveryMethod,
    'delivery_address': deliveryAddress,
    'delivery_fee': deliveryFee,
  };

  factory Quotation.fromMap(Map<String, dynamic> map, [List<QuotationItem> items = const []]) => Quotation(
    id: map['id'] as String,
    businessId: map['business_id'] as String,
    quotationNumber: map['quotation_number'] as String,
    customerName: map['customer_name'] as String?,
    customerPhone: map['customer_phone'] as String?,
    totalAmount: (map['total_amount'] as num).toDouble(),
    discountAmount: (map['discount_amount'] as num?)?.toDouble() ?? 0.0,
    notes: map['notes'] as String?,
    status: map['status'] as String? ?? 'PENDIENTE',
    validUntil: map['valid_until'] != null ? DateTime.tryParse(map['valid_until'] as String) : null,
    createdAt: DateTime.parse(map['created_at'] as String),
    sellerName: map['seller_name'] as String?,
    items: items,
    source: map['source'] as String? ?? sourceLocal,
    openedAt: DateTime.tryParse('${map['opened_at'] ?? ''}'),
    deliveryMethod: map['delivery_method'] as String?,
    deliveryAddress: map['delivery_address'] as String?,
    deliveryFee: (map['delivery_fee'] as num?)?.toDouble(),
    heldMark: map['held_mark'] as String?,
    heldBy: map['held_by'] as String?,
    heldAt: DateTime.tryParse('${map['held_at'] ?? ''}'),
  );
}
