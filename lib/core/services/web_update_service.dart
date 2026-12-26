import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../app_version.dart';
import '../database/app_database.dart';
import 'web_reload_stub.dart' if (dart.library.js_interop) 'web_reload_web.dart' as reload;

/// Aviso de versión nueva en la web (stockealo.online/app).
///
/// La web guarda la app en el navegador (service worker) y la gente se quedaba
/// con versiones viejas. Cada cierto tiempo se consulta el version.json publicado
/// (sin caché) y, si su número de compilación es mayor que el de esta app, se
/// ofrece actualizar: se borra lo guardado y se recarga la página.
class WebUpdateService {
  WebUpdateService._();
  static final WebUpdateService instance = WebUpdateService._();

  /// Cada cuánto se vuelve a consultar mientras la app está abierta
  static const Duration checkEvery = Duration(minutes: 30);

  /// Compilación publicada si es más nueva que la que está corriendo; null si no hay
  /// versión nueva, no es la web, no hubo conexión o se acaba de intentar con esa misma.
  Future<int?> checkForNewVersion() async {
    if (!kIsWeb) return null;
    try {
      final url = Uri.base.resolve('version.json').replace(
        queryParameters: {'t': DateTime.now().millisecondsSinceEpoch.toString()},
      );
      final res = await http
          .get(url, headers: {'Cache-Control': 'no-cache'})
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      final data = jsonDecode(res.body);
      if (data is! Map<String, dynamic>) return null;
      if (!isNewer(data, currentBuild: kAppBuildNumber)) return null;
      final build = buildOf(data)!;
      return triedRecently(await _lastTry(), build: build, now: DateTime.now()) ? null : build;
    } catch (_) {
      return null;
    }
  }

  static const _tryKey = 'web_update_try';

  /// Si después de recargar sigue la vieja, no se repite el aviso enseguida (0.18.28)
  static const Duration retryAfter = Duration(hours: 1);

  Future<Map<String, dynamic>?> _lastTry() async {
    try {
      final raw = await AppDatabase.instance.getSetting(_tryKey);
      return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Baja la app publicada ([build]) y recarga la página
  Future<void> reloadToLatest(int build) async {
    try {
      await AppDatabase.instance.setSetting(_tryKey, jsonEncode({'build': build, 'at': DateTime.now().toIso8601String()}));
    } catch (_) {}
    await reload.clearCacheAndReload();
  }

  /// true una sola vez, cuando la app abre ya actualizada después de tocar «Actualizar»
  Future<bool> takeJustUpdated({@visibleForTesting int currentBuild = kAppBuildNumber}) async {
    final last = await _lastTry();
    final build = last?['build'];
    if (build is! int || build > currentBuild) return false;
    await AppDatabase.instance.setSetting(_tryKey, null);
    return true;
  }

  @visibleForTesting
  static bool triedRecently(Map<String, dynamic>? last, {required int build, required DateTime now}) {
    final at = DateTime.tryParse('${last?['at']}');
    return at != null && last?['build'] == build && now.difference(at).abs() < retryAfter;
  }

  @visibleForTesting
  static bool isNewer(Map<String, dynamic> versionJson, {required int currentBuild}) {
    final build = buildOf(versionJson);
    return build != null && build > currentBuild;
  }

  static int? buildOf(Map<String, dynamic> versionJson) {
    final raw = versionJson['build_number'];
    return raw is int ? raw : int.tryParse('${raw ?? ''}');
  }
}
