import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/business_clock.dart';
import '../../../../core/utils/clock_text.dart';
import '../../../../core/utils/countries.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/stocky_empty_state.dart';
import '../../../business/models/business.dart';
import '../../../customers/data/debt_reminder.dart';
import '../../../home/navigation/app_places.dart';
import '../../../sales/data/sales_repository.dart';
import '../../../sales/models/quotation.dart';
import '../../../sales/presentation/widgets/order_sale.dart';
import '../../data/store_orders_repository.dart';

/// «Pedidos de la tienda» (0.18.22): su propio lugar en el menú, con el número de nuevos.
/// Antes estaban mezclados en Ventas › Cotizaciones.
class StoreOrdersScreen extends StatefulWidget {
  final Business business;
  final String role;

  const StoreOrdersScreen({super.key, required this.business, required this.role});

  @override
  State<StoreOrdersScreen> createState() => _StoreOrdersScreenState();
}

class _StoreOrdersScreenState extends State<StoreOrdersScreen> {
  List<Quotation>? _orders;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    StoreOrdersRepository.instance.unseen.addListener(_load);
    _refresh();
  }

  @override
  void dispose() {
    StoreOrdersRepository.instance.unseen.removeListener(_load);
    super.dispose();
  }

  Future<void> _refresh() async {
    await StoreOrdersRepository.instance.pull(widget.business.id);
    await _load();
  }

  Future<void> _load() async {
    try {
      final all = await SalesRepository.instance.getQuotations(businessId: widget.business.id);
      if (mounted) setState(() => _orders = all.where((q) => q.fromStore).toList());
    } catch (_) {
      if (mounted) setState(() => _orders ??= const []);
    }
  }

  /// «Ver pedido»: el tiquete. Abrirlo le quita la marca «Nuevo»
  Future<void> _open(Quotation q) async {
    if (q.isNew) await StoreOrdersRepository.instance.markOpened(q.id);
    if (!mounted) return;
    OrderSale.showTicket(context, q);
    await _load();
  }

  /// El chat con el cliente, con el saludo escrito
  Future<void> _whatsApp(Quotation q) async {
    final number = DebtReminder.normalizePhone(q.customerPhone, country: countryByCode(widget.business.country));
    if (number == null) {
      AppToast.showWarning(context, 'Este pedido no tiene un celular completo.');
      return;
    }
    if (q.isNew) await StoreOrdersRepository.instance.markOpened(q.id);
    final name = (q.customerName ?? '').trim();
    final text = 'Hola${name.isEmpty ? '' : ' $name'}, te escribe ${widget.business.name}. Recibimos tu pedido ${q.quotationNumber} '
        'por ${CurrencyFormatter.format(q.totalAmount)}.';
    var opened = false;
    try {
      opened = await launchUrl(Uri.parse('https://wa.me/$number?text=${Uri.encodeComponent(text)}'), mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!mounted) return;
    if (!opened) AppToast.showWarning(context, 'No se pudo abrir WhatsApp. El celular es ${q.customerPhone}.');
    await _load();
  }

  Future<void> _sell(Quotation q) async {
    if (_busy) return;
    setState(() => _busy = true);
    await OrderSale.sell(context, q);
    if (!mounted) return;
    setState(() => _busy = false);
    // También si no se vendió: pudo venderlo o eliminarlo otra persona (0.18.23)
    await StoreOrdersRepository.instance.refreshUnseen(widget.business.id);
    await _load();
  }

  Future<void> _delete(Quotation q) async {
    final ok = await AppDialog.confirm(
      context: context,
      title: '¿Eliminar el pedido ${q.quotationNumber}?',
      message: 'Se quita de la lista. No se puede deshacer.',
      confirmText: 'Eliminar',
      destructive: true,
    );
    if (!ok) return;
    try {
      await SalesRepository.instance.deleteQuotation(q.id);
    } on StateError catch (e) {
      if (mounted) AppToast.showWarning(context, e.message);
    }
    await StoreOrdersRepository.instance.refreshUnseen(widget.business.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final orders = _orders;
    if (orders == null) return const Center(child: CircularProgressIndicator());
    final fresh = orders.where((q) => q.isNew && !q.isExpired).length;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: LayoutBuilder(
        builder: (context, box) {
          final side = ContentWidth.gutter(box.maxWidth, 720) + AppSpace.lg;
          return ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(side, AppSpace.lg, side, 96 + MediaQuery.paddingOf(context).bottom),
            children: [
              if (orders.isEmpty)
                StockyEmptyState(
                  title: 'Todavía no hay pedidos',
                  message: 'Cuando alguien pida en tu tienda en línea, aparece aquí listo para vender.',
                  actionLabel: Permissions.can(widget.role, Perm.store) ? 'Ver mi tienda en línea' : null,
                  onAction: Permissions.can(widget.role, Perm.store) ? () => AppPlace.go(AppPlace.tienda) : null,
                ),
              if (fresh > 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpace.md),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: StatusPill(fresh == 1 ? '1 nuevo' : '$fresh nuevos', tone: AppTone.accent),
                  ),
                ),
              for (final q in orders) Padding(padding: const EdgeInsets.only(bottom: AppSpace.md), child: _card(q)),
            ],
          );
        },
      ),
    );
  }

  Widget _card(Quotation q) {
    final c = context.colors;
    final sold = q.status == 'FACTURADA';
    return AppCard(
      key: ValueKey('order-${q.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(q.customerName?.isNotEmpty == true ? q.customerName! : 'Sin nombre',
                    style: AppText.bodyLarge(context, weight: FontWeight.w700)),
              ),
              const SizedBox(width: AppSpace.sm),
              Text(CurrencyFormatter.format(q.totalAmount), style: AppText.amount(context, size: AppText.sizeBodyLarge)),
              // Lo ya vendido no se elimina
              if (!sold)
                PopupMenuButton<String>(
                  tooltip: 'Más opciones',
                  icon: Icon(Icons.more_vert, size: 20, color: c.inkMuted),
                  onSelected: (_) => _delete(q),
                  itemBuilder: (_) => const [PopupMenuItem(value: 'delete', child: Text('Eliminar pedido'))],
                ),
            ],
          ),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (sold)
                const StatusPill('Vendido', tone: AppTone.success, compact: true)
              else if (q.isExpired)
                const StatusPill('Vencido', compact: true)
              else if (q.isNew)
                const StatusPill('Nuevo', tone: AppTone.accent, compact: true),
              Text('${q.quotationNumber} · ${agoText(q.createdAt, now: appNow())}', style: AppText.small(context, color: c.inkMuted)),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          for (final i in q.items) Text(OrderSale.itemText(i), style: AppText.body(context)),
          if (q.deliveryMethod != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.xs),
              child: Text(q.isShipping ? 'Domicilio: ${q.deliveryAddress ?? ''}' : 'Para recoger en el local',
                  style: AppText.small(context, color: c.inkMuted)),
            ),
          if (q.notes?.isNotEmpty == true)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.xs),
              child: Text(q.notes!, style: AppText.small(context, color: c.inkMuted)),
            ),
          const SizedBox(height: AppSpace.md),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            children: [
              TextButton(onPressed: () => _open(q), child: const Text('Ver pedido')),
              OutlinedButton(onPressed: () => _whatsApp(q), child: const Text('WhatsApp')),
              if (!sold && !q.isExpired && Permissions.can(widget.role, Perm.sell))
                FilledButton(onPressed: _busy ? null : () => _sell(q), child: const Text('Vender')),
            ],
          ),
        ],
      ),
    );
  }
}
