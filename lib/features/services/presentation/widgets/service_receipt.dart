import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/database/app_database.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/utils/business_clock.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/join_names.dart';
import '../../../business/data/branch_repository.dart';
import '../../../business/models/business.dart';
import '../../../business/models/ticket_info.dart';
import '../../../business/presentation/active_business_scope.dart';
import '../../../customers/data/customer_repository.dart';
import '../../../sales/data/sales_repository.dart';
import '../../../sales/models/payment_method.dart';
import '../../../sales/models/sale.dart';
import '../../../sales/models/transfer_info.dart';
import '../../../sales/presentation/widgets/sale_document.dart';
import '../../data/order_whatsapp.dart';
import '../../data/services_repository.dart';
import '../../models/phase_messages.dart';
import '../../models/service_models.dart';

/// El recibo de un servicio cobrado (0.18.29). Se arma aquí, a partir del trabajo
/// guardado, para que salga igual recién cobrado y al abrirlo después desde Ventas o Caja.
class ServiceReceipt {
  final WorkOrder order;

  /// Las líneas de los servicios y las de los productos que se cobraron ahí mismo
  final List<Sale> services;
  final List<Sale> products;
  final Map<String, String> staffNames;

  /// Fiado: lo que abonó al cobrar
  final double deposit;

  const ServiceReceipt({required this.order, required this.services, this.products = const [], this.staffNames = const {}, this.deposit = 0});

  /// La nota del abono que se hace al cobrar; con ella se encuentra después
  static String depositNote(WorkOrder order) => 'Abono al cobrar ${order.title}';

  /// El recibo del cobro al que pertenece [sale]; null si no es un servicio, si el trabajo
  /// no está en este equipo o si ese cobro se anuló y el trabajo se volvió a abrir
  static Future<ServiceReceipt?> of(Sale sale) async {
    if (!sale.isService || sale.isReturn || sale.workOrderId == null) return null;
    final order = await ServicesRepository.instance.getOrder(sale.workOrderId!);
    if (order == null || !order.saleIds.contains(sale.id)) return null;
    final db = await AppDatabase.instance.database;
    final all = (await SalesRepository.instance.linesOf(sale)).where((s) => s.isService && !s.isReturn).toList();
    final live = all.where((s) => !s.isVoided).toList();
    final rows = await db.query('sales',
        where: 'work_order_id = ? AND product_id IS NOT NULL AND return_of IS NULL AND voided_at IS NULL',
        whereArgs: [order.id],
        orderBy: 'rowid');
    // Solo los de este cobro: si hubo uno anterior que se anuló, los suyos son de antes
    final products = [for (final r in rows) SalesRepository.saleFromRow(r)].where((s) => !s.isService && !s.date.isBefore(sale.date)).toList();
    final staff = await ServicesRepository.instance.getStaff(order.businessId, includeInactive: true, where: StaffWhere.all);
    return ServiceReceipt(
      order: order,
      services: live.isEmpty ? all : live,
      products: live.isEmpty ? const [] : products,
      staffNames: {for (final s in staff) s.id: s.name},
      deposit: await _depositOf(order, sale),
    );
  }

  static Future<double> _depositOf(WorkOrder order, Sale sale) async {
    if (sale.paymentMethod != PaymentMethod.credit || (sale.customerName ?? '').trim().isEmpty) return 0;
    final customer = await CustomerRepository.instance.findByName(order.businessId, sale.customerName!);
    if (customer == null) return 0;
    final db = await AppDatabase.instance.database;
    final rows = await db.query('customer_payments', where: 'customer_id = ? AND notes LIKE ?', whereArgs: [customer.id, '${depositNote(order)}%']);
    for (final r in rows) {
      final at = BusinessClock.parseWall(r['date']);
      // El de este cobro se guarda enseguida; otro día sería de otra visita
      if (at != null && !at.isBefore(sale.date) && at.difference(sale.date).inMinutes < 10) return (r['amount'] as num).toDouble();
    }
    return 0;
  }

  List<Sale> get _all => [...services, ...products];
  Sale get _first => services.first;
  bool get _voided => _first.isVoided;
  double get total => _all.fold(0.0, (t, s) => t + s.totalAmount);
  double get tip => _voided ? 0 : order.tip;
  bool get isCredit => _first.paymentMethod == PaymentMethod.credit;

  /// Los empleados que atendieron, sin repetir
  String get _staff => joinNames([for (final id in order.staffIds) if (staffNames[id] case final name?) name]);

  /// Cuánto entró por cada medio, sumando servicios y productos
  Map<String, double> get _methods {
    final out = <String, double>{};
    for (final s in _all) {
      for (final e in PaymentMethod.amounts(s.paymentMethod, s.totalAmount, s.paymentSplit).entries) {
        out[e.key] = (out[e.key] ?? 0) + e.value;
      }
    }
    return out;
  }

  /// [debtAfter]: lo que debe el cliente en total, recién cobrado. Al abrirlo después se
  /// muestra lo que quedó debiendo de este cobro.
  SaleDocument document({double? debtAfter}) {
    const money = CurrencyFormatter.format;
    String day(DateTime d) => DateFormat('dd MMM yyyy', 'es_CO').format(d).toUpperCase();
    // Cada servicio con su precio de lista; el descuento va en su propio renglón
    final prices = List.of(order.lines);
    double listPrice(Sale s) {
      final i = prices.indexWhere((l) => l.serviceId == s.serviceId && l.name == s.productName);
      return i < 0 ? s.totalAmount : prices.removeAt(i).price;
    }

    final gross = [for (final s in services) listPrice(s)];
    final discount = (gross.fold(0.0, (t, p) => t + p) - services.fold(0.0, (t, s) => t + s.totalAmount)).roundToDouble();
    final methods = _methods;
    final owes = debtAfter ?? (total - deposit);
    return SaleDocument(
      title: 'Comprobante',
      number: (_first.invoiceNumber ?? _first.id).replaceFirst('#', ''),
      date: _first.date,
      lines: [
        for (final (i, s) in services.indexed) SaleDocumentLine(quantity: 1, name: s.productName, unitPrice: gross[i], total: gross[i]),
        for (final s in products)
          SaleDocumentLine(quantity: s.quantity, name: s.productName, unitPrice: s.totalAmount / s.quantity, total: s.totalAmount),
      ],
      discount: discount > 0 ? discount : 0,
      total: total,
      paymentMethod: methods.length > 1
          ? PaymentMethod.label(PaymentMethod.mixed)
          : TransferInfo.paymentLabel(methods.keys.single, _first.transferBank, _first.transferRef, receipt: true),
      customerName: _first.customerName ?? order.customerName,
      header: [if ((order.plate ?? '').isNotEmpty) TicketRow('Placa', order.plate!)],
      sellerName: _staff.isEmpty ? _first.sellerName : _staff,
      notice: _voided ? 'Venta anulada${(_first.voidReason ?? '').isEmpty ? '' : ': ${_first.voidReason}'}' : null,
      closing: '¡Gracias por tu visita!',
      stamp: _voided
          ? TicketStamp('ANULADA', detail: day(_first.voidedAt!), tone: AppTone.danger)
          : isCredit
              ? TicketStamp('FIADO', detail: 'Debe ${money(owes)}', tone: AppTone.warning)
              : TicketStamp('PAGADO', detail: day(_first.date)),
      branch: BranchRepository.instance.ticketBranch(order.branchId),
      after: [
        if (methods.length > 1)
          for (final e in methods.entries) TicketRow('  ${PaymentMethod.receiptLabel(e.key)}', money(e.value)),
        // La propina es del empleado: va aparte y no suma en la venta
        if (tip > 0) TicketRow(_staff.isEmpty ? 'Propina' : 'Propina para $_staff', money(tip)),
        if (tip > 0 && !isCredit) TicketRow('Pagó en total', money(total + tip), bold: true),
        if (isCredit && !_voided) ...[
          if (deposit > 0) TicketRow('Abonó hoy', money(deposit)),
          TicketRow('Queda debiendo', money(owes), bold: true),
        ],
      ],
    );
  }

  /// Lo que se le escribe al cliente: el mensaje «Entregado» del negocio (o uno corto si
  /// está apagado) y el recibo en texto
  String message(Business business, SaleDocument doc) {
    final who = (order.customerName ?? '').trim().split(' ').first;
    final hello = OrderWhatsApp.phaseText(MessagePhase.delivered, order, business, staffNames: staffNames) ??
        'Hola${who.isEmpty ? '' : ' $who'}, gracias por venir a ${business.name}. Aquí está tu recibo:';
    return '$hello\n\n${doc.toText(business.name, TicketInfo.of(business))}';
  }

  /// Muestra el recibo. [justPaid]: recién cobrado, desde el tablero.
  Future<void> show(BuildContext context, {bool justPaid = false}) async {
    final business = ActiveBusinessScope.read(context);
    double? debt;
    if (justPaid && isCredit) {
      debt = (await CustomerRepository.instance.findByName(order.businessId, _first.customerName ?? ''))?.debtBalance;
      if (!context.mounted) return;
    }
    final doc = document(debtAfter: debt);
    const money = CurrencyFormatter.format;
    final methods = _methods;
    final who = (order.customerName ?? '').trim().split(' ').first;
    final canWrite = business != null && !_voided && (order.customerPhone ?? '').trim().isNotEmpty;
    return TicketViewer.show(
      context,
      business: business,
      businessName: business?.name ?? 'Mi negocio',
      doc: doc,
      headline: _voided ? 'Venta anulada' : (justPaid ? 'Servicio cobrado' : 'Comprobante de servicio'),
      headlineTone: _voided ? AppTone.danger : AppTone.success,
      subline: _voided
          ? null
          : isCredit
              ? (deposit > 0 ? '${money(deposit)} de abono · fiado' : '${money(total)} fiado')
              : '${money(total + tip)} ${PaymentMethod.phrase(methods.length > 1 ? PaymentMethod.mixed : methods.keys.single)}',
      closeLabel: justPaid ? 'Listo' : 'Cerrar',
      primary: canWrite
          ? (
              label: 'Enviar a ${who.isEmpty ? 'su' : who} ${who.isEmpty ? 'WhatsApp' : 'por WhatsApp'}',
              icon: Icons.chat_outlined,
              onTap: () => OrderWhatsApp.send(order, business, message(business, doc)),
            )
          : null,
    );
  }
}
