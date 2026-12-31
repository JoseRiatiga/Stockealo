import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../core/design/color_swatch_dot.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../data/product_repository.dart';
import '../../models/product.dart';
import '../../models/product_variant.dart';
import '../widgets/barcode_modal.dart';
import '../widgets/open_supply.dart';
import '../widgets/product_image_view.dart';
import '../widgets/stock_status_badge.dart';
import 'product_form_screen.dart';
import '../../../auth/data/auth_repository.dart';
import '../../../team/data/team_repository.dart';
import '../../../suppliers/data/supplier_repository.dart';
import '../../../suppliers/models/purchase.dart';
import '../../../sales/presentation/screens/sell_screen.dart';
import '../../../home/navigation/app_places.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/danger_button.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/permissions/permission_guard.dart';
import '../../../business/data/branch_repository.dart';
import '../../../business/data/branch_prices.dart';
import '../../../../core/utils/money_input.dart';
import '../../../../core/services/data_events.dart';
import '../../../team/data/activity_repository.dart';
import '../../../business/data/transfer_repository.dart';
import '../../../business/presentation/screens/new_transfer_screen.dart';
import '../../../business/presentation/screens/transfers_screen.dart';
import '../../../home/navigation/app_pane.dart';

class ProductDetailScreen extends StatefulWidget {
  final Product product;

  const ProductDetailScreen({super.key, required this.product});

  @override
  State<ProductDetailScreen> createState() => _ProductDetailScreenState();
}

class _ProductDetailScreenState extends State<ProductDetailScreen> {
  final _repository = ProductRepository();
  final _authRepo = AuthRepository.instance;
  final _teamRepo = TeamRepository.instance;

  late Product _product;
  String _userRole = 'OWNER';

  @override
  void initState() {
    super.initState();
    _product = widget.product;
    _checkRole();
    // La lista no trae las variantes: se cargan aquí para ver tallas y colores
    _refreshProduct();
    _loadInTransit();
    _loadBranchPrices();
  }

  Future<void> _checkRole() async {
    final user = _authRepo.currentUser;
    if (user != null) {
      final role = await _teamRepo.getUserRoleInBusiness(
        businessId: _product.businessId,
        userId: user.id,
        userEmail: user.email,
      );
      if (mounted) setState(() => _userRole = role);
    }
  }

  // Con «Todas las sedes» solo se mira (0.18.14): editar o ajustar el stock es en una sede
  bool get canEdit => Permissions.can(_userRole, Perm.productsEdit) && !BranchRepository.instance.viewAll.value;
  bool get canViewCosts => Permissions.can(_userRole, Perm.costs);

  bool get _withVariants => _product.hasVariants && _product.variants.isNotEmpty;

  /// Último costo con cada proveedor, sacado de las entradas de mercancía
  List<SupplierCost> _supplierCosts = const [];

  Future<void> _refreshProduct() async {
    try {
      final updated = await _repository.getProductById(_product.id, _product.businessId);
      if (updated != null && mounted) setState(() => _product = updated);
      final costs = await SupplierRepository.instance.latestCosts(_product.businessId);
      if (mounted) setState(() => _supplierCosts = costs[_product.id] ?? const []);
    } catch (e) {
      debugPrint('No se pudo recargar el producto: $e');
    }
  }

  /// Lo agrega a la cuenta de Vender y lleva allá
  Future<void> _sell() async {
    await SellScreen.sell(context, _product);
    AppPlace.go(AppPlace.vender);
  }

  Future<void> _showAdjustStockDialog() async {
    if (!PermissionGuard.check(context, Perm.stockAdjust)) return;
    final c = context.colors;
    final variants = _product.variants;
    final totalController = TextEditingController(text: _product.stock.toString());
    final variantControllers = {
      for (final v in variants) v.id: TextEditingController(text: v.stock.toString()),
    };
    final reasonController = TextEditingController();

    int? parse(TextEditingController t) {
      final n = int.tryParse(t.text.trim());
      return n != null && n >= 0 ? n : null;
    }

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final valid = _withVariants
              ? variantControllers.values.every((t) => parse(t) != null)
              : parse(totalController) != null;
          final newTotal = _withVariants
              ? variantControllers.values.fold<int>(0, (s, t) => s + (parse(t) ?? 0))
              : (parse(totalController) ?? 0);
          return AppDialog(
icon: Icons.inventory_2_outlined,
title: 'Ajustar stock',
subtitle: _product.name,
content: SizedBox(
              width: 380,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _withVariants
                          ? 'Escribe cuántas unidades hay de cada talla y color. El total se calcula solo.'
                          : 'Indica la nueva cantidad física disponible y el motivo:',
                      style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted),
                    ),
                    const SizedBox(height: 14),
                    if (_withVariants) ...[
                      for (final v in variants)
                        Padding(
                          padding: const EdgeInsets.only(bottom: AppSpace.sm),
                          child: Row(
                            children: [
                              if (ColorSwatchDot.hasSwatch(v.colorHex)) ...[
                                ColorSwatchDot(hex: v.colorHex, hex2: v.colorHex2, size: 18),
                                const SizedBox(width: AppSpace.sm),
                              ],
                              Expanded(
                                child: Text(
                                  v.label.isEmpty ? 'Sin nombre' : v.label,
                                  style: TextStyle(fontSize: AppText.sizeBody, color: c.ink, fontWeight: FontWeight.w600),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              SizedBox(
                                width: 90,
                                child: TextField(
                                  controller: variantControllers[v.id],
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                                  textAlign: TextAlign.center,
                                  onChanged: (_) => setLocal(() {}),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    suffixText: 'u.',
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      Container(
                        margin: const EdgeInsets.only(top: AppSpace.xs, bottom: AppSpace.md),
                        padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: 10),
                        decoration: BoxDecoration(
                          color: c.surfaceMuted,
                          borderRadius: BorderRadius.circular(AppRadius.control),
                        ),
                        child: Row(
                          children: [
                            Text('Nuevo total', style: TextStyle(color: c.inkMuted, fontSize: AppText.sizeSmall)),
                            const Spacer(),
                            Text(
                              '$newTotal unidades',
                              style: TextStyle(color: c.ink, fontWeight: FontWeight.bold, fontSize: AppText.sizeBody),
                            ),
                          ],
                        ),
                      ),
                    ] else ...[
                      TextField(
                        controller: totalController,
                        keyboardType: TextInputType.number,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        autofocus: true,
                        onChanged: (_) => setLocal(() {}),
                        decoration: const InputDecoration(
                          labelText: 'Nuevo stock total',
                          prefixIcon: Icon(Icons.pin_outlined),
                        ),
                      ),
                      const SizedBox(height: AppSpace.md),
                    ],
                    TextField(
                      controller: reasonController,
                      decoration: const InputDecoration(
                        labelText: 'Motivo del ajuste',
                        hintText: 'Ej. Conteo físico, merma, compra...',
                        prefixIcon: Icon(Icons.comment_outlined),
                      ),
                    ),
                  ],
                ),
              ),
            ),
actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: valid ? () => Navigator.pop(ctx, true) : null,
                child: const Text('Guardar'),
              ),
            ],
);
        },
      ),
    );

    if (result == true) {
      final reason = reasonController.text.trim().isEmpty ? 'Ajuste manual de stock' : reasonController.text.trim();
      if (_withVariants) {
        await _repository.adjustVariantStocks(
          _product,
          {for (final e in variantControllers.entries) e.key: parse(e.value) ?? 0},
          reason,
        );
      } else {
        await _repository.adjustStock(_product.id, _product.businessId, parse(totalController)!, reason);
      }
      await _refreshProduct();
      if (mounted) {
        AppToast.show(context, message: 'Stock actualizado correctamente', type: ToastType.info);
      }
    }
  }

  Future<void> _confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
title: '¿Eliminar producto?',
content: Text('¿Seguro que deseas eliminar "${_product.name}" del catálogo?'),
actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          DangerButton(label: 'Eliminar', onPressed: () => Navigator.pop(ctx, true)),
        ],
),
    );

    if (confirmed == true) {
      await _repository.deleteProduct(_product.id, _product.businessId);
      if (mounted) {
        AppToast.show(context, message: 'Producto eliminado', type: ToastType.info);
        Navigator.pop(context, true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final isWide = MediaQuery.of(context).size.width >= 780;
    final hasDescription = _product.description != null && _product.description!.isNotEmpty;
    final showValuation = canViewCosts && _product.stock > 0;

    final rightColumn = <Widget>[
      _buildHeaderBlock(),
      const SizedBox(height: 14),
      _buildStockCard(),
      if (_withVariants) ...[
        const SizedBox(height: 14),
        _buildVariantsCard(),
      ],
      if (!_product.isSupply || canViewCosts) ...[const SizedBox(height: 14), _buildPricingCard()],
      if (canViewCosts && _supplierCosts.isNotEmpty) ...[
        const SizedBox(height: 14),
        _buildSupplierCostsCard(),
      ],
      if (showValuation) ...[
        const SizedBox(height: 14),
        _buildValuationCard(),
      ],
    ];

    return Scaffold(
      backgroundColor: c.paper,
      appBar: AppBar(
        // «Producto» (0.18.14): «Detalle de producto» se cortaba en el celular con los 4 botones
        title: const Text('Producto'),
        actions: [
          IconButton(
            icon: const Icon(Icons.qr_code_2_outlined),
            tooltip: 'Código de barras / QR',
            onPressed: () => BarcodeModal.show(context, _product),
          ),
          if (canEdit)
            IconButton(
              icon: const Icon(Icons.delete_outline_outlined),
              tooltip: 'Eliminar',
              onPressed: _confirmDelete,
            ),
        ],
      ),
      // 0.18.7: el scroll ocupa todo el ancho (rueda del mouse en cualquier lado) y
      // el contenido queda en la columna de 1040
      body: LayoutBuilder(
        builder: (context, box) {
          final side = ContentWidth.gutter(box.maxWidth, 1040);
          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              AppSpace.lg + side,
              AppSpace.lg,
              AppSpace.lg + side,
              MediaQuery.of(context).padding.bottom + 28,
            ),
            child: isWide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 340,
                        child: Column(
                          children: [
                            _buildPhotoCard(),
                            const SizedBox(height: 14),
                            _buildBarcodeCard(),
                            if (canEdit) ...[const SizedBox(height: 14), _buildQuickActionsCard()],
                            if (_showBranchPrices) ...[const SizedBox(height: 14), _buildBranchPricesCard()],
                          ],
                        ),
                      ),
                      const SizedBox(width: 20),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ...rightColumn,
                            if (hasDescription) ...[
                              const SizedBox(height: 14),
                              _buildDescriptionCard(),
                            ],
                          ],
                        ),
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildPhotoCard(),
                      const SizedBox(height: 14),
                      ...rightColumn,
                      const SizedBox(height: 14),
                      _buildBarcodeCard(),
                      if (_showBranchPrices) ...[const SizedBox(height: 14), _buildBranchPricesCard()],
                      if (hasDescription) ...[
                        const SizedBox(height: 14),
                        _buildDescriptionCard(),
                      ],
                    ],
                  ),
          );
        },
      ),
    );
  }

  /// Tarjeta base del diseño: superficie con borde fino
  Widget _card({required Widget child, EdgeInsets padding = const EdgeInsets.all(18), Color? color}) {
    final c = context.colors;
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? c.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: c.line),
      ),
      child: child,
    );
  }

  Widget _row(String label, String value, {Color? valueColor, bool bold = false}) {
    final c = context.colors;
    return Row(
      children: [
        Expanded(child: Text(label, style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted))),
        const SizedBox(width: AppSpace.sm),
        Text(
          value,
          style: TextStyle(
            fontSize: AppText.sizeBody,
            fontWeight: bold ? FontWeight.bold : FontWeight.w600,
            color: valueColor ?? c.ink,
          ),
        ),
      ],
    );
  }

  Future<void> _edit() async {
    final updated = await AppPane.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => ProductFormScreen(productToEdit: _product, businessId: _product.businessId)),
    );
    if (updated == true) _refreshProduct();
  }

  /// La foto y, debajo, «Editar producto» en grande (0.18.22): antes era un lápiz arriba
  Widget _buildPhotoCard() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildPhoto(),
          if (canEdit) ...[
            const SizedBox(height: AppSpace.md),
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: _edit,
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Editar producto'),
            ),
          ],
        ],
      );

  Widget _buildPhoto() {
    return _card(
      padding: const EdgeInsets.all(AppSpace.sm),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.control),
        child: ProductImageView(
          imagePath: _product.photoPath,
          width: double.infinity,
          height: 240,
          iconSize: 64,
          placeholderText: 'Sin foto asignada',
        ),
      ),
    );
  }

  Widget _buildBarcodeCard() {
    final c = context.colors;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => BarcodeModal.show(context, _product),
        borderRadius: BorderRadius.circular(AppRadius.card),
        child: _card(
          color: Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: AppSpace.md),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(AppSpace.sm),
                decoration: BoxDecoration(
                  color: c.surfaceMuted,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.qr_code_outlined, size: 22, color: c.accent),
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Código / SKU', style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkMuted)),
                    const SizedBox(height: 2),
                    Text(
                      _product.code,
                      style: TextStyle(fontSize: AppText.sizeBody, fontWeight: FontWeight.bold, color: c.ink),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_outlined, size: 20, color: c.inkFaint),
            ],
          ),
        ),
      ),
    );
  }

  /// «Ajustar stock físico». Vender ya está junto al stock: aquí no se repite
  /// (0.16.7, hallazgo 9: «Vender» y «Registrar venta» hacían lo mismo)
  Widget _buildQuickActionsCard() {
    final branches = BranchRepository.instance;
    final canTransfer = branches.openBranches.isNotEmpty && branches.activeUsable && TransfersScreen.canSend() && _product.stock > 0;
    if (_withVariants && !canTransfer && _inTransit.isEmpty) return const SizedBox.shrink();
    return _card(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Con tallas o colores se ajusta en «Tallas y colores» (0.18.22)
          if (!_withVariants)
            OutlinedButton.icon(
              onPressed: _showAdjustStockDialog,
              icon: const Icon(Icons.tune_outlined, size: 17),
              label: const Text('Ajustar stock físico'),
            ),
          // Traslados entre sedes (0.18.5)
          if (canTransfer) ...[
            if (!_withVariants) const SizedBox(height: AppSpace.sm),
            OutlinedButton.icon(
              onPressed: _sendToBranch,
              icon: const Icon(Icons.swap_horiz_outlined, size: 17),
              label: const Text('Enviar a otra sede'),
            ),
          ],
          for (final line in _inTransit)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.sm),
              child: Text(line, style: AppText.small(context, color: context.colors.inkMuted)),
            ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Precio en cada sede (0.18.12)

  /// Dueño y administradores (los que eligen sede), con sedes abiertas
  bool get _showBranchPrices =>
      canEdit && !_product.isSupply && BranchRepository.instance.canSwitch && BranchRepository.instance.openBranches.isNotEmpty;

  Map<String, double> _branchPrices = const {};

  Future<void> _loadBranchPrices() async {
    if (BranchRepository.instance.openBranches.isEmpty) return;
    final prices = await BranchPrices.ofItem(_product.id);
    if (mounted) setState(() => _branchPrices = prices);
  }

  /// El precio del negocio (aunque la sede elegida tenga precio propio)
  double get _businessPrice => _product.businessPrice ?? _product.salePrice;

  Widget _buildBranchPricesCard() {
    final c = context.colors;
    final repo = BranchRepository.instance;
    Widget row(String name, String price, {String? tag, VoidCallback? onTap, Key? key}) => InkWell(
          key: key,
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.small),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Expanded(child: Text(name, style: AppText.body(context))),
                if (tag != null) ...[
                  Text(tag, style: AppText.caption(context).copyWith(color: c.accent, fontWeight: FontWeight.w600)),
                  const SizedBox(width: AppSpace.sm),
                ],
                Text(price, style: AppText.body(context, weight: FontWeight.w600)),
                if (onTap != null) Icon(Icons.chevron_right_outlined, size: 18, color: c.inkMuted),
              ],
            ),
          ),
        );
    return _card(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Precio en cada sede', style: AppText.title(context)),
          const SizedBox(height: 2),
          Text('Todas cobran el precio del negocio, salvo las que tengan precio propio.', style: AppText.small(context, color: c.inkMuted)),
          const SizedBox(height: AppSpace.sm),
          row(repo.mainName, CurrencyFormatter.format(_businessPrice), tag: 'Precio del negocio'),
          for (final b in repo.openBranches)
            row(
              b.name,
              CurrencyFormatter.format(_branchPrices[b.id] ?? _businessPrice),
              tag: _branchPrices.containsKey(b.id) ? 'Precio propio' : null,
              key: ValueKey('branch-price-${b.id}'),
              onTap: () => _editBranchPrice(b.id, b.name),
            ),
        ],
      ),
    );
  }

  Future<void> _editBranchPrice(String branchId, String branchName) async {
    final own = _branchPrices[branchId];
    final controller = TextEditingController(text: own == null ? '' : MoneyInput.text(own));
    // 'guardar', 'negocio' o null (cancelar). La ventana va en el navegador raíz: la
    // ficha está dentro del panel, y un pop normal cerraba la ficha (prueba en Chrome)
    final action = await AppDialog.show<String>(
      context: context,
      icon: Icons.sell_outlined,
      title: 'Precio en $branchName',
      subtitle: 'El precio del negocio es ${CurrencyFormatter.format(_businessPrice)}. Si lo cambias, esta sede no cambia.',
      content: TextField(
        controller: controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: MoneyInput.formatters,
        decoration: const InputDecoration(labelText: 'Precio propio', prefixText: '\$ '),
      ),
      actions: [
        if (own != null)
          TextButton(onPressed: () => Navigator.of(context, rootNavigator: true).pop('negocio'), child: const Text('Volver al precio del negocio')),
        FilledButton(onPressed: () => Navigator.of(context, rootNavigator: true).pop('guardar'), child: const Text('Guardar')),
      ],
    );
    final value = MoneyInput.parse(controller.text);
    controller.dispose();
    if (action == null || !mounted) return;
    final price = action == 'negocio' || value <= 0 || value == _businessPrice ? null : value;
    try {
      await BranchPrices.set(businessId: _product.businessId, branchId: branchId, itemId: _product.id, price: price);
      ActivityRepository.instance.log(
        businessId: _product.businessId,
        action: ActivityAction.productUpdate,
        summary: price == null
            ? '${_product.name} vuelve al precio del negocio en $branchName'
            : 'Puso a ${_product.name} el precio ${CurrencyFormatter.format(price)} en $branchName',
        data: {'product_id': _product.id, 'branch_id': branchId, 'price': price},
      );
      DataEvents.instance.productsChanged();
      await _loadBranchPrices();
      await _refreshProduct();
      if (mounted) {
        AppToast.showSuccess(context, price == null ? '$branchName cobra el precio del negocio.' : '$branchName cobra ${CurrencyFormatter.format(price)}.');
      }
    } catch (e) {
      if (mounted) AppToast.showError(context, e.toString().replaceFirst('Exception: ', ''));
    }
  }

  /// «3 en camino a Norte» (0.18.5)
  List<String> _inTransit = const [];

  Future<void> _loadInTransit() async {
    if (BranchRepository.instance.openBranches.isEmpty) return;
    try {
      final all = await TransferRepository.instance.list(_product.businessId);
      final lines = TransferRepository.inTransitFrom(all, BranchRepository.active)[_product.id] ?? const [];
      if (mounted) setState(() => _inTransit = lines);
    } catch (_) {
      // Sin conexión no se muestra
    }
  }

  Future<void> _sendToBranch() async {
    final sent = await NewTransferScreen.open(
      context,
      businessId: _product.businessId,
      fromBranchId: BranchRepository.active,
      preset: _product.hasVariants && _product.variants.isNotEmpty ? const [] : [(product: _product, quantity: 1)],
    );
    if (sent == true && mounted) {
      await _refreshProduct();
      await _loadInTransit();
    }
  }

  Widget _buildHeaderBlock() {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: c.surfaceMuted,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(color: c.line),
              ),
              child: Text(
                _product.category,
                style: TextStyle(color: c.inkMuted, fontWeight: FontWeight.w600, fontSize: AppText.sizeCaption),
              ),
            ),
            StockStatusBadge(product: _product),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          _product.name,
          style: TextStyle(fontSize: AppText.sizeHeading, fontWeight: FontWeight.bold, color: c.ink, height: 1.25),
        ),
      ],
    );
  }

  Widget _buildStockCard() {
    final c = context.colors;
    final variants = _product.variants;
    final outOfStock = variants.where((v) => v.stock <= 0).length;
    return _card(
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Inventario disponible', style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkMuted)),
                const SizedBox(height: 6),
                Text(
                  '${_product.stock} ${_product.stock == 1 ? 'unidad' : 'unidades'}',
                  style: TextStyle(fontSize: AppText.sizePage, fontWeight: FontWeight.bold, color: c.ink),
                ),
                if (_product.hasPack && _product.stock >= _product.packUnits!)
                  Text(_product.stockText, style: AppText.small(context, weight: FontWeight.w600)),
                const SizedBox(height: AppSpace.xs),
                Text(
                  _withVariants
                      ? 'Suma de ${variants.length} ${variants.length == 1 ? 'variante' : 'variantes'}'
                          '${outOfStock > 0 ? ' · $outOfStock agotada${outOfStock == 1 ? '' : 's'}' : ''}'
                      : '${_product.isSupply ? 'Insumo · ' : ''}${_product.alertText}',
                  style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpace.md),
          if (_product.isSupply)
            // Un insumo no se vende: se abre para usarlo (0.18.37)
            if (OpenSupplyButtons.visibleFor(_product))
              Flexible(child: OpenSupplyButtons(product: _product, onOpened: _refreshProduct))
            else
              const SizedBox.shrink()
          else
          FilledButton.icon(
            onPressed: _sell,
            icon: const Icon(Icons.shopping_bag_outlined, size: 17),
            label: const Text('Vender'),
          ),
        ],
      ),
    );
  }

  /// Tallas y colores, agrupados por talla, con la cantidad de cada uno
  Widget _buildVariantsCard() {
    final c = context.colors;
    final groups = <String, List<ProductVariant>>{};
    for (final v in _product.variants) {
      groups.putIfAbsent(v.attributeValue.trim(), () => []).add(v);
    }
    final firstName = _product.variants.first.attributeName.trim();
    final plural = switch (firstName.toLowerCase()) {
      '' || 'talla' => 'Tallas',
      'presentación' => 'Presentaciones',
      _ => firstName,
    };
    final title = _product.variants.any((v) => v.hasSecondAttribute) ? '$plural y colores' : plural;

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(title, style: TextStyle(fontWeight: FontWeight.bold, fontSize: AppText.sizeBody, color: c.ink)),
              ),
              if (canEdit)
                TextButton.icon(
                  onPressed: _showAdjustStockDialog,
                  icon: const Icon(Icons.tune_outlined, size: 16),
                  label: const Text('Ajustar'),
                ),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          for (final entry in groups.entries) ...[
            if (entry.key.isNotEmpty && entry.value.any((v) => v.hasSecondAttribute))
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.sm, bottom: 6),
                child: Text(
                  '${firstName.isEmpty ? 'Talla' : firstName} ${entry.key} · '
                  '${entry.value.fold<int>(0, (s, v) => s + v.stock)} u.',
                  style: TextStyle(fontSize: AppText.sizeCaption, fontWeight: FontWeight.w600, color: c.inkMuted),
                ),
              ),
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
              children: [
                for (final v in entry.value) _variantChip(v, showFirst: !v.hasSecondAttribute || entry.key.isEmpty),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
          ],
        ],
      ),
    );
  }

  Widget _variantChip(ProductVariant v, {required bool showFirst}) {
    final c = context.colors;
    final out = v.stock <= 0;
    final name = showFirst ? v.label : (v.attribute2Value ?? '').trim();
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
      decoration: BoxDecoration(
        color: out ? c.dangerSoft : c.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: out ? c.danger.withValues(alpha: 0.3) : c.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (ColorSwatchDot.hasSwatch(v.colorHex)) ...[
            ColorSwatchDot(hex: v.colorHex, hex2: v.colorHex2, size: 16),
            const SizedBox(width: 6),
          ],
          Text(
            name.isEmpty ? 'Sin nombre' : name,
            style: TextStyle(fontSize: AppText.sizeSmall, color: c.ink, fontWeight: FontWeight.w500),
          ),
          const SizedBox(width: AppSpace.sm),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: out ? c.danger : c.surface,
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Text(
              out ? 'Agotado' : '${v.stock}',
              style: TextStyle(
                fontSize: AppText.sizeCaption,
                fontWeight: FontWeight.bold,
                color: out ? Colors.white : c.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPricingCard() {
    final c = context.colors;
    return _card(
      child: _product.isSupply
          ? _row('Costo de cada unidad', _product.purchasePrice > 0 ? CurrencyFormatter.format(_product.purchasePrice) : 'Sin costo')
          : Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Precio de venta', style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
              ),
              Text(
                CurrencyFormatter.format(_product.salePrice),
                style: TextStyle(fontSize: AppText.sizeHeading, fontWeight: FontWeight.bold, color: c.ink),
              ),
            ],
          ),
          if (_product.sellsPack) ...[
            const SizedBox(height: 10),
            _row('Paquete de ${_product.packUnits}', CurrencyFormatter.format(_product.packPrice!)),
          ],
          if (canViewCosts) ...[
            Divider(height: 24, color: c.line),
            _row('Costo de compra', _product.purchasePrice > 0 ? CurrencyFormatter.format(_product.purchasePrice) : 'Sin costo'),
            const SizedBox(height: 10),
            // Sin costo no hay ganancia que mostrar (0.18.14): antes decía «+100 %»
            if (_product.purchasePrice <= 0)
              Align(
                alignment: Alignment.centerLeft,
                child: Text('Pon el costo para ver la ganancia.', style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
              )
            else
              _row(
                'Ganancia por unidad',
                '${CurrencyFormatter.format(_product.profit)} (${_product.profitMarginLabel(decimals: 1)})',
                valueColor: _product.profit >= 0 ? c.success : c.danger,
                bold: true,
              ),
            if (_product.sellsBelowCost) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  'Por debajo del costo: cada venta deja pérdida',
                  style: TextStyle(fontSize: AppText.sizeCaption, color: c.danger),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  /// Lo que cobra cada proveedor por este producto (última compra), el más barato arriba
  Widget _buildSupplierCostsCard() {
    final c = context.colors;
    const months = ['ene', 'feb', 'mar', 'abr', 'may', 'jun', 'jul', 'ago', 'sep', 'oct', 'nov', 'dic'];
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Costo por proveedor', style: TextStyle(fontWeight: FontWeight.bold, fontSize: AppText.sizeBody, color: c.ink)),
          Text('Según tus últimas entradas de mercancía', style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkMuted)),
          const SizedBox(height: AppSpace.md),
          for (final (i, s) in _supplierCosts.indexed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(s.supplierName, style: TextStyle(color: c.ink, fontWeight: FontWeight.w600, fontSize: AppText.sizeSmall)),
                        Text(
                          '${s.date.day} ${months[s.date.month - 1]} ${s.date.year}'
                          '${s.change == null || s.change == 0 ? '' : (s.change! > 0 ? ' · subió ${CurrencyFormatter.format(s.change!)}' : ' · bajó ${CurrencyFormatter.format(-s.change!)}')}',
                          style: TextStyle(color: (s.change ?? 0) > 0 ? c.warning : c.inkMuted, fontSize: AppText.sizeCaption),
                        ),
                      ],
                    ),
                  ),
                  if (i == 0 && _supplierCosts.length > 1)
                    Container(
                      margin: const EdgeInsets.only(right: AppSpace.sm),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(color: c.successSoft, borderRadius: BorderRadius.circular(AppRadius.pill)),
                      child: Text('Más barato', style: TextStyle(color: c.success, fontSize: AppText.sizeCaption, fontWeight: FontWeight.w600)),
                    ),
                  Text(CurrencyFormatter.format(s.unitCost), style: TextStyle(color: c.ink, fontWeight: FontWeight.bold)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildValuationCard() {
    final c = context.colors;
    final totalCost = _product.purchasePrice * _product.stock;
    final totalSale = _product.salePrice * _product.stock;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Valor del inventario',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: AppText.sizeBody, color: c.ink),
          ),
          const SizedBox(height: AppSpace.md),
          _row('Invertido en stock', CurrencyFormatter.format(totalCost)),
          // Un insumo no se vende: no hay venta ni ganancia que estimar (0.18.37)
          if (!_product.isSupply) ...[
            const SizedBox(height: AppSpace.sm),
            _row('Venta total estimada', CurrencyFormatter.format(totalSale)),
            const SizedBox(height: AppSpace.sm),
            _row('Ganancia proyectada', CurrencyFormatter.format(totalSale - totalCost), valueColor: c.success, bold: true),
          ],
        ],
      ),
    );
  }

  Widget _buildDescriptionCard() {
    final c = context.colors;
    return _card(
      padding: const EdgeInsets.all(AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Descripción / notas',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: AppText.sizeSmall, color: c.inkMuted),
          ),
          const SizedBox(height: 6),
          Text(_product.description!, style: TextStyle(color: c.ink, fontSize: AppText.sizeSmall, height: 1.4)),
        ],
      ),
    );
  }
}
