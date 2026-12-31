import '../../products/models/pack.dart';
import '../../products/models/product.dart';
import '../../products/models/product_variant.dart';
import 'promotion.dart';

class CartItem {
  final Product product;
  final ProductVariant? variant;
  int quantity;
  double customUnitPrice;
  double? discountPercent;

  /// La promoción que aplica a esta línea (la pone [SellCart] según las vigentes)
  Promotion? promotion;

  /// Descuento solo de esta línea, en dinero (0.15.0). El precio unitario no cambia: así
  /// la venta guarda cuánto se descontó y la nube aplica el límite de descuento del rol.
  double lineDiscount = 0;

  /// El precio lo pone Vender (normal o por mayor, 0.17.0). Un precio cotizado o
  /// guardado a mano no se toca.
  final bool autoPrice;

  /// Se está cobrando con precio por mayor (lo pone [SellCart])
  bool wholesale = false;

  /// «Precio en esta venta» (0.18.11): el precio que se pidió a mano para esta venta;
  /// null = el de siempre. El producto no cambia. Si es más bajo, [unitPrice] sigue
  /// siendo el de lista y la diferencia va en [lineDiscount]: así la nube aplica el
  /// «Descuento máximo» del rol. Si es más alto, [unitPrice] pasa a ser ese.
  double? manualPrice;

  /// El precio con que llegó la línea si no lo pone Vender (cotización o en espera)
  late final double fixedPrice = customUnitPrice;

  /// Sin Pro (0.17.1): el precio por mayor que tendría esta línea con Pro, para mostrarlo
  /// en gris; no se cobra. Null si no llega a ningún escalón.
  double? wholesalePreview;

  /// Va por paquete (0.18.37): cuántas unidades trae; null = unidades sueltas.
  /// [quantity] siempre está en unidades y [unitPrice] es el del paquete entre las que trae.
  final int? packUnits;

  bool get isPack => packUnits != null;

  /// Cuántos paquetes van en la línea
  int get packCount => isPack ? quantity ~/ packUnits! : 0;

  /// Lo que sube o baja la línea de a uno: un paquete o una unidad
  int get step => packUnits ?? 1;

  CartItem({
    required this.product,
    this.variant,
    this.packUnits,
    this.quantity = 1,
    double? customUnitPrice,
    this.discountPercent,
    bool? autoPrice,
  })  : autoPrice = autoPrice ?? customUnitPrice == null,
        customUnitPrice = customUnitPrice ?? _normalPrice(product, variant, packUnits) {
    fixedPrice;
  }

  static double _normalPrice(Product p, ProductVariant? v, int? packUnits) =>
      packUnits != null && (p.packPrice ?? 0) > 0 ? p.packPrice! / packUnits : p.salePrice + (v?.additionalPrice ?? 0.0);

  /// Precio normal de una unidad (con lo que suma la talla o el color, o dentro de su paquete)
  double get basePrice => _normalPrice(product, variant, packUnits);

  String get displayName => variant != null ? '${product.name} (${variant!.label})' : product.name;

  int get availableStock => variant != null ? variant!.stock : product.stock;

  /// «Paquete de 10»
  String get packLabel => 'Paquete de $packUnits';

  /// Lo que vale una vez de lo que se lleva: el paquete completo o la unidad
  double get stepPrice => perStep(unitPrice);

  /// Un precio por unidad, dicho como se lleva: el del paquete completo o el mismo
  double perStep(double unit) => isPack ? Pack.money(unit * packUnits!) : unit;

  double get unitPrice => customUnitPrice;
  double get unitCost => product.purchasePrice;

  /// Por paquete se redondea a centavos: 3 × (10.000 / 3) son 10.000 exactos
  double _lineTotal(double unit) => isPack ? Pack.money(quantity * unit) : quantity * unit;

  double get originalSubtotal => _lineTotal(basePrice);
  double get subtotal => _lineTotal(unitPrice);
  double get totalCost => quantity * unitCost;
  double get netProfit => subtotal - totalCost;
  double get itemSavings => originalSubtotal - subtotal;

  /// Lo que descuenta la promoción en esta línea
  double get promoDiscount => promotion?.discountFor(unitPrice, quantity) ?? 0;

  /// Con «Precio en esta venta»: lo que se cobra por unidad
  double get chargedUnitPrice => quantity <= 0 ? unitPrice : (subtotal - lineDiscount) / quantity;

  /// Lo que se cobra por la línea con la promoción y su descuento
  double get netSubtotal => (subtotal - promoDiscount - lineDiscount).clamp(0, double.infinity).toDouble();
}
