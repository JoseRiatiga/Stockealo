/// Plantillas por tipo de negocio de servicios (0.12.0).
///
/// Stockealo da la plantilla y el negocio solo elige su tipo: de aquí salen los
/// nombres que se ven en pantalla (cómo se llama cada trabajo, qué dato lo
/// identifica, cómo se llaman los estados) y los servicios de ejemplo. Ninguna
/// pantalla escribe "moto" ni "placa" a mano.
library;

/// Qué dato identifica cada trabajo
enum IdentifierKind { plate, serial, none }

/// Tipo de vehículo de un lavadero (el precio cambia según el tipo)
class VehicleKind {
  final String code;
  final String label;

  const VehicleKind(this.code, this.label);
}

/// Servicio de ejemplo: precio único o un precio por tipo de vehículo
class TemplateExample {
  final String name;
  final int minutes;
  final double commissionPct;

  /// Precio cuando la plantilla no tiene tipos de vehículo
  final double price;

  /// Precio por tipo de vehículo; un tipo que no aparece no se ofrece
  final Map<String, double> prices;

  const TemplateExample(this.name, this.minutes, this.commissionPct, {this.price = 0, this.prices = const {}});
}

class ServiceTemplate {
  final String code;

  /// Nombre del tipo de negocio ("Lavadero de motos y carros")
  final String label;

  /// Cómo se llama cada trabajo ("Vehículo", "Cliente", "Equipo")
  final String unit;
  final String unitPlural;

  /// El trabajo es masculino o femenino ("el vehículo listo", "la orden lista")
  final bool feminine;

  final IdentifierKind identifier;

  /// "En proceso" con el nombre del negocio ("Lavando", "Atendiendo")
  final String inProgress;

  /// Variantes con su propio precio (0.14.0, para todos): tipo de vehículo en el
  /// lavadero y el taller, largo del cabello en la barbería. Vacío = un solo precio.
  final List<VehicleKind> vehicleKinds;

  /// Cómo se llaman las variantes en pantalla («Tipo de vehículo», «Largo del cabello»)
  final String kindsTitle;

  /// Las variantes son vehículos: hay que elegirla al recibir y el mensaje dice «tu
  /// moto». Si no (barbería), es opcional y un servicio sin precios por variante
  /// cobra lo mismo para todos.
  final bool kindsAreVehicles;

  final List<TemplateExample> examples;

  const ServiceTemplate({
    required this.code,
    required this.label,
    required this.unit,
    required this.unitPlural,
    this.feminine = false,
    required this.identifier,
    required this.inProgress,
    this.vehicleKinds = const [],
    this.kindsTitle = 'Tipo de vehículo',
    this.kindsAreVehicles = true,
    this.examples = const [],
  });

  /// Estados propios del negocio (0.14.0), además de los normales
  List<(String, String)> get stages => switch (code) {
        'TALLER' => const [('ESPERANDO_APROBACION', 'Esperando aprobación'), ('ESPERANDO_REPUESTO', 'Esperando repuesto')],
        'TECNICO' => const [('ESPERANDO_APROBACION', 'Esperando aprobación'), ('ESPERANDO_REPUESTO', 'Esperando repuesto')],
        'LAVANDERIA' => const [('SECANDO', 'Secando'), ('PLANCHANDO', 'Planchando')],
        _ => const [],
      };

  String stageLabel(String? code) => stages.firstWhere((s) => s.$1 == code, orElse: () => (code ?? '', code ?? '')).$2;

  /// Fecha de entrega al recibir
  bool get usesDueDate => code == 'TALLER' || code == 'TECNICO' || code == 'LAVANDERIA';

  /// Presupuesto que el cliente aprueba antes de empezar
  bool get usesQuote => code == 'TALLER' || code == 'TECNICO';

  /// Recepción con fotos, accesorios y garantía
  bool get usesReception => code == 'TALLER' || code == 'TECNICO';

  /// Se cobra por cantidad (lavandería): el precio del servicio es por kilo o por prenda
  bool get byWeight => code == 'LAVANDERIA';

  /// Unidad de un servicio por cantidad: «prendas» si es por prenda; si no, «kg»
  String unitFor(String serviceName) => serviceName.toLowerCase().contains('prenda') ? 'prendas' : 'kg';

  /// Hay que elegir la variante antes de recibir (solo con vehículos)
  bool get kindsRequired => usesVehicleKinds && kindsAreVehicles;

  bool get usesIdentifier => identifier != IdentifierKind.none;
  bool get usesVehicleKinds => vehicleKinds.isNotEmpty;

  /// "Placa", "Serial" o null
  String? get identifierLabel => switch (identifier) {
        IdentifierKind.plate => 'Placa',
        IdentifierKind.serial => 'Serial',
        IdentifierKind.none => null,
      };

  String get readyLabel => feminine ? 'Lista' : 'Listo';
  String get deliveredLabel => feminine ? 'Entregada' : 'Entregado';
  String get waitingLabel => 'En espera';

  /// Trabajo con algunos servicios terminados y otros esperando
  String get partialLabel => 'A medias';

  /// "la moto", "la camioneta" pero "el carro"
  static bool vehicleFeminine(String? code) => code == 'MOTO' || code == 'CAMIONETA';

  String vehicleLabel(String? code) =>
      vehicleKinds.firstWhere((k) => k.code == code, orElse: () => VehicleKind(code ?? '', code ?? '')).label;

  // ---------------------------------------------------------------------------
  // Plantillas
  // ---------------------------------------------------------------------------

  static const lavadero = ServiceTemplate(
    code: 'LAVADERO',
    label: 'Lavadero de motos y carros',
    unit: 'Vehículo',
    unitPlural: 'Vehículos',
    identifier: IdentifierKind.plate,
    inProgress: 'Lavando',
    vehicleKinds: [VehicleKind('MOTO', 'Moto'), VehicleKind('CARRO', 'Carro'), VehicleKind('CAMIONETA', 'Camioneta')],
    examples: [
      TemplateExample('Lavado sencillo', 20, 40, prices: {'MOTO': 10000, 'CARRO': 20000, 'CAMIONETA': 25000}),
      TemplateExample('Lavado completo', 35, 40, prices: {'MOTO': 15000, 'CARRO': 30000, 'CAMIONETA': 35000}),
      TemplateExample('Lavado y polichado', 50, 40, prices: {'MOTO': 25000, 'CARRO': 45000, 'CAMIONETA': 55000}),
      TemplateExample('Desengrase de motor', 25, 40, prices: {'MOTO': 12000, 'CARRO': 20000, 'CAMIONETA': 25000}),
      TemplateExample('Lavado de casco', 10, 40, prices: {'MOTO': 5000}),
      TemplateExample('Aspirado', 15, 40, prices: {'CARRO': 8000, 'CAMIONETA': 10000}),
    ],
  );

  /// Barbería (0.18.14, pedido del dueño): un precio por servicio. En una barbería de
  /// caballeros un motilado cuesta lo mismo; corto, medio y largo es del salón de belleza.
  static const barberia = ServiceTemplate(
    code: 'BARBERIA',
    label: 'Barbería',
    unit: 'Cliente',
    unitPlural: 'Clientes',
    identifier: IdentifierKind.none,
    inProgress: 'Atendiendo',
    examples: [
      TemplateExample('Corte', 30, 50, price: 15000),
      TemplateExample('Corte y barba', 45, 50, price: 22000),
      TemplateExample('Barba', 20, 50, price: 10000),
      TemplateExample('Cejas', 10, 50, price: 5000),
      TemplateExample('Mascarilla', 20, 50, price: 10000),
    ],
  );

  /// Salón de belleza o peluquería (0.18.14): el precio cambia con el largo del cabello.
  /// El largo se acuerda en el local: se elige al recibir o al cobrar (es opcional).
  static const salon = ServiceTemplate(
    code: 'SALON',
    label: 'Salón de belleza o peluquería',
    unit: 'Cliente',
    unitPlural: 'Clientes',
    identifier: IdentifierKind.none,
    inProgress: 'Atendiendo',
    vehicleKinds: [VehicleKind('CORTO', 'Corto'), VehicleKind('MEDIO', 'Medio'), VehicleKind('LARGO', 'Largo')],
    kindsTitle: 'Largo del cabello',
    kindsAreVehicles: false,
    examples: [
      TemplateExample('Corte', 40, 40, prices: {'CORTO': 20000, 'MEDIO': 25000, 'LARGO': 30000}),
      TemplateExample('Cepillado', 40, 40, prices: {'CORTO': 20000, 'MEDIO': 25000, 'LARGO': 35000}),
      TemplateExample('Tinte', 90, 40, prices: {'CORTO': 60000, 'MEDIO': 80000, 'LARGO': 100000}),
      TemplateExample('Cejas', 15, 40, price: 8000),
    ],
  );

  static const spa = ServiceTemplate(
    code: 'SPA',
    label: 'Spa o uñas',
    unit: 'Cliente',
    unitPlural: 'Clientes',
    identifier: IdentifierKind.none,
    inProgress: 'Atendiendo',
    examples: [
      TemplateExample('Manicure', 40, 40, price: 15000),
      TemplateExample('Pedicure', 50, 40, price: 18000),
      TemplateExample('Semipermanente', 60, 40, price: 35000),
    ],
  );

  static const taller = ServiceTemplate(
    code: 'TALLER',
    label: 'Taller',
    unit: 'Vehículo',
    unitPlural: 'Vehículos',
    identifier: IdentifierKind.plate,
    inProgress: 'En reparación',
    // Precio según el vehículo, como el lavadero (0.14.0)
    vehicleKinds: [VehicleKind('MOTO', 'Moto'), VehicleKind('CARRO', 'Carro'), VehicleKind('CAMIONETA', 'Camioneta')],
    examples: [
      TemplateExample('Cambio de aceite', 30, 30, price: 15000),
      TemplateExample('Revisión general', 60, 30, price: 30000),
      TemplateExample('Ajuste de frenos', 40, 30, price: 20000),
    ],
  );

  static const tecnico = ServiceTemplate(
    code: 'TECNICO',
    label: 'Servicio técnico',
    unit: 'Equipo',
    unitPlural: 'Equipos',
    identifier: IdentifierKind.serial,
    inProgress: 'En reparación',
    examples: [
      TemplateExample('Diagnóstico', 30, 30, price: 20000),
      TemplateExample('Mantenimiento', 60, 30, price: 40000),
      TemplateExample('Cambio de pantalla', 60, 30, price: 60000),
    ],
  );

  static const lavanderia = ServiceTemplate(
    code: 'LAVANDERIA',
    label: 'Lavandería',
    unit: 'Pedido',
    unitPlural: 'Pedidos',
    identifier: IdentifierKind.none,
    inProgress: 'En proceso',
    examples: [
      TemplateExample('Lavado por kilo', 120, 20, price: 6000),
      TemplateExample('Lavado y planchado', 180, 20, price: 12000),
      TemplateExample('Planchado por prenda', 15, 20, price: 3000),
    ],
  );

  static const otro = ServiceTemplate(
    code: 'OTRO',
    label: 'Otro',
    unit: 'Orden',
    unitPlural: 'Órdenes',
    feminine: true,
    identifier: IdentifierKind.none,
    inProgress: 'En proceso',
  );

  static const all = [lavadero, barberia, salon, spa, taller, tecnico, lavanderia, otro];

  /// La plantilla que se sugiere según lo que el negocio respondió en «¿Para qué usarás
  /// Stockealo?» al crearse (su tipo, guardado en `icon`). null si es un negocio de
  /// productos (licorera, tienda…): entonces no se marca ninguna.
  static ServiceTemplate? suggestedFor(String? businessKind) => switch (businessKind) {
        'lavadero' => lavadero,
        'barberia' => barberia,
        'belleza' || 'peluqueria' => salon,
        'spa' || 'unas' => spa,
        'taller' || 'llantas' || 'motos' || 'bicicletas' => taller,
        'servicio_tecnico' || 'celulares' || 'computadores' || 'electronica' => tecnico,
        'lavanderia' || 'sastreria' => lavanderia,
        _ => null,
      };

  /// Vive de sus servicios. Una tienda de celulares o de motos también puede tener taller,
  /// pero empieza por sus productos.
  static bool isServiceBusiness(String? businessKind) =>
      suggestedFor(businessKind) != null &&
      !const {'llantas', 'motos', 'bicicletas', 'celulares', 'computadores', 'electronica'}.contains(businessKind);

  /// Plantilla del negocio. Los códigos de la 0.11.0 siguen funcionando:
  /// "Lavadero de motos" pasó a "Lavadero de motos y carros".
  static ServiceTemplate of(String? code) {
    if (code == 'LAVADERO_MOTOS') return lavadero;
    return all.firstWhere((t) => t.code == code, orElse: () => otro);
  }
}
