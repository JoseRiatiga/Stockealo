import 'package:flutter/foundation.dart';

/// What the Services main button asks the open view to do (0.18.15 redesign): the button
/// lives in the Services tab (bottom on phone, top-right on desktop), the work stays in
/// the view that owns it.
enum ServicesAction {
  /// Board: receive a customer (or a vehicle)
  receive,

  /// Agenda: new appointment
  newAppointment,

  /// Employees: add one
  addStaff,

  /// Prices: add a service
  addService,
}

/// One request; a new object every time so listeners fire even for the same action
class ServicesRequest {
  final ServicesAction action;
  const ServicesRequest(this.action);
}

/// The channel between the Services tab and its views
class ServicesActions extends ValueNotifier<ServicesRequest?> {
  ServicesActions() : super(null);

  void send(ServicesAction action) => value = ServicesRequest(action);

  /// «Recibir» pedido desde fuera de Servicios (Inicio, los accesos rápidos, 0.18.32): la
  /// pestaña lo atiende al abrirse
  static final receiveRequest = ValueNotifier<bool>(false);

  /// Takes the pending request for [action], if any (so it runs once)
  bool take(ServicesAction action) {
    if (value?.action != action) return false;
    value = null;
    return true;
  }
}
