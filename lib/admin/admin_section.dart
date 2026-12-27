import 'package:flutter/material.dart';

/// Las cinco secciones del panel (0.18.30; antes eran doce)
enum AdminSection {
  home('Inicio', Icons.home_outlined),
  clients('Clientes', Icons.people_outline_outlined),
  income('Ingresos', Icons.payments_outlined),
  help('Ayuda', Icons.forum_outlined),
  system('Sistema', Icons.tune_outlined);

  final String label;
  final IconData icon;

  const AdminSection(this.label, this.icon);

  List<AdminTab> get tabs => [for (final t in AdminTab.values) if (t.section == this) t];
}

/// Cada pestaña del panel. Es lo que se abre: la sección se sabe por su pestaña
enum AdminTab {
  home(AdminSection.home, 'Inicio'),
  businesses(AdminSection.clients, 'Negocios'),
  people(AdminSection.clients, 'Personas'),
  payments(AdminSection.income, 'Pagos'),
  subscriptions(AdminSection.income, 'Suscripciones'),
  plans(AdminSection.income, 'Planes y precios'),
  codes(AdminSection.income, 'Códigos y cupones'),
  messages(AdminSection.help, 'Mensajes'),
  errors(AdminSection.help, 'Errores'),
  maintenance(AdminSection.system, 'Mantenimiento'),
  cloud(AdminSection.system, 'Nube y copias'),
  contact(AdminSection.system, 'Pago y contacto'),
  team(AdminSection.system, 'Equipo'),
  log(AdminSection.system, 'Registro');

  final AdminSection section;
  final String label;

  const AdminTab(this.section, this.label);
}

/// Dónde está una página dentro del panel: con esto [AdminPage] pone el título de la
/// sección y sus pestañas. Sin él (una página suelta) usa su propio título.
class AdminTabScope extends InheritedWidget {
  final AdminTab tab;
  final ValueChanged<AdminTab> onOpen;

  /// Cuánto hay sin revisar en una pestaña («Mensajes · 3»)
  final Map<AdminTab, int> pending;

  const AdminTabScope({super.key, required this.tab, required this.onOpen, this.pending = const {}, required super.child});

  static AdminTabScope? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AdminTabScope>();

  @override
  bool updateShouldNotify(AdminTabScope old) => tab != old.tab || pending.toString() != old.pending.toString();
}
