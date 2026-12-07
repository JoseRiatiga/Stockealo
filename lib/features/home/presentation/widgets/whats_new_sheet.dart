import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/app_version.dart';
import '../../../../core/database/app_database.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../data/app_functions.dart';
import '../../data/whats_new_entries.dart';
import 'where_things_moved_sheet.dart';

/// Lo que se le cuenta a la persona de una versión con algo nuevo para usar (0.18.9).
/// [headline] va en el aviso de una línea del Inicio; [title] y [body] en la hoja de
/// «Ver»; [functionId] (de `kAppFunctions`) es a dónde lleva «Probarlo ahora».
typedef WhatsNewHighlight = ({String version, String headline, String title, String body, String? functionId});

/// Novedades (0.16.0, fase 7; 0.18.9 sin ventana). Antes salía una ventana en cada
/// versión, y con casi dos versiones por día se volvió una molestia. Ahora:
/// - una versión con algo para usar está en [highlights]: sale un aviso de una línea
///   arriba del Inicio ([WhatsNewBanner]), que se cierra con la × o se va solo a los
///   [bannerDays] días;
/// - una versión de solo arreglos no avisa: queda en Ajustes › Acerca de › Novedades.
/// Va dentro de la app para que se vea también sin conexión y en la web.
class WhatsNewSheet {
  WhatsNewSheet._();

  /// Última versión con la que se abrió la app en este equipo
  static const seenKey = 'whats_new_version';

  /// Última novedad que la persona ya vio o cerró (versión)
  static const dismissedKey = 'whats_new_dismissed';

  /// «versión|fecha» del primer día que se mostró el aviso, para que se vaya solo
  static const bannerSinceKey = 'whats_new_banner_since';

  static const bannerDays = 3;

  /// Cuántas versiones se ven en la app (0.18.17); las demás están en la web
  static const shownInApp = 4;

  /// Registro de todas las versiones, armado con la misma lista al publicar la web
  static const allVersionsUrl = 'https://stockealo.online/versiones/';

  /// Versiones con algo nuevo para usar, la más nueva primero. Al publicar una
  /// versión así, se agrega aquí (además de en [entries]).
  static const highlights = <WhatsNewHighlight>[
    (
      version: '0.18.16',
      headline: 'Ahora puedes cerrar la caja una vez a la semana',
      title: 'Caja semanal',
      body: 'Si no cierras la caja todos los días, ve a Ajustes, después a Módulos, y elige «Cada semana». '
          'La app deja de avisarte cada día que la caja quedó abierta.',
      // Lleva a Ajustes, donde está Módulos: el texto dice que se cambia ahí (0.18.18)
      functionId: 'modules',
    ),
    (
      version: '0.18.12',
      headline: 'Ya puedes anotar de qué banco llegó una transferencia',
      title: 'Banco y referencia en la transferencia',
      body: 'Al cobrar por transferencia, toca el banco y escribe la referencia si quieres (los dos son opcionales). '
          'El cierre de caja te muestra cuánto llegó por cada banco.',
      functionId: 'new_sale',
    ),
    (
      version: '0.18.11',
      headline: 'Ya puedes cobrar otro precio solo en una venta',
      title: 'Otro precio en esta venta',
      body: 'En Vender, toca «Precio» debajo del producto: pon el precio de esta venta o un descuento, sin cambiar el producto. '
          'Para cobrar otro valor por todo, toca «Cambiar total».',
      functionId: 'new_sale',
    ),
    (
      version: '0.18.10',
      headline: 'Tu tienda ya puede mostrar un mapa con tu local',
      title: 'Mapa y «Cómo llegar» en tu tienda',
      body: 'En Tienda en línea › Lo básico, ubica tu local en el mapa: tus clientes lo ven con un botón «Cómo llegar». '
          'Además, las opciones de la tienda quedaron ordenadas en 5 secciones.',
      functionId: 'online_store',
    ),
    (
      version: '0.18.7',
      headline: 'Ya puedes ordenar las tallas arrastrándolas',
      title: 'Ordena las tallas',
      body: 'Al crear o editar un producto, mantén presionada una talla en «Existencias» y muévela. '
          'También hay botón «Pantalón» y botones − y + para la cantidad.',
      functionId: 'new_product',
    ),
    (
      version: '0.18.5',
      headline: 'Ya puedes enviar mercancía de una sede a otra',
      title: 'Traslados entre sedes',
      body: 'En Stock › Traslados envías productos a otra sede; quedan «En camino» hasta que los reciban contando lo que llegó.',
      functionId: 'transfers',
    ),
  ];

  /// La más nueva primero. La lista vive en whats_new_entries.dart
  static const entries = kWhatsNewEntries;

  /// Lo de una versión, si está en la lista
  static WhatsNewEntry? entryFor(String version) {
    for (final e in entries) {
      if (e.version == version) return e;
    }
    return null;
  }

  /// -1, 0 o 1 al comparar «0.18.7» con «0.18.10» por números
  static int compareVersions(String a, String b) {
    List<int> parts(String v) => [for (final p in v.split('.')) int.tryParse(p) ?? 0];
    final x = parts(a), y = parts(b);
    for (var i = 0; i < 3; i++) {
      final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
      if (d != 0) return d.sign;
    }
    return 0;
  }

  /// Al abrir la app (0.18.9: ya no muestra nada; solo anota la versión). A quien
  /// recién se registra no se le muestran novedades viejas. A quien venía del aviso
  /// en ventana (hasta la 0.18.8) se le dan por vistas las de su versión anterior.
  static Future<void> prepare({String version = kAppVersion}) async {
    final db = AppDatabase.instance;
    final seen = await db.getSetting(seenKey);
    if (seen == version) return;
    await db.setSetting(seenKey, version);
    if (await db.getSetting(dismissedKey) != null) return;
    final usedBefore = await WhereThingsMovedSheet.usedBefore(db);
    await db.setSetting(dismissedKey, !usedBefore ? version : (seen ?? version));
  }

  /// La novedad que falta por ver, o null. Se va sola a los [bannerDays] días.
  static Future<WhatsNewHighlight?> pending({String version = kAppVersion, DateTime? now}) async {
    final db = AppDatabase.instance;
    final dismissed = await db.getSetting(dismissedKey);
    if (dismissed == null) return null;
    WhatsNewHighlight? next;
    for (final h in highlights) {
      if (compareVersions(h.version, version) <= 0 && compareVersions(h.version, dismissed) > 0) {
        next = h;
        break;
      }
    }
    if (next == null) return null;
    final today = now ?? DateTime.now();
    final since = (await db.getSetting(bannerSinceKey))?.split('|');
    if (since == null || since.length != 2 || since.first != next.version) {
      await db.setSetting(bannerSinceKey, '${next.version}|${today.toIso8601String()}');
    } else {
      final first = DateTime.tryParse(since.last);
      if (first != null && today.difference(first).inDays >= bannerDays) {
        await dismiss(next.version);
        return null;
      }
    }
    return next;
  }

  /// La persona cerró o vio la novedad: no vuelve a salir
  static Future<void> dismiss(String version) => AppDatabase.instance.setSetting(dismissedKey, version);

  /// La hoja de «Ver»: una sola novedad, en palabras simples. Devuelve true si tocó
  /// «Probarlo ahora».
  static Future<bool> showHighlight(BuildContext context, WhatsNewHighlight h) async {
    final tried = await AppSheet.show<bool>(
      context: context,
      title: h.title,
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(h.body, style: AppText.body(ctx)),
          const SizedBox(height: AppSpace.lg),
          if (h.functionId != null) ...[
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Probarlo ahora')),
            const SizedBox(height: AppSpace.sm),
          ],
          TextButton(
            onPressed: () {
              Navigator.pop(ctx, false);
              show(context);
            },
            child: const Text('Ver todas las novedades'),
          ),
        ],
      ),
    );
    await dismiss(h.version);
    return tried == true;
  }

  /// Todas las novedades, o solo las de una versión
  static Future<void> show(BuildContext context, {WhatsNewEntry? only}) => AppSheet.show<void>(
        context: context,
        title: only != null ? 'Lo nuevo en Stockealo ${only.version}' : 'Novedades',
        subtitle: only?.title,
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (only != null)
              _Items(only)
            else
            ...[
              for (final e in entries.take(shownInApp)) ...[
                Row(
                  children: [
                    Expanded(child: Text('${e.version} · ${e.title}', style: AppText.body(ctx, weight: FontWeight.w600))),
                    // 0.18.17: cada versión dice si trae algo para usar o solo arreglos
                    _Tag(e.isNew),
                  ],
                ),
                const SizedBox(height: AppSpace.xs),
                _Items(e),
                const SizedBox(height: AppSpace.md),
              ],
              TextButton.icon(
                onPressed: () => _openAllVersions(ctx),
                icon: const Icon(Icons.open_in_new_outlined, size: 18),
                label: const Text('Ver todas las versiones'),
              ),
            ],
            const SizedBox(height: AppSpace.md),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido')),
          ],
        ),
      );
}

/// Abre stockealo.online/versiones; si no se puede, lo dice
Future<void> _openAllVersions(BuildContext context) async {
  final opened = await launchUrl(Uri.parse(WhatsNewSheet.allVersionsUrl), mode: LaunchMode.externalApplication);
  if (!opened && context.mounted) {
    AppToast.showError(context, 'No se pudo abrir la página. Búscala en stockealo.online/versiones');
  }
}

/// «Novedad» o «Arreglos» junto a cada versión en la lista
class _Tag extends StatelessWidget {
  final bool isNew;
  const _Tag(this.isNew);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: isNew ? c.accent.withValues(alpha: .12) : c.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        isNew ? 'Novedad' : 'Arreglos',
        style: AppText.caption(context, color: isNew ? c.accent : c.inkMuted).copyWith(fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// Aviso de una línea arriba del Inicio cuando hay una novedad sin ver (0.18.9).
/// «Ver» abre la hoja; la × lo cierra. No sale para versiones de solo arreglos.
class WhatsNewBanner extends StatefulWidget {
  /// Lleva al lugar de la función de «Probarlo ahora» (número de `AppFunction.tab`)
  final ValueChanged<int> onNavigateToTab;

  const WhatsNewBanner({super.key, required this.onNavigateToTab});

  @override
  State<WhatsNewBanner> createState() => _WhatsNewBannerState();
}

class _WhatsNewBannerState extends State<WhatsNewBanner> {
  WhatsNewHighlight? _item;

  @override
  void initState() {
    super.initState();
    // Prepara primero (anota la versión): si el Inicio abre antes que el resto de
    // la app, el aviso no se pierde (revisión de Codex, 0.18.9)
    WhatsNewSheet.prepare().then((_) => WhatsNewSheet.pending()).then((h) {
      if (mounted) setState(() => _item = h);
    }).catchError((_) {});
  }

  Future<void> _close() async {
    final h = _item;
    if (h == null) return;
    setState(() => _item = null);
    await WhatsNewSheet.dismiss(h.version);
  }

  Future<void> _open() async {
    final h = _item;
    if (h == null) return;
    setState(() => _item = null);
    final tried = await WhatsNewSheet.showHighlight(context, h);
    if (!tried) return;
    final f = kAppFunctions.where((f) => f.id == h.functionId).firstOrNull;
    if (f != null) widget.onNavigateToTab(f.tab);
  }

  @override
  Widget build(BuildContext context) {
    final h = _item;
    if (h == null) return const SizedBox.shrink();
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.md),
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.card),
          side: BorderSide(color: c.accent.withValues(alpha: .35)),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.card),
          onTap: _open,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(AppSpace.md, AppSpace.sm, AppSpace.xs, AppSpace.sm),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(color: c.accent.withValues(alpha: .12), borderRadius: BorderRadius.circular(AppRadius.control)),
                  child: Icon(Icons.auto_awesome_outlined, size: 18, color: c.accent),
                ),
                const SizedBox(width: AppSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('NUEVO', style: AppText.caption(context, color: c.accent).copyWith(fontWeight: FontWeight.w700)),
                      Text(h.headline, style: AppText.body(context, weight: FontWeight.w600)),
                    ],
                  ),
                ),
                TextButton(onPressed: _open, child: const Text('Ver')),
                IconButton(
                  tooltip: 'Cerrar aviso',
                  onPressed: _close,
                  icon: Icon(Icons.close_outlined, size: 18, color: c.inkMuted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Items extends StatelessWidget {
  final WhatsNewEntry entry;
  const _Items(this.entry);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in entry.items)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(Icons.check_circle_outline, size: 16, color: c.accent),
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(child: Text(item, style: AppText.small(context, color: c.ink))),
              ],
            ),
          ),
      ],
    );
  }
}
