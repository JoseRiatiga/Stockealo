import '../models/service_models.dart';

/// Cuánto se demora de verdad cada servicio (0.18.33), de «Empezar» a «Terminar»,
/// separado por tipo de vehículo. Con pocos trabajos no promedia: se usa la duración
/// puesta a mano en Precios.
class ServiceTimes {
  /// Desde cuántos trabajos se promedia y cuántos se miran, los más recientes
  static const minSamples = 5, maxSamples = 20;

  final Map<(String, String?), int> _average;

  const ServiceTimes._(this._average);

  static const none = ServiceTimes._({});

  /// [orders]: los más recientes primero
  factory ServiceTimes.from(Iterable<WorkOrder> orders) {
    final samples = <(String, String?), List<double>>{};
    for (final o in orders) {
      if (o.status == WorkOrder.cancelled) continue;
      for (final l in o.lines) {
        final from = l.startedAt, to = l.finishedAt;
        // Terminado tarde en la app: esa hora no es la de verdad
        if (!l.isDone || l.lateFinish || from == null || to == null) continue;
        final minutes = to.difference(from).inSeconds / 60;
        // «Empezar» y «Terminar» seguidos: lo anotaron cuando ya estaba hecho
        if (minutes < 1) continue;
        final list = samples.putIfAbsent((l.serviceId, o.vehicleKind), () => []);
        if (list.length < maxSamples) list.add(minutes);
      }
    }
    final average = <(String, String?), int>{};
    for (final MapEntry(:key, :value) in samples.entries) {
      if (value.length < minSamples) continue;
      final middle = ([...value]..sort())[value.length ~/ 2];
      // Los raros no cuentan: mucho más o mucho menos que lo de siempre
      final usual = [for (final m in value) if (m <= middle * 2.5 && m >= middle / 2.5) m];
      if (usual.length < minSamples) continue;
      average[key] = (usual.reduce((a, b) => a + b) / usual.length).round().clamp(1, 1 << 30);
    }
    return ServiceTimes._(average);
  }

  /// Minutos en promedio; null = todavía no hay suficientes
  int? of(String serviceId, String? vehicleKind) => _average[(serviceId, vehicleKind)];
}
