import 'payment_method.dart';

/// Transferencia (0.18.12): de qué banco vino y la referencia del comprobante.
/// Los dos son opcionales. Es el único lugar con la lista de bancos: Vender, pago
/// mixto, abonos y Cobrar un trabajo usan esto mismo.
class TransferInfo {
  final String? bank;
  final String? ref;

  const TransferInfo({this.bank, this.ref});

  /// Los seis bancos más usados (Nequi no va: es su propia forma de pago)
  static const mainBanks = ['Bancolombia', 'Davivienda', 'Daviplata', 'Banco de Bogotá', 'BBVA', 'Nu'];

  /// «Más bancos»
  static const moreBanks = [
    'Banco de Occidente',
    'Scotiabank Colpatria',
    'AV Villas',
    'Banco Popular',
    'Banco Caja Social',
    'Banco Agrario',
    'Banco Falabella',
    'Itaú',
    'Banco Pichincha',
    'Lulo Bank',
    'Movii',
    'Dale!',
    'Banco Finandina',
    'Banco W',
  ];

  /// En el cierre de caja, las transferencias sin banco
  static const noBank = 'Sin banco';

  static String? _clean(String? v) {
    final t = (v ?? '').trim();
    return t.isEmpty ? null : (t.length > 60 ? t.substring(0, 60) : t);
  }

  /// Sin espacios de sobra; null si no queda nada
  static TransferInfo? of(String? bank, String? ref) {
    final b = _clean(bank), r = _clean(ref);
    return b == null && r == null ? null : TransferInfo(bank: b, ref: r);
  }

  bool get isEmpty => bank == null && ref == null;

  /// Solo se guarda si de verdad entró algo por transferencia
  static bool appliesTo(String method, Map<String, double>? split) => switch (method.toUpperCase()) {
        PaymentMethod.transfer => true,
        PaymentMethod.mixed => (split?[PaymentMethod.transfer] ?? 0) > 0,
        _ => false,
      };

  /// Columnas de la tabla (ventas y abonos)
  Map<String, Object?> get columns => {'transfer_bank': bank, 'transfer_ref': ref};

  /// «Bancolombia · Ref. 4821»; null si no hay nada
  static String? describe(String? bank, String? ref) {
    final parts = [
      if ((bank ?? '').trim().isNotEmpty) bank!.trim(),
      if ((ref ?? '').trim().isNotEmpty) 'Ref. ${ref!.trim()}',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// La forma de pago con su banco: «Transferencia · Bancolombia · Ref. 4821»
  /// Con [receipt], sin banco dice «Transferencia» (lo lee el cliente); en la app, «Otro banco»
  static String paymentLabel(String? method, String? bank, String? ref, {bool receipt = false}) {
    final extra = describe(bank, ref);
    if (extra != null) return '${PaymentMethod.receiptLabel(method)} · $extra';
    return receipt ? PaymentMethod.receiptLabel(method) : PaymentMethod.label(method);
  }
}
