import 'package:flutter/material.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/filter_tabs.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../auth/data/auth_repository.dart';
import '../../../business/models/business.dart';
import '../../../business/presentation/active_business_scope.dart';
import '../../../cash/presentation/widgets/open_cash.dart';
import '../../../customers/data/branch_debts.dart';
import '../../../customers/data/customer_repository.dart';
import '../../../products/data/product_repository.dart';
import '../../../products/models/product.dart';
import '../../../products/models/product_variant.dart';
import '../../../team/presentation/widgets/authorization_gate.dart';
import '../../data/sales_repository.dart';
import '../../models/payment_method.dart';
import '../../models/sale.dart';
import 'digital_ticket_modal.dart';
import 'return_pieces.dart';
import 'transfer_fields.dart';
import 'variant_picker.dart';

/// «Cambiar por otra talla» (0.18.29): desde una venta, en un solo paso. En el computador
/// sale a la derecha, sin salir de Ventas.
abstract final class ExchangeSale {
  /// Devuelve true si se hizo el cambio
  static Future<bool> run(BuildContext context, Sale sale) async {
    final repo = SalesRepository.instance;
    if (repo.exchangeBlock(sale) case final why?) {
      AppToast.showWarning(context, why);
      return false;
    }
    final left = sale.quantity - await repo.returnedQuantity(sale.id);
    final product = await ProductRepository.instance.getProductById(sale.productId, sale.businessId);
    final customer = sale.paymentMethod == PaymentMethod.credit && (sale.customerName ?? '').trim().isNotEmpty
        ? await CustomerRepository.instance.findByName(sale.businessId, sale.customerName!.trim())
        : null;
    final owes = customer == null ? null : (total: customer.debtBalance, here: BranchDebts.inBranch(await BranchDebts.ofCustomer(customer.id, customer.debtBalance), sale.branchId));
    if (!context.mounted) return false;
    if (left <= 0) {
      AppToast.showInfo(context, 'Ya se cambió o se devolvió todo lo de esta venta.');
      return false;
    }
    if (product == null) {
      AppToast.showWarning(context, 'Este producto ya no está en el inventario. Puedes devolver la plata con «Devolver».');
      return false;
    }
    if (!product.variants.any((v) => v.id != sale.variantId && v.stock > 0)) {
      AppToast.showWarning(context, 'No quedan otras tallas de este producto. Puedes devolver la plata con «Devolver».');
      return false;
    }
    final business = ActiveBusinessScope.read(context);
    final done = await AppSidePanel.show<SaleExchange>(
      context: context,
      title: 'Cambiar por otra talla',
      subtitle: '${sale.listName} · trajo la ${sale.variantName ?? ''}',
      builder: (_) => ExchangeForm(sale: sale, product: product, left: left, business: business, debt: owes),
    );
    if (done == null) return false;
    if (context.mounted) await DigitalTicketModal.showExchange(context, back: done.back, taken: done.taken, justDone: true);
    return true;
  }
}

@visibleForTesting
class ExchangeForm extends StatefulWidget {
  final Sale sale;
  final Product product;

  /// Cuántas se pueden cambiar todavía
  final int left;
  final Business? business;

  /// Si fue fiado: lo que debe el cliente en total y en la sede de la venta
  final ({double total, double here})? debt;

  const ExchangeForm({super.key, required this.sale, required this.product, required this.left, this.business, this.debt});

  @override
  State<ExchangeForm> createState() => _ExchangeFormState();
}

class _ExchangeFormState extends State<ExchangeForm> {
  final _reason = TextEditingController();
  final _transfer = TransferController();
  var _qty = 1;
  var _restock = true;
  var _saving = false;
  ProductVariant? _to;
  late String _extra = _isCredit ? PaymentMethod.cash : widget.sale.paymentMethod;

  Sale get _sale => widget.sale;
  bool get _isCredit => _sale.paymentMethod == PaymentMethod.credit;
  ProductVariant? get _from => widget.product.variants.where((v) => v.id == _sale.variantId).firstOrNull;

  ({double paid, double difference}) _amounts(ProductVariant to, [int? quantity]) =>
      SalesRepository.exchangeAmounts(_sale, from: _from, to: to, quantity: quantity ?? _qty);

  @override
  void dispose() {
    _reason.dispose();
    _transfer.dispose();
    super.dispose();
  }

  /// Lo que el rol no puede hacer solo y la nube va a revisar
  List<String> _needsApproval(double paid, double difference) {
    final total = paid + difference;
    final cost = (widget.product.purchasePrice > _sale.unitCost ? widget.product.purchasePrice : _sale.unitCost) * _qty;
    final limit = Permissions.myLimit(RoleLimit.creditMax);
    final owes = (widget.debt?.total ?? 0) + difference;
    return [
      if (cost - total > 0.5 && !Permissions.mine(Perm.sellBelowCost)) 'Con lo que pagó, la que se lleva queda por debajo del costo.',
      if (_isCredit && !Permissions.mine(Perm.credit)) 'La venta es fiada y tu rol no permite fiar.',
      if (_isCredit && difference > 0 && limit != null && owes > limit + 0.5)
        '${_sale.customerName} quedaría debiendo ${CurrencyFormatter.format(owes)} y el límite de fiado es ${CurrencyFormatter.format(limit)}.',
    ];
  }

  Future<void> _confirm() async {
    final to = _to;
    if (to == null || _saving) return;
    final (:paid, :difference) = _amounts(to);
    if (_asksBank(difference) && _transfer.takeNequi()) _extra = PaymentMethod.nequi;
    setState(() => _saving = true);
    try {
      String? auth;
      final reasons = _needsApproval(paid, difference);
      if (reasons.isNotEmpty) {
        auth = await AuthorizationGate.allow(
          context,
          businessId: _sale.businessId,
          action: 'Cambiar ${_sale.productName} por la ${to.label}',
          reasons: reasons,
          amount: paid + difference,
        );
        if (auth == null || !mounted) return;
      }
      final business = widget.business;
      if (business != null) {
        final open = await CashGate.ensureOpen(context, business: business, userName: AuthRepository.instance.currentUser?.displayName ?? '');
        if (!open || !mounted) return;
      }
      final done = await SalesRepository.instance.exchangeSale(
        _sale,
        to: to,
        quantity: _qty,
        restock: _restock,
        reason: _reason.text,
        extraMethod: difference > 0 && !_isCredit ? _extra : null,
        extraTransfer: _asksBank(difference) ? _transfer.info : null,
        authRequestId: auth,
      );
      if (!mounted) return;
      if (done.handBack > 0) {
        AppToast.showInfo(context, 'Entrégale ${CurrencyFormatter.format(done.handBack)} y anótalo en Caja como salida.');
      }
      Navigator.pop(context, done);
    } on StateError catch (e) {
      if (mounted) AppToast.showWarning(context, e.message);
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  bool _asksBank(double difference) =>
      difference > 0 && !_isCredit && _extra == PaymentMethod.transfer && _sale.paymentMethod != PaymentMethod.transfer;

  /// Qué pasa con la plata, en una línea
  Widget _money(ProductVariant to) {
    final (:paid, :difference) = _amounts(to);
    const money = CurrencyFormatter.format;
    final diff = money(difference.abs());
    if (_isCredit) {
      final who = (_sale.customerName ?? '').trim().isEmpty ? 'el cliente' : _sale.customerName!.trim();
      final debt = widget.debt;
      if (difference == 0) {
        return _Note(tone: AppTone.success, icon: Icons.check_outlined, strong: 'La deuda de $who queda igual.', text: debt == null ? '' : 'Sigue debiendo ${money(debt.total)}.');
      }
      if (difference > 0) {
        return _Note(tone: AppTone.warning, icon: Icons.assignment_outlined, strong: 'La deuda de $who sube $diff.', text: debt == null ? '' : 'Queda debiendo ${money(debt.total + difference)}.');
      }
      final off = debt == null || debt.here >= -difference ? -difference : debt.here;
      final hand = -difference - off;
      return _Note(
        tone: AppTone.warning,
        icon: Icons.assignment_outlined,
        strong: off > 0 ? 'La deuda de $who baja ${money(off)}.' : 'Entrégale ${money(hand)}.',
        text: hand <= 0
            ? ''
            : off > 0
                ? 'Los otros ${money(hand)} ya los había pagado: entrégaselos y anótalo en Caja como salida.'
                : 'Ya había pagado este fiado. Anótalo en Caja como salida.',
      );
    }
    if (difference == 0) {
      return const _Note(tone: AppTone.success, icon: Icons.check_outlined, strong: 'Mismo precio.', text: 'No se cobra ni se devuelve nada.');
    }
    if (difference > 0) {
      return _Note(
          tone: AppTone.warning, icon: Icons.payments_outlined, strong: 'Cobra $diff.', text: 'Pagó ${money(paid)} y la ${to.label} vale ${money(paid + difference)}.');
    }
    return _Note(
      tone: AppTone.warning,
      icon: Icons.payments_outlined,
      strong: 'Devuélvele $diff ${PaymentMethod.phrase(_sale.paymentMethod)}.',
      text: _sale.paymentMethod == PaymentMethod.cash ? 'Así fue como pagó, y sale de la caja de hoy.' : 'Así fue como pagó.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final to = _to;
    final difference = to == null ? 0.0 : _amounts(to).difference;
    final diff = CurrencyFormatter.format(difference.abs());
    final short = to != null && to.stock < _qty;
    Widget title(String t) => Padding(
          padding: const EdgeInsets.only(top: AppSpace.lg, bottom: AppSpace.sm),
          child: Text(t, style: AppText.body(context, weight: FontWeight.w600)),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ReturnQuantity(
          label: '¿Cuántas cambia?',
          detail: 'Compró ${_sale.quantity}${widget.left < _sale.quantity ? ' · quedan ${widget.left} por cambiar' : ''}',
          value: _qty,
          max: widget.left,
          onChanged: (v) => setState(() => _qty = v),
        ),
        title('¿Cuál se lleva?'),
        VariantOptions(
          variants: widget.product.variants,
          selectedId: to?.id,
          broughtId: _sale.variantId,
          // La diferencia contra lo que pagó, por unidad
          differenceOf: (v) => _amounts(v, 1).difference,
          onPick: (v) => setState(() => _to = v),
        ),
        title('La que trajo'),
        Align(
          alignment: Alignment.centerLeft,
          child: RestockTabs(value: _restock, damaged: 'Llegó dañada', onChanged: (v) => setState(() => _restock = v)),
        ),
        if (to != null) ...[
          const SizedBox(height: AppSpace.lg),
          if (short)
            _Note(tone: AppTone.warning, icon: Icons.warning_amber_outlined, strong: 'De la ${to.label} ${to.stock == 1 ? 'queda 1' : 'quedan ${to.stock}'}.', text: 'Cambia menos o escoge otra.')
          else
            _money(to),
          if (difference > 0 && !_isCredit && !short) ...[
            title('¿Cómo paga los $diff?'),
            Align(
              alignment: Alignment.centerLeft,
              child: FilterTabs<String>(
                wrap: true,
                options: {for (final m in PaymentMethod.forMixed) m: PaymentMethod.label(m)},
                value: _extra,
                onChanged: (v) => setState(() => _extra = v),
              ),
            ),
            if (_asksBank(difference)) ...[
              const SizedBox(height: AppSpace.md),
              TransferFields(controller: _transfer),
            ],
          ],
        ],
        const SizedBox(height: AppSpace.lg),
        TextField(
          controller: _reason,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Motivo (opcional)', hintText: 'Ej.: le quedó pequeña'),
        ),
        const SizedBox(height: AppSpace.lg),
        FilledButton(
          onPressed: to == null || short || _saving ? null : _confirm,
          child: Text(_saving
              ? 'Cambiando…'
              : to == null
                  ? 'Escoge la que se lleva'
                  : difference > 0 && !_isCredit
                      ? 'Cambiar y cobrar $diff'
                      : 'Cambiar por la ${to.label}'),
        ),
      ],
    );
  }
}

class _Note extends StatelessWidget {
  final AppTone tone;
  final IconData icon;
  final String strong;
  final String text;

  const _Note({required this.tone, required this.icon, required this.strong, required this.text});

  @override
  Widget build(BuildContext context) => SaleNote(
        tone: tone,
        icon: icon,
        child: Text.rich(TextSpan(children: [
          TextSpan(text: strong, style: const TextStyle(fontWeight: FontWeight.w700)),
          if (text.isNotEmpty) TextSpan(text: ' $text'),
        ]), style: AppText.body(context)),
      );
}
