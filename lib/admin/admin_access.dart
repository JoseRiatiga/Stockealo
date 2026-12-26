import 'package:flutter/material.dart';

import '../core/theme/app_tokens.dart';
import '../features/pro/data/pro_admin_service.dart';

/// La respuesta de «¿esta cuenta es administradora?», guardada para no volver a
/// preguntar con cada aviso de la sesión (0.18.29).
///
/// «Sí» y «no» valen para la cuenta. Una sesión vencida o un fallo de internet no dicen
/// nada de la cuenta: valen solo para esa sesión, y al entrar otra vez se pregunta de nuevo.
class AdminAccessCache {
  final Future<AdminAccess> Function() ask;

  AdminAccessCache(this.ask);

  String? _user;
  String? _token;
  AdminAccess? _last;
  Future<AdminAccess>? _answer;

  Future<AdminAccess> of(String userId, String token) {
    final settled = _last == null || _last == AdminAccess.granted || _last == AdminAccess.denied;
    if (_answer == null || _user != userId || (!settled && _token != token)) {
      _user = userId;
      _token = token;
      _last = null;
      late final Future<AdminAccess> asked;
      asked = ask().then((v) {
        if (identical(_answer, asked)) _last = v;
        return v;
      });
      _answer = asked;
    }
    return _answer!;
  }

  void clear() => _answer = _last = _user = _token = null;
}

/// Por qué no se abre el panel, con lo que se puede hacer
class AdminAccessMessage extends StatelessWidget {
  final AdminAccess access;
  final String email;
  final VoidCallback onSignOut;
  final VoidCallback onRetry;

  const AdminAccessMessage({super.key, required this.access, required this.email, required this.onSignOut, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (text, action, onTap) = switch (access) {
      AdminAccess.expired => ('Tu sesión se venció.', 'Entrar otra vez', onSignOut),
      AdminAccess.failed => ('No se pudo comprobar tu cuenta. Revisa tu internet.', 'Intentar de nuevo', onRetry),
      _ => ('La cuenta $email no es administradora.', 'Cerrar sesión', onSignOut),
    };
    return Scaffold(
      backgroundColor: c.paper,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lock_outline, size: 40, color: c.inkMuted),
              const SizedBox(height: AppSpace.md),
              Text(text, textAlign: TextAlign.center, style: TextStyle(fontSize: AppText.sizeBodyLarge, color: c.ink)),
              const SizedBox(height: AppSpace.lg),
              OutlinedButton(onPressed: onTap, child: Text(action)),
            ],
          ),
        ),
      ),
    );
  }
}
