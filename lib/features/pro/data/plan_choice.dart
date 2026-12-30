import 'package:flutter/foundation.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/web_reload_stub.dart'
    if (dart.library.js_interop) '../../../core/services/web_reload_web.dart' as address;

/// El plan que la persona escogió en la página principal (0.18.35). Llega en la dirección
/// (`/app/?crear=1&plan=servicios&pago=anual`), se guarda en este equipo mientras crea su
/// cuenta y su negocio, y luego la app abre Pro con ese plan marcado, una sola vez.
@immutable
class PlanChoice {
  /// 'business' (Pro) o 'services' (Pro Servicios), como en `pro_plans`
  final String kind;
  final bool yearly;

  const PlanChoice(this.kind, {this.yearly = false});

  static const _key = 'plan_choice';

  /// Si no termina de registrarse en estos días, se olvida
  static const keepFor = Duration(days: 7);

  /// Los nombres de los enlaces de la página principal (web_site/index.html)
  static const _kinds = {'pro': 'business', 'servicios': 'services'};

  static PlanChoice? fromUri(Uri uri) {
    final kind = _kinds[uri.queryParameters['plan']];
    return kind == null ? null : PlanChoice(kind, yearly: uri.queryParameters['pago'] == 'anual');
  }

  /// La misma dirección sin el plan: al recargar no se vuelve a abrir Pro
  static Uri withoutPlan(Uri uri) {
    final rest = {...uri.queryParametersAll}
      ..remove('plan')
      ..remove('pago');
    return Uri(
      scheme: uri.scheme,
      userInfo: uri.userInfo,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
      queryParameters: rest.isEmpty ? null : rest,
      fragment: uri.hasFragment ? uri.fragment : null,
    );
  }

  /// Al abrir la app: guarda el plan de la dirección. Va en el archivo del equipo, porque
  /// todavía no hay cuenta (y Google vuelve sin esos datos en la dirección).
  static Future<void> remember(Uri uri, {DateTime? now}) async {
    final choice = fromUri(uri);
    if (choice == null) return;
    try {
      final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
      await AppDatabase.instance.saveDeviceSettings({_key: '${choice.kind}|${choice.yearly ? 'year' : 'month'}|$at'});
      address.replaceAddress(withoutPlan(uri).toString());
    } catch (e) {
      debugPrint('Plan de la página principal: $e');
    }
  }

  /// El plan guardado, y lo olvida: sirve una sola vez. null = ninguno, o ya pasó el tiempo
  static Future<PlanChoice?> take({DateTime? now}) async {
    try {
      final parts = (await AppDatabase.instance.deviceSetting(_key))?.split('|');
      if (parts == null || parts.length != 3) return null;
      await AppDatabase.instance.saveDeviceSettings({_key: ''});
      final at = DateTime.fromMillisecondsSinceEpoch(int.tryParse(parts[2]) ?? 0);
      if ((now ?? DateTime.now()).difference(at) > keepFor || !_kinds.containsValue(parts[0])) return null;
      return PlanChoice(parts[0], yearly: parts[1] == 'year');
    } catch (e) {
      debugPrint('Plan de la página principal: $e');
      return null;
    }
  }

  @override
  bool operator ==(Object other) => other is PlanChoice && other.kind == kind && other.yearly == yearly;

  @override
  int get hashCode => Object.hash(kind, yearly);
}
