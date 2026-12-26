import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/color_swatch_dot.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../products/data/product_repository.dart';
import '../../../products/models/product.dart';
import '../../../products/models/product_variant.dart';

/// Elegir la talla, el color o la presentación de un producto antes de venderlo.
/// Con talla y color, las tallas van en una fila y debajo de cada una sus colores: se ve
/// todo de una mirada y se sigue escogiendo con UN toque (0.18.26).
class VariantPicker {
  VariantPicker._();

  /// La variante elegida, o null si se cerró. Si el producto no tiene variantes, null.
  static Future<ProductVariant?> pick(BuildContext context, Product product) async {
    var variants = product.variants;
    if (variants.isEmpty) variants = await ProductRepository.instance.getVariantsForProduct(product.id);
    if (variants.isEmpty || !context.mounted) return null;

    final attribute = variants.first.attributeName.toLowerCase();
    return AppSheet.show<ProductVariant>(
      context: context,
      title: product.name,
      subtitle: VariantOptions.hasTwo(variants) ? 'Toca la $attribute y el color' : 'Elige la $attribute',
      builder: (ctx) => VariantOptions(variants: variants, onPick: (v) => Navigator.pop(ctx, v)),
    );
  }
}

/// Las tallas, colores o presentaciones para tocar una. Sola escoge para vender; en un
/// cambio (0.18.29) además marca la elegida, la que trajo y la diferencia de cada una.
class VariantOptions extends StatelessWidget {
  final List<ProductVariant> variants;
  final ValueChanged<ProductVariant> onPick;
  final String? selectedId;

  /// La que trajo el cliente: se ve, pero no se puede escoger
  final String? broughtId;

  /// En un cambio, cuánto cuesta de más o de menos contra la que trajo
  final double Function(ProductVariant v)? differenceOf;

  const VariantOptions({super.key, required this.variants, required this.onPick, this.selectedId, this.broughtId, this.differenceOf});

  /// ¿Tiene talla y color?
  static bool hasTwo(List<ProductVariant> variants) =>
      variants.any((v) => v.hasSecondAttribute) && variants.any((v) => v.attributeValue.trim().isNotEmpty);

  @override
  Widget build(BuildContext context) {
    if (!hasTwo(variants)) {
      return Wrap(spacing: AppSpace.sm, runSpacing: AppSpace.sm, children: [
        for (final v in variants)
          _VariantChip(variant: v, text: v.label, price: _priceOf(v), selected: v.id == selectedId, brought: v.id == broughtId, onTap: () => onPick(v)),
      ]);
    }
    final groups = <String, List<ProductVariant>>{};
    for (final v in variants) {
      groups.putIfAbsent(v.attributeValue.trim(), () => []).add(v);
    }
    return _SizeGrid(groups: groups, options: this);
  }

  /// «+ $5.000», «- $5.000» o, en un cambio, «Igual»; null si no hay nada que decir
  String? _priceOf(ProductVariant v) {
    final difference = differenceOf?.call(v) ?? v.additionalPrice;
    if (difference > 0) return '+ ${CurrencyFormatter.format(difference)}';
    if (differenceOf == null) return null;
    return difference < 0 ? '- ${CurrencyFormatter.format(-difference)}' : 'Igual';
  }

  /// En un cambio la diferencia va una vez, debajo de la talla, si todos sus colores
  /// cuestan lo mismo
  String? _groupPrice(List<ProductVariant> group) {
    if (differenceOf == null) return null;
    final prices = {for (final v in group) _priceOf(v)};
    return prices.length == 1 ? prices.single : null;
  }
}

/// Una columna por talla: su nombre arriba y sus colores debajo, con lo que queda.
/// Hasta 4 por fila en el celular y 6 en el computador; si hay más, sigue otra fila.
class _SizeGrid extends StatelessWidget {
  final Map<String, List<ProductVariant>> groups;
  final VariantOptions options;

  const _SizeGrid({required this.groups, required this.options});

  static const _gap = AppSpace.sm;

  /// Cuántas columnas caben sin apretar el nombre del color, según el tamaño de letra.
  /// Con pocas tallas se reparten el ancho, sin dejar un hueco al lado.
  static int columnsFor(double width, double scale, int items) {
    final fit = ((width + _gap) / (70 * scale + _gap)).floor().clamp(2, width >= 520 ? 6 : 4);
    return math.min(fit, math.max(items, 3));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final attribute = options.variants.first.attributeName.toLowerCase();
    Widget header(String name, List<ProductVariant> group) => Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: AppSpace.xs),
          decoration: BoxDecoration(color: c.surfaceMuted, borderRadius: BorderRadius.circular(AppRadius.tile)),
          child: Column(children: [
            Text(name.isEmpty ? 'Sin $attribute' : name, textAlign: TextAlign.center, style: AppText.title(context)),
            if (options._groupPrice(group) case final price?)
              Text(price, textAlign: TextAlign.center, style: AppText.caption(context, weight: FontWeight.w600, color: price == 'Igual' ? c.inkMuted : c.ink)),
          ]),
        );
    Widget cell(ProductVariant v, {required bool price}) => Padding(
          padding: const EdgeInsets.only(top: _gap),
          child: _ColorCell(
            variant: v,
            price: price ? options._priceOf(v) : null,
            selected: v.id == options.selectedId,
            brought: v.id == options.broughtId,
            onTap: () => options.onPick(v),
          ),
        );

    return LayoutBuilder(builder: (context, box) {
      final columns = columnsFor(
        box.maxWidth,
        MediaQuery.textScalerOf(context).scale(1),
        groups.length == 1 ? groups.values.single.length : groups.length,
      );
      Widget row(List<Widget> cells) => Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < columns; i++) ...[
                if (i > 0) const SizedBox(width: _gap),
                Expanded(child: i < cells.length ? cells[i] : const SizedBox()),
              ],
            ],
          );

      // Una sola talla: sus colores a lo ancho, no en una columna larga
      if (groups.length == 1) {
        final colors = groups.values.single;
        return Column(children: [
          header(groups.keys.single, colors),
          for (var i = 0; i < colors.length; i += columns) row([for (final v in colors.skip(i).take(columns)) cell(v, price: options._groupPrice(colors) == null)]),
        ]);
      }
      final entries = groups.entries.toList();
      return Column(children: [
        for (var i = 0; i < entries.length; i += columns) ...[
          if (i > 0) const SizedBox(height: AppSpace.lg),
          row([
            for (final g in entries.skip(i).take(columns))
              Column(children: [header(g.key, g.value), for (final v in g.value) cell(v, price: options._groupPrice(g.value) == null)]),
          ]),
        ],
      ]);
    });
  }
}

/// Un color de una talla: con un toque queda en la cuenta. Agotado va gris y tachado.
class _ColorCell extends StatelessWidget {
  final ProductVariant variant;
  final String? price;
  final bool selected;
  final bool brought;
  final VoidCallback onTap;

  const _ColorCell({required this.variant, required this.price, required this.selected, required this.brought, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final v = variant;
    final available = v.stock > 0 && !brought;
    final name = v.attribute2Value?.trim().isNotEmpty == true ? v.attribute2Value!.trim() : 'Sin color';
    final extra = price;
    final radius = BorderRadius.circular(AppRadius.control);
    return Semantics(
      button: true,
      enabled: available,
      selected: selected,
      label: '${v.label}, ${brought ? 'la que trajo' : available ? '${v.stock} disponibles' : 'agotada'}${extra == null ? '' : ', $extra'}',
      excludeSemantics: true,
      child: Material(
        color: selected ? ToneColors.of(context, AppTone.accent).soft : available ? c.surface : c.surfaceMuted,
        shape: RoundedRectangleBorder(
            borderRadius: radius, side: BorderSide(color: selected ? c.accent : available ? c.lineStrong : c.line, width: selected ? 2 : 1)),
        child: InkWell(
          borderRadius: radius,
          onTap: available ? onTap : null,
          child: Container(
            width: double.infinity,
            constraints: const BoxConstraints(minHeight: 54),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs, vertical: 7),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // El punto va dentro del texto: el segundo renglón usa todo el ancho
                Text.rich(
                  TextSpan(children: [
                    if (ColorSwatchDot.hasSwatch(v.colorHex))
                      WidgetSpan(
                        alignment: PlaceholderAlignment.middle,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 5),
                          child: ColorSwatchDot(hex: v.colorHex, hex2: v.colorHex2, size: 14),
                        ),
                      ),
                    // Lo tachado es el nombre, no el punto del color
                    TextSpan(text: name, style: available || brought ? null : const TextStyle(decoration: TextDecoration.lineThrough)),
                  ]),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: AppText.small(context, weight: FontWeight.w700, color: available ? c.ink : c.inkFaint),
                ),
                const SizedBox(height: 2),
                Text(
                  brought ? 'Trajo esta' : !available ? 'Agotada' : (v.stock == 1 ? 'Queda 1' : 'Quedan ${v.stock}'),
                  textAlign: TextAlign.center,
                  style: AppText.caption(context, color: c.inkMuted),
                ),
                if (extra != null)
                  Text(extra, textAlign: TextAlign.center, style: AppText.caption(context, weight: FontWeight.w700, color: c.ink)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _VariantChip extends StatelessWidget {
  final ProductVariant variant;
  final String text;
  final String? price;
  final bool selected;
  final bool brought;
  final VoidCallback onTap;

  const _VariantChip({required this.variant, required this.text, required this.price, required this.selected, required this.brought, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final available = variant.stock > 0 && !brought;
    final radius = BorderRadius.circular(AppRadius.control);
    return Semantics(
      button: true,
      enabled: available,
      selected: selected,
      label: '$text, ${brought ? 'la que trajo' : available ? '${variant.stock} disponibles' : 'agotada'}',
      excludeSemantics: true,
      child: Material(
        color: selected ? ToneColors.of(context, AppTone.accent).soft : c.surface,
        shape: RoundedRectangleBorder(
            borderRadius: radius, side: BorderSide(color: selected ? c.accent : available ? c.lineStrong : c.line, width: selected ? 2 : 1)),
        child: InkWell(
          borderRadius: radius,
          onTap: available ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.md + 2, vertical: AppSpace.sm + 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (ColorSwatchDot.hasSwatch(variant.colorHex)) ...[
                      ColorSwatchDot(hex: variant.colorHex, hex2: variant.colorHex2, size: 16),
                      const SizedBox(width: 6),
                    ],
                    Text(text, style: AppText.bodyLarge(context, weight: FontWeight.w700, color: available ? c.ink : c.inkFaint)),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  brought ? 'Trajo esta' : available ? '${variant.stock} disp.' : 'Agotada',
                  style: AppText.caption(context, weight: FontWeight.w600, color: available || brought ? c.inkMuted : c.danger),
                ),
                if (price case final extra?)
                  Text(extra, style: AppText.caption(context, weight: FontWeight.w700, color: c.ink)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
