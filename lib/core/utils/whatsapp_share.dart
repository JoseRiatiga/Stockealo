import 'package:url_launcher/url_launcher.dart';

/// Abre WhatsApp con [text] escrito y sin número: la persona elige a quién mandarlo
/// (cierre del día, datos del domicilio). Falso si no se pudo abrir.
Future<bool> shareByWhatsApp(String text) async {
  try {
    return await launchUrl(Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}'), mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}
