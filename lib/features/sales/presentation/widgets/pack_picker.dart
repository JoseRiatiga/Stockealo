import 'package:flutter/material.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../products/models/product.dart';

/// «Toca cómo lo lleva» (0.18.37): por unidad o el paquete completo
class PackPicker {
  PackPicker._();

  /// true = paquete, false = unidad, null = se cerró. [inCart] son las unidades que ya
  /// van en la cuenta: lo que queda se dice sin ellas.
  static Future<bool?> pick(BuildContext context, Product product, {int inCart = 0}) => AppSheet.show<bool>(
        context: context,
        title: product.name,
        subtitle: 'Toca cómo lo lleva',
        builder: (ctx) => PackOptions(product: product, left: product.stock - inCart, onPick: (pack) => Navigator.pop(ctx, pack)),
      );
}

class PackOptions extends StatelessWidget {
  final Product product;
  final int left;
  final ValueChanged<bool> onPick;

  const PackOptions({super.key, required this.product, required this.left, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final packs = left ~/ product.packUnits!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _option(context, const ValueKey('sell-unit'), 'Unidad', left > 0 ? 'Quedan $left' : 'No quedan', product.salePrice, left > 0, false),
        const SizedBox(height: AppSpace.sm),
        _option(context, const ValueKey('sell-pack'), 'Paquete de ${product.packUnits}', packs > 0 ? 'Quedan $packs' : 'No alcanza',
            product.packPrice!, packs > 0, true),
      ],
    );
  }

  Widget _option(BuildContext context, Key key, String title, String note, double price, bool enabled, bool pack) {
    final c = context.colors;
    return Opacity(
      opacity: enabled ? 1 : 0.55,
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.control), side: BorderSide(color: c.line)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: key,
          onTap: enabled ? () => onPick(pack) : null,
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.lg),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: AppText.bodyLarge(context, weight: FontWeight.w700)),
                      Text(note, style: AppText.caption(context)),
                    ],
                  ),
                ),
                Text(CurrencyFormatter.format(price), style: AppText.amount(context, size: AppText.sizeTitle, weight: FontWeight.w800)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
