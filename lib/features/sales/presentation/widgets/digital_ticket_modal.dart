import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../business/data/branch_repository.dart';

import '../../../../core/design/status_pill.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../business/presentation/active_business_scope.dart';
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
    double gross(Sale s) => s.quantity * s.chargedUnitPrice - s.promotionDiscount;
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
            quantity: s.quantity,
            // Con promoción (0.13.4): «Camiseta · Promo Fin de mes −$5.000»
            name: s.promotionName == null || s.promotionDiscount <= 0
                ? s.productName
                : '${s.productName} · Promo ${s.promotionName} −${CurrencyFormatter.format(s.promotionDiscount)}',
            // Precio cambiado en la venta (0.18.11): el de lista sale tachado
            unitPrice: s.lineDiscount > 0 ? s.chargedUnitPrice : s.unitPrice,
            listPrice: s.lineDiscount > 0 ? s.unitPrice : null,
            total: useGross ? gross(s) : s.totalAmount,
          ),
      ],
      discount: adjust,
      total: total,
      paymentMethod: TransferInfo.paymentLabel(first.paymentMethod, first.transferBank, first.transferRef),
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
        for (final e in split.entries) TicketRow('  ${PaymentMethod.label(e.key)}', CurrencyFormatter.format(e.value)),
        // Es del domiciliario: va aparte y no suma en la venta (0.18.22)
        if (fee > 0) ...DeliveryRows.fee(fee, total, label: 'Domicilio (para el domiciliario)', paid: !toCollect),
        if (received != null && received > 0) TicketRow('Recibido', CurrencyFormatter.format(received)),
        if (change != null && change > 0) TicketRow('Vuelto', CurrencyFormatter.format(change), bold: true),
        if (credit && debtAfter != null) TicketRow('Saldo pendiente', CurrencyFormatter.format(debtAfter), bold: true),
      ],
    );
  }
}
