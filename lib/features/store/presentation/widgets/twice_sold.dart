import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show toBeginningOfSentenceCase;

import '../../../../core/design/app_card.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/danger_button.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/business_clock.dart';
import '../../../../core/utils/clock_text.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../sales/data/sales_repository.dart';
import '../../../services/data/commissions_repository.dart';
import '../../../sales/models/payment_method.dart';
import '../../../sales/models/sale.dart';
import '../../../sales/presentation/widgets/digital_ticket_modal.dart';
import '../../../sales/presentation/widgets/void_sale.dart';
import '../../../team/data/person_names.dart';

/// El aviso de un pedido con dos ventas (0.18.27): se soltó y después subió una venta
/// hecha sin internet, o dos equipos lo vendieron sin conexión.
class TwiceSoldCard extends StatelessWidget {
  final String code;
  final VoidCallback onOpen;

  const TwiceSoldCard({super.key, required this.code, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AppCard(
      color: c.warningSoft,
      borderColor: c.warning.withValues(alpha: 0.5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(AppRadius.control)),
                child: Icon(Icons.warning_amber_outlined, color: c.warning, size: 22),
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('El pedido $code se vendió dos veces', style: AppText.body(context, weight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text('El stock también bajó dos veces. Mira cuál venta sobra y anúlala.', style: AppText.small(context, color: c.ink)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.md),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(onPressed: onOpen, child: const Text('Ver las dos ventas')),
          ),
        ],
      ),
    );
  }
}

/// Las ventas de un mismo pedido, o los cobros de un mismo trabajo (0.18.34), para anular la
/// que sobra. La app no anula nada sola.
class TwiceSoldSheet extends StatefulWidget {
  final String businessId;
  final String code;

  /// El trabajo de Servicios; null = un pedido de la tienda
  final String? workOrderId;

  const TwiceSoldSheet({super.key, required this.businessId, required this.code, this.workOrderId});

  static Future<void> showCharges(BuildContext context, {required String businessId, required String code, required String workOrderId}) =>
      AppSidePanel.show<void>(
        context: context,
        title: 'Dos cobros de $code',
        builder: (_) => TwiceSoldSheet(businessId: businessId, code: code, workOrderId: workOrderId),
      );

  static Future<void> show(BuildContext context, {required String businessId, required String code}) => AppSidePanel.show<void>(
        context: context,
        title: 'Dos ventas del pedido $code',
        builder: (_) => TwiceSoldSheet(businessId: businessId, code: code),
      );

  @override
  State<TwiceSoldSheet> createState() => _TwiceSoldSheetState();
}

class _TwiceSoldSheetState extends State<TwiceSoldSheet> {
  List<List<Sale>>? _sales;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    TwiceSoldOrder? mine;
    var failed = false;
    try {
      final repo = SalesRepository.instance, work = widget.workOrderId;
      mine = work == null
          ? (await repo.ordersSoldTwice(widget.businessId)).where((o) => o.code == widget.code).firstOrNull
          : (await repo.servicesChargedTwice(widget.businessId)).where((o) => o.sales.first.first.workOrderId == work).firstOrNull;
    } catch (e) {
      debugPrint('Pedido vendido dos veces: $e');
      failed = true;
    }
    if (!mounted) return;
    if (failed) AppToast.showError(context, 'No se pudieron cargar las ventas. Intenta de nuevo.');
    // Ya quedó una sola: no hay nada más que mirar
    if (mine == null) {
      Navigator.pop(context);
      return;
    }
    final sales = mine.sales;
    setState(() => _sales = sales);
  }

  Future<void> _void(Sale sale) async {
    if (!await VoidSale.run(context, sale)) return;
    final work = widget.workOrderId;
    // Ese cobro ya no existe: su propina tampoco
    if (work != null && (await SalesRepository.instance.serviceSalesOf(work)).every((s) => s.date != sale.date)) {
      await CommissionsRepository.instance.onOrderReopened(work, charge: sale.date);
    }
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final sales = _sales;
    if (sales == null) return const Center(child: Padding(padding: EdgeInsets.all(AppSpace.xl), child: CircularProgressIndicator()));
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final lines in sales) Padding(padding: const EdgeInsets.only(bottom: AppSpace.md), child: _sale(lines)),
        Text(widget.workOrderId == null
            ? 'Al anular una, sus productos vuelven al stock. La app no anula nada sola.'
            : 'Mira con el cliente cuántas veces pagó. La app no anula nada sola.', style: AppText.small(context, color: c.inkMuted)),
      ],
    );
  }

  Widget _sale(List<Sale> lines) {
    final c = context.colors;
    final first = lines.first;
    final seller = PersonNames.display(first.sellerName);
    return AppCard(
      key: ValueKey('sale-${first.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(seller.isEmpty ? 'Venta' : '${widget.workOrderId == null ? 'Vendió' : 'Cobró'} $seller', style: AppText.body(context, weight: FontWeight.w700))),
              const SizedBox(width: AppSpace.sm),
              Text(CurrencyFormatter.format(lines.fold<double>(0, (t, l) => t + l.totalAmount)), style: AppText.amount(context, size: AppText.sizeBodyLarge)),
            ],
          ),
          const SizedBox(height: AppSpace.xs),
          Text(
            '${toBeginningOfSentenceCase(whenText(first.date, now: appNow()))} · ${PaymentMethod.label(first.paymentMethod)}\n'
            '${[for (final l in lines) '${l.quantity} × ${l.listName}'].join(', ')}'
            '${(first.invoiceNumber ?? '').isEmpty ? '' : '\nRecibo ${first.invoiceNumber}'}',
            style: AppText.small(context, color: c.inkMuted),
          ),
          const SizedBox(height: AppSpace.md),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            children: [
              TextButton(onPressed: () => DigitalTicketModal.show(context, salesList: lines), child: const Text('Ver recibo')),
              if (Permissions.mine(Perm.voidSale))
                DangerButton(label: widget.workOrderId == null ? 'Anular esta venta' : 'Anular este cobro', icon: Icons.block_outlined, onPressed: () => _void(first)),
            ],
          ),
        ],
      ),
    );
  }
}
