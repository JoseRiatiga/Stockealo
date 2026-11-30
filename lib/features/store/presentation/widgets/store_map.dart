import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/theme/app_tokens.dart';
import 'store_map_web_location.dart' if (dart.library.io) 'store_map_no_location.dart' as device;

/// Mapa del local (0.18.10, boceto aprobado). OpenStreetMap: gratis, sin clave ni
/// cuenta de facturación (decisión del dueño, 28 nov). Pide poco a sus servidores (un
/// mapa pequeño, sin recargar solo) y muestra «© OpenStreetMap», como piden a cambio.
///
/// - En la app ([interactive] = true): el dueño mueve el pin tocando el mapa.
/// - En la tienda: el mapa quieto con el pin, y «Cómo llegar» abre Google Maps por enlace
///   (abrir un enlace no cuesta nada).
class StoreMap extends StatelessWidget {
  final double lat;
  final double lng;
  final double height;
  final bool interactive;

  /// Al tocar el mapa (solo con [interactive]): nueva posición del pin
  final ValueChanged<LatLng>? onMoved;

  const StoreMap({
    super.key,
    required this.lat,
    required this.lng,
    this.height = 150,
    this.interactive = false,
    this.onMoved,
  });

  static const tileUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';

  /// En las pruebas no se piden imágenes del mapa a internet
  @visibleForTesting
  static bool showTiles = true;

  /// Nombre con que la app se identifica ante OpenStreetMap (lo piden en su política)
  static const userAgent = 'online.stockealo.app';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final point = LatLng(lat, lng);
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.control),
      child: SizedBox(
        height: height,
        child: FlutterMap(
          // Sin key, el mapa no se mueve al cambiar el pin desde afuera
          key: ValueKey('$lat,$lng'),
          options: MapOptions(
            initialCenter: point,
            initialZoom: 16,
            interactionOptions: InteractionOptions(
              flags: interactive ? InteractiveFlag.all & ~InteractiveFlag.rotate : InteractiveFlag.none,
            ),
            onTap: interactive && onMoved != null ? (_, p) => onMoved!(p) : null,
          ),
          children: [
            if (showTiles) TileLayer(urlTemplate: tileUrl, userAgentPackageName: userAgent),
            MarkerLayer(markers: [
              Marker(
                point: point,
                width: 40,
                height: 40,
                alignment: Alignment.topCenter,
                child: Icon(Icons.location_on, size: 40, color: c.danger),
              ),
            ]),
            // «© OpenStreetMap»: lo piden a cambio de usar sus mapas gratis. Propio y
            // pequeño (el del paquete no cabía en mapas angostos)
            Align(
              alignment: Alignment.bottomRight,
              child: Material(
                color: c.surface.withValues(alpha: 0.85),
                child: InkWell(
                  onTap: () => launchUrl(Uri.parse('https://www.openstreetmap.org/copyright'),
                      mode: LaunchMode.externalApplication),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                    child: Text('© OpenStreetMap', style: AppText.caption(context, color: c.ink)),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// «Cómo llegar»: Google Maps en ese punto, por enlace (sin clave ni cobro)
  static Uri directions(double lat, double lng) =>
      Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lng');

  static Future<void> openDirections(double lat, double lng) =>
      launchUrl(directions(lat, lng), mode: LaunchMode.externalApplication);

  /// Busca una dirección en OpenStreetMap (Nominatim). Una consulta por toque, nunca
  /// sola: su política pide pocas y con el nombre de la app. null si no la encuentra.
  static Future<LatLng?> search(String address, {String countryCode = 'co', http.Client? client}) async {
    final q = address.trim();
    if (q.isEmpty) return null;
    final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
      'q': q,
      'format': 'json',
      'limit': '1',
      'countrycodes': countryCode.toLowerCase(),
    });
    try {
      final res = await (client ?? http.Client())
          .get(uri, headers: kIsWeb ? const {} : const {'User-Agent': userAgent})
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final list = jsonDecode(res.body) as List;
      if (list.isEmpty) return null;
      final first = list.first as Map;
      final lat = double.tryParse('${first['lat']}');
      final lon = double.tryParse('${first['lon']}');
      return lat == null || lon == null ? null : LatLng(lat, lon);
    } catch (_) {
      return null;
    }
  }

  /// «Usar mi ubicación»: solo en la web (el navegador pide el permiso). En la app del
  /// celular haría falta un permiso de ubicación nuevo: por ahora no se ofrece.
  static bool get canUseDeviceLocation => device.available;
  static Future<LatLng?> deviceLocation() => device.current();
}
