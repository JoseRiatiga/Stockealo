/// La hora como se escribe en toda la app (0.16.3): «5:04 p. m.», en 12 horas.
/// Antes la pastilla de la caja usaba el formato del navegador («17:04») y el resto
/// «5:04 p. m.». Da lo mismo que `DateFormat('h:mm a', 'es_CO')` (con el espacio
/// fino que no deja partir «p. m.»), sin depender de cargar el idioma.
String clockText(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'a.\u202Fm.' : 'p.\u202Fm.'}';
}

/// Cuándo fue una venta (24 nov): «hoy 5:04 p. m.», «ayer 5:04 p. m.» o
/// «11 nov · 5:04 p. m.». Con «Todas las fechas», solo la hora no decía de qué día era.
String whenText(DateTime d, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final day = DateTime(d.year, d.month, d.day);
  final today = DateTime(n.year, n.month, n.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'hoy ${clockText(d)}';
  if (diff == 1) return 'ayer ${clockText(d)}';
  return '${dayText(d, now: n)} · ${clockText(d)}';
}

/// El día como en toda la app (0.18.14): «1 dic», y con el año si no es este año
/// («1 dic 2025»). Comisiones decía «1/12/2026».
String dayText(DateTime d, {DateTime? now}) {
  const months = ['ene', 'feb', 'mar', 'abr', 'may', 'jun', 'jul', 'ago', 'sep', 'oct', 'nov', 'dic'];
  final year = d.year == (now ?? DateTime.now()).year ? '' : ' ${d.year}';
  return '${d.day} ${months[d.month - 1]}$year';
}

/// Hace cuánto (0.18.22): «hace 5 min», «hace 3 horas»; de ayer para atrás, [whenText]
String agoText(DateTime d, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final diff = n.difference(d);
  if (diff.isNegative || diff.inMinutes < 1) return 'ahora';
  if (diff.inMinutes < 60) return 'hace ${diff.inMinutes} min';
  if (d.day == n.day && diff.inHours < 24) return 'hace ${diff.inHours} ${diff.inHours == 1 ? 'hora' : 'horas'}';
  return whenText(d, now: n);
}
