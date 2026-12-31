import 'package:flutter/material.dart';

import '../../../../core/theme/app_tokens.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/data/branch_repository.dart';
import '../../../sales/presentation/widgets/variant_picker.dart';
import '../../../../core/permissions/permissions.dart';
import '../../data/product_repository.dart';
import '../../models/product.dart';

/// «Abrí otro» y «Abrí un paquete» de un insumo (0.18.37): lo que se abre para usar resta
/// del inventario y sale como «Insumos usados» en Ganancias.
class OpenSupplyButtons extends StatefulWidget {
  final Product product;
  final VoidCallback? onOpened;

  const OpenSupplyButtons({super.key, required this.product, this.onOpened});

  /// Con permiso para mover el stock y un insumo que no está en «Todas las sedes»
  static bool visibleFor(Product p) => p.isSupply && Permissions.mine(Perm.stockAdjust);

  @override
  State<OpenSupplyButtons> createState() => _OpenSupplyButtonsState();
}

class _OpenSupplyButtonsState extends State<OpenSupplyButtons> {
  bool _busy = false;

  Future<void> _open(int units) async {
    if (_busy) return;
    if (BranchRepository.instance.viewAll.value) {
      AppToast.showWarning(context, 'Estás viendo todas las sedes. Para mover stock, elige una sede en el menú.');
      return;
    }
    final p = widget.product;
    setState(() => _busy = true);
    try {
      String? variantId;
      if (p.hasVariants) {
        variantId = (await VariantPicker.pick(context, p))?.id;
        if (variantId == null) return;
      }
      final left = await ProductRepository.instance.openSupply(p.id, p.businessId, units, variantId: variantId);
      if (!mounted) return;
      if (left == null) {
        AppToast.showWarning(context, 'No alcanza: revisa cuánto queda de ${p.name}.');
      } else {
        AppToast.showSuccess(context, '${units > 1 ? 'Abriste un paquete' : 'Abriste otro'}: ${p.name}. ${left == 1 ? 'Queda 1' : 'Quedan $left'} por abrir.');
        widget.onOpened?.call();
      }
    } catch (e) {
      debugPrint('Abrir insumo: $e');
      if (mounted) AppToast.showError(context, 'No se pudo guardar. Inténtalo de nuevo.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.product;
    Widget button(String key, String label, int units) => OutlinedButton(
          key: ValueKey('$key-${p.id}'),
          onPressed: _busy || p.stock < units ? null : () => _open(units),
          style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
          child: Text(label),
        );
    return Wrap(
      spacing: AppSpace.sm,
      runSpacing: AppSpace.xs,
      alignment: WrapAlignment.end,
      children: [
        if (p.hasPack) button('open-pack', 'Abrí un paquete', p.packUnits!),
        button('open-one', 'Abrí otro', 1),
      ],
    );
  }
}
