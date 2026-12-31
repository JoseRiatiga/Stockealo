/// Paquetes (0.18.37): un producto puede venir en paquetes de N unidades. El inventario
/// SIEMPRE cuenta unidades; aquí solo está cómo se dice y se calcula.
abstract final class Pack {
  /// Un paquete trae 2 unidades o más
  static const minUnits = 2;

  static bool valid(int? units) => units != null && units >= minUnits;

  static String unitsText(int n) => '$n ${n == 1 ? 'unidad' : 'unidades'}';

  static String packsText(int n) => '$n ${n == 1 ? 'paquete' : 'paquetes'}';

  /// «3 paquetes y 4 sueltas». Con menos de un paquete, solo las unidades
  static String stockText(int stock, int packUnits) {
    if (!valid(packUnits) || stock < packUnits) return unitsText(stock);
    final packs = stock ~/ packUnits, loose = stock % packUnits;
    return loose == 0 ? packsText(packs) : '${packsText(packs)} y $loose ${loose == 1 ? 'suelta' : 'sueltas'}';
  }

  /// Una línea vendida como se le dice al cliente. Con [packUnits]: cuántos paquetes, «…
  /// · paquete de 10» y el precio del paquete; si no, las unidades tal cual
  static ({int count, String name, double unitPrice}) line(
      {required int quantity, required String name, required double unitPrice, int? packUnits}) {
    if (!valid(packUnits) || quantity % packUnits! != 0) return (count: quantity, name: name, unitPrice: unitPrice);
    return (count: quantity ~/ packUnits, name: '$name · paquete de $packUnits', unitPrice: money(unitPrice * packUnits));
  }

  /// Lo que cuesta cada unidad de un paquete, SIN redondear: 3 unidades por $10.000
  /// vuelven a dar $10.000 al multiplicar
  static double unitCost(double packCost, int units) => valid(units) ? packCost / units : packCost;

  /// El mínimo del aviso como lo escribió la persona: «2 paquetes» o «20»
  static String minText(int minStock, {int? packUnits, bool inPacks = false}) =>
      inPacks && valid(packUnits) && minStock > 0 && minStock % packUnits! == 0 ? packsText(minStock ~/ packUnits) : '$minStock';

  /// Dos decimales: 3 × (10.000 / 3) son 10.000 exactos
  static double money(double v) => (v * 100).roundToDouble() / 100;
}
