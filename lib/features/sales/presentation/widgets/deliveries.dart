import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/app_clipboard.dart';
import '../../../../core/utils/business_clock.dart';
import '../../../../core/utils/clock_text.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/whatsapp_share.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../auth/data/auth_repository.dart';
import '../../../business/presentation/active_business_scope.dart';
import '../../../cash/presentation/widgets/open_cash.dart';
import '../../../store/data/online_store_service.dart';
import '../../data/sales_repository.dart';
import '../../models/payment_method.dart';
import '../../models/quotation.dart';
import '../../models/sale.dart';
import 'order_sale.dart';

/// De dónde vino un pedido en el local (al cotizar en Vender). null si se cancela.
Future<String?> askQuotationSource(BuildContext context) => AppDialog.show<String>(
      context: context,
      icon: Icons.receipt_long_outlined,
      title: '¿De dónde viene el pedido?',
      content: Builder(
        builder: (ctx) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              leading: const Icon(Icons.storefront_outlined),
              title: const Text('En el local'),
              subtitle: const Text('El cliente está aquí'),
              onTap: () => Navigator.pop(ctx, Quotation.sourceLocal),
            ),
            ListTile(
              leading: const Icon(Icons.chat_outlined),
              title: const Text('WhatsApp'),
              subtitle: const Text('Lo pidió por mensaje'),
              onTap: () => Navigator.pop(ctx, Quotation.sourceWhatsApp),
            ),
          ],
        ),
      ),
    );

/// Ventas › Por entregar: lo que se vendió y todavía no se ha entregado
class DeliveriesSheet extends StatefulWidget {
  final String businessId;

  const DeliveriesSheet({super.key, required this.businessId});

  static Future<void> show(BuildContext context, {required String businessId}) => AppSidePanel.show<void>(
        context: context,
        title: 'Por entregar',
        subtitle: 'Pedidos que el cliente recoge después o que van por domicilio.',
        builder: (_) => DeliveriesSheet(businessId: businessId),
      );

  /// Lo que falta llevar: sin lo que ya se devolvió (0.18.23)
  static List<Sale> toCarry(List<Sale> lines) => [for (final l in lines) if (!l.fullyReturned) l];

  /// Los datos para el domiciliario: quién, a dónde, qué lleva y cuánto cobrar
  static String courierText(List<Sale> lines, {required double toCollect}) {
    final s = lines.first;
    final fee = lines.fold<double>(0, (t, l) => t + l.deliveryFee);
    const money = CurrencyFormatter.format;
    return [
      '*${s.isShipping ? 'Domicilio' : 'Pedido para recoger'}*',
      if (s.customerName?.isNotEmpty == true) 'Cliente: ${s.customerName}',
      if (s.deliveryPhone != null) 'Celular: ${s.deliveryPhone}',
      if (s.shippingAddress.isNotEmpty) 'Dirección: ${s.shippingAddress}',
      'Lleva: ${toCarry(lines).map((l) => '${l.quantityLeft} × ${l.productName}').join(', ')}',
      if (toCollect <= 0)
        s.paymentMethod == PaymentMethod.credit ? 'Va fiado, no hay que cobrar' : 'Ya está pagado, no hay que cobrar'
      else
        'Cobrar: ${money(toCollect)}${fee > 0 ? ' (${money(fee)} son del domicilio)' : ''}',
    ].join('\n');
  }

  @override
  State<DeliveriesSheet> createState() => _DeliveriesSheetState();
}

class _DeliveriesSheetState extends State<DeliveriesSheet> {
  List<({List<Sale> lines, double toCollect})>? _groups;
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = SalesRepository.instance;
    if (_failed) setState(() => _failed = false);
    try {
      final groups = [
        for (final g in await repo.pendingDeliveries(widget.businessId)) (lines: g, toCollect: await repo.amountToCollect(g)),
      ];
      if (mounted) setState(() => _groups = groups);
    } catch (e) {
      debugPrint('Por entregar: $e');
      if (mounted) setState(() => _failed = true);
    }
  }

  /// «Entregado». Si faltaba cobrar, primero la caja y cómo pagó: la plata entra ahora
  Future<void> _deliver(({List<Sale> lines, double toCollect}) g) async {
    if (_busy) return;
    final pending = g.lines.any((s) => s.paymentMethod == PaymentMethod.onDelivery);
    if (pending && !Permissions.mine(Perm.sell)) {
      AppToast.showWarning(context, 'Tu rol no puede cobrar. Pídele a alguien que venda que lo marque entregado.');
      return;
    }
    setState(() => _busy = true);
    try {
      String? method;
      if (pending) {
        final biz = ActiveBusinessScope.read(context);
        final user = AuthRepository.instance.currentUser;
        if (biz != null && !await CashGate.ensureOpen(context, business: biz, userName: user?.displayName ?? '')) return;
        if (!mounted) return;
        method = await _askPayment(g);
        if (method == null) return;
      }
      await SalesRepository.instance.markDelivered(g.lines, paymentMethod: method);
      if (!mounted) return;
      AppToast.showSuccess(context, method == null ? 'Marcado como entregado.' : 'Entregado y cobrado ${PaymentMethod.phrase(method)}.');
      await _load();
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e'.replaceFirst('Bad state: ', '').replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// «¿Cómo pagó Ana?»
  Future<String?> _askPayment(({List<Sale> lines, double toCollect}) g) {
    final fee = g.lines.fold<double>(0, (t, l) => t + l.deliveryFee);
    final first = (g.lines.first.customerName ?? '').trim().split(' ').first;
    var method = PaymentMethod.cash;
    return AppSheet.show<String>(
      context: context,
      title: first.isEmpty ? '¿Cómo pagó?' : '¿Cómo pagó $first?',
      subtitle: 'La plata entra hoy a tu caja.',
      maxWidth: 460,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            AmountsBox(rows: [
              ('Productos (entra a tu caja)', g.toCollect - fee),
              if (fee > 0) ('Domicilio (del domiciliario)', fee),
            ], total: ('Total', g.toCollect)),
            const SizedBox(height: AppSpace.md),
            PaymentBoxes(value: method, onChanged: (v) => set(() => method = v)),
            const SizedBox(height: AppSpace.lg),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: () => Navigator.pop(ctx, method),
              child: const Text('Entregado y cobrado'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _send(String text) async {
    if (!await shareByWhatsApp(text) && mounted) AppToast.showWarning(context, 'No se pudo abrir WhatsApp. Usa «Copiar».');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final groups = _groups;
    if (_failed) {
      return Padding(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('No se pudo cargar lo que falta por entregar.',
                textAlign: TextAlign.center, style: AppText.body(context, color: c.inkMuted)),
            const SizedBox(height: AppSpace.md),
            OutlinedButton(onPressed: _load, child: const Text('Reintentar')),
          ],
        ),
      );
    }
    if (groups == null) return const Padding(padding: EdgeInsets.all(AppSpace.xl), child: Center(child: CircularProgressIndicator()));
    if (groups.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.xl),
        child: Text('No hay nada por entregar.', textAlign: TextAlign.center, style: AppText.body(context, color: c.inkMuted)),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final g in groups) Padding(padding: const EdgeInsets.only(bottom: AppSpace.md), child: _card(c, g)),
      ],
    );
  }

  Widget _card(StockealoColors c, ({List<Sale> lines, double toCollect}) g) {
    final s = g.lines.first;
    final address = s.shippingAddress;
    final text = DeliveriesSheet.courierText(g.lines, toCollect: g.toCollect);
    final sold = g.lines.fold<double>(0, (t, l) => t + (l.returned == 0 ? l.totalAmount : l.unitPrice * l.quantityLeft));
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(s.customerName?.isNotEmpty == true ? s.customerName! : 'Sin nombre',
                    style: AppText.bodyLarge(context, weight: FontWeight.w700)),
              ),
              const SizedBox(width: AppSpace.sm),
              Text(CurrencyFormatter.format(g.toCollect > 0 ? g.toCollect : sold), style: AppText.amount(context, size: AppText.sizeBodyLarge)),
            ],
          ),
          const SizedBox(height: AppSpace.xs),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.xs,
            children: [
              if (g.toCollect > 0)
                const StatusPill('Por cobrar', tone: AppTone.warning, compact: true)
              else if (s.paymentMethod == PaymentMethod.credit)
                const StatusPill('Fiado', tone: AppTone.warning, compact: true)
              else
                const StatusPill('Pagado', tone: AppTone.success, compact: true),
              StatusPill(s.isShipping ? 'Domicilio' : 'Lo recoge', compact: true),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          for (final l in DeliveriesSheet.toCarry(g.lines)) Text('${l.quantityLeft} × ${l.productName}', style: AppText.body(context)),
          const SizedBox(height: AppSpace.xs),
          Text(
            [
              if (address.isNotEmpty) address,
              if (s.deliveryPhone != null) s.deliveryPhone!,
              [if ((s.invoiceNumber ?? '').isNotEmpty) s.invoiceNumber!, whenText(s.date, now: appNow())].join(' · '),
            ].join('\n'),
            style: AppText.small(context, color: c.inkMuted),
          ),
          const SizedBox(height: AppSpace.md),
          if (s.isShipping) ...[
            OutlinedButton(onPressed: () => _send(text), child: const Text('Enviar al domiciliario')),
            const SizedBox(height: AppSpace.sm),
          ],
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => AppClipboard.copy(context, text, message: 'Datos del pedido copiados.'),
                  child: const Text('Copiar'),
                ),
              ),
              if (address.isNotEmpty) ...[
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => launchUrl(PublicStore.mapsUrl(address), mode: LaunchMode.externalApplication),
                    child: const Text('Ver en el mapa'),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            onPressed: _busy ? null : () => _deliver(g),
            child: const Text('Entregado'),
          ),
        ],
      ),
    );
  }
}
