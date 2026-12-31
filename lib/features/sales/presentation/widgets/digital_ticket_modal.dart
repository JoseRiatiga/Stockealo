import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../business/data/branch_repository.dart';

import '../../../../core/design/status_pill.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../business/presentation/active_business_scope.dart';
import '../../../products/models/pack.dart';
import '../../../services/presentation/widgets/service_receipt.dart';
import '../../data/sales_repository.dart';
import '../../models/payment_method.dart';
import '../../models/transfer_info.dart';
import '../../models/sale.dart';
import 'sale_document.dart';

/// Comprobante de una venta (todas las líneas de una misma venta), como tiquete de
/// papel con su sello: PAGADO, FIADO (con lo que queda debiendo) o ANULADA.
class DigitalTicketModal {
  DigitalTicketModal._();

  /// [received] y [change]: lo que entregó el cliente y el vuelto (efectivo).
  /// [debtAfter]: lo que queda debiendo el cliente (fiado).
  /// [justSold]: recién cobrada en Vender («Venta registrada» y «Nueva venta»).
  static Future<void> show(
    BuildContext context, {
    Sale? sale,
    List<Sale>? salesList,
    String? businessName,
    String? invoiceNumber,
    double? discountAmount,
    double? received,
    double? change,
    double? debtAfter,
    bool justSold = false,

    /// Venta de práctica (0.17.0): el recibo de muestra, sin nada guardado
    bool practice = false,
  }) {
    final items = salesList ?? [if (sale != null) sale];
    assert(items.isNotEmpty);
    final business = ActiveBusinessScope.read(context);
    final doc = buildReceipt(
      items,
      invoiceNumber: invoiceNumber,
      discount: discountAmount ?? 0,
      received: received,
      change: change,
      debtAfter: debtAfter,
      practice: practice,
    );
    final first = items.first;
    // Lo que paga el cliente: también el domicilio (0.18.22)
    final charged = items.fold(doc.total, (sum, s) => sum + s.deliveryFee);
    if (practice) {
      return TicketViewer.show(
        context,
        business: business,
        businessName: businessName ?? business?.name ?? 'Mi negocio',
        doc: doc,
        headline: 'Venta de práctica',
        headlineTone: AppTone.accent,
        subline: 'Así se ve el recibo. No se guardó nada: el stock, la caja y Reportes no cambiaron.',
        closeLabel: 'Listo',
      );
    }
    return TicketViewer.show(
      context,
      business: business,
      businessName: businessName ?? business?.name ?? 'Mi negocio',
      doc: doc,
      headline: first.isVoided ? 'Venta anulada' : (justSold ? 'Venta registrada' : 'Comprobante de venta'),
      headlineTone: first.isVoided ? AppTone.danger : AppTone.success,
      subline: first.isVoided ? null : '${CurrencyFormatter.format(charged)} ${PaymentMethod.phrase(first.paymentMethod)}',
      closeLabel: justSold ? 'Nueva venta' : 'Cerrar',
    );
  }

  /// El comprobante de una venta ya hecha, el que le toque (0.18.29): el de un cambio de
  /// talla, el de un servicio o el de la venta. [lines]: sus líneas, si ya se tienen.
  static Future<void> open(BuildContext context, Sale sale, {List<Sale>? lines}) async {
    final repo = SalesRepository.instance;
    final pair = await repo.exchangePair(sale);
    final service = pair == null ? await ServiceReceipt.of(sale) : null;
    final items = pair != null || service != null ? const <Sale>[] : lines ?? await repo.linesOf(sale);
    if (!context.mounted) return;
    if (pair != null) return showExchange(context, back: pair.back, taken: pair.taken);
    if (service != null) return service.show(context);
    return show(context, salesList: items);
  }

  /// El recibo de «Cambiar por otra talla» (0.18.29)
  static Future<void> showExchange(BuildContext context, {required Sale back, required Sale taken, bool justDone = false}) {
    final business = ActiveBusinessScope.read(context);
    final difference = taken.totalAmount + back.totalAmount;
    final amount = CurrencyFormatter.format(difference.abs());
    final how = PaymentMethod.phrase(_differenceMethod(back, taken));
    return TicketViewer.show(
      context,
      business: business,
      businessName: business?.name ?? 'Mi negocio',
      doc: buildExchange(back: back, taken: taken),
      headline: taken.isVoided ? 'Cambio anulado' : justDone ? 'Cambio registrado' : 'Comprobante de cambio',
      headlineTone: taken.isVoided ? AppTone.danger : AppTone.success,
      subline: taken.isVoided
          ? null
          : difference == 0
              ? 'No pagó diferencia'
              : taken.paymentMethod == PaymentMethod.credit
                  ? '$amount ${difference > 0 ? 'más' : 'menos'} · fiado'
                  : difference > 0
                      ? '$amount $how'
                      : 'Le devolviste $amount $how',
    );
  }

  /// Con qué se pagó o se devolvió la diferencia
  static String _differenceMethod(Sale back, Sale taken) =>
      PaymentMethod.decodeSplit(taken.paymentSplit).keys.where((m) => m != back.paymentMethod).firstOrNull ?? taken.paymentMethod;

  /// Lo que trajo, lo que se lleva y la diferencia
  static SaleDocument buildExchange({required Sale back, required Sale taken}) {
    String line(Sale s) => '${s.quantity.abs() > 1 ? '${s.quantity.abs()} x ' : ''}${s.productName}';
    final difference = taken.totalAmount + back.totalAmount;
    String day(DateTime d) => DateFormat('dd MMM yyyy', 'es_CO').format(d).toUpperCase();
    return SaleDocument(
      title: 'Cambio',
      number: (taken.invoiceNumber ?? taken.id).replaceFirst('#', ''),
      date: taken.date,
      lines: const [],
      before: [
        TicketRow('TRAJO', CurrencyFormatter.format(back.totalAmount), bold: true),
        TicketRow(line(back), ''),
        TicketRow('SE LLEVA', CurrencyFormatter.format(taken.totalAmount), bold: true),
        TicketRow(line(taken), ''),
      ],
      total: difference,
      totalLabel: 'Diferencia',
      paymentMethod: difference == 0 ? null : TransferInfo.paymentLabel(_differenceMethod(back, taken), taken.transferBank, taken.transferRef, receipt: true),
      customerName: taken.customerName,
      sellerName: taken.sellerName,
      notice: taken.isVoided ? 'Cambio anulado${(taken.voidReason ?? '').isEmpty ? '' : ': ${taken.voidReason}'}' : null,
      closing: '¡Gracias por tu compra!',
      stamp: taken.isVoided
          ? TicketStamp('ANULADA', detail: day(taken.voidedAt!), tone: AppTone.danger)
          : TicketStamp('CAMBIO', detail: day(taken.date), tone: AppTone.info),
      branch: BranchRepository.instance.ticketBranch(taken.branchId),
      after: [TicketRow('Venta original', (taken.exchangeOf ?? '').replaceFirst('#', ''))],
    );
  }

  /// Arma el comprobante a partir de las líneas de la venta
  static SaleDocument buildReceipt(
    List<Sale> items, {
    String? invoiceNumber,
    double discount = 0,
    double? received,
    double? change,
    double? debtAfter,
    bool practice = false,
  }) {
    final first = items.first;
    final number = invoiceNumber ??
        ((first.invoiceNumber ?? '').isNotEmpty
            ? first.invoiceNumber!.replaceFirst('#', '')
            : (first.id.length >= 8 ? first.id.substring(0, 8) : first.id).toUpperCase());
    final day = DateFormat('dd MMM yyyy', 'es_CO').format(first.date).toUpperCase();
    // También el pago mixto con una parte fiada (0.16.8)
    final credit = items.any((s) => PaymentMethod.creditPart(s.paymentMethod, s.totalAmount, s.paymentSplit) > 0);
    final toCollect = items.any((s) => s.paymentMethod == PaymentMethod.onDelivery);
    final fee = items.fold(0.0, (sum, s) => sum + s.deliveryFee);
    final stamp = practice
        ? TicketStamp('PRÁCTICA', detail: day, tone: AppTone.accent)
        : first.isVoided
        ? TicketStamp('ANULADA', detail: DateFormat('dd MMM yyyy', 'es_CO').format(first.voidedAt!).toUpperCase(), tone: AppTone.danger)
        : credit
            ? TicketStamp('FIADO', detail: debtAfter == null ? day : 'Debe ${CurrencyFormatter.format(debtAfter)}', tone: AppTone.warning)
            // «Paga al recibir» (0.18.22): todavía no ha entrado la plata
            : TicketStamp(toCollect ? 'POR COBRAR' : 'PAGADO', detail: day, tone: toCollect ? AppTone.warning : AppTone.accent);
    // Cada línea con su precio, antes del ajuste a toda la venta; el ajuste va en su
    // propio renglón y las líneas suman el subtotal (prueba del 30 nov). Al ver de
    // nuevo un recibo el ajuste no llega aparte: se saca de la diferencia.
    // Por paquete, a centavos: 3 × (10.000 / 3) son 10.000 exactos (0.18.37)
    double gross(Sale s) => Pack.money(s.quantity * s.chargedUnitPrice - s.promotionDiscount);
    final total = items.fold(0.0, (sum, s) => sum + s.totalAmount);
    final grossTotal = items.fold(0.0, (sum, s) => sum + gross(s));
    var adjust = discount;
    if (adjust <= 0 && !items.any((s) => s.isReturn)) {
      final diff = (grossTotal - total).roundToDouble();
      if (diff > 0.5) adjust = diff;
    }
    final useGross = adjust > 0 && (grossTotal - adjust - total).abs() < 1;
    if (!useGross) adjust = discount;
    final split = <String, double>{};
    for (final s in items) {
      for (final e in PaymentMethod.decodeSplit(s.paymentSplit).entries) {
        split[e.key] = (split[e.key] ?? 0) + e.value;
      }
    }
    return SaleDocument(
      title: 'Comprobante',
      number: number,
      date: first.date,
      lines: [
        for (final s in items)
          SaleDocumentLine(
            quantity: s.asSold('').count,
            // Con promoción (0.13.4): «Camiseta · Promo Fin de mes −$5.000»
            name: s.promotionName == null || s.promotionDiscount <= 0
                ? s.asSold(s.productName).name
                : '${s.productName} · Promo ${s.promotionName} −${CurrencyFormatter.format(s.promotionDiscount)}',
            // Precio cambiado en la venta (0.18.11): el de lista sale tachado
            unitPrice: s.asSold('', s.lineDiscount > 0 ? s.chargedUnitPrice : s.unitPrice).unitPrice,
            listPrice: s.lineDiscount > 0 ? s.asSold('').unitPrice : null,
            total: useGross ? gross(s) : s.totalAmount,
          ),
      ],
      discount: adjust,
      total: total,
      paymentMethod: TransferInfo.paymentLabel(first.paymentMethod, first.transferBank, first.transferRef, receipt: true),
      customerName: first.customerName,
      sellerName: first.sellerName,
      notice: first.isVoided
          ? 'Venta anulada${(first.voidReason ?? '').isEmpty ? '' : ': ${first.voidReason}'}'
          : (credit ? 'Venta a crédito (fiado)' : null),
      closing: '¡Gracias por tu compra!',
      stamp: stamp,
      before: DeliveryRows.where(
        address: first.isShipping ? first.shippingAddress : null,
        pickup: first.deliveryStatus == Sale.toDeliver && !first.isShipping,
      ),
      branch: BranchRepository.instance.ticketBranch(first.branchId),
      after: [
        for (final e in split.entries) TicketRow('  ${PaymentMethod.receiptLabel(e.key)}', CurrencyFormatter.format(e.value)),
        // Es del domiciliario: va aparte y no suma en la venta (0.18.22)
        if (fee > 0) ...DeliveryRows.fee(fee, total, label: 'Domicilio (para el domiciliario)', paid: !toCollect),
        if (received != null && received > 0) TicketRow('Recibido', CurrencyFormatter.format(received)),
        if (change != null && change > 0) TicketRow('Vuelto', CurrencyFormatter.format(change), bold: true),
        if (credit && debtAfter != null) TicketRow('Saldo pendiente', CurrencyFormatter.format(debtAfter), bold: true),
      ],
    );
  }
}
