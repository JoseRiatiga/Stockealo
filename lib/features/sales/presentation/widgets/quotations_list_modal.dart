import '../../../../core/theme/app_tokens.dart';
import '../../../../core/widgets/app_toast.dart';
import 'package:flutter/material.dart';

import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/stocky_empty_state.dart';
import '../../data/sales_repository.dart';
import '../../models/quotation.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/design/app_dialog.dart';
import 'order_sale.dart';

class QuotationsListModal extends StatefulWidget {
  final String businessId;

  const QuotationsListModal({super.key, required this.businessId});

  static Future<void> show(BuildContext context, {required String businessId}) {
    return showModalBottomSheet(
      showDragHandle: false,
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => QuotationsListModal(businessId: businessId),
    );
  }

  @override
  State<QuotationsListModal> createState() => _QuotationsListModalState();
}

class _QuotationsListModalState extends State<QuotationsListModal> {
  final _salesRepo = SalesRepository();
  List<Quotation> _quotations = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadQuotations();
  }

  Future<void> _loadQuotations() async {
    setState(() => _isLoading = true);
    try {
      // Los de la tienda en línea están en «Pedidos de la tienda» (0.18.22)
      final all = await _salesRepo.getQuotations(businessId: widget.businessId);
      final list = all.where((q) => !q.fromStore).toList();
      if (mounted) {
        setState(() {
          _quotations = list;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _sell(Quotation q) async {
    if (await OrderSale.sell(context, q) && mounted) _loadQuotations();
  }

  Future<void> _deleteQuotation(Quotation q) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
title: '¿Eliminar Cotización?',
content: Text('Se eliminará ${q.quotationNumber}. Esta acción no se puede deshacer.'),
actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Eliminar', style: TextStyle(color: context.colors.danger)),
          ),
        ],
),
    );

    if (confirm == true) {
      try {
        await _salesRepo.deleteQuotation(q.id);
      } on StateError catch (e) {
        if (mounted) AppToast.showWarning(context, e.message);
      }
      _loadQuotations();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bgColor = context.colors.surface;
    final borderColor = context.colors.line;
    final cardBg = context.colors.surfaceMuted;
    final textMain = context.colors.ink;
    final textMuted = context.colors.inkMuted;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.85,
      ),
      padding: EdgeInsets.fromLTRB(20, 16, 20, MediaQuery.of(context).padding.bottom + 20),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        border: Border.all(color: borderColor, width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.only(bottom: 16),
              decoration: BoxDecoration(
                color: context.colors.lineStrong,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: context.colors.accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.description_outlined, color: context.colors.accent, size: 20),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Cotizaciones y Presupuestos',
                        style: TextStyle(fontSize: AppText.sizeTitle, fontWeight: FontWeight.bold, color: textMain),
                      ),
                      Text(
                        '${_quotations.length} registradas (no descuentan stock)',
                        style: TextStyle(fontSize: AppText.sizeCaption, color: textMuted),
                      ),
                    ],
                  )),
                ],
              )),
              IconButton(
                icon: const Icon(Icons.close_outlined),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
          const SizedBox(height: 14),

          Expanded(
            child: _isLoading
                ? Center(child: CircularProgressIndicator(color: context.colors.accent))
                : _quotations.isEmpty
                    ? const StockyEmptyState(
                        title: 'No hay cotizaciones pendientes',
                        message: 'Cuando guardes una venta como proforma o cotización, aparecerá aquí lista para enviar o vender.',
                        mascotSize: 72,
                      )
                    : ListView.separated(
                        itemCount: _quotations.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, idx) {
                          final q = _quotations[idx];
                          final isBilled = q.status == 'FACTURADA';

                          return Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: cardBg,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: isBilled
                                    ? context.colors.accent.withValues(alpha: 0.3)
                                    : borderColor,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Expanded(child: Wrap(
                                      spacing: 8,
                                      runSpacing: 4,
                                      crossAxisAlignment: WrapCrossAlignment.center,
                                      children: [
                                        Text(
                                          q.quotationNumber,
                                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: AppText.sizeBody, color: textMain),
                                        ),
                                        StatusPill(
                                          isBilled ? 'Vendida' : (q.isExpired ? 'Vencida' : 'Pendiente'),
                                          tone: isBilled ? AppTone.success : (q.isExpired ? AppTone.neutral : AppTone.warning),
                                          compact: true,
                                        ),
                                        // De dónde vino (0.13.4)
                                        if (q.source != Quotation.sourceLocal) const StatusPill('WhatsApp', tone: AppTone.info, compact: true),
                                      ],
                                    )),
                                    Text(
                                      CurrencyFormatter.formatCOP(q.totalAmount),
                                      style: TextStyle(
                                        fontSize: AppText.sizeBodyLarge,
                                        fontWeight: FontWeight.bold,
                                        color: textMain,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),

                                if (q.customerName?.isNotEmpty == true)
                                  Text(
                                    'Cliente: ${q.customerName}',
                                    style: TextStyle(fontSize: AppText.sizeCaption, color: textMuted),
                                  ),

                                const SizedBox(height: 6),
                                // Resumen de ítems
                                Text(
                                  q.items.map((i) => '${i.quantity}x ${i.productName}').join(' • '),
                                  style: TextStyle(fontSize: AppText.sizeCaption, color: textMain.withValues(alpha: 0.85)),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 10),

                                // Botones de acción
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    IconButton(
                                      icon: Icon(Icons.delete_outline_outlined, size: 18, color: context.colors.danger),
                                      tooltip: 'Eliminar',
                                      onPressed: () => _deleteQuotation(q),
                                    ),
                                    const SizedBox(width: 4),
                                    OutlinedButton.icon(
                                      icon: const Icon(Icons.share_outlined, size: 14),
                                      label: const Text('WhatsApp', style: TextStyle(fontSize: AppText.sizeCaption)),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: context.colors.accent,
                                        side: BorderSide(color: context.colors.accent),
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                      ),
                                      onPressed: () => OrderSale.showTicket(context, q),
                                    ),
                                    if (!isBilled) ...[
                                      const SizedBox(width: 8),
                                      ElevatedButton.icon(
                                        icon: const Icon(Icons.point_of_sale_outlined, size: 14),
                                        label: const Text('Vender', style: TextStyle(fontSize: AppText.sizeCaption, fontWeight: FontWeight.bold)),
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: context.colors.accent,
                                          foregroundColor: Colors.white,
                                          visualDensity: VisualDensity.compact,
                                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                        ),
                                        onPressed: () => _sell(q),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
