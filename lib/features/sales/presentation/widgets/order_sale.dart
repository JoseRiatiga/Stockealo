import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/choice_box.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/money_input.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../auth/data/auth_repository.dart';
import '../../../business/presentation/active_business_scope.dart';
import '../../../cash/presentation/widgets/open_cash.dart';
import '../../../products/data/product_repository.dart';
import '../../../products/models/pack.dart';
import '../../../products/models/product_variant.dart';
import '../../../store/data/store_orders_repository.dart';
import '../../data/sales_repository.dart';
import '../../models/cart_item.dart';
import '../../models/payment_method.dart';
import '../../models/quotation.dart';
import '../../models/sale.dart';
import 'digital_ticket_modal.dart';
import 'sale_document.dart';

/// Lo que se decide al vender un pedido o una cotización: cómo se entrega y cómo paga
typedef OrderSaleChoice = ({String? deliveryStatus, String? deliveryNote, double deliveryFee, String paymentMethod});

/// Pasar un pedido de la tienda o una cotización a venta (0.18.22): primero la caja y
/// después UNA sola ventana con la entrega y el pago. Lo usan «Pedidos de la tienda» y
/// Cotizaciones.
abstract final class OrderSale {
  /// Devuelve true si se vendió
  static Future<bool> sell(BuildContext context, Quotation q) async {
    if (q.status == 'FACTURADA') {
      AppToast.showWarning(context, 'Este pedido ya se vendió.');
      return false;
    }
    if (q.isHeld) {
      final message = await StoreOrdersRepository.instance.heldMessage(q.id, q.businessId);
      if (context.mounted) AppToast.showWarning(context, message);
      return false;
    }
    if (q.isExpired) {
      AppToast.showWarning(context, 'Este pedido venció. Pídele al cliente que lo haga de nuevo.');
      return false;
    }
    final biz = ActiveBusinessScope.read(context);
    // Este equipo lo apartó en la nube, o no se supo, y todavía no es una venta (0.18.23)
    var claimed = false;
    try {
      // Si falta stock se dice antes de preguntar nada
      await _items(q);
      if (!context.mounted) return false;
      final user = AuthRepository.instance.currentUser;
      if (biz != null && !await CashGate.ensureOpen(context, business: biz, userName: user?.displayName ?? '')) return false;
      if (!context.mounted) return false;
      final choice = await AppSidePanel.show<OrderSaleChoice>(
        context: context,
        title: q.fromStore ? 'Vender pedido ${q.quotationNumber}' : 'Vender ${q.quotationNumber}',
        subtitle: [
          if (q.customerName?.isNotEmpty == true) q.customerName!,
          for (final i in q.items) itemText(i),
        ].join(' · '),
        builder: (_) => OrderSaleForm(order: q),
      );
      if (choice == null) return false;
      final items = await _items(q);
      if (q.fromStore) {
        claimed = true;
        var claim = await StoreOrdersRepository.instance.claim(q);
        while (claim == OrderClaim.slow) {
          final retry = context.mounted ? await _askSlow(context) : null;
          if (retry == null) {
            await StoreOrdersRepository.instance.release(q);
            return false;
          }
          if (!retry) break;
          claim = await StoreOrdersRepository.instance.claim(q);
        }
        if (claim == OrderClaim.held) {
          final message = await StoreOrdersRepository.instance.heldMessage(q.id, q.businessId);
          if (context.mounted) AppToast.showWarning(context, message);
          return false;
        }
        if (claim == OrderClaim.sold || claim == OrderClaim.rejected) {
          if (context.mounted) {
            AppToast.showWarning(context,
                'Otra persona del equipo ya ${claim == OrderClaim.sold ? 'vendió' : 'eliminó'} este pedido.');
          }
          return false;
        }
      }
      final sales = await SalesRepository.instance.recordMultiProductSale(
        businessId: q.businessId,
        items: items,
        paymentMethod: choice.paymentMethod,
        customerName: q.customerName,
        discountAmount: q.discountAmount,
        notes: q.fromStore ? SalesRepository.storeNote(q.quotationNumber) : 'Facturada desde Cotización ${q.quotationNumber}',
        deliveryStatus: choice.deliveryStatus,
        deliveryNote: choice.deliveryNote,
        deliveryFee: choice.deliveryFee,
        quotationId: q.id,
      );
      claimed = false;
      StoreOrdersRepository.instance.claimSold(q.id);
      if (context.mounted) {
        DigitalTicketModal.show(context, salesList: sales, discountAmount: q.discountAmount, justSold: true);
      }
      return true;
    } catch (e) {
      if (claimed) await StoreOrdersRepository.instance.release(q);
      if (context.mounted) AppToast.showError(context, '$e'.replaceFirst('Exception: ', '').replaceFirst('Bad state: ', ''));
      return false;
    }
  }

  /// Internet lento (0.18.25): true = intentar de nuevo, false = vender de todas formas,
  /// null = cerró la pregunta y no se vende
  static Future<bool?> _askSlow(BuildContext context) => AppDialog.show<bool>(
        context: context,
        icon: Icons.wifi_off_outlined,
        tone: AppTone.warning,
        title: 'No se pudo confirmar',
        content: Builder(
          builder: (ctx) => Text(
            'El internet está muy lento y no pudimos confirmar si otra persona ya vendió este pedido.',
            style: AppText.body(ctx, color: ctx.colors.inkMuted),
          ),
        ),
        actions: [
          Builder(builder: (ctx) => OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Vender de todas formas'))),
          Builder(builder: (ctx) => FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Intentar de nuevo'))),
        ],
      );

  /// «2 × Camiseta, talla M, Negro»
  static String itemText(QuotationItem i) {
    final l = i.asSold(itemName(i));
    return '${l.count} × ${l.name}';
  }

  /// El producto con su talla y color una sola vez: los pedidos de la tienda ya la traen en el nombre
  static String itemName(QuotationItem i) {
    final variant = i.variantName ?? '';
    return variant.isEmpty || i.productName.contains(variant) ? i.productName : '${i.productName} ($variant)';
  }

  /// Los productos como están hoy en el catálogo, con el precio del pedido
  static Future<List<CartItem>> _items(Quotation q) async {
    final out = <CartItem>[];
    final asked = <String, int>{};
    for (final i in q.items) {
      final product = await ProductRepository.instance.getProductById(i.productId, q.businessId);
      if (product == null) throw Exception('El producto «${i.productName}» ya no existe en el catálogo.');
      ProductVariant? variant;
      if (i.variantId != null && product.hasVariants) {
        variant = product.variants.where((v) => v.id == i.variantId).firstOrNull;
      }
      if (product.isSupply) throw Exception('«${i.productName}» ahora es un insumo: no se vende.');
      final available = variant?.stock ?? product.stock;
      // Sueltas y paquetes del mismo producto salen del mismo stock (0.18.37)
      final key = '${product.id}|${variant?.id ?? ''}';
      final wanted = asked[key] = (asked[key] ?? 0) + i.quantity;
      if (available < wanted) {
        throw Exception('No alcanza el stock de «${i.productName}»: quedan $available y el pedido lleva $wanted.');
      }
      out.add(CartItem(
        product: product,
        variant: variant,
        quantity: i.quantity,
        customUnitPrice: i.unitPrice,
        packUnits: Pack.valid(i.packUnits) && i.quantity % i.packUnits! == 0 ? i.packUnits : null,
      ));
    }
    return out;
  }

  /// El pedido o la cotización como tiquete, para verlo o compartirlo
  static Future<void> showTicket(BuildContext context, Quotation q) {
    final business = ActiveBusinessScope.read(context);
    final store = q.fromStore;
    // Ya vendido, no vence ni hay nada que confirmar (0.18.22)
    final sold = q.status == 'FACTURADA';
    final until = sold ? null : q.validUntil;
    return TicketViewer.show(
      context,
      business: business,
      businessName: business?.name ?? 'Mi negocio',
      headline: store ? 'Pedido de la tienda' : 'Cotización',
      headlineTone: AppTone.info,
      subline: [
        CurrencyFormatter.format(q.totalAmount),
        if (until != null) 'válid${store ? 'o' : 'a'} hasta el ${DateFormat("d 'de' MMMM", 'es_CO').format(until)}',
      ].join(' · '),
      doc: SaleDocument(
        title: store ? 'Pedido' : 'Cotización',
        number: q.quotationNumber,
        date: q.createdAt,
        validUntil: until,
        lines: [
          for (final (l, total) in [for (final i in q.items) (i.asSold(itemName(i)), i.subtotal)])
            SaleDocumentLine(quantity: l.count, name: l.name, unitPrice: l.unitPrice, total: total),
        ],
        before: DeliveryRows.where(address: q.isShipping ? q.deliveryAddress ?? '' : null, pickup: q.deliveryMethod == Quotation.pickup),
        after: q.isShipping ? DeliveryRows.fee(q.deliveryFee, q.totalAmount) : const [],
        totalLabel: store ? (q.isShipping ? 'Productos' : 'Total') : null,
        discount: q.discountAmount,
        total: q.totalAmount,
        customerName: q.customerName,
        sellerName: q.sellerName,
        notes: q.notes,
        closing: sold ? '¡Gracias por tu compra!' : 'Para confirmar tu pedido, responde a este mensaje.',
        stamp: TicketStamp(
          !store ? 'COTIZACIÓN' : (sold ? 'VENDIDO' : 'POR CONFIRMAR'),
          detail: until == null ? null : 'Hasta ${DateFormat('dd MMM', 'es_CO').format(until).toUpperCase()}',
          tone: AppTone.info,
        ),
      ),
    );
  }
}

/// La ventana de «Vender pedido»: ¿cómo se entrega?, el domicilio y ¿cómo paga?
class OrderSaleForm extends StatefulWidget {
  final Quotation order;

  const OrderSaleForm({super.key, required this.order});

  @override
  State<OrderSaleForm> createState() => _OrderSaleFormState();
}

enum _Delivery { now, pickup, ship }

class _OrderSaleFormState extends State<OrderSaleForm> {
  late _Delivery _delivery = switch (widget.order.deliveryMethod) {
    Quotation.shipping => _Delivery.ship,
    Quotation.pickup => _Delivery.pickup,
    _ => _Delivery.now,
  };
  late String _payment = _delivery == _Delivery.now ? PaymentMethod.cash : PaymentMethod.onDelivery;
  late final _address = TextEditingController(text: widget.order.deliveryAddress ?? '');
  late final _fee = TextEditingController(text: MoneyInput.text(widget.order.deliveryFee ?? 0));
  bool _addressMissing = false;

  bool get _ships => _delivery == _Delivery.ship;
  double get _feeAmount => _ships ? MoneyInput.parse(_fee.text) : 0;

  @override
  void dispose() {
    _address.dispose();
    _fee.dispose();
    super.dispose();
  }

  void _pickDelivery(_Delivery d) => setState(() {
        _delivery = d;
        // Si ya se lo llevó, paga ahora
        if (d == _Delivery.now && _payment == PaymentMethod.onDelivery) _payment = PaymentMethod.cash;
      });

  void _sell() {
    if (_ships && _address.text.trim().isEmpty) {
      setState(() => _addressMissing = true);
      return;
    }
    Navigator.pop<OrderSaleChoice>(context, (
      deliveryStatus: _delivery == _Delivery.now ? null : Sale.toDeliver,
      deliveryNote: switch (_delivery) {
        _Delivery.now => null,
        _Delivery.pickup => Sale.deliveryNoteFor(phone: widget.order.customerPhone),
        _Delivery.ship => Sale.deliveryNoteFor(address: _address.text, phone: widget.order.customerPhone),
      },
      deliveryFee: _feeAmount,
      paymentMethod: _payment,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final total = widget.order.totalAmount;
    Widget label(String text) => Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.sm),
          child: Text(text, style: AppText.body(context, weight: FontWeight.w700)),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        label('¿Cómo se entrega?'),
        ChoiceBoxes<_Delivery>(
          columns: 3,
          options: const [
            (value: _Delivery.now, label: 'Ya se lo llevó', detail: null),
            (value: _Delivery.pickup, label: 'Lo recoge', detail: null),
            (value: _Delivery.ship, label: 'Domicilio', detail: null),
          ],
          value: _delivery,
          onChanged: _pickDelivery,
        ),
        if (_ships) ...[
          const SizedBox(height: AppSpace.md),
          TextField(
            key: const ValueKey('order-address'),
            controller: _address,
            maxLength: 200,
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) {
              if (_addressMissing) setState(() => _addressMissing = false);
            },
            decoration: InputDecoration(
              labelText: 'Dirección',
              counterText: '',
              errorText: _addressMissing ? 'Escribe a dónde se lleva' : null,
            ),
          ),
          const SizedBox(height: AppSpace.md),
          TextField(
            key: const ValueKey('order-fee'),
            controller: _fee,
            keyboardType: TextInputType.number,
            inputFormatters: MoneyInput.formatters,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Costo del domicilio', prefixText: '\$ ', helperText: 'Es del domiciliario'),
          ),
        ],
        const SizedBox(height: AppSpace.lg),
        label('¿Cómo paga?'),
        if (_delivery != _Delivery.now) ...[
          ChoiceBox(
            label: PaymentMethod.label(PaymentMethod.onDelivery),
            detail: 'La plata entra a la caja cuando lo entregues',
            selected: _payment == PaymentMethod.onDelivery,
            onTap: () => setState(() => _payment = PaymentMethod.onDelivery),
          ),
          const SizedBox(height: AppSpace.sm),
        ],
        PaymentBoxes(value: _payment, onChanged: (v) => setState(() => _payment = v)),
        const SizedBox(height: AppSpace.lg),
        AmountsBox(rows: [
          ('Tu venta', total),
          if (_feeAmount > 0) ('Domicilio (del domiciliario)', _feeAmount),
        ], total: ('El cliente paga', total + _feeAmount)),
        const SizedBox(height: AppSpace.md),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: _sell,
          child: Text('Vender ${CurrencyFormatter.format(total)}'),
        ),
        const SizedBox(height: AppSpace.xs),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('Cancelar', style: AppText.body(context, color: c.inkMuted)),
        ),
      ],
    );
  }
}

/// Efectivo, Nequi, Transferencia o Tarjeta, en cajitas
class PaymentBoxes extends StatelessWidget {
  final String? value;
  final ValueChanged<String> onChanged;

  const PaymentBoxes({super.key, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) => ChoiceBoxes<String>(
        options: [for (final m in PaymentMethod.forOrders) (value: m, label: PaymentMethod.label(m), detail: null)],
        value: value,
        onChanged: onChanged,
      );
}

/// Cajita con renglones de plata y el total grande abajo
class AmountsBox extends StatelessWidget {
  final List<(String, double)> rows;
  final (String, double) total;

  const AmountsBox({super.key, required this.rows, required this.total});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget row((String, double) r, {bool strong = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            children: [
              Expanded(child: Text(r.$1, style: strong ? AppText.title(context) : AppText.body(context, color: c.inkMuted))),
              const SizedBox(width: AppSpace.sm),
              Text(CurrencyFormatter.format(r.$2), style: strong ? AppText.title(context) : AppText.body(context, weight: FontWeight.w600)),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(AppRadius.card), border: Border.all(color: c.line)),
      child: Column(children: [for (final r in rows) row(r), Divider(color: c.line), row(total, strong: true)]),
    );
  }
}
