import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../home/navigation/app_pane.dart';

/// «Lista y detalle», el marco de las pestañas de Servicios (0.18.31): en el computador la
/// lista va a la izquierda y lo elegido a la derecha; en el celular, solo la lista.
class SplitView extends StatelessWidget {
  /// Desde este ancho cabe el detalle al lado
  static const wideFrom = 860.0;
  static const maxWidth = 1400 + AppSpace.lg * 2;

  /// Aire abajo para que Stocky no tape el último botón
  static const padding = EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.lg, AppSpace.lg, 120);

  final Future<void> Function() onRefresh;
  final List<Widget> Function(BuildContext context, bool wide) builder;

  const SplitView({super.key, required this.onRefresh, required this.builder});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => RefreshIndicator(
          onRefresh: onRefresh,
          child: ContentListView(maxWidth: maxWidth, padding: padding, children: builder(context, box.maxWidth >= wideFrom)),
        ),
      );

  /// La lista y, si cabe, su detalle
  static Widget columns({required bool wide, required Widget list, required List<Widget> Function() detail}) => !wide
      ? list
      : Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 400, child: list),
            const SizedBox(width: AppSpace.lg),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: detail())),
          ],
        );
}

/// Las filas y sus títulos en una sola tarjeta
class ListCard extends StatelessWidget {
  final List<Widget> children;
  const ListCard({super.key, required this.children});

  @override
  Widget build(BuildContext context) => AppCard(
        padding: EdgeInsets.zero,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.card),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
      );
}

/// «En espera · 3»: título gris de un grupo de la lista
class GroupTitle extends StatelessWidget {
  final String title;
  final String value;
  final VoidCallback? onTap;

  /// Con [onTap]: si el grupo está abierto
  final bool open;

  const GroupTitle(this.title, this.value, {super.key, this.onTap, this.open = true});

  @override
  Widget build(BuildContext context) {
    final style = AppText.body(context, weight: FontWeight.w700);
    return Material(
      color: context.colors.surfaceMuted,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.sm + 2),
          child: Row(
            children: [
              Expanded(child: Text(title, style: style)),
              Text(value, style: style),
              if (onTap != null) Icon(open ? Icons.expand_less_outlined : Icons.expand_more_outlined, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

/// Una fila de la lista: cómo se reconoce, de quién es y, a la derecha, lo que importa
class SplitRow extends StatelessWidget {
  final Widget? leading;
  final String title;
  final String? subtitle;
  final Color? subtitleColor;
  final int subtitleLines;
  final Widget? trailing;
  final bool selected;
  final VoidCallback? onTap;

  const SplitRow(
      {super.key, this.leading, required this.title, this.subtitle, this.subtitleColor, this.subtitleLines = 2, this.trailing, this.selected = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: selected ? c.accent.withValues(alpha: 0.1) : c.surface,
          child: Semantics(
            button: onTap != null,
            selected: selected,
            child: InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
                child: Row(
                  children: [
                    if (leading != null) ...[leading!, const SizedBox(width: AppSpace.md)],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(context, weight: FontWeight.w600)),
                          if ((subtitle ?? '').isNotEmpty)
                            Text(subtitle!, maxLines: subtitleLines, overflow: TextOverflow.ellipsis, style: AppText.small(context, color: subtitleColor)),
                        ],
                      ),
                    ),
                    if (trailing != null) ...[const SizedBox(width: AppSpace.sm), trailing!],
                  ],
                ),
              ),
            ),
          ),
        ),
        Divider(height: 1, color: c.line),
      ],
    );
  }
}

/// Filtros en pastillas: la elegida va en negro
class ChoicePills<T> extends StatelessWidget {
  final Map<T, String> options;
  final T? value;
  final ValueChanged<T> onChanged;

  const ChoicePills({super.key, required this.options, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Wrap(
      spacing: AppSpace.sm,
      runSpacing: AppSpace.sm,
      children: [
        for (final e in options.entries)
          Semantics(
            button: true,
            selected: e.key == value,
            child: Material(
              color: e.key == value ? c.ink : c.surface,
              shape: StadiumBorder(side: BorderSide(color: e.key == value ? c.ink : c.lineStrong)),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => onChanged(e.key),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
                  child: Center(
                    widthFactor: 1,
                    child: Text(e.value, style: AppText.small(context, weight: FontWeight.w600, color: e.key == value ? c.surface : c.ink)),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Un dato del detalle con su botón: «Horario · El mismo del negocio · Cambiar»
class DetailLine extends StatelessWidget {
  final String label;
  final String value;
  final Widget? action;

  const DetailLine({super.key, required this.label, required this.value, this.action});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: AppText.small(context)),
                  Text(value, style: AppText.bodyLarge(context, weight: FontWeight.w600)),
                ],
              ),
            ),
            if (action != null) ...[const SizedBox(width: AppSpace.md), action!],
          ],
        ),
      );
}

/// Celular: el detalle de lo que se tocó, en su propia pantalla. Se vuelve a dibujar con
/// [refresh], porque los datos los guarda la lista que quedó atrás.
class DetailPage extends StatelessWidget {
  final String title;
  final Listenable refresh;
  final List<Widget> Function(BuildContext context) children;

  /// Botón principal, siempre abajo
  final Widget? Function(BuildContext context)? footer;

  const DetailPage({super.key, required this.title, required this.refresh, required this.children, this.footer});

  static Future<void> open(BuildContext context, DetailPage page) => AppPane.open<void>(context, (_) => page);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: refresh,
        builder: (context, _) {
          final c = context.colors;
          final bottom = footer?.call(context);
          return Scaffold(
            backgroundColor: c.paper,
            appBar: AppBar(title: Text(title)),
            body: SafeArea(
              child: Column(
                children: [
                  Expanded(child: ContentListView(padding: const EdgeInsets.all(AppSpace.lg), children: children(context))),
                  if (bottom != null)
                    Container(
                      decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.line))),
                      padding: const EdgeInsets.all(AppSpace.lg),
                      child: Center(
                        heightFactor: 1,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: ContentWidth.max),
                          child: SizedBox(width: double.infinity, child: bottom),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      );
}

/// El aviso de una lista vacía
class EmptyList extends StatelessWidget {
  final String title;
  final String? detail;
  final Widget? action;

  const EmptyList(this.title, {super.key, this.detail, this.action});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.xxl),
        child: Column(
          children: [
            Text(title, textAlign: TextAlign.center, style: AppText.bodyLarge(context, weight: FontWeight.w600)),
            if (detail != null) ...[
              const SizedBox(height: AppSpace.xs),
              Text(detail!, textAlign: TextAlign.center, style: AppText.body(context, color: context.colors.inkMuted)),
            ],
            if (action != null) ...[const SizedBox(height: AppSpace.md), action!],
          ],
        ),
      );
}
