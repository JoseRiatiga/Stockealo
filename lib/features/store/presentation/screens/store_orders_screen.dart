import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/design/danger_button.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/services/data_events.dart';
import '../../../../core/services/notification_service.dart';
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
import '../../../team/data/activity_repository.dart';
import '../../../team/data/person_names.dart';
import '../../data/store_orders_repository.dart';
import '../widgets/twice_sold.dart';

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

  /// Los nombres de quienes tienen apartado un pedido, por su correo
  Map<String, String> _names = const {};

  /// Pedidos que quedaron con dos ventas: solo los ve quien puede soltar (0.18.27)
  List<TwiceSoldOrder> _twice = const [];

  bool get _manages => Permissions.isManager(widget.role);

  /// Lo que pone al día la lista abierta: los pedidos y las ventas, de aquí o de otro equipo
  late final _sources = Listenable.merge([
    StoreOrdersRepository.instance.unseen,
    StoreOrdersRepository.instance.changes,
    DataEvents.instance.salesVersion,
    NotificationService.instance.remoteSalesVersion,
  ]);

  @override
  void initState() {
    super.initState();
    _sources.addListener(_load);
    _refresh();
  }

  @override
  void dispose() {
    _sources.removeListener(_load);
    super.dispose();
  }

  Future<void> _refresh() async {
    await StoreOrdersRepository.instance.pull(widget.business.id);
    await _load();
  }

  Future<void> _load() async {
    try {
      final all = await SalesRepository.instance.getQuotations(businessId: widget.business.id);
      final orders = all.where((q) => q.fromStore).toList();
      final names = <String, String>{};
      var twice = _twice;
      // Si esto falla, los pedidos se ven igual
      try {
        for (final q in orders.where((q) => q.isHeld)) {
          final name = await PersonNames.ofTeam(q.businessId, q.heldBy);
          if (name != null) names[q.heldBy!] = name;
        }
        if (_manages) twice = await SalesRepository.instance.ordersSoldTwice(widget.business.id);
      } catch (e) {
        debugPrint('Pedidos: $e');
      }
      if (mounted) {
        setState(() {
          _orders = orders;
          _names = names;
          _twice = twice;
        });
      }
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

  /// «Lo apartó Juan a las 2:40 p. m.»
  String _heldTitle(Quotation q) {
    final at = q.heldAt;
    final now = appNow();
    final when = at == null
        ? ''
        : DateUtils.isSameDay(at, now)
            ? ' a ${atClockText(at)}'
            : ' ${whenText(at, now: now)}';
    return 'Lo apartó ${_names[q.heldBy] ?? 'otro equipo'}$when';
  }

  bool _canRelease(Quotation q) =>
      _manages && q.heldAt != null && !appNow().isBefore(q.heldAt!.add(StoreOrdersRepository.releaseAfter));

  String _heldDetail(Quotation q) {
    final at = q.heldAt;
    if (!_manages || at == null) return 'Si no lo vende, vuelve solo a quedar por vender.';
    if (_canRelease(q)) return 'Lleva ${spanText(appNow().difference(at))} apartado.';
    return 'Lo puedes soltar desde ${atClockText(at.add(StoreOrdersRepository.releaseAfter))}';
  }

  /// «Soltar pedido» (0.18.27): lo apartó otro equipo y no lo vendió
  Future<void> _releaseHeld(Quotation q) async {
    final name = _names[q.heldBy];
    final ok = await AppDialog.show<bool>(
      context: context,
      icon: Icons.lock_open_outlined,
      tone: AppTone.warning,
      title: '¿Soltar el pedido ${q.quotationNumber}?',
      content: Builder(
        builder: (ctx) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${[if (q.customerName?.isNotEmpty == true) q.customerName!, CurrencyFormatter.format(q.totalAmount)].join(' · ')}. ${_heldTitle(q)}',
              style: AppText.body(ctx, color: ctx.colors.inkMuted),
            ),
            const SizedBox(height: AppSpace.md),
            Container(
              padding: const EdgeInsets.all(AppSpace.md),
              decoration: BoxDecoration(color: ctx.colors.warningSoft, borderRadius: BorderRadius.circular(AppRadius.control)),
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: name == null ? 'Pregúntale a tu equipo antes de soltarlo. ' : 'Pregúntale a $name antes de soltarlo. ',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const TextSpan(
                    text: 'Si ya lo vendió sin internet, esa venta va a subir cuando vuelva a conectarse y el pedido '
                        'quedaría vendido dos veces.',
                  ),
                ]),
                style: AppText.body(ctx),
              ),
            ),
          ],
        ),
      ),
      actions: [
        Builder(builder: (ctx) => OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar'))),
        Builder(
          builder: (ctx) =>
              DangerButton(label: 'Soltar pedido', icon: Icons.lock_open_outlined, onPressed: () => Navigator.pop(ctx, true)),
        ),
      ],
    );
    if (ok != true || !mounted || _busy) return;
    setState(() => _busy = true);
    final repo = StoreOrdersRepository.instance;
    final result = await repo.releaseHeld(q);
    if (result == HeldRelease.done) {
      ActivityRepository.instance.log(
        businessId: q.businessId,
        action: ActivityAction.orderRelease,
        summary: 'Soltó el pedido ${q.quotationNumber}${name == null ? '' : ', que tenía apartado $name'}',
        data: {'quotation_id': q.id},
      );
    }
    if (mounted) {
      setState(() => _busy = false);
      switch (result) {
        case HeldRelease.done:
          AppToast.showSuccess(context, 'Soltaste el pedido ${q.quotationNumber}. Ya se puede vender.');
        case HeldRelease.sold:
          AppToast.showInfo(context, 'Este pedido ya se vendió. No hacía falta soltarlo.');
        case HeldRelease.changed:
          AppToast.showInfo(context, 'Este pedido cambió mientras tanto. La lista ya está al día.');
        case HeldRelease.tooSoon:
          AppToast.showWarning(context, 'Todavía no ha pasado una hora desde que lo apartaron.');
        case HeldRelease.failed:
          AppToast.showWarning(context, 'No se pudo soltar. Revisa tu internet e intenta de nuevo.');
      }
    }
    if (mounted) await _refresh();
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
              for (final o in _twice)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpace.md),
                  child: TwiceSoldCard(
                    code: o.code,
                    onOpen: () => TwiceSoldSheet.show(context, businessId: widget.business.id, code: o.code),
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
    final twice = sold && _twice.any((o) => o.code == q.quotationNumber);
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
              // Lo ya vendido no se elimina, ni lo que otro equipo está vendiendo
              if (!sold && !q.isHeld)
                PopupMenuButton<String>(
                  tooltip: 'Más opciones',
                  icon: Icon(Icons.more_vert, size: 20, color: c.inkMuted),
                  onSelected: (_) => _delete(q),
                  itemBuilder: (_) => const [PopupMenuItem(value: 'delete', child: Text('Eliminar pedido'))],
                ),
            ],
          ),
          // Sin el menú de tres puntos la fila de arriba es más baja
          if (sold || q.isHeld) const SizedBox(height: AppSpace.xs),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (twice)
                const StatusPill('Vendido dos veces', tone: AppTone.warning, icon: Icons.warning_amber_outlined, compact: true)
              else if (sold)
                const StatusPill('Vendido', tone: AppTone.success, compact: true)
              else if (q.isHeld)
                const StatusPill('Apartado en otro equipo', tone: AppTone.warning, icon: Icons.lock_outline, compact: true)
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
          if (q.isHeld) ...[
            const SizedBox(height: AppSpace.md),
            Container(
              padding: const EdgeInsets.all(AppSpace.md),
              decoration: BoxDecoration(color: c.surfaceMuted, borderRadius: BorderRadius.circular(AppRadius.control)),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lock_outline, size: 18, color: c.inkMuted),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_heldTitle(q), style: AppText.small(context, color: c.ink).copyWith(fontWeight: FontWeight.w700)),
                        Text(_heldDetail(q), style: AppText.small(context, color: c.inkMuted)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: AppSpace.md),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            children: [
              TextButton(onPressed: () => _open(q), child: const Text('Ver pedido')),
              OutlinedButton(onPressed: () => _whatsApp(q), child: const Text('WhatsApp')),
              if (q.isHeld && _canRelease(q))
                DangerButton(
                  label: 'Soltar pedido',
                  icon: Icons.lock_open_outlined,
                  onPressed: _busy ? null : () => _releaseHeld(q),
                ),
              if (!sold && !q.isHeld && !q.isExpired && Permissions.can(widget.role, Perm.sell))
                FilledButton(onPressed: _busy ? null : () => _sell(q), child: const Text('Vender')),
            ],
          ),
        ],
      ),
    );
  }
}
