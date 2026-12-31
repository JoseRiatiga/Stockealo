import '../../../core/utils/currency_formatter.dart';
import '../models/pack.dart';

/// Textos y cuentas del formulario de producto (0.18.37), sin pantalla: se prueban solos
abstract final class ProductFormTexts {
  static const _beautyKinds = {'barberia', 'belleza', 'unas', 'spa'};

  /// Para qué sirve «¿Es un insumo?», con ejemplos del tipo de negocio
  static String supplyHint(String? kind) {
    final examples = kind == 'lavadero' ? 'champú, cera…' : (_beautyKinds.contains(kind) ? 'guantes, cuchillas…' : 'bolsas, empaques…');
    return 'Actívalo si no lo vendes, solo lo usas: $examples';
  }

  /// La nota de la ganancia, pegada a los precios. [tone]: 1 gana, -1 pierde, 0 neutra
  static ({String text, int tone}) profit({
    required double unitCost,
    required double unitPrice,
    required bool isSupply,
    required bool packOn,
    int? packUnits,
    double packCost = 0,
    double packPrice = 0,
  }) {
    const money = CurrencyFormatter.format;
    if (packOn && !Pack.valid(packUnits)) return (text: 'Escribe cuántas unidades trae (2 o más).', tone: 0);
    if (isSupply) {
      return (text: packOn && unitCost > 0 ? 'Cada unidad te cuesta ${money(unitCost)}.' : 'Es un costo del negocio, no una pérdida.', tone: 0);
    }
    if (unitPrice <= 0) return (text: 'Ganancia: escribe el precio de venta.', tone: 0);
    final unit = unitPrice - unitCost;
    final sellsPack = packOn && packPrice > 0;
    final pack = sellsPack ? packPrice - packCost : 0.0;
    if (unit < 0 || pack < 0) {
      final losses = [if (unit < 0) '${money(-unit)} por unidad', if (pack < 0) '${money(-pack)} por paquete'];
      return (text: 'Ojo: a este precio pierdes ${losses.join(' y ')}.', tone: -1);
    }
    if (!packOn) return (text: 'Ganancia unitaria: ${money(unit)}', tone: 1);
    if (!sellsPack) return (text: 'Ganas ${money(unit)} por unidad. El paquete no se ofrece al vender.', tone: 1);
    final saves = unitPrice * packUnits! - packPrice;
    return (
      text: 'Ganas ${money(unit)} por unidad y ${money(pack)} por paquete.'
          '${saves > 0 ? ' Por el paquete, el cliente se ahorra ${money(saves)}.' : ''}',
      tone: 1
    );
  }

  /// Cuándo avisa. [quantity] en paquetes si [inPacks]; null = todavía sin escribir
  static String alert(int? quantity, {bool inPacks = false, int? packUnits}) {
    if (quantity == null) return 'Escribe con cuántas te avisamos.';
    if (quantity <= 0) return 'Te avisamos cuando se agote.';
    final verb = quantity == 1 ? 'quede' : 'queden';
    if (inPacks && Pack.valid(packUnits)) {
      return 'Te avisamos cuando $verb ${Pack.packsText(quantity)} (${Pack.unitsText(quantity * packUnits!)}) o menos.';
    }
    return 'Te avisamos cuando $verb ${Pack.valid(packUnits) ? Pack.unitsText(quantity) : quantity} o menos.';
  }

  /// Lo que hay dentro de «Más opciones» cuando está cerrado
  static String moreSummary({
    required bool isSupply,
    bool comparePrice = false,
    bool priceTiers = false,
    bool brand = false,
    bool description = false,
    bool supplier = false,
  }) {
    final has = [
      if (comparePrice && !isSupply) 'precio de antes',
      if (priceTiers && !isSupply) 'precio por cantidad',
      if (brand) 'marca',
      if (description) 'descripción',
      if (supplier) 'proveedor',
    ];
    if (has.isEmpty) {
      return isSupply ? 'Marca, descripción y proveedor' : 'Precio de antes, precio por cantidad, marca, descripción y proveedor';
    }
    final last = has.removeLast();
    return 'Ya tiene: ${has.isEmpty ? last : '${has.join(', ')} y $last'}';
  }

  /// El mínimo al cambiar entre unidades y paquetes: 30 unidades de a 10 son 3 paquetes
  static int toPacks(int units, int packUnits) {
    if (units <= 0) return 0;
    final packs = (units / packUnits).round();
    return packs < 1 ? 1 : packs;
  }
}
