import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Lo que cambia con cada versión. Se vuelve a bajar antes de recargar (0.18.28): la página
/// publicada deja que el navegador la reuse unos minutos, y recargar sola volvía a abrir la
/// app vieja con el mismo aviso
const _appFiles = [
  './',
  'index.html',
  'flutter_bootstrap.js',
  'main.dart.js',
  'assets/FontManifest.json',
  'assets/AssetManifest.bin.json',
  'assets/fonts/MaterialIcons-Regular.otf',
];

Future<void> _download(String path) async {
  try {
    final url = Uri.base.resolve(path).toString();
    final res = await web.window.fetch(url.toJS, web.RequestInit(cache: 'reload')).toDart;
    // Hasta el final: si no, no queda guardado para la recarga
    await res.arrayBuffer().toDart;
  } catch (_) {}
}

/// Cambia la dirección de la barra sin recargar (0.18.35)
void replaceAddress(String url) => web.window.history.replaceState(null, '', url);

/// Quita el service worker y lo guardado en caché, baja de nuevo la app y recarga la
/// página para que quede la versión publicada
Future<void> clearCacheAndReload() async {
  try {
    final registrations = await web.window.navigator.serviceWorker.getRegistrations().toDart;
    for (final r in registrations.toDart) {
      await r.unregister().toDart;
    }
  } catch (_) {}
  try {
    final keys = await web.window.caches.keys().toDart;
    for (final k in keys.toDart) {
      await web.window.caches.delete(k.toDart).toDart;
    }
  } catch (_) {}
  // Con mala señal no se queda esperando: recarga con lo que alcanzó a bajar
  await Future.wait(_appFiles.map(_download)).timeout(const Duration(seconds: 90), onTimeout: () => const []);
  web.window.location.reload();
}
