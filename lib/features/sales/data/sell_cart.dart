import 'dart:math' as math;
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;

import '../../../core/database/app_database.dart';
import '../../products/data/product_repository.dart';

import '../../products/models/price_tier.dart';
import '../../products/models/product.dart';
import '../../products/models/product_variant.dart';
import '../models/cart_item.dart';
import '../models/promotion.dart';
import '../../../core/utils/business_clock.dart';

/// Una venta que se dejó «para después» (el cliente fue por algo y se atiende a otro)
class HeldSale {
  final List<CartItem> lines;
  final double discount;
  final String customer;
  final DateTime at;

  HeldSale({required this.lines, required this.discount, required this.customer, required this.at});

  double get total => (lines.fold<double>(0, (s, l) => s + l.netSubtotal) - discount).clamp(0, double.infinity);
  int get units => lines.fold<int>(0, (s, l) => s + l.quantity);
}

/// LA cuenta que se está cobrando en Vender. Vive mientras la app está abierta: si
/// la persona va a otro lugar y vuelve, la venta sigue ahí. Desde otras pantallas
/// (detalle de un producto, buscador) se agregan productos con [add].
class SellCart extends ChangeNotifier {
  SellCart._();
  static final SellCart instance = SellCart._();

  final List<CartItem> lines = [];
  final List<HeldSale> held = [];

  /// Negocio de las ventas en espera cargadas (0.15.0: se guardan en el celular)
  String? businessId;

  /// Descuento a toda la venta, en dinero
  double discount = 0;

  /// Venta de práctica (0.17.0, bloque A): Vender muestra el recibo sin guardar nada
  bool practice = false;

  /// Empieza la primera venta con [product] ya puesto, de verdad o de práctica.
  /// Devuelve el aviso si no se pudo agregar (sin stock).
  String? startFirstSale(Product product, {bool practice = false, ProductVariant? variant}) {
    if (lines.isNotEmpty && !this.practice) {
      held.add(HeldSale(lines: List.of(lines), discount: discount, customer: customer, at: appNow()));
      _saveHeld();
    }
    lines.clear();
    discount = 0;
    customer = '';
    this.practice = practice;
    final problem = add(product, variant);
    notifyListeners();
    return problem;
  }

  void endPractice() {
    if (!practice) return;
    practice = false;
    lines.clear();
    discount = 0;
    customer = '';
    notifyListeners();
  }

  /// Promociones vigentes del negocio: se aplican solas a cada línea (0.13.4)
  List<Promotion> promotions = const [];

  void setPromotions(List<Promotion> list) {
    promotions = list;
    _applyPromotions();
    notifyListeners();
  }

  /// Precios al por mayor encendidos (0.17.0: solo con Pro; Vender lo pone)
  bool wholesaleEnabled = false;

  void setWholesale(bool value) {
    if (wholesaleEnabled == value) return;
    wholesaleEnabled = value;
    _applyPromotions();
    notifyListeners();
  }

  /// Precio por cantidad y promociones (0.17.0). En una línea con escalón alcanzado se
  /// queda lo mejor para el cliente: el precio por mayor (sin promoción) o el precio
  /// normal con la promoción; no se suman los dos.
  void _applyPromotions() {
    final now = appNow();
    for (final l in lines) {
      Promotion? promoAt(double price) => Promotion.best(promotions,
          productId: l.product.id, category: l.product.category, unitPrice: price, quantity: l.quantity, at: now);
      l.wholesalePreview = null;
      if (!l.autoPrice) {
        l.customUnitPrice = l.fixedPrice;
        l.wholesale = false;
        l.promotion = l.isPack ? null : promoAt(l.unitPrice);
        _applyManualPrice(l);
        continue;
      }
      // El paquete tiene su precio (0.18.37): ni promoción ni precio por cantidad
      if (l.isPack) {
        l.customUnitPrice = l.basePrice;
        l.wholesale = false;
        l.promotion = null;
        _applyManualPrice(l);
        continue;
      }
      final base = l.basePrice;
      final reached = PriceTier.forQuantity(l.product.priceTiers, l.quantity);
      // Sin Pro: se cobra el precio normal y solo se muestra lo que pasaría con Pro
      if (!wholesaleEnabled && reached != null) {
        final would = reached.price + (l.variant?.additionalPrice ?? 0.0);
        if (would < base) l.wholesalePreview = would;
      }
      final tier = wholesaleEnabled ? reached : null;
      final promo = promoAt(base);
      final withPromo = l.quantity * base - (promo?.discountFor(base, l.quantity) ?? 0);
      final tierPrice = tier == null ? null : tier.price + (l.variant?.additionalPrice ?? 0.0);
      if (tierPrice != null && tierPrice < base && l.quantity * tierPrice <= withPromo) {
        l.customUnitPrice = tierPrice;
        l.wholesale = true;
        l.promotion = null;
      } else {
        l.customUnitPrice = base;
        l.wholesale = false;
        l.promotion = promo;
      }
      _applyManualPrice(l);
    }
  }

  /// «Precio en esta venta» (0.18.11): reemplaza precio por mayor y promoción. Más bajo
  /// que el de lista = descuento de la línea; más alto = ese pasa a ser el precio.
  static void _applyManualPrice(CartItem l) {
    final manual = l.manualPrice;
    if (manual == null) return;
    l.promotion = null;
    l.wholesale = false;
    if (manual >= l.customUnitPrice) {
      l.customUnitPrice = manual;
      l.lineDiscount = 0;
    } else {
      l.lineDiscount = ((l.customUnitPrice - manual) * l.quantity).roundToDouble();
    }
  }

  /// Pone el precio de una línea solo para esta venta; null lo quita (0.18.11)
  void setLinePrice(int index, double? price) {
    if (index < 0 || index >= lines.length) return;
    final l = lines[index];
    l.manualPrice = price == null ? null : math.max(0, price).toDouble();
    l.lineDiscount = 0;
    _fitDiscount();
    notifyListeners();
  }

  /// Se sabe el costo de todo lo que hay en la cuenta (para «Máximo sin perder»)
  bool get knowsCost => lines.isNotEmpty && lines.every((l) => l.unitCost > 0);

  /// Lo que descuentan las promociones en toda la cuenta
  double get promoDiscount => lines.fold<double>(0, (s, l) => s + l.promoDiscount);
  String customer = '';

  bool get isEmpty => lines.isEmpty;
  int get units => lines.fold<int>(0, (s, l) => s + l.quantity);
  double get subtotal => lines.fold<double>(0, (s, l) => s + l.subtotal);
  /// Descuentos de cada línea (0.15.0)
  double get lineDiscounts => lines.fold<double>(0, (s, l) => s + l.lineDiscount);

  /// Todo lo descontado a mano: por línea y a toda la venta (las promociones no cuentan)
  double get manualDiscount => lineDiscounts + discount;

  double get total => (subtotal - promoDiscount - lineDiscounts - discount).clamp(0, double.infinity);
  double get cost => lines.fold<double>(0, (s, l) => s + l.totalCost);

  /// El descuento más alto sin vender por debajo del costo
  double get maxSafeDiscount => (subtotal - promoDiscount - lineDiscounts - cost).clamp(0, double.infinity);

  /// Descuento de una línea, en dinero (0.15.0); 0 lo quita
  void setLineDiscount(int index, double amount) {
    if (index < 0 || index >= lines.length) return;
    final l = lines[index];
    // Un descuento reemplaza al «Precio en esta venta»
    if (l.manualPrice != null) {
      l.manualPrice = null;
      _applyPromotions();
    }
    final max = (l.subtotal - l.promoDiscount).clamp(0, double.infinity).toDouble();
    l.lineDiscount = amount.clamp(0, max).toDouble();
    _fitDiscount();
    notifyListeners();
  }

  /// Con ese descuento la venta deja pérdida
  bool get hasLoss => lines.isNotEmpty && total < cost - 0.5;
  double get loss => (cost - total).clamp(0, double.infinity);

  /// Unidades del producto (y su talla) que ya van en la cuenta, sueltas y en paquetes.
  /// [except] no se cuenta: es la línea que se está cambiando
  int unitsOf(Product product, [ProductVariant? variant, CartItem? except]) => lines.fold(
      0, (s, l) => s + (l.product.id == product.id && l.variant?.id == variant?.id && !identical(l, except) ? l.quantity : 0));

  /// Agrega una unidad. Devuelve el aviso si no se puede (sin stock o ya están todas).
  String? add(Product product, [ProductVariant? variant]) => _add(product, variant, null);

  /// Agrega un paquete completo (0.18.37). Si el paquete no tiene precio propio, van sus
  /// unidades sueltas, al precio de la unidad.
  String? addPack(Product product) => _add(product, null, product.sellsPack ? product.packUnits : null, units: product.hasPack ? product.packUnits! : 1);

  String? _add(Product product, ProductVariant? variant, int? packUnits, {int units = 1}) {
    final available = variant?.stock ?? product.stock;
    final name = variant == null ? product.name : '${product.name} (${variant.label})';
    if (product.isSupply) return '$name es un insumo: no se vende';
    if (available <= 0) return '$name no tiene stock';
    final step = packUnits ?? units;
    if (unitsOf(product, variant) + step > available) {
      return step == 1 ? 'Solo hay $available de $name' : 'No alcanza para otro paquete de $name: hay $available';
    }
    final i = lines.indexWhere((l) => l.product.id == product.id && l.variant?.id == variant?.id && l.packUnits == packUnits);
    if (i >= 0) {
      lines[i].quantity += step;
    } else {
      lines.add(CartItem(product: product, variant: variant, packUnits: packUnits, quantity: step));
    }
    _fitDiscount();
    notifyListeners();
    return null;
  }

  /// Cambia la cantidad de una línea, en unidades (0 la quita). Devuelve el aviso si no
  /// hay tantas, contando lo que va en otra línea del mismo producto (0.18.37).
  String? setQuantity(int index, int quantity) {
    if (index < 0 || index >= lines.length) return null;
    final line = lines[index];
    if (quantity <= 0) {
      lines.removeAt(index);
    } else if (quantity + unitsOf(line.product, line.variant, line) > line.availableStock) {
      return 'Solo hay ${line.availableStock} de ${line.displayName}';
    } else {
      line.quantity = quantity;
    }
    _fitDiscount();
    notifyListeners();
    return null;
  }

  void setDiscount(double value) {
    // Tope: lo que queda después de promociones y descuentos de línea (0.16.6, hallazgo 8)
    discount = value.clamp(0, math.max(0, subtotal - promoDiscount - lineDiscounts)).toDouble();
    notifyListeners();
  }

  void setCustomer(String value) {
    customer = value;
    notifyListeners();
  }

  /// El descuento nunca supera lo que se está vendiendo (y las promociones se recalculan)
  void _fitDiscount() {
    _applyPromotions();
    for (final l in lines) {
      final lineMax = l.subtotal - l.promoDiscount;
      if (l.lineDiscount > lineMax) l.lineDiscount = lineMax < 0 ? 0 : lineMax;
    }
    final max = subtotal - promoDiscount - lineDiscounts;
    if (discount > max) discount = max < 0 ? 0 : max;
  }

  void clear() {
    practice = false;
    lines.clear();
    discount = 0;
    customer = '';
    notifyListeners();
  }

  /// «Guardar para después»: la cuenta pasa a En espera y Vender queda libre. Termina
  /// cuando ya quedó guardada (0.18.28): antes de recargar la web hay que esperarla.
  /// Falso si no se pudo guardar.
  Future<bool> hold() async {
    if (lines.isEmpty || practice) return true;
    held.add(HeldSale(lines: List.of(lines), discount: discount, customer: customer, at: appNow()));
    lines.clear();
    discount = 0;
    customer = '';
    final saving = _saveHeld();
    notifyListeners();
    return saving;
  }

  static String _key(String businessId) => 'held_sales_$businessId';

  /// Guarda las ventas en espera en el celular: no se pierden al cerrar la app (0.15.0)
  Future<bool> _saveHeld() async {
    final b = businessId;
    if (b == null) return false;
    final data = [
      for (final h in held)
        {
          'at': h.at.toIso8601String(),
          'discount': h.discount,
          'customer': h.customer,
          'lines': [
            for (final l in h.lines)
              {
                'product_id': l.product.id,
                'variant_id': l.variant?.id,
                'quantity': l.quantity,
                if (l.isPack) 'pack_units': l.packUnits,
                'unit_price': l.fixedPrice,
                'auto': l.autoPrice,
                'discount_percent': l.discountPercent,
                'line_discount': l.lineDiscount,
                'manual_price': l.manualPrice,
              },
          ],
        },
    ];
    try {
      await AppDatabase.instance.setSetting(_key(b), data.isEmpty ? null : jsonEncode(data));
      return true;
    } catch (e) {
      debugPrint('Ventas en espera sin guardar: $e');
      return false;
    }
  }

  /// Carga las ventas en espera guardadas del negocio. Un producto que ya no existe se
  /// salta; si la venta se queda sin productos, no se carga.
  Future<void> restore(String forBusiness) async {
    businessId = forBusiness;
    held.clear();
    try {
      final raw = await AppDatabase.instance.getSetting(_key(forBusiness));
      if (raw != null) {
        final repo = ProductRepository.instance;
        for (final h in jsonDecode(raw) as List) {
          final saved = <CartItem>[];
          for (final l in (h['lines'] as List)) {
            final product = await repo.getProductById(l['product_id'] as String, forBusiness);
            if (product == null) continue;
            ProductVariant? variant;
            final variantId = l['variant_id'] as String?;
            if (variantId != null) {
              variant = (await repo.getVariantsForProduct(product.id)).where((v) => v.id == variantId).firstOrNull;
              if (variant == null) continue;
            }
            if (product.isSupply) continue;
            // Si el paquete cambió mientras esperaba, quedan sus unidades sueltas
            final pack = (l['pack_units'] as num?)?.toInt();
            final samePack = pack != null && product.sellsPack && product.packUnits == pack;
            saved.add(CartItem(
              product: product,
              variant: variant,
              packUnits: samePack ? pack : null,
              quantity: (l['quantity'] as num).toInt(),
              customUnitPrice: (l['unit_price'] as num?)?.toDouble(),
              autoPrice: pack != null && !samePack ? true : l['auto'] as bool?,
              discountPercent: (l['discount_percent'] as num?)?.toDouble(),
            )
              ..lineDiscount = (l['line_discount'] as num?)?.toDouble() ?? 0
              ..manualPrice = (l['manual_price'] as num?)?.toDouble());
          }
          if (saved.isEmpty) continue;
          held.add(HeldSale(
            lines: saved,
            discount: (h['discount'] as num?)?.toDouble() ?? 0,
            customer: h['customer'] as String? ?? '',
            at: DateTime.tryParse('${h['at']}') ?? appNow(),
          ));
        }
      }
    } catch (e) {
      debugPrint('Ventas en espera sin cargar: $e');
    }
    if (businessId == forBusiness) notifyListeners();
  }

  /// Retoma una venta en espera. Si había algo en la cuenta, eso pasa a En espera.
  void resume(int index) {
    if (index < 0 || index >= held.length) return;
    final h = held.removeAt(index);
    // La práctica no pasa a En espera y la venta retomada es de verdad (0.17.0)
    if (practice) {
      practice = false;
      lines.clear();
    }
    if (lines.isNotEmpty) {
      held.add(HeldSale(lines: List.of(lines), discount: discount, customer: customer, at: appNow()));
    }
    lines
      ..clear()
      ..addAll(h.lines);
    _applyPromotions();
    discount = h.discount;
    customer = h.customer;
    _saveHeld();
    notifyListeners();
  }

  /// Al cambiar de negocio la cuenta y lo que estaba en espera ya no aplican (lo guardado
  /// de cada negocio sigue en el celular y vuelve al volver a ese negocio)
  void reset() {
    _empty();
    notifyListeners();
  }

  void _empty() {
    practice = false;
    lines.clear();
    held.clear();
    businessId = null;
    discount = 0;
    customer = '';
  }

  /// Deja la cuenta lista al abrir Vender (0.18.26): la vacía si era de otro negocio y
  /// pone el precio por mayor. Cambia todo de una, para que Vender se dibuje bien, pero
  /// avisa cuando termina el dibujo: otras partes de la pantalla (Stocky) también
  /// escuchan la cuenta y no se pueden cambiar a mitad.
  void prepare({required bool clear, required bool wholesale}) {
    if (!clear && wholesaleEnabled == wholesale) return;
    if (clear) _empty();
    wholesaleEnabled = wholesale;
    _applyPromotions();
    WidgetsBinding.instance.addPostFrameCallback((_) => notifyListeners());
  }
}
