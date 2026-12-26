import 'dart:math' as math;

import '../../../products/presentation/category_icons.dart';
import '../../../../core/utils/money_input.dart';
import 'package:flutter/material.dart';
import '../../../business/data/branch_repository.dart';
import '../../../business/presentation/widgets/branch_picker_sheet.dart';
import 'package:flutter/services.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/qty_stepper.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/utils/clock_text.dart';
import '../../../../core/services/data_events.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../auth/data/auth_repository.dart';
import '../../../business/models/business.dart';
import '../../../cash/data/cash_register_repository.dart';
import '../../../cash/presentation/widgets/open_cash.dart';
import '../../../customers/data/customer_repository.dart';
import '../../../products/data/product_repository.dart';
import '../../../products/models/product.dart';
import '../../../products/models/product_variant.dart';
import '../../../products/presentation/widgets/product_image_view.dart';
import '../../data/sales_repository.dart';
import '../../data/sell_cart.dart';
import '../../models/payment_method.dart';
import '../../models/sale.dart';
import '../../models/transfer_info.dart';
import '../../../customers/data/branch_debts.dart';
import '../widgets/transfer_fields.dart';
import '../widgets/digital_ticket_modal.dart';
import '../widgets/price_editor.dart';
import '../../models/cart_item.dart';
import '../../../pro/data/pro_service.dart';
import '../widgets/quotations_list_modal.dart';
import '../widgets/variant_picker.dart';
import '../../../../core/codes/code_reader.dart';
import '../../data/promotions_repository.dart';
import '../widgets/deliveries.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/permissions/permission_guard.dart';
import '../../../team/presentation/widgets/authorization_gate.dart';
import '../../../dashboard/data/sold_out_prefs.dart';

/// Vender: el punto de venta. Buscar o escanear (también con lector USB: el código
/// entra solo al carrito), tocar productos, cobrar con el botón y seguir con la
/// siguiente venta sin cerrar ni abrir ventanas. Diseño aprobado el 11 nov 2026.
///
/// En el computador la cuenta va fija a la derecha; en el celular es una barra
/// abajo («3 productos · \$ 9.600 · Cobrar») que sube el detalle.
class SellScreen extends StatefulWidget {
  final Business business;
  final String role;

  const SellScreen({super.key, required this.business, required this.role});

  /// Desde este ancho la cuenta va al lado de los productos
  static const wideFrom = 900.0;

  /// Agrega un producto a la cuenta de Vender y lleva allá (desde el detalle de
  /// un producto o el buscador). Pregunta la talla o el color si hace falta.
  static Future<void> sell(BuildContext context, Product product, {ProductVariant? variant}) async {
    // Todas las entradas al carrito pasan por aquí (escáner, búsqueda, accesos): con
    // «Todas las sedes» no se arma el carrito con precios y stock de otra sede (0.18.14)
    if (BranchRepository.instance.viewAll.value && !SellCart.instance.practice) {
      AppToast.showWarning(context, 'Estás viendo todas las sedes. Para vender, elige una sede en el menú.');
      return;
    }
    var v = variant;
    if (product.hasVariants && v == null) {
      v = await VariantPicker.pick(context, product);
      if (v == null) return;
    }
    final problem = SellCart.instance.add(product, v);
    if (context.mounted && problem != null) AppToast.showWarning(context, problem);
  }

  @override
  State<SellScreen> createState() => _SellScreenState();
}

/// Cómo se está pagando la cuenta (cambia sin tocar la cuenta)
class _Payment extends ChangeNotifier {
  String method = PaymentMethod.cash;

  /// Efectivo recibido (null = exacto)
  double? received;
  final Map<String, TextEditingController> mixed = {
    for (final m in PaymentMethod.forMixedSale) m: TextEditingController(),
  };

  /// Banco y referencia si entra algo por transferencia (0.18.12)
  final TransferController transfer = TransferController();

  /// Se piden banco y referencia: transferencia, o mixto con parte por transferencia
  bool get asksTransfer => TransferInfo.appliesTo(method, method == PaymentMethod.mixed ? split : null);

  /// Lo que se guarda con la venta
  TransferInfo? get transferInfo => asksTransfer ? transfer.info : null;

  void set(String m) {
    method = m;
    received = null;
    notifyListeners();
  }

  void receive(double? value) {
    received = value;
    notifyListeners();
  }

  Map<String, double> get split => {
        for (final e in mixed.entries)
          e.key: MoneyInput.parse(e.value.text),
      };

  double get mixedPaid => split.values.fold<double>(0, (a, b) => a + b);

  /// Lo que queda fiado: todo si es fiado, la parte «Fiado» si es mixto (0.16.8)
  double creditOf(double total) => switch (method) {
        PaymentMethod.credit => total,
        PaymentMethod.mixed => split[PaymentMethod.credit] ?? 0,
        _ => 0,
      };

  void reset() {
    method = PaymentMethod.cash;
    received = null;
    for (final c in mixed.values) {
      c.clear();
    }
    transfer.reset();
    notifyListeners();
  }

  void changed() => notifyListeners();

  @override
  void dispose() {
    for (final c in mixed.values) {
      c.dispose();
    }
    transfer.dispose();
    super.dispose();
  }
}

/// La última venta, para el aviso «✓ Venta registrada» con «Enviar recibo»
class _LastSale {
  final List<Sale> sales;
  final double discount;
  final double total;
  final int units;
  final String method;
  final double change;
  final double? received;
  final double? debtAfter;

  const _LastSale(this.sales, this.discount, this.total, this.units, this.method, this.change, this.received, this.debtAfter);

  void showTicket(BuildContext context, {bool justSold = false}) => DigitalTicketModal.show(
        context,
        salesList: sales,
        discountAmount: discount,
        received: received,
        change: change,
        debtAfter: debtAfter,
        justSold: justSold,
      );
}

/// Un cliente de la lista, o el nombre escrito que todavía no existe
typedef _CustomerOption = ({String name, bool isNew});

class _SellScreenState extends State<SellScreen> {
  final _cart = SellCart.instance;
  final _pay = _Payment();
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _customer = TextEditingController();

  /// Fiados por sede (0.18.12): «Carlos debe $45.000 en Norte» (no bloquea la venta)
  String? _debtElsewhere;

  Future<void> _checkDebtElsewhere(String name) async {
    final clean = name.trim();
    final repo = BranchRepository.instance;
    String? msg;
    if (clean.isNotEmpty && repo.hasBranches) {
      final c = await CustomerRepository.instance.findByName(widget.business.id, clean);
      if (c != null && c.debtBalance > 0) {
        final by = await BranchDebts.ofCustomer(c.id, c.debtBalance);
        final here = BranchRepository.active;
        final parts = [
          for (final e in by.entries)
            if (e.key != here) '${CurrencyFormatter.format(e.value)} en ${repo.nameOf(e.key)}',
        ];
        if (parts.isNotEmpty) msg = '${c.name} debe ${parts.join(' y ')}';
      }
    }
    // Solo si el nombre no cambió mientras se buscaba
    if (mounted && _customer.text.trim() == clean && msg != _debtElsewhere) setState(() => _debtElsewhere = msg);
  }

  /// Tarjeta de precio abierta (0.18.11): la línea ([CartItem]), [_totalKey] o null.
  /// Va en un notificador: en el celular la cuenta es una hoja que se redibuja con él.
  final _editing = ValueNotifier<Object?>(null);
  static const _totalKey = 'total';

  List<Product> _products = const [];
  List<String> _customers = const [];
  String? _category;
  bool _loading = true;
  bool _saving = false;
  bool _cashClosed = false;
  _LastSale? _last;

  bool get _canBelowCost => Permissions.can(widget.role, Perm.sellBelowCost);
  String get _userName => AuthRepository.instance.currentUser?.displayName ?? '';

  @override
  void initState() {
    super.initState();
    // La cuenta es de un negocio: al cambiar de negocio no se arrastra
    final other = [..._cart.lines, for (final h in _cart.held) ...h.lines].any((l) => l.product.businessId != widget.business.id);
    // Precios al por mayor solo con Pro (0.17.0)
    _cart.prepare(clear: other, wholesale: ProService.instance.status.value.active);
    // Las ventas en espera de este negocio, guardadas en el celular (0.15.0)
    if (_cart.businessId != widget.business.id) _cart.restore(widget.business.id);
    _customer.text = _cart.customer;
    _load();
    DataEvents.instance.salesVersion.addListener(_reloadStock);
    // Nombre, precio, stock o clientes cambiados en otra pantalla (0.16.4)
    DataEvents.instance.productsVersion.addListener(_reloadStock);
    DataEvents.instance.customersVersion.addListener(_reloadStock);
    DataEvents.instance.cashVersion.addListener(_checkCash);
    _cart.addListener(_onCart);
    ProService.instance.status.addListener(_onPro);
    // Otra sede o «Todas las sedes» (0.18.1): sin el aviso de la venta de la sede anterior
    BranchRepository.instance.addListener(_onBranch);
  }

  void _onBranch() {
    if (!mounted) return;
    setState(() => _last = null);
    _load();
  }

  void _onPro() => _cart.setWholesale(ProService.instance.status.value.active);

  @override
  void dispose() {
    DataEvents.instance.salesVersion.removeListener(_reloadStock);
    DataEvents.instance.productsVersion.removeListener(_reloadStock);
    DataEvents.instance.customersVersion.removeListener(_reloadStock);
    DataEvents.instance.cashVersion.removeListener(_checkCash);
    _cart.removeListener(_onCart);
    ProService.instance.status.removeListener(_onPro);
    BranchRepository.instance.removeListener(_onBranch);
    _pay.dispose();
    _editing.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _customer.dispose();
    super.dispose();
  }

  void _onCart() {
    if (_customer.text != _cart.customer) {
      _customer.text = _cart.customer;
      _checkDebtElsewhere(_cart.customer);
    }
    // Agregar algo nuevo cierra el aviso de la venta anterior
    if (_last != null && !_cart.isEmpty) setState(() => _last = null);
    // Cuenta vacía («Nueva venta», Para después, retomar): el pago vuelve a efectivo
    if (_cart.isEmpty && (_pay.method != PaymentMethod.cash || _pay.received != null || _pay.mixedPaid > 0)) _pay.reset();
    // La tarjeta de precio se cierra si su línea ya no está o la cuenta quedó vacía
    final open = _editing.value;
    if (open != null && (_cart.isEmpty || (open is CartItem && !_cart.lines.contains(open)))) _editing.value = null;
  }

  Future<void> _load() async {
    final products = await ProductRepository.instance.searchProducts('', businessId: widget.business.id);
    final customers = await CustomerRepository.instance.getCustomers(widget.business.id);
    final categories = await ProductRepository.instance.getCategories(widget.business.id);
    final closed = await isCashClosedFor(widget.business);
    // Agotados que el dueño pidió ocultar en Vender (0.16.0): vuelven solos con el stock
    final hidden = await SoldOutPrefs.hidden(widget.business.id);
    // Las promociones vigentes se aplican solas a la cuenta (0.13.4)
    _cart.setPromotions(await PromotionsRepository.instance.live(widget.business.id));
    if (!mounted) return;
    setState(() {
      _products = products.where((p) => p.isActive && !(p.stock <= 0 && hidden.contains(p.id))).toList();
      _customers = [for (final c in customers) c.name];
      _categoryIcons = {for (final c in categories) c.name.trim().toLowerCase(): c.icon};
      _cashClosed = closed;
      _loading = false;
    });
  }

  void _reloadStock() {
    if (mounted) _load();
  }

  Future<void> _checkCash() async {
    final closed = await isCashClosedFor(widget.business);
    if (mounted && closed != _cashClosed) setState(() => _cashClosed = closed);
  }

  // ---------------------------------------------------------------------------
  // Productos
  // ---------------------------------------------------------------------------

  /// Ícono de cada categoría por nombre en minúscula (0.16.8, #28)
  Map<String, String?> _categoryIcons = const {};

  List<String> get _categories {
    final set = <String>{for (final p in _products) if (p.category.trim().isNotEmpty) p.category.trim()};
    return set.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  List<Product> get _visible {
    final q = _search.text.trim().toLowerCase();
    return _products.where((p) {
      if (_category != null && p.category.trim() != _category) return false;
      if (q.isEmpty) return true;
      return p.name.toLowerCase().contains(q) || p.code.toLowerCase().contains(q);
    }).toList()
      // Lo que hay primero; lo agotado al final
      ..sort((a, b) {
        final out = (a.stock <= 0 ? 1 : 0) - (b.stock <= 0 ? 1 : 0);
        return out != 0 ? out : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
  }

  Future<void> _add(Product p, [ProductVariant? v]) async {
    await SellScreen.sell(context, p, variant: v);
  }

  /// Enter en el buscador: el lector de código escribe el código y da Enter.
  /// Código exacto (o de una talla) → entra solo; si queda un solo resultado, ese.
  Future<void> _submitSearch(String text) async {
    final code = text.trim();
    if (code.isEmpty) return;
    final product = await ProductRepository.instance.getProductByCode(code, widget.business.id);
    if (!mounted) return;
    if (product != null) {
      final variant = product.variants.where((v) => v.skuOrBarcode == code).firstOrNull;
      await _add(product, variant);
      _search.clear();
      setState(() {});
      _searchFocus.requestFocus();
      return;
    }
    final visible = _visible;
    if (visible.length == 1) {
      await _add(visible.first);
      _search.clear();
      setState(() {});
      _searchFocus.requestFocus();
    } else if (visible.isEmpty) {
      AppToast.showWarning(context, 'No hay ningún producto con «$code»');
    }
  }

  Future<void> _scan() async {
    final code = await CodeReader.scan(context, title: 'Escanear para vender', caption: 'Vender');
    if (code != null && code.isNotEmpty) await _submitSearch(code);
  }

  // ---------------------------------------------------------------------------
  // Cobrar
  // ---------------------------------------------------------------------------

  Future<void> _charge({BuildContext? sheet}) async {
    if (_cart.isEmpty || _saving) return;
    // Con la tarjeta de precio abierta no se cobra: lo escrito aún no se aplicó (0.18.11)
    if (_editing.value != null) {
      AppToast.showWarning(context, 'Primero toca «Aplicar» o «Cancelar» en el precio.');
      return;
    }
    // Sedes (0.18.0): con «Todas las sedes» solo se mira; para vender hay una sede elegida
    if (BranchRepository.instance.viewAll.value) {
      AppToast.showWarning(context, 'Estás viendo todas las sedes. Para vender, elige una sede en el menú.');
      return;
    }
    final total = _cart.total;
    final method = _pay.method;
    final customer = _customer.text.trim();

    final fiado = _pay.creditOf(total);
    if (fiado > 0 && customer.isEmpty) {
      AppToast.showWarning(context, 'Para fiar escribe a quién le fías.');
      return;
    }
    if (method == PaymentMethod.mixed && (_pay.mixedPaid - total).abs() > 0.5) {
      final diff = total - _pay.mixedPaid;
      AppToast.showWarning(
          context, diff > 0 ? 'Falta repartir ${CurrencyFormatter.format(diff)} del pago mixto.' : 'El pago mixto pasa el total por ${CurrencyFormatter.format(-diff)}.');
      return;
    }
    final received = _pay.received;
    if (method == PaymentMethod.cash && received != null && received < total) {
      AppToast.showWarning(context, 'Recibiste menos del total: faltan ${CurrencyFormatter.format(total - received)}.');
      return;
    }
    // Venta de práctica (0.17.0): el recibo sin guardar nada ni pedir caja o autorización
    if (_cart.practice) {
      final sales = SalesRepository.practiceSale(
        businessId: widget.business.id,
        items: List.of(_cart.lines),
        paymentMethod: method,
        customerName: customer,
        discountAmount: _cart.discount,
        paymentSplit: method == PaymentMethod.mixed ? _pay.split : null,
        transfer: _pay.transferInfo,
      );
      final discount = _cart.discount;
      final change = method == PaymentMethod.cash && received != null ? received - total : 0.0;
      if (sheet != null && sheet.mounted) Navigator.pop(sheet);
      _cart.clear();
      _pay.reset();
      await DigitalTicketModal.show(context, salesList: sales, discountAmount: discount, received: received, change: change, practice: true);
      if (mounted) AppToast.showInfo(context, 'Listo: ya sabes vender. La próxima venta sí queda guardada.');
      return;
    }
    // Ya debe en otra sede (0.18.12): fiar otra vez pide confirmar
    if (fiado > 0 && _debtElsewhere != null) {
      final ok = await AppDialog.confirm(
        context: context,
        title: 'Ya debe en otra sede',
        message: '$_debtElsewhere. ¿Fiar de todas formas?',
        confirmText: 'Sí, fiar',
      );
      if (!ok || !mounted) return;
    }
    // Lo que el rol no permite o pasa su límite pide autorización (0.15.0)
    final reasons = await _needsApproval(fiado, customer);
    if (!mounted) return;
    String? authId;
    if (reasons.isNotEmpty) {
      authId = await AuthorizationGate.allow(
        context,
        businessId: widget.business.id,
        action: 'Venta de ${CurrencyFormatter.format(total)}',
        reasons: reasons,
        amount: total,
      );
      if (authId == null || !mounted) return;
    } else if (_cart.hasLoss) {
      // Quien sí puede vender con pérdida lo confirma
      final ok = await AppDialog.confirm(
        context: context,
        title: 'Venta por debajo del costo',
        message: 'Con ese descuento pierdes ${CurrencyFormatter.format(_cart.loss)} frente a lo que te costó. ¿La autorizas?',
        confirmText: 'Sí, autorizar',
        destructive: true,
        confirmIcon: Icons.trending_down_outlined,
      );
      if (!ok || !mounted) return;
    }
    // Caja obligatoria si el negocio la usa
    if (!await CashGate.ensureOpen(context, business: widget.business, userName: _userName, pending: total)) return;
    if (!mounted) return;

    setState(() => _saving = true);
    try {
      final units = _cart.units;
      final discount = _cart.discount;
      final sales = await SalesRepository.instance.recordMultiProductSale(
        businessId: widget.business.id,
        items: List.of(_cart.lines),
        paymentMethod: method,
        customerName: customer.isEmpty ? null : customer,
        discountAmount: discount,
        paymentSplit: method == PaymentMethod.mixed ? _pay.split : null,
        transfer: _pay.transferInfo,
        authRequestId: authId,
      );
      final change = method == PaymentMethod.cash && received != null ? received - total : 0.0;
      // Fiado: lo que queda debiendo, para el tiquete
      double? debtAfter;
      if (fiado > 0) {
        final all = await CustomerRepository.instance.getCustomers(widget.business.id);
        debtAfter = all.where((c) => c.name.toLowerCase() == customer.toLowerCase()).firstOrNull?.debtBalance;
      }
      if (sheet != null && sheet.mounted) Navigator.pop(sheet);
      _cart.clear();
      _pay.reset();
      if (!mounted) return;
      setState(() {
        _saving = false;
        _cashClosed = false;
        _last = _LastSale(sales, discount, total, units, method, change, received, debtAfter);
      });
      // En el celular el tiquete «sale de la impresora» al cobrar; en el computador queda el aviso
      if (MediaQuery.sizeOf(context).width < SellScreen.wideFrom) {
        _last!.showTicket(context, justSold: true);
      } else {
        _searchFocus.requestFocus();
      }
    } on CashClosedException {
      if (mounted) setState(() => _saving = false);
      _checkCash();
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppToast.showError(context, e.toString().replaceFirst('Exception: ', ''));
    }
  }

  /// Por qué esta venta necesita autorización; vacío = puede seguir
  Future<List<String>> _needsApproval(double fiado, String customer) async {
    final reasons = <String>[];
    if (_cart.manualDiscount > 0) {
      final base = _cart.subtotal - _cart.promoDiscount;
      final pct = base <= 0 ? 0.0 : _cart.manualDiscount * 100 / base;
      final limit = Permissions.myLimit(RoleLimit.discountPct);
      if (!Permissions.mine(Perm.discount)) {
        reasons.add('Tu rol no permite dar descuentos.');
      } else if (limit != null && pct > limit + 0.01) {
        reasons.add('El descuento es de ${pct.toStringAsFixed(pct % 1 == 0 ? 0 : 1)} % y tu límite es ${limit.round()} %.');
      }
    }
    if (fiado > 0) {
      final limit = Permissions.myLimit(RoleLimit.creditMax);
      if (!Permissions.mine(Perm.credit)) {
        reasons.add('Tu rol no permite fiar.');
      } else if (limit != null && customer.isNotEmpty) {
        final current = (await CustomerRepository.instance.findByName(widget.business.id, customer))?.debtBalance ?? 0;
        if (current + fiado > limit + 0.5) {
          reasons.add('$customer quedaría debiendo ${CurrencyFormatter.format(current + fiado)} y el límite de fiado es '
              '${CurrencyFormatter.format(limit)}.');
        }
      }
    }
    if (_cart.hasLoss && !_canBelowCost) {
      reasons.add('Con ese descuento la venta deja pérdida de ${CurrencyFormatter.format(_cart.loss)}.');
    }
    return reasons;
  }

  Future<void> _quote() async {
    if (_cart.isEmpty) return;
    if (!PermissionGuard.check(context, Perm.quotations)) return;
    if (_cart.hasLoss && !_canBelowCost) {
      AppToast.showError(context, 'No se puede cotizar por debajo del costo.');
      return;
    }
    // ¿El cliente está aquí o lo pidió por WhatsApp? (0.13.4)
    final source = await askQuotationSource(context);
    if (source == null || !mounted) return;
    try {
      final q = await SalesRepository.instance.recordQuotation(
        businessId: widget.business.id,
        items: List.of(_cart.lines),
        customerName: _customer.text.trim().isEmpty ? null : _customer.text.trim(),
        discountAmount: _cart.discount,
        source: source,
      );
      _cart.clear();
      if (mounted) AppToast.showSuccess(context, 'Cotización ${q.quotationNumber} guardada en Ventas › Cotizaciones');
    } catch (e) {
      if (mounted) AppToast.showError(context, e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _clear() async {
    // 0.18.11: sin atajos Esc ni F9 (se tocaban sin querer); solo con los botones
    if (_cart.isEmpty || _editing.value != null) return;
    final ok = await AppDialog.confirm(
      context: context,
      title: 'Vaciar la cuenta',
      message: 'Se quitan los ${_cart.units} productos de esta venta.',
      confirmText: 'Vaciar',
      destructive: true,
    );
    if (ok) {
      _cart.clear();
      _pay.reset();
    }
  }

  Future<void> _showHeld() async {
    await AppSheet.show<void>(
      context: context,
      title: 'Ventas en espera',
      subtitle: 'Toca una para seguir cobrándola. Lo que tengas en la cuenta pasa a espera.',
      builder: (ctx) => ListenableBuilder(
        listenable: _cart,
        builder: (ctx, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_cart.held.isEmpty) Text('No hay ventas en espera.', style: AppText.body(ctx, color: ctx.colors.inkMuted)),
            for (var i = 0; i < _cart.held.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpace.sm),
                child: ListTile(
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.control), side: BorderSide(color: ctx.colors.line)),
                  title: Text(
                    _cart.held[i].customer.isEmpty ? 'Venta de las ${clockText(_cart.held[i].at)}' : _cart.held[i].customer,
                    style: AppText.body(ctx, weight: FontWeight.w600),
                  ),
                  subtitle: Text('${_cart.held[i].units} productos', style: AppText.small(ctx)),
                  trailing: Text(CurrencyFormatter.format(_cart.held[i].total), style: AppText.body(ctx, weight: FontWeight.w700)),
                  onTap: () {
                    _cart.resume(i);
                    Navigator.pop(ctx);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Pantalla
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f2): () => _searchFocus.requestFocus(),
      },
      child: ColoredBox(
        color: c.paper,
        child: LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= SellScreen.wideFrom;
            if (wide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: _productsPane(wide: true)),
                  Container(
                    width: math.min(400, box.maxWidth * 0.36),
                    decoration: BoxDecoration(color: c.surface, border: Border(left: BorderSide(color: c.line))),
                    child: _account(inSheet: false),
                  ),
                ],
              );
            }
            return Column(
              children: [
                Expanded(child: _productsPane(wide: false)),
                _bottomBar(),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _productsPane({required bool wide}) {
    final c = context.colors;
    final side = wide ? AppSpace.xl : AppSpace.md + 2;
    final products = _visible;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(side, wide ? AppSpace.lg : AppSpace.md, side, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _practiceNotice(),
              if (BranchRepository.instance.viewAll.value && !_cart.practice)
                ...[const AllBranchesNotice(), const SizedBox(height: AppSpace.md)]
              else if (_cashClosed && !_cart.practice)
                ...[_cashNotice(), const SizedBox(height: AppSpace.md)],
              if (_last != null && !wide) ...[_saleDone(), const SizedBox(height: AppSpace.md)],
              Row(
                children: [
                  Expanded(child: _searchField(wide)),
                  if (!wide) ...[
                    const SizedBox(width: AppSpace.sm),
                    SizedBox(
                      width: 48,
                      height: 48,
                      child: IconButton.filled(
                        tooltip: 'Escanear con la cámara',
                        style: IconButton.styleFrom(backgroundColor: c.ink, foregroundColor: c.surface),
                        onPressed: _scan,
                        icon: const Icon(Icons.qr_code_scanner_outlined),
                      ),
                    ),
                  ],
                ],
              ),
              _pendingRow(),
              const SizedBox(height: AppSpace.md),
              _categoryChips(),
              const SizedBox(height: AppSpace.md),
            ],
          ),
        ),
        Expanded(
          // «Todas las sedes» (0.18.14): no se arma el carrito con precios y stock de otra
          // sede; antes dejaba armarlo y solo frenaba al cobrar
          child: BranchRepository.instance.viewAll.value && !_cart.practice
              ? const SizedBox.shrink()
              : _loading
              ? const Center(child: CircularProgressIndicator())
              : products.isEmpty
                  ? _emptyProducts()
                  : wide
                      ? GridView.builder(
                          padding: EdgeInsets.fromLTRB(side, 0, side, AppSpace.xl),
                          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 200,
                            mainAxisExtent: 186,
                            crossAxisSpacing: AppSpace.md,
                            mainAxisSpacing: AppSpace.md,
                          ),
                          itemCount: products.length,
                          itemBuilder: (_, i) => _ProductTile(product: products[i], index: i, onTap: () => _add(products[i])),
                        )
                      : ListenableBuilder(
                          listenable: _cart,
                          builder: (context, _) => ListView.separated(
                            padding: EdgeInsets.fromLTRB(side, 0, side, AppSpace.lg),
                            itemCount: products.length,
                            separatorBuilder: (_, __) => const SizedBox(height: AppSpace.sm),
                            itemBuilder: (_, i) => _ProductRow(
                              product: products[i],
                              index: i,
                              inCart: _cart.lines.where((l) => l.product.id == products[i].id).fold<int>(0, (s, l) => s + l.quantity),
                              onTap: () => _add(products[i]),
                            ),
                          ),
                        ),
        ),
      ],
    );
  }

  /// Aviso de la venta de práctica (0.17.0, bloque A)
  Widget _practiceNotice() => ListenableBuilder(
        listenable: _cart,
        builder: (context, _) {
          if (!_cart.practice) return const SizedBox.shrink();
          final c = context.colors;
          return Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.md),
            child: Container(
              padding: const EdgeInsets.fromLTRB(AppSpace.md, AppSpace.sm, AppSpace.sm, AppSpace.sm),
              decoration: BoxDecoration(
                color: c.accent.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(AppRadius.card),
                border: Border.all(color: c.accent.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(Icons.school_outlined, color: c.accent),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Text(
                      'Venta de práctica: agrega productos, elige cómo te pagan y cobra. Verás el recibo y no se guarda nada.',
                      style: AppText.small(context, color: c.ink),
                    ),
                  ),
                  TextButton(onPressed: _cart.endPractice, child: const Text('Salir')),
                ],
              ),
            ),
          );
        },
      );

  /// Ventas en espera y cotizaciones, en todos los tamaños (0.16.6, hallazgos 4 y 49).
  /// Escucha la cuenta: el contador baja apenas se retoma una venta (hallazgo 5).
  Widget _pendingRow() {
    final quotes = Permissions.can(widget.role, Perm.quotations);
    return ListenableBuilder(
      listenable: _cart,
      builder: (context, _) {
        final held = _cart.held.length;
        if (held == 0 && !quotes) return const SizedBox.shrink();
        final style = OutlinedButton.styleFrom(visualDensity: VisualDensity.compact);
        return Padding(
          padding: const EdgeInsets.only(top: AppSpace.sm),
          child: Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            children: [
              if (held > 0)
                OutlinedButton.icon(
                  style: style,
                  onPressed: _showHeld,
                  icon: const Icon(Icons.pause_circle_outline, size: 18),
                  label: Text('En espera $held'),
                ),
              if (quotes)
                OutlinedButton.icon(
                  style: style,
                  onPressed: () => QuotationsListModal.show(context, businessId: widget.business.id),
                  icon: const Icon(Icons.request_quote_outlined, size: 18),
                  label: const Text('Cotizaciones'),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _searchField(bool wide) {
    final c = context.colors;
    return TextField(
      controller: _search,
      focusNode: _searchFocus,
      autofocus: wide,
      textInputAction: TextInputAction.done,
      onChanged: (_) => setState(() {}),
      onSubmitted: _submitSearch,
      style: AppText.bodyLarge(context),
      decoration: InputDecoration(
        hintText: wide ? 'Escanea el código o escribe el nombre del producto' : 'Buscar producto',
        prefixIcon: Icon(wide ? Icons.qr_code_scanner_outlined : Icons.search_outlined, color: c.inkMuted),
        suffixIcon: _search.text.isEmpty
            ? (wide ? Padding(
                padding: const EdgeInsets.only(right: AppSpace.md),
                child: Center(widthFactor: 1, child: Text('F2 · lector listo', style: AppText.caption(context))),
              ) : null)
            : IconButton(
                tooltip: 'Borrar',
                onPressed: () => setState(_search.clear),
                icon: const Icon(Icons.close_outlined, size: 18),
              ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.control + 2),
          borderSide: BorderSide(color: c.accent, width: 2),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.control + 2),
          borderSide: BorderSide(color: c.accent, width: 2),
        ),
        contentPadding: EdgeInsets.symmetric(vertical: wide ? AppSpace.lg : AppSpace.md),
      ),
    );
  }

  Widget _categoryChips() {
    final cats = _categories;
    if (cats.length < 2) return const SizedBox.shrink();
    Widget chip(String label, String? value) {
      final selected = _category == value;
      final icon = value == null ? CategoryIcon.all : CategoryIcon.of(_categoryIcons[value.toLowerCase()]);
      final c = context.colors;
      return Padding(
        padding: const EdgeInsets.only(right: AppSpace.sm),
        child: ChoiceChip(
          avatar: icon == null ? null : Icon(icon, size: 18, color: selected ? c.surface : c.accent),
          label: Text(label),
          selected: selected,
          showCheckmark: false,
          onSelected: (_) => setState(() => _category = value),
        ),
      );
    }

    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [chip('Todas', null), for (final cat in cats) chip(cat, cat)],
      ),
    );
  }

  Widget _emptyProducts() {
    final c = context.colors;
    final searching = _search.text.trim().isNotEmpty || _category != null;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.inventory_2_outlined, size: 40, color: c.inkFaint),
            const SizedBox(height: AppSpace.md),
            Text(searching ? 'No hay productos con «${_search.text.trim()}»' : 'Todavía no tienes productos',
                textAlign: TextAlign.center, style: AppText.title(context)),
            const SizedBox(height: AppSpace.xs),
            Text(
              searching ? 'Revisa cómo lo escribiste o cambia de categoría.' : 'Créalos en Productos para empezar a vender.',
              textAlign: TextAlign.center,
              style: AppText.body(context, color: c.inkMuted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cashNotice() {
    final t = ToneColors.of(context, AppTone.warning);
    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(color: t.soft, borderRadius: BorderRadius.circular(AppRadius.control)),
      child: Row(
        children: [
          Icon(Icons.point_of_sale_outlined, color: t.strong),
          const SizedBox(width: AppSpace.md - 2),
          Expanded(
            child: Text('La caja está cerrada. Ábrela para poder cobrar.',
                style: AppText.body(context, weight: FontWeight.w600, color: context.colors.ink)),
          ),
          FilledButton(
            onPressed: () async {
              await CashGate.ensureOpen(context, business: widget.business, userName: _userName);
              _checkCash();
            },
            child: const Text('Abrir caja'),
          ),
        ],
      ),
    );
  }

  /// «✓ Venta registrada · 5 productos · \$ 9.600 · Efectivo» con «Enviar recibo»
  Widget _saleDone() {
    final last = _last!;
    final t = ToneColors.of(context, AppTone.success);
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(AppSpace.md, AppSpace.sm, AppSpace.xs, AppSpace.sm),
        decoration: BoxDecoration(color: t.soft, borderRadius: BorderRadius.circular(AppRadius.control)),
        child: Row(
          children: [
            Icon(Icons.check_circle_outline, color: t.text),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Venta registrada · ${last.units} ${last.units == 1 ? 'producto' : 'productos'} · '
                    '${CurrencyFormatter.format(last.total)} · ${PaymentMethod.label(last.method)}'
                    // A quién se le fió (0.18.22)
                    '${last.method == PaymentMethod.credit && (last.sales.first.customerName ?? '').isNotEmpty ? ' a ${last.sales.first.customerName}' : ''}',
                    style: AppText.small(context, weight: FontWeight.w600, color: t.text),
                  ),
                  if (last.change > 0)
                    Text('Vuelto: ${CurrencyFormatter.format(last.change)}', style: AppText.small(context, weight: FontWeight.w700, color: t.text)),
                ],
              ),
            ),
            TextButton(
              onPressed: () => last.showTicket(context),
              child: const Text('Ver recibo'),
            ),
          ],
        ),
      ),
    );
  }

  /// Celular: «3 productos · toca para ver», el total y Cobrar
  Widget _bottomBar() {
    final c = context.colors;
    return ListenableBuilder(
      listenable: _cart,
      builder: (context, _) {
        if (_cart.isEmpty) return const SizedBox.shrink();
        return Material(
          color: c.surface,
          child: Container(
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.line))),
            padding: EdgeInsets.fromLTRB(AppSpace.md + 2, AppSpace.sm + 2, AppSpace.md + 2, AppSpace.md + MediaQuery.paddingOf(context).bottom),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: _openAccountSheet,
                    borderRadius: BorderRadius.circular(AppRadius.control),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${_cart.units} ${_cart.units == 1 ? 'producto' : 'productos'} · toca para ver', style: AppText.caption(context)),
                        Text(CurrencyFormatter.format(_cart.total), style: AppText.heading(context)),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  height: 52,
                  child: FilledButton(onPressed: _openAccountSheet, child: const Text('Cobrar')),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _openAccountSheet() => AppSheet.show<void>(
        context: context,
        title: 'Cuenta',
        builder: (ctx) => _account(inSheet: true, sheet: ctx),
      );

  // ---------------------------------------------------------------------------
  // La cuenta (al lado en el computador, en una hoja en el celular)
  // ---------------------------------------------------------------------------

  Widget _account({required bool inSheet, BuildContext? sheet}) {
    return ListenableBuilder(
      listenable: Listenable.merge([_cart, _pay, _editing]),
      builder: (context, _) {
        final c = context.colors;
        final lines = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_cart.isEmpty)
              Container(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.xl, horizontal: AppSpace.lg),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.control + 2),
                  border: Border.all(color: c.lineStrong),
                ),
                child: Text('Toca un producto o escanéalo para agregarlo.',
                    textAlign: TextAlign.center, style: AppText.body(context, color: c.inkMuted)),
              ),
            for (var i = 0; i < _cart.lines.length; i++) _line(i),
          ],
        );
        final footer = _cart.isEmpty ? const SizedBox.shrink() : _checkout(sheet: sheet);

        if (inSheet) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [lines, const SizedBox(height: AppSpace.md), footer]);
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpace.lg + 2, AppSpace.lg, AppSpace.sm, AppSpace.sm),
              child: Row(
                children: [
                  Expanded(child: Text('Cuenta', style: AppText.heading(context))),
                  if (!_cart.isEmpty) TextButton(onPressed: _clear, child: const Text('Vaciar')),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(AppSpace.lg + 2, 0, AppSpace.lg + 2, AppSpace.lg),
                children: [
                  if (_last != null) ...[_saleDone(), const SizedBox(height: AppSpace.md)],
                  lines,
                  const SizedBox(height: AppSpace.md),
                  if (!_cart.isEmpty) _checkout(withActions: false),
                ],
              ),
            ),
            if (!_cart.isEmpty)
              Container(
                padding: const EdgeInsets.fromLTRB(AppSpace.lg + 2, 0, AppSpace.lg + 2, AppSpace.md),
                decoration: BoxDecoration(border: Border(top: BorderSide(color: c.line))),
                child: _chargeActions(),
              ),
          ],
        );
      },
    );
  }

  Widget _line(int i) {
    final c = context.colors;
    final l = _cart.lines[i];
    void set(int q) {
      final problem = _cart.setQuantity(i, q);
      if (problem != null) AppToast.showWarning(context, problem);
    }

    final manual = l.manualPrice;
    final editing = identical(_editing.value, l);
    final caption = AppText.caption(context);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.sm + 2),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.line))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l.displayName, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppText.body(context, weight: FontWeight.w600)),
                    // «Precio en esta venta» (0.18.11): el de siempre tachado y el nuevo
                    if (manual != null && manual < l.unitPrice)
                      Text.rich(TextSpan(children: [
                        TextSpan(
                            text: CurrencyFormatter.format(l.unitPrice),
                            style: caption.copyWith(decoration: TextDecoration.lineThrough, color: c.inkFaint)),
                        TextSpan(text: '  ${CurrencyFormatter.format(manual)} c/u', style: caption),
                      ]))
                    else
                      Text('${CurrencyFormatter.format(l.unitPrice)} c/u', style: caption),
                    // Se toca para poner otro precio o un descuento; ya puesto, dice «Cambiar»
                    InkWell(
                      onTap: () => _openPrice(l),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          manual != null
                              ? 'Precio de esta venta · Cambiar'
                              : (l.lineDiscount > 0 ? 'Descuento −${CurrencyFormatter.format(l.lineDiscount)} · Cambiar' : 'Precio'),
                          style: AppText.caption(context,
                              weight: FontWeight.w700, color: manual != null || l.lineDiscount > 0 ? c.accent : c.inkFaint),
                        ),
                      ),
                    ),
                    // La pérdida se avisa en la línea que la causa (0.16.6, hallazgo 8)
                    if (l.lineDiscount > 0 && l.netSubtotal < l.totalCost - 0.5)
                      Text(
                          '${manual != null ? 'Con este precio' : 'Con este descuento'} pierdes '
                          '${CurrencyFormatter.format(l.totalCost - l.netSubtotal)}.',
                          style: AppText.caption(context, weight: FontWeight.w600, color: c.danger)),
                    // Sin Pro, solo el dueño ve lo que ahorraría con el precio por mayor (0.17.1)
                    if (!l.wholesale && manual == null && l.wholesalePreview != null && widget.role == Permissions.owner)
                      Text(
                        'Con Pro: ${CurrencyFormatter.format(l.wholesalePreview!)} c/u por mayor '
                        '(ahorra ${CurrencyFormatter.format((l.basePrice - l.wholesalePreview!) * l.quantity)})',
                        style: AppText.caption(context, color: c.inkFaint),
                      ),
                    if (l.wholesale)
                      Text(
                        'Precio por mayor: ${CurrencyFormatter.format(l.unitPrice)} c/u (antes ${CurrencyFormatter.format(l.basePrice)})',
                        style: AppText.caption(context, weight: FontWeight.w700, color: c.success),
                      ),
                    if (l.promotion != null)
                      Text(
                        l.promoDiscount > 0
                            ? '${l.promotion!.name} (${l.promotion!.badge}) −${CurrencyFormatter.format(l.promoDiscount)}'
                            : '${l.promotion!.name}: lleva ${l.promotion!.buyQty} y paga ${l.promotion!.payQty}',
                        style: AppText.caption(context, weight: FontWeight.w700, color: c.accent),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              QtyStepper(
                value: l.quantity,
                removeDeletes: l.quantity == 1,
                onRemove: () => set(l.quantity - 1),
                onAdd: () => set(l.quantity + 1),
              ),
              const SizedBox(width: AppSpace.sm),
              SizedBox(
                width: 84,
                child: Text(CurrencyFormatter.format(l.netSubtotal),
                    textAlign: TextAlign.right, style: AppText.amount(context, size: AppText.sizeBody)),
              ),
            ],
          ),
          if (editing)
            PriceEditor(
              key: ObjectKey(l),
              priceLabel: 'Nuevo precio',
              base: (l.subtotal - l.promoDiscount).clamp(0, double.infinity).toDouble(),
              quantity: l.quantity,
              allowPrice: Permissions.can(widget.role, Perm.changePrice),
              maxSafe: l.unitCost > 0 ? (l.subtotal - l.promoDiscount - l.totalCost).clamp(0, double.infinity).toDouble() : null,
              currentPrice: manual,
              currentDiscount: manual == null ? l.lineDiscount : 0,
              onCancel: _closePrice,
              onApply: (edit) => _applyLine(l, edit),
            ),
        ],
      ),
    );
  }

  /// Abre la tarjeta de precio de una línea o de toda la venta; una a la vez (0.18.11)
  void _openPrice(Object what) {
    if (what == _totalKey && !PermissionGuard.check(context, Perm.discount)) return;
    _editing.value = identical(_editing.value, what) ? null : what;
  }

  void _closePrice() {
    _editing.value = null;
    if (MediaQuery.sizeOf(context).width >= SellScreen.wideFrom) _searchFocus.requestFocus();
  }

  void _applyLine(CartItem l, PriceEdit edit) {
    final i = _cart.lines.indexOf(l);
    if (i < 0) return _closePrice();
    switch (edit) {
      case PriceSet(:final value):
        _cart.setLinePrice(i, value);
      case DiscountSet(:final amount):
        _cart.setLineDiscount(i, amount);
      case PriceCleared():
        _cart.setLinePrice(i, null);
    }
    _closePrice();
  }

  void _applyTotal(PriceEdit edit) {
    final base = _cart.subtotal - _cart.promoDiscount - _cart.lineDiscounts;
    switch (edit) {
      case PriceSet(:final value):
        _cart.setDiscount(base - value);
      case DiscountSet(:final amount):
        _cart.setDiscount(amount);
      case PriceCleared():
        _cart.setDiscount(0);
    }
    _closePrice();
  }

  /// Alguna línea ya muestra su propia pérdida
  bool get _lineShowsLoss => _cart.lines.any((l) => l.lineDiscount > 0 && l.netSubtotal < l.totalCost - 0.5);

  /// Cliente, subtotales, total y cómo paga. En el computador va con la cuenta y
  /// «Cobrar» queda fijo abajo (0.16.6, hallazgo 13); en el celular, todo seguido.
  Widget _checkout({BuildContext? sheet, bool withActions = true}) {
    final c = context.colors;
    final total = _cart.total;
    final method = _pay.method;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _customerField(),
        const SizedBox(height: AppSpace.md),
        _totalRow('Subtotal', CurrencyFormatter.format(_cart.subtotal)),
        if (_cart.promoDiscount > 0) _totalRow('Promociones', '− ${CurrencyFormatter.format(_cart.promoDiscount)}'),
        // Lo rebajado en cada producto (precio de esta venta o descuento), para que
        // Subtotal − rebajas − ajuste dé el Total (prueba del 30 nov)
        if (_cart.lineDiscounts > 0) _totalRow('Rebajas en productos', '− ${CurrencyFormatter.format(_cart.lineDiscounts)}'),
        // «Cambiar total» (0.18.11): cuánto se cobra por todo; la rebaja se reparte
        if (_cart.discount > 0)
          Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () => _openPrice(_totalKey),
                  borderRadius: BorderRadius.circular(AppRadius.small),
                  child: _totalRow('Ajuste · Cambiar', '− ${CurrencyFormatter.format(_cart.discount)}', danger: _cart.hasLoss),
                ),
              ),
              IconButton(
                tooltip: 'Quitar el ajuste',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close, size: 18),
                onPressed: () {
                  _cart.setDiscount(0);
                  if (identical(_editing.value, _totalKey)) _closePrice();
                },
              ),
            ],
          )
        else
          InkWell(
            onTap: () => _openPrice(_totalKey),
            borderRadius: BorderRadius.circular(AppRadius.small),
            child: _totalRow('¿Cobras otro valor?', 'Cambiar total', link: true),
          ),
        if (identical(_editing.value, _totalKey))
          PriceEditor(
            key: const ValueKey('total-price'),
            priceLabel: 'Total a cobrar',
            base: _cart.subtotal - _cart.promoDiscount - _cart.lineDiscounts,
            allowPrice: true,
            onlyLower: true,
            maxSafe: _cart.knowsCost ? _cart.maxSafeDiscount : null,
            currentDiscount: _cart.discount,
            onCancel: _closePrice,
            onApply: _applyTotal,
          ),
        if (_cart.hasLoss && (_cart.discount > 0 || !_lineShowsLoss))
          Text(
              _cart.discount > 0
                  ? 'Con ese descuento pierdes ${CurrencyFormatter.format(_cart.loss)}.'
                  : 'Esta venta deja pérdida de ${CurrencyFormatter.format(_cart.loss)}.',
              style: AppText.caption(context, weight: FontWeight.w600, color: c.danger)),
        const SizedBox(height: AppSpace.sm),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(child: Text('Total', style: AppText.title(context))),
            Text(CurrencyFormatter.format(total), style: AppText.amount(context, size: AppText.sizeDisplay + 4, weight: FontWeight.w800)),
          ],
        ),
        const SizedBox(height: AppSpace.md),
        _methods(),
        if (method == PaymentMethod.cash) ...[const SizedBox(height: AppSpace.md), _cashBox(total)],
        if (method == PaymentMethod.mixed) ...[const SizedBox(height: AppSpace.md), _mixedBox(total)],
        // Banco y referencia, opcionales (0.18.12)
        if (_pay.asksTransfer) ...[const SizedBox(height: AppSpace.md), TransferFields(controller: _pay.transfer)],
        if (_pay.creditOf(total) > 0 && _customer.text.trim().isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.sm),
            child: Text('Para fiar, escribe arriba a quién.', style: AppText.small(context, color: c.warning)),
          ),
        if (withActions) _chargeActions(sheet: sheet),
      ],
    );
  }

  /// «Cobrar \$35.000», o «Fiar \$35.000 a Ana» si todo queda fiado (0.18.22)
  String _chargeLabel(double total) {
    if (_saving) return 'Cobrando…';
    final amount = CurrencyFormatter.format(total);
    if (_pay.method != PaymentMethod.credit) return 'Cobrar $amount';
    final who = _customer.text.trim();
    return who.isEmpty ? 'Fiar $amount' : 'Fiar $amount a $who';
  }

  /// «Cobrar», «Para después» y «Cotizar»
  Widget _chargeActions({BuildContext? sheet}) {
    final c = context.colors;
    final total = _cart.total;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: AppSpace.md),
        SizedBox(
          height: 56,
          child: FilledButton(
            onPressed: _saving ? null : () => _charge(sheet: sheet),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(_chargeLabel(total),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.bodyLarge(context, weight: FontWeight.w700, color: c.onAccent)),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        Row(
          children: [
            Expanded(
              child: TextButton.icon(
                onPressed: () {
                  _cart.hold();
                  if (sheet != null) Navigator.pop(sheet);
                },
                icon: const Icon(Icons.pause_circle_outline, size: 18),
                label: const Text('Para después'),
              ),
            ),
            Expanded(
              child: TextButton.icon(
                onPressed: () {
                  if (sheet != null) Navigator.pop(sheet);
                  _quote();
                },
                icon: const Icon(Icons.request_quote_outlined, size: 18),
                label: const Text('Cotizar'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _totalRow(String label, String value, {bool link = false, bool danger = false}) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label, style: AppText.body(context, color: c.inkMuted))),
          Text(value,
              style: AppText.body(context,
                  weight: link ? FontWeight.w600 : FontWeight.w500, color: danger ? c.danger : (link ? c.accent : c.inkMuted))),
        ],
      ),
    );
  }

  Future<void> _createCustomer(String name) async {
    try {
      final created = await CustomerRepository.instance.createCustomer(businessId: widget.business.id, name: name);
      if (!mounted) return;
      setState(() => _customers = [..._customers, created.name]);
      AppToast.showSuccess(context, 'Cliente «${created.name}» creado.');
    } catch (e) {
      if (mounted) AppToast.showError(context, 'No se pudo crear el cliente: $e');
    }
  }

  Widget _customerField() {
    final credit = _pay.creditOf(_cart.total) > 0;
    return Autocomplete<_CustomerOption>(
      displayStringForOption: (o) => o.name,
      optionsBuilder: (v) {
        final typed = v.text.trim();
        final q = typed.toLowerCase();
        if (q.isEmpty) return const Iterable<_CustomerOption>.empty();
        return [
          for (final n in _customers.where((n) => n.toLowerCase().contains(q)).take(5)) (name: n, isNew: false),
          // Un nombre que no está (0.18.22): se ve que es nuevo y no que quedó mal escrito
          if (!_customers.any((n) => n.trim().toLowerCase() == q)) (name: typed, isNew: true),
        ];
      },
      onSelected: (o) {
        _cart.setCustomer(o.name);
        if (o.isNew) {
          _createCustomer(o.name);
        } else {
          _checkDebtElsewhere(o.name);
        }
      },
      optionsViewBuilder: (context, onSelected, options) => Align(
        alignment: Alignment.topLeft,
        child: Material(
          elevation: 4,
          color: context.colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.control),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 260, maxWidth: 340),
            child: ListView(
              padding: EdgeInsets.zero,
              shrinkWrap: true,
              children: [
                for (final o in options)
                  ListTile(
                    dense: true,
                    leading: Icon(o.isNew ? Icons.person_add_alt_outlined : Icons.person_outline, size: 20),
                    title: Text(o.isNew ? 'Crear cliente "${o.name}"' : o.name, style: AppText.body(context)),
                    onTap: () => onSelected(o),
                  ),
              ],
            ),
          ),
        ),
      ),
      fieldViewBuilder: (context, controller, focus, onSubmit) {
        if (controller.text != _customer.text) controller.text = _customer.text;
        return TextField(
          controller: controller,
          focusNode: focus,
          textCapitalization: TextCapitalization.words,
          onChanged: (t) {
            _customer.text = t;
            _cart.customer = t;
            _pay.changed();
            _checkDebtElsewhere(t);
          },
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.person_outline, size: 20),
            hintText: credit ? 'Cliente (obligatorio para fiar)' : 'Cliente (opcional)',
            // Debe en otra sede (0.18.12): se avisa, no se bloquea
            helperText: _debtElsewhere,
            helperMaxLines: 2,
            helperStyle: AppText.small(context, weight: FontWeight.w600, color: context.colors.warning),
          ),
        );
      },
    );
  }

  Widget _methods() {
    return LayoutBuilder(builder: (context, box) {
      const gap = AppSpace.sm - 2;
      // Tres columnas solo si cabe «Transferencia» con su ícono (0.16.6, hallazgo 14)
      final cols = (box.maxWidth - gap * 2) / 3 >= 124 ? 3 : 2;
      final w = (box.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final m in PaymentMethod.forSale)
            SizedBox(
              width: w,
              height: 42,
              child: _choice(PaymentMethod.label(m), _pay.method == m, () => _pay.set(m), icon: PaymentMethod.icon(m)),
            ),
        ],
      );
    });
  }

  /// Botón de elección: el elegido en tinta oscura (como los chips del diseño)
  Widget _choice(String label, bool selected, VoidCallback onTap, {IconData? icon}) {
    final c = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? c.ink : c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.tile),
          side: BorderSide(color: selected ? c.ink : c.line),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.tile),
          onTap: onTap,
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[Icon(icon, size: 16, color: selected ? c.surface : c.inkMuted), const SizedBox(width: 6)],
                Flexible(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.small(context, weight: FontWeight.w600, color: selected ? c.surface : c.ink)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Efectivo: «Recibí» con atajos de billetes y el vuelto en grande
  Widget _cashBox(double total) {
    final c = context.colors;
    final bills = <double>{
      for (final step in [10000.0, 20000.0, 50000.0, 100000.0])
        if ((total / step).ceil() * step > total) (total / step).ceil() * step,
    }.toList()
      ..sort();
    final received = _pay.received;
    final change = received == null ? 0.0 : math.max(0.0, received - total);
    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(color: c.paper, borderRadius: BorderRadius.circular(AppRadius.control)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Recibí', style: AppText.small(context)),
          const SizedBox(height: AppSpace.sm),
          Wrap(
            spacing: AppSpace.sm - 2,
            runSpacing: AppSpace.sm - 2,
            children: [
              SizedBox(height: 36, width: 86, child: _choice('Exacto', received == null, () => _pay.receive(null))),
              for (final b in bills.take(3))
                SizedBox(height: 36, width: 96, child: _choice(CurrencyFormatter.format(b), received == b, () => _pay.receive(b))),
              SizedBox(
                height: 36,
                width: 110,
                child: TextField(
                  keyboardType: TextInputType.number,
                  inputFormatters: MoneyInput.formatters,
                  onChanged: (t) => _pay.receive(t.isEmpty ? null : MoneyInput.parse(t)),
                  style: AppText.small(context),
                  decoration: const InputDecoration(isDense: true, hintText: 'Otro valor', contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 9)),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(child: Text('Vuelto', style: AppText.body(context, weight: FontWeight.w600))),
              Text(
                received != null && received < total ? 'Faltan ${CurrencyFormatter.format(total - received)}' : CurrencyFormatter.format(change),
                style: AppText.amount(context,
                    size: AppText.sizeHeading + 2, color: received != null && received < total ? c.danger : c.success),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Mixto: cuánto entra por cada medio y cuánto falta repartir
  Widget _mixedBox(double total) {
    final c = context.colors;
    final left = total - _pay.mixedPaid;
    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(color: c.paper, borderRadius: BorderRadius.circular(AppRadius.control)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final m in PaymentMethod.forMixedSale)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.sm),
              child: Row(
                children: [
                  Icon(PaymentMethod.icon(m), size: 18, color: c.inkMuted),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(child: Text(PaymentMethod.label(m), style: AppText.body(context))),
                  SizedBox(
                    width: 130,
                    child: TextField(
                      controller: _pay.mixed[m],
                      keyboardType: TextInputType.number,
                      inputFormatters: MoneyInput.formatters,
                      onChanged: (_) => _pay.changed(),
                      textAlign: TextAlign.right,
                      decoration: InputDecoration(
                        isDense: true,
                        prefixText: '\$ ',
                        hintText: '0',
                        suffixIcon: left > 0.5
                            ? IconButton(
                                tooltip: 'Poner aquí lo que falta',
                                iconSize: 16,
                                onPressed: () {
                                  final current = MoneyInput.parse(_pay.mixed[m]!.text);
                                  _pay.mixed[m]!.text = MoneyInput.text(current + left);
                                  _pay.changed();
                                },
                                icon: const Icon(Icons.add_outlined),
                              )
                            : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Text(
            left.abs() <= 0.5
                ? 'Repartido completo'
                : left > 0
                    ? 'Falta repartir ${CurrencyFormatter.format(left)}'
                    : 'Pasa el total por ${CurrencyFormatter.format(-left)}',
            textAlign: TextAlign.right,
            style: AppText.small(context, weight: FontWeight.w600, color: left.abs() <= 0.5 ? c.success : c.warning),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Productos
// -----------------------------------------------------------------------------

/// Etiqueta de stock: «62 u.», «Quedan 5» o «Sin stock»
StatusPill _stockPill(Product p) {
  if (p.stock <= 0) return const StatusPill('Sin stock', tone: AppTone.danger, compact: true);
  if (p.isLowStock) return StatusPill('Quedan ${p.stock}', dotTone: AppTone.warning, compact: true);
  return StatusPill('${p.stock} u.', tone: AppTone.neutral, compact: true);
}

/// Foto del producto, o sus iniciales sobre un color suave
class _ProductPicture extends StatelessWidget {
  final Product product;
  final int index;
  final double? width;
  final double height;

  const _ProductPicture({required this.product, required this.index, this.width, required this.height});

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(AppRadius.tile);
    if ((product.photoPath ?? '').isNotEmpty) {
      return ProductImageView(imagePath: product.photoPath, width: width, height: height, borderRadius: radius);
    }
    const tones = [AppTone.warning, AppTone.info, AppTone.accent, AppTone.success, AppTone.danger, AppTone.neutral];
    final t = ToneColors.of(context, tones[product.name.hashCode.abs() % tones.length]);
    // Solo palabras con letra o número: «Aceite (Prueba)» da «AP», no «A(» (0.18.14)
    final words = product.name
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .take(2);
    return ExcludeSemantics(
      child: Container(
        width: width,
        height: height,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: t.soft, borderRadius: radius),
        child: Text(words.map((w) => w[0].toUpperCase()).join(), style: AppText.heading(context, color: context.colors.inkMuted)),
      ),
    );
  }
}

/// Computador: tarjeta de la cuadrícula
class _ProductTile extends StatelessWidget {
  final Product product;
  final int index;
  final VoidCallback onTap;

  const _ProductTile({required this.product, required this.index, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final out = product.stock <= 0;
    final radius = BorderRadius.circular(AppRadius.card - 2);
    return Opacity(
      opacity: out ? 0.55 : 1,
      child: Semantics(
        button: true,
        enabled: !out,
        label: '${product.name}, ${CurrencyFormatter.format(product.salePrice)}, ${out ? 'sin stock' : '${product.stock} disponibles'}',
        excludeSemantics: true,
        child: Material(
          color: c.surface,
          shape: RoundedRectangleBorder(borderRadius: radius, side: BorderSide(color: c.line)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: out ? null : onTap,
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _ProductPicture(product: product, index: index, width: double.infinity, height: 72),
                  const SizedBox(height: AppSpace.sm),
                  Expanded(
                    child: Text(product.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppText.body(context, weight: FontWeight.w600)),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(CurrencyFormatter.format(product.salePrice),
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.amount(context, size: AppText.sizeTitle, weight: FontWeight.w800)),
                      ),
                      _stockPill(product),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Celular: renglón grande, fácil de tocar; muestra cuántos van en la cuenta
class _ProductRow extends StatelessWidget {
  final Product product;
  final int index;
  final int inCart;
  final VoidCallback onTap;

  const _ProductRow({required this.product, required this.index, required this.inCart, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final out = product.stock <= 0;
    final radius = BorderRadius.circular(AppRadius.card - 2);
    return Opacity(
      opacity: out ? 0.55 : 1,
      child: Semantics(
        button: true,
        enabled: !out,
        label: '${product.name}, ${CurrencyFormatter.format(product.salePrice)}${inCart > 0 ? ', $inCart en la cuenta' : ''}',
        excludeSemantics: true,
        child: Material(
          color: c.surface,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(color: inCart > 0 ? c.accent : c.line, width: inCart > 0 ? 2 : 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: out ? null : onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm + 2),
              child: Row(
                children: [
                  _ProductPicture(product: product, index: index, width: 48, height: 48),
                  const SizedBox(width: AppSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(product.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppText.bodyLarge(context, weight: FontWeight.w600)),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Text(CurrencyFormatter.format(product.salePrice),
                                style: AppText.amount(context, size: AppText.sizeBodyLarge, weight: FontWeight.w800)),
                            const SizedBox(width: AppSpace.sm),
                            _stockPill(product),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (inCart > 0)
                    Container(
                      constraints: const BoxConstraints(minWidth: 30),
                      height: 30,
                      padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(AppRadius.pill)),
                      child: Text('$inCart', style: AppText.body(context, weight: FontWeight.w800, color: c.onAccent)),
                    )
                  else if (!out)
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(border: Border.all(color: c.line), borderRadius: BorderRadius.circular(AppRadius.tile)),
                      child: Icon(Icons.add_outlined, color: c.inkMuted),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
