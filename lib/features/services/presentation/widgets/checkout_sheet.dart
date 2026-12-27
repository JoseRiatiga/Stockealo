import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/models/business.dart';
import '../../../auth/data/auth_repository.dart';
import '../../../cash/presentation/widgets/open_cash.dart';
import '../../../sales/data/sales_repository.dart';
import '../../models/service_models.dart';
import '../../../sales/models/cart_item.dart';
import '../../../products/models/product.dart';
import '../../../products/data/product_repository.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../customers/data/customer_repository.dart';
import '../../../sales/models/payment_method.dart';
import '../../../sales/models/transfer_info.dart';
import '../../../sales/presentation/widgets/transfer_fields.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/permissions/permission_guard.dart';
import '../../../team/presentation/widgets/authorization_gate.dart';
import 'service_receipt.dart';

/// Cobrar un trabajo listo: efectivo, Nequi, transferencia o fiado, con descuento y
/// propina. Cada servicio queda como una línea de venta; después se entrega.
/// 0.14.0: también se cobran productos o repuestos (pomada, shampoo, una llanta),
/// que salen del inventario y no dejan comisión.
class CheckoutSheet extends StatefulWidget {
  final WorkOrder order;
  final Business business;
  final Map<String, String> staffNames;

  /// Avisa apenas el servicio queda cobrado, aunque falten los productos (0.18.30)
  final VoidCallback? onCharged;

  const CheckoutSheet({super.key, required this.order, required this.business, required this.staffNames, this.onCharged});

  /// true si el servicio quedó cobrado, así se haya cerrado la ventana sin cobrar el resto
  static Future<bool> show(
    BuildContext context, {
    required WorkOrder order,
    required Business business,
    required Map<String, String> staffNames,
  }) async {
    var charged = false;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => CheckoutSheet(order: order, business: business, staffNames: staffNames, onCharged: () => charged = true),
    );
    return charged;
  }

  @override
  State<CheckoutSheet> createState() => _CheckoutSheetState();
}

class _CheckoutSheetState extends State<CheckoutSheet> {
  final _discount = TextEditingController();
  final _tip = TextEditingController();
  late final _customer = TextEditingController(text: widget.order.customerName ?? '');
  String _method = 'EFECTIVO';
  bool _saving = false;

  /// La hora del cobro del servicio, cuando ya quedó hecho. Si después falla el abono o un
  /// producto, «Cobrar» solo termina lo que falta: el servicio no se repite (0.18.30)
  DateTime? _chargedAt;
  bool _deposited = false;

  /// El servicio se cobró y lo demás falló: la ventana pasa a mostrar solo lo que falta
  bool _halfDone = false;
  String? _authId;

  /// Productos o repuestos que se cobran con el servicio
  final List<CartItem> _products = [];

  /// Pago mixto: cuánto en cada medio (0.14.0)
  final _split = {for (final m in PaymentMethod.forMixed) m: TextEditingController()};

  /// Fiado con abono: lo que paga ahora (el resto queda debiendo)
  final _deposit = TextEditingController();

  /// Banco y referencia si entra algo por transferencia (0.18.12)
  final _transfer = TransferController();
  bool get _asksTransfer => TransferInfo.appliesTo(_method, _method == PaymentMethod.mixed ? _splitValues : null);

  Map<String, double> get _splitValues => {
        for (final e in _split.entries)
          if ((double.tryParse(e.value.text.trim()) ?? 0) > 0) e.key: double.parse(e.value.text.trim()),
      };

  double get _depositValue => double.tryParse(_deposit.text.trim()) ?? 0;

  double get _productsTotal => _products.fold(0.0, (t, l) => t + l.subtotal);

  Future<void> _addProduct() async {
    final picked = await ProductPickerSheet.show(context, businessId: widget.business.id);
    if (picked == null || !mounted) return;
    setState(() {
      final i = _products.indexWhere((l) => l.product.id == picked.product.id && l.variant?.id == picked.variant?.id);
      if (i >= 0) {
        if (_products[i].quantity < _products[i].availableStock) _products[i].quantity++;
      } else {
        _products.add(picked);
      }
    });
  }

  @override
  void dispose() {
    for (final c in [_discount, _tip, _customer, _deposit, ..._split.values]) {
      c.dispose();
    }
    _transfer.dispose();
    super.dispose();
  }

  double get _sub => widget.order.subtotal;
  double get _disc => (double.tryParse(_discount.text.trim()) ?? 0).clamp(0, _sub).toDouble();
  double get _tipValue => double.tryParse(_tip.text.trim()) ?? 0;
  double get _total => _sub - _disc + _productsTotal;

  bool get _owesDeposit => _method == 'FIADO' && _depositValue > 0 && !_deposited;

  /// El servicio ya se cobró: lo que falta es el abono, los productos o nada
  Future<void> _finish() async {
    setState(() => _saving = true);
    try {
      // Fiado con abono: lo que paga ahora baja la deuda de una vez
      if (_owesDeposit) {
        final customer = await CustomerRepository.instance.findByName(widget.business.id, _customer.text.trim());
        if (customer != null) {
          await CustomerRepository.instance.recordPayment(
            customerId: customer.id,
            businessId: widget.business.id,
            amount: _depositValue,
            paymentMethod: 'EFECTIVO',
            notes: ServiceReceipt.depositNote(widget.order),
            // Servicios por sede (0.18.13): el abono es de la sede del trabajo
            debtBranchId: widget.order.branchId,
          );
        }
        _deposited = true;
      }
      // Los productos o repuestos: venta normal que descuenta el inventario
      if (_products.isNotEmpty) {
        await SalesRepository.instance.recordMultiProductSale(
          authRequestId: _authId,
          businessId: widget.business.id,
          items: _products,
          paymentMethod: _method == PaymentMethod.mixed ? PaymentMethod.cash : _method,
          transfer: _method == PaymentMethod.transfer ? _transfer.info : null,
          customerName: _customer.text.trim().isEmpty ? null : _customer.text.trim(),
          notes: 'Con la orden ${widget.order.title}',
          // Para que salgan en el recibo del servicio (0.18.29)
          workOrderId: widget.order.id,
          now: _chargedAt,
        );
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      _failed(e);
    }
  }

  void _failed(Object e) {
    if (!mounted) return;
    setState(() {
      _saving = false;
      _halfDone = _chargedAt != null;
    });
    AppToast.showError(context, e.toString().replaceFirst('Exception: ', ''));
  }

  Future<void> _pay() async {
    if (_chargedAt != null) return _finish();
    if (!PermissionGuard.check(context, Perm.servicesCharge)) return;
    if (_method == 'FIADO' && _customer.text.trim().isEmpty) {
      AppToast.showWarning(context, 'Para fiar escribe el nombre del cliente.');
      return;
    }
    // Mixto: los medios suman lo de los servicios (los productos van aparte, en efectivo)
    final servicesTotal = _sub - _disc;
    if (_method == PaymentMethod.mixed) {
      final sum = _splitValues.values.fold(0.0, (t, v) => t + v);
      if ((sum - servicesTotal).abs() > 1) {
        AppToast.showWarning(context,
            'Los medios suman ${CurrencyFormatter.format(sum)} y los servicios son ${CurrencyFormatter.format(servicesTotal)}.');
        return;
      }
    }
    if (_method == 'FIADO' && _depositValue >= servicesTotal && servicesTotal > 0) {
      AppToast.showWarning(context, 'El abono cubre todo: mejor cóbralo en efectivo o Nequi.');
      return;
    }
    // Fiar sin permiso o por encima del fiado máximo pide autorización (0.15.0)
    // con los productos, que también quedan fiados (0.18.30)
    String? authId;
    if (_method == 'FIADO') {
      final credit = servicesTotal + _productsTotal;
      final name = _customer.text.trim();
      final limit = Permissions.myLimit(RoleLimit.creditMax);
      final owes = (await CustomerRepository.instance.findByName(widget.business.id, name))?.debtBalance ?? 0;
      final reasons = [
        if (!Permissions.mine(Perm.credit)) 'Tu rol no permite fiar.',
        if (limit != null && owes + credit > limit + 0.5)
          '$name quedaría debiendo ${CurrencyFormatter.format(owes + credit)} y el límite de fiado es '
              '${CurrencyFormatter.format(limit)}.',
      ];
      if (!mounted) return;
      if (reasons.isNotEmpty) {
        authId = await AuthorizationGate.allow(
          context,
          businessId: widget.business.id,
          action: 'Fiar ${CurrencyFormatter.format(credit)} a $name',
          reasons: reasons,
          amount: credit,
        );
        if (authId == null || !mounted) return;
      }
    }
    // Caja obligatoria: si el negocio la usa y está cerrada, se abre aquí mismo
    final user = AuthRepository.instance.currentUser;
    if (!await CashGate.ensureOpen(context, business: widget.business, userName: user?.displayName ?? '')) return;
    if (!mounted) return;
    setState(() => _saving = true);
    try {
      // Guarda la venta, las comisiones y el trabajo pagado en la misma operación
      final sales = await SalesRepository.instance.recordServiceSale(
        authRequestId: authId,
        order: widget.order,
        paymentMethod: _method,
        customerName: _customer.text,
        discountAmount: _disc,
        staffNames: widget.staffNames,
        tipAmount: _tipValue,
        paymentSplit: _method == PaymentMethod.mixed ? _splitValues : null,
        transfer: _asksTransfer ? _transfer.info : null,
      );
      _authId = authId;
      _chargedAt = sales.first.date;
      widget.onCharged?.call();
    } catch (e) {
      return _failed(e);
    }
    if (mounted) await _finish();
  }

  /// Productos o repuestos que se llevan con el servicio
  List<Widget> _productRows(StockealoColors c) => [
        for (final l in _products)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Expanded(child: Text('${l.quantity} × ${l.displayName}', style: TextStyle(color: c.ink, fontSize: AppText.sizeBody))),
                IconButton(
                  tooltip: 'Quitar uno',
                  visualDensity: VisualDensity.compact,
                  onPressed: _saving ? null : () => setState(() => l.quantity > 1 ? l.quantity-- : _products.remove(l)),
                  icon: const Icon(Icons.remove_circle_outline, size: 18),
                ),
                Text(CurrencyFormatter.format(l.subtotal), style: TextStyle(color: c.ink)),
              ],
            ),
          ),
      ];

  /// El servicio ya se cobró y algo falló después: solo se ve lo que falta
  List<Widget> _pending(StockealoColors c) => [
        AppCard(
          child: Text(
            'El servicio ya quedó cobrado. ${_owesDeposit ? 'Falta anotar el abono de ${CurrencyFormatter.format(_depositValue)}${_products.isEmpty ? '.' : ' y cobrar los productos.'}' : _products.isEmpty ? 'No falta nada más.' : 'Falta cobrar los productos.'}',
            style: AppText.body(context),
          ),
        ),
        const SizedBox(height: AppSpace.md),
        ..._productRows(c),
        const SizedBox(height: AppSpace.lg),
        if (_owesDeposit || _products.isNotEmpty) ...[
          FilledButton(
            onPressed: _saving ? null : _finish,
            child: Text(_saving
                ? 'Cobrando...'
                : _products.isEmpty
                    ? 'Anotar el abono'
                    : 'Cobrar lo que falta: ${CurrencyFormatter.format(_productsTotal)}'),
          ),
          const SizedBox(height: AppSpace.sm),
        ],
        OutlinedButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(_owesDeposit || _products.isNotEmpty ? 'Terminar sin cobrar lo demás' : 'Terminar'),
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final o = widget.order;
    final digits = [FilteringTextInputFormatter.digitsOnly];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: ContentWidth(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.lg),
          children: [
            Text('Cobrar ${o.title}', style: TextStyle(fontSize: AppText.sizeHeading, fontWeight: FontWeight.w700, color: c.ink)),
            const SizedBox(height: AppSpace.md),
            if (_halfDone) ..._pending(c) else ...[
              for (final l in o.lines)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${l.name}${l.staffIds.isEmpty ? '' : ' · ${l.staffIds.map((id) => widget.staffNames[id] ?? 'Empleado').join(', ')}'}',
                          style: TextStyle(color: c.ink, fontSize: AppText.sizeBody),
                        ),
                      ),
                      Text(CurrencyFormatter.format(l.price), style: TextStyle(color: c.ink)),
                    ],
                  ),
                ),
              ..._productRows(c),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _addProduct,
                  icon: const Icon(Icons.add_shopping_cart_outlined, size: 18),
                  label: const Text('Agregar producto o repuesto'),
                ),
              ),
              Divider(color: c.line),
              const SizedBox(height: AppSpace.sm),
              // La ayuda de Propina no baja la casilla de Descuento
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _discount,
                      keyboardType: TextInputType.number,
                      inputFormatters: digits,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(labelText: 'Descuento', prefixText: '\$ ', isDense: true),
                    ),
                  ),
                  const SizedBox(width: AppSpace.md),
                  Expanded(
                    child: TextField(
                      controller: _tip,
                      keyboardType: TextInputType.number,
                      inputFormatters: digits,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Propina',
                        prefixText: '\$ ',
                        isDense: true,
                        helperText: 'Completa para quien atendió',
                        helperMaxLines: 2,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.md),
              Wrap(
                spacing: AppSpace.sm,
                children: [
                  for (final (code, label) in const [
                    ('EFECTIVO', 'Efectivo'),
                    ('NEQUI', 'Nequi'),
                    ('TRANSFERENCIA', 'Transferencia'),
                    ('MIXTO', 'Mixto'),
                    ('FIADO', 'Fiado'),
                  ])
                    ChoiceChip(label: Text(label), selected: _method == code, onSelected: (_) => setState(() => _method = code)),
                ],
              ),
              if (_method == PaymentMethod.mixed) ...[
                const SizedBox(height: AppSpace.md),
                Text('¿Cuánto en cada medio? (los servicios: ${CurrencyFormatter.format(_sub - _disc)})',
                    style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
                const SizedBox(height: AppSpace.xs),
                Wrap(
                  spacing: AppSpace.sm,
                  runSpacing: AppSpace.sm,
                  children: [
                    for (final e in _split.entries)
                      SizedBox(
                        width: 150,
                        child: TextField(
                          controller: e.value,
                          keyboardType: TextInputType.number,
                          inputFormatters: digits,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(labelText: PaymentMethod.label(e.key), prefixText: '\$ ', isDense: true),
                        ),
                      ),
                  ],
                ),
              ],
              // Banco y referencia, opcionales (0.18.12)
              if (_asksTransfer) ...[
                const SizedBox(height: AppSpace.md),
                TransferFields(controller: _transfer),
              ],
              if (_method == 'FIADO') ...[
                const SizedBox(height: AppSpace.md),
                TextField(
                  controller: _customer,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Cliente que queda debiendo'),
                ),
                const SizedBox(height: AppSpace.sm),
                TextField(
                  controller: _deposit,
                  keyboardType: TextInputType.number,
                  inputFormatters: digits,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'Abona ahora (opcional)',
                    prefixText: '\$ ',
                    helperText: _depositValue > 0
                        ? 'Queda debiendo ${CurrencyFormatter.format((_sub - _disc - _depositValue).clamp(0, double.infinity))}'
                        : 'En efectivo; el resto queda fiado',
                  ),
                ),
              ],
              const SizedBox(height: AppSpace.lg),
              FilledButton(
                onPressed: _saving ? null : _pay,
                child: Text(_saving
                    ? 'Cobrando...'
                    : 'Cobrar ${CurrencyFormatter.format(_total)}${_tipValue > 0 ? ' + ${CurrencyFormatter.format(_tipValue)} de propina' : ''}'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Elegir un producto del inventario (con talla o color si tiene) para cobrarlo
/// junto con el servicio. Devuelve una línea de 1 unidad.
class ProductPickerSheet extends StatefulWidget {
  final String businessId;

  const ProductPickerSheet({super.key, required this.businessId});

  static Future<CartItem?> show(BuildContext context, {required String businessId}) => AppSheet.show<CartItem>(
        context: context,
        title: 'Agregar producto o repuesto',
        subtitle: 'Sale del inventario al cobrar.',
        builder: (_) => ProductPickerSheet(businessId: businessId),
      );

  @override
  State<ProductPickerSheet> createState() => _ProductPickerSheetState();
}

class _ProductPickerSheetState extends State<ProductPickerSheet> {
  final _query = TextEditingController();
  List<Product> _found = const [];

  @override
  void initState() {
    super.initState();
    _search('');
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    final list = await ProductRepository.instance.searchProducts(q, businessId: widget.businessId);
    if (mounted) setState(() => _found = list.where((p) => p.isActive && p.stock > 0).take(40).toList());
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _query,
          autofocus: true,
          onChanged: _search,
          decoration: const InputDecoration(hintText: 'Buscar producto', prefixIcon: Icon(Icons.search_outlined)),
        ),
        const SizedBox(height: AppSpace.sm),
        if (_found.isEmpty)
          Padding(
            padding: const EdgeInsets.all(AppSpace.lg),
            child: Text('No hay productos con existencias con ese nombre.', textAlign: TextAlign.center, style: TextStyle(color: c.inkMuted)),
          ),
        for (final p in _found)
          if (p.variants.isEmpty)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(p.name),
              subtitle: Text('Quedan ${p.stock}'),
              trailing: Text(CurrencyFormatter.format(p.salePrice)),
              onTap: () => Navigator.pop(context, CartItem(product: p)),
            )
          else
            for (final v in p.variants.where((v) => v.stock > 0))
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${p.name} (${v.label})'),
                subtitle: Text('Quedan ${v.stock}'),
                trailing: Text(CurrencyFormatter.format(p.salePrice + v.additionalPrice)),
                onTap: () => Navigator.pop(context, CartItem(product: p, variant: v)),
              ),
      ],
    );
  }
}
