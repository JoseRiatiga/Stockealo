import '../../../core/utils/business_clock.dart';
import '../../products/models/pack.dart';

class Sale {
  final String id;
  final String businessId;
  final String productId;
  final String productName;
  final String? productPhotoPath;
  final int quantity;
  final double unitPrice;
  final double unitCost;
  final double totalAmount;
  final double netProfit;
  /// Código de [PaymentMethod] (EFECTIVO, NEQUI, TRANSFERENCIA, TARJETA, FIADO o MIXTO)
  final String paymentMethod;
  final String? customerName;
  final String? sellerName;
  final DateTime date;
  final bool isSynced;
  final String? variantId;
  final String? variantName;

  /// Se vendió por paquete (0.18.37): cuántas unidades trae. [quantity] y [unitPrice]
  /// siempre van por unidad; null = unidades sueltas
  final int? packUnits;

  bool get isPack => Pack.valid(packUnits) && quantity % packUnits! == 0;

  /// Cuántos paquetes completos van en la línea
  int get packCount => isPack ? quantity ~/ packUnits! : 0;

  /// La línea como se le dice al cliente: «2 × Jabón · paquete de 10»
  ({int count, String name, double unitPrice}) asSold(String name, [double? price]) =>
      Pack.line(quantity: quantity, name: name, unitPrice: price ?? unitPrice, packUnits: packUnits);

  /// Línea de servicio (lavado, corte...): no tiene producto (productId vacío)
  final String? serviceId;
  final String? workOrderId;

  /// Empleados que hicieron el servicio (lista JSON de ids)
  final String? staffIds;

  /// Número de la venta (todas las líneas de una misma venta lo comparten)
  final String? invoiceNumber;

  /// Anulada: sigue en el historial, pero no cuenta en totales, caja ni reportes
  final DateTime? voidedAt;
  final String? voidReason;
  final String? voidedBy;

  /// Pago mixto: cuánto entró por cada medio en esta línea (JSON)
  final String? paymentSplit;

  /// Promoción que se aplicó a la línea (0.13.4) y cuánto descontó
  final String? promotionId;
  final String? promotionName;
  final double promotionDiscount;

  /// Lo que se bajó a mano en esta línea (0.18.11): «Precio en esta venta» o el
  /// descuento de la línea. No incluye promoción ni la parte del ajuste del total.
  final double lineDiscount;

  /// Precio por unidad que se cobró en la línea, sin contar el ajuste del total
  double get chargedUnitPrice => quantity == 0 ? unitPrice : unitPrice - lineDiscount / quantity;

  /// «Por entregar» (0.13.4): null = se lo llevó; 'PENDIENTE' o 'ENTREGADO'
  final String? deliveryStatus;

  /// Cómo se entrega: «Lo recoge después» o la dirección del envío
  final String? deliveryNote;
  final DateTime? deliveredAt;

  /// Costo del domicilio (0.18.22): es del domiciliario. Va en la primera línea del
  /// comprobante y ninguna suma de ventas, ganancia o caja lo cuenta
  final double deliveryFee;

  /// Cuándo se cobró un «Paga al recibir» (0.18.22); null = se cobró al vender
  final DateTime? paidAt;

  /// Devolución (0.15.0): la venta de la que se devolvió; la cantidad y el total van en
  /// negativo, con el mismo medio de pago, así la caja y los reportes se ajustan solos
  final String? returnOf;

  /// Sede de la venta (0.18.0); null = Principal
  final String? branchId;

  /// Transferencia (0.18.12): de qué banco vino y la referencia del comprobante.
  /// Opcionales; se repiten en todas las líneas de la venta
  final String? transferBank;
  final String? transferRef;
  bool get isReturn => returnOf != null;

  /// «Cambiar por otra talla» (0.18.29): el número de la venta original. Lo llevan la que
  /// volvió y la que se llevó; se lee de la nota de la venta
  final String? exchangeOf;
  bool get isExchange => exchangeOf != null;

  static const toDeliver = 'PENDIENTE';
  static const delivered = 'ENTREGADO';

  bool get pendingDelivery => deliveryStatus == toDeliver && !isVoided && !fullyReturned;

  /// Cómo se escribe la entrega en [deliveryNote] (0.18.22): «Envío: dirección · Cel.
  /// 300…» o «Lo recoge después · Cel. 300…». Es texto para que cualquier versión de la
  /// app lo muestre tal cual.
  static String deliveryNoteFor({String? address, String? phone}) {
    final a = address?.trim() ?? '', p = phone?.trim() ?? '';
    return '${address == null ? 'Lo recoge después' : 'Envío${a.isEmpty ? '' : ': $a'}'}${p.isEmpty ? '' : ' · Cel. $p'}';
  }

  static final _phoneInNote = RegExp(r' · Cel\. ([+\d][\d ()-]*)$');

  /// ¿Va por domicilio?
  bool get isShipping => deliveryNote?.startsWith('Envío') ?? false;

  /// La dirección del domicilio, sin el celular
  String get shippingAddress =>
      isShipping ? deliveryNote!.replaceFirst(_phoneInNote, '').replaceFirst(RegExp(r'^Envío:?\s*'), '').trim() : '';

  /// El celular de quien recibe
  String? get deliveryPhone => _phoneInNote.firstMatch(deliveryNote ?? '')?.group(1)?.trim();

  bool get isService => serviceId != null || productId.isEmpty;

  /// Nombre de hoy del producto (0.16.8, decisión D1): solo se llena al leer de la
  /// base con el producto; no se guarda
  final String? currentName;

  /// Placa del vehículo si se cobró en Servicios (0.18.22): también solo al leer, de su orden
  final String? plate;

  /// Cuántas unidades de esta línea ya se devolvieron (0.18.23); solo al leer, no se guarda
  final int returned;

  /// Lo que todavía se queda el cliente
  int get quantityLeft => quantity - returned;

  /// Se devolvió todo: ya no hay nada que entregar
  bool get fullyReturned => returned > 0 && quantityLeft <= 0;

  /// Para listas y reportes: el nombre de hoy. El recibo usa [productName], el del día
  String get listName => (currentName ?? '').trim().isNotEmpty ? currentName!.trim() : productName;
  bool get isVoided => voidedAt != null;

  Sale({
    required this.id,
    this.businessId = 'default_business',
    required this.productId,
    required this.productName,
    this.productPhotoPath,
    required this.quantity,
    required this.unitPrice,
    required this.unitCost,
    required this.totalAmount,
    required this.netProfit,
    required this.paymentMethod,
    this.customerName,
    this.sellerName,
    required this.date,
    this.isSynced = false,
    this.variantId,
    this.variantName,
    this.packUnits,
    this.serviceId,
    this.workOrderId,
    this.staffIds,
    this.invoiceNumber,
    this.voidedAt,
    this.voidReason,
    this.voidedBy,
    this.paymentSplit,
    this.promotionId,
    this.promotionName,
    this.promotionDiscount = 0,
    this.lineDiscount = 0,
    this.deliveryStatus,
    this.deliveryNote,
    this.deliveredAt,
    this.deliveryFee = 0,
    this.paidAt,
    this.returnOf,
    this.branchId,
    this.transferBank,
    this.transferRef,
    this.currentName,
    this.plate,
    this.returned = 0,
    this.exchangeOf,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'business_id': businessId,
      'product_id': productId.isEmpty ? null : productId,
      'product_name': productName,
      'product_photo_path': productPhotoPath,
      'quantity': quantity,
      'unit_price': unitPrice,
      'unit_cost': unitCost,
      'total_amount': totalAmount,
      'net_profit': netProfit,
      'payment_method': paymentMethod,
      'customer_name': customerName,
      'seller_name': sellerName,
      'date': date.toIso8601String(),
      'is_synced': isSynced ? 1 : 0,
      'variant_id': variantId,
      'variant_name': variantName,
      if (packUnits != null) 'pack_units': packUnits,
      'service_id': serviceId,
      'work_order_id': workOrderId,
      'staff_ids': staffIds,
      'invoice_number': invoiceNumber,
      'voided_at': voidedAt?.toIso8601String(),
      'void_reason': voidReason,
      'voided_by': voidedBy,
      'payment_split': paymentSplit,
      'promotion_id': promotionId,
      'promotion_name': promotionName,
      'promotion_discount': promotionDiscount,
      if (lineDiscount > 0) 'line_discount': lineDiscount,
      'delivery_status': deliveryStatus,
      'delivery_note': deliveryNote,
      'delivered_at': deliveredAt?.toIso8601String(),
      if (deliveryFee > 0) 'delivery_fee': deliveryFee,
      if (paidAt != null) 'paid_at': paidAt!.toIso8601String(),
      'return_of': returnOf,
      'branch_id': branchId,
      if ((transferBank ?? '').isNotEmpty) 'transfer_bank': transferBank,
      if ((transferRef ?? '').isNotEmpty) 'transfer_ref': transferRef,
    };
  }

  factory Sale.fromMap(Map<String, dynamic> map) {
    return Sale(
      id: map['id'] as String,
      businessId: map['business_id'] as String? ?? 'default_business',
      productId: map['product_id'] as String? ?? '',
      productName: map['product_name'] as String,
      productPhotoPath: map['product_photo_path'] as String?,
      quantity: (map['quantity'] as num).toInt(),
      unitPrice: (map['unit_price'] as num).toDouble(),
      unitCost: (map['unit_cost'] as num).toDouble(),
      totalAmount: (map['total_amount'] as num).toDouble(),
      netProfit: (map['net_profit'] as num).toDouble(),
      paymentMethod: map['payment_method'] as String,
      customerName: map['customer_name'] as String?,
      sellerName: map['seller_name'] as String?,
      date: BusinessClock.parseWall(map['date'])!,
      isSynced: (map['is_synced'] as int?) == 1,
      variantId: map['variant_id'] as String?,
      variantName: map['variant_name'] as String?,
      packUnits: (map['pack_units'] as num?)?.toInt(),
      serviceId: map['service_id'] as String?,
      workOrderId: map['work_order_id'] as String?,
      staffIds: map['staff_ids'] as String?,
      invoiceNumber: map['invoice_number'] as String?,
      voidedAt: BusinessClock.parseWall(map['voided_at']),
      voidReason: map['void_reason'] as String?,
      voidedBy: map['voided_by'] as String?,
      paymentSplit: map['payment_split'] as String?,
      promotionId: map['promotion_id'] as String?,
      promotionName: map['promotion_name'] as String?,
      promotionDiscount: (map['promotion_discount'] as num?)?.toDouble() ?? 0,
      lineDiscount: (map['line_discount'] as num?)?.toDouble() ?? 0,
      deliveryStatus: map['delivery_status'] as String?,
      deliveryNote: map['delivery_note'] as String?,
      deliveredAt: BusinessClock.parseWall(map['delivered_at']),
      deliveryFee: (map['delivery_fee'] as num?)?.toDouble() ?? 0,
      paidAt: BusinessClock.parseWall(map['paid_at']),
      returnOf: map['return_of'] as String?,
      branchId: map['branch_id'] as String?,
      transferBank: map['transfer_bank'] as String?,
      transferRef: map['transfer_ref'] as String?,
    );
  }
}
