import 'package:flutter/foundation.dart';

import '../features/pro/data/pro_admin_service.dart';
import 'admin_errors_page.dart' show AppErrorGroup;

/// Lo que nadie ha revisado: mensajes de los usuarios y errores de la app. Lo usan el
/// número del menú, las pestañas de Ayuda y «Por atender» del Inicio, con la misma cuenta.
class AdminInbox extends ChangeNotifier {
  AdminInbox._();
  static final instance = AdminInbox._();

  /// null = todavía no se sabe, o no se pudo leer
  List<Map<String, dynamic>>? messages;
  List<AppErrorGroup>? errors;

  int get count => (messages?.length ?? 0) + (errors?.length ?? 0);

  /// Si una de las dos falla, la otra se ve igual
  Future<void> load() async {
    final admin = ProAdminService.instance;
    await Future.wait([
      _try(() async => messages = await admin.feedback(status: 'NUEVO')),
      _try(() async => errors = [
            for (final r in await admin.errorGroups()) AppErrorGroup.fromJson(r),
          ].where((g) => g.unseen).toList()),
    ]);
    notifyListeners();
  }

  Future<void> _try(Future<void> Function() read) async {
    try {
      await read();
    } catch (e) {
      debugPrint('Ayuda: sin contar lo pendiente: $e');
    }
  }

  @visibleForTesting
  void reset() {
    messages = null;
    errors = null;
  }
}
