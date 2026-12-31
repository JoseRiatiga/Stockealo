import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../products/models/pack.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/stat_card.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../business/models/business.dart';
import '../../../customers/data/debt_reminder.dart';
import '../../../home/navigation/app_places.dart';
import '../../../products/presentation/widgets/restock_order_modal.dart';
import '../../../suppliers/data/supplier_repository.dart';
import '../../../store/presentation/widgets/twice_sold.dart';
import '../../../suppliers/models/supplier.dart';
import '../../data/home_data.dart';
import '../../../sales/presentation/widgets/deliveries.dart';
import '../../data/sold_out_prefs.dart';
import '../../../products/data/product_repository.dart';
import '../../../../core/widgets/app_toast.dart';

/// Cómo se ve cada aviso: ícono, tono, título, detalle y pastilla. Lo usan la fila
/// del Inicio y su panel, para que digan siempre lo mismo.
extension AttentionLook on AttentionItem {
  IconData get icon => switch (kind) {
        AttentionKind.outOfStock || AttentionKind.lowStock => Icons.inventory_2_outlined,
        AttentionKind.overdueDebt => Icons.person_outline,
        AttentionKind.cashLeftOpen => Icons.point_of_sale_outlined,
        AttentionKind.storeOrders => Icons.storefront_outlined,
        AttentionKind.toDeliver => Icons.local_shipping_outlined,
        AttentionKind.bookings => Icons.event_available_outlined,
        AttentionKind.unpaidServices || AttentionKind.chargedTwice => Icons.payments_outlined,
      };

  AppTone get tone => switch (kind) {
        AttentionKind.outOfStock || AttentionKind.cashLeftOpen || AttentionKind.chargedTwice => AppTone.danger,
        AttentionKind.overdueDebt || AttentionKind.lowStock || AttentionKind.toDeliver || AttentionKind.unpaidServices => AppTone.warning,
        AttentionKind.storeOrders || AttentionKind.bookings => AppTone.info,
      };

  String get title => switch (kind) {
        AttentionKind.outOfStock => 'Se acabó $name',
        AttentionKind.lowStock => 'Quedan $stock de $name',
        AttentionKind.overdueDebt => '$name debe ${CurrencyFormatter.format(amount)}',
        // «Caja · Norte» con sedes (0.18.14): dice de qué sede es
        AttentionKind.cashLeftOpen => name.startsWith('Caja · ') ? 'La caja de ${name.substring(7)} quedó abierta' : 'La caja quedó abierta',
        AttentionKind.storeOrders =>
          count == 1 ? '1 pedido de la tienda por confirmar' : '$count pedidos de la tienda por confirmar',
        AttentionKind.toDeliver => count == 1 ? '1 pedido por entregar' : '$count pedidos por entregar',
        AttentionKind.bookings => count == 1 ? '1 reserva por confirmar' : '$count reservas por confirmar',
        AttentionKind.unpaidServices => count == 1 ? '$name quedó sin cobrar' : '$count trabajos quedaron sin cobrar',
        AttentionKind.chargedTwice => 'Se cobró dos veces $name',
      };

  String get detail => switch (kind) {
        AttentionKind.outOfStock => waitingDays != null
            ? 'Lo pediste hace $waitingDays días y no ha llegado'
            : '${soldThisWeek > 0 ? 'Esta semana vendiste $soldThisWeek' : 'Sin unidades'}'
                '${reminded ? ' · te avisamos si no llega' : ' · ¿Lo vas a volver a pedir?'}',
        AttentionKind.lowStock => 'Mínimo $minText${soldThisWeek > 0 ? ' · vendiste $soldThisWeek esta semana' : ''}',
        AttentionKind.overdueDebt => neverPaid ? 'Hace $days días · no ha abonado' : 'Último abono hace $days días',
        AttentionKind.cashLeftOpen => 'Desde el ${DateFormat("d MMM, h:mm a", 'es_CO').format(since!)}',
        AttentionKind.storeOrders => 'Llegaron de tu tienda en línea · vencen a los 7 días',
        AttentionKind.toDeliver => 'El cliente los recoge o van por domicilio',
        AttentionKind.bookings => 'Pedidas desde tu tienda en línea',
        AttentionKind.unpaidServices =>
          '${CurrencyFormatter.format(amount)} · ${count == 1 ? 'listo' : 'el más viejo, listo'} desde el ${DateFormat('d MMM', 'es_CO').format(since!)}',
        AttentionKind.chargedTwice => '${CurrencyFormatter.format(amount)} de más · ${DateFormat('d MMM, h:mm a', 'es_CO').format(since!)}',
      };

  String get pill => switch (kind) {
        AttentionKind.outOfStock => 'Agotado',
        AttentionKind.lowStock => 'Quedan $stock',
        AttentionKind.overdueDebt => 'Vencido',
        AttentionKind.cashLeftOpen => 'Sin cerrar',
        AttentionKind.storeOrders => 'Por confirmar',
        AttentionKind.toDeliver => 'Por entregar',
        AttentionKind.bookings => 'Por confirmar',
        AttentionKind.unpaidServices => 'Por cobrar',
        AttentionKind.chargedTwice => 'Dos cobros',
      };
}

/// Fila de «Necesita atención» del Inicio para un aviso
class AttentionItemRow extends StatelessWidget {
  final AttentionItem item;
  final VoidCallback onTap;

  const AttentionItemRow({super.key, required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) =>
      AttentionRow(icon: item.icon, tone: item.tone, title: item.title, detail: item.detail, pill: item.pill, onTap: onTap);
}

/// Panel «Resolver»: qué pasó, por qué, la solución sugerida y el botón que la hace.
/// En el computador entra por la derecha; en el celular sube desde abajo.
class AttentionPanel {
  AttentionPanel._();

  static Future<void> show(
    BuildContext context, {
    required AttentionItem item,
    required Business business,
    required String userName,
    required ValueChanged<int> onNavigate,
  }) {
    final t = ToneColors.of(context, item.tone);
    return AppSidePanel.show<void>(
      context: context,
      title: item.title,
      subtitle: item.detail,
      leading: Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(color: t.soft, borderRadius: BorderRadius.circular(AppRadius.control)),
        child: Icon(item.icon, size: 20, color: t.strong),
      ),
      builder: (ctx) => _PanelBody(item: item, business: business, userName: userName, onNavigate: onNavigate, host: context),
    );
  }
}

class _PanelBody extends StatelessWidget {
  final AttentionItem item;
  final Business business;
  final String userName;
  final ValueChanged<int> onNavigate;

  /// La pantalla que abrió el panel: lo que se abre después de cerrarlo va sobre ella
  final BuildContext host;

  const _PanelBody({required this.item, required this.business, required this.userName, required this.onNavigate, required this.host});

  void _go(BuildContext context, int place) {
    Navigator.of(context).maybePop();
    onNavigate(place);
  }

  @override
  Widget build(BuildContext context) {
    final children = switch (item.kind) {
      AttentionKind.outOfStock || AttentionKind.lowStock => _stock(context),
      AttentionKind.overdueDebt => _debt(context),
      AttentionKind.cashLeftOpen => _cash(context),
      AttentionKind.storeOrders => _orders(context),
      AttentionKind.toDeliver => _deliveries(context),
      AttentionKind.unpaidServices => [
          const _Reason(
            icon: '?',
            tone: AppTone.info,
            title: 'Qué es',
            text: 'Trabajos que se terminaron otro día y nadie ha cobrado. Mientras no se cobren, no salen en Ventas ni '
                'dejan comisión.',
          ),
          _Solution(
            title: 'Cobrarlos o cancelarlos',
            detail: 'Están en Servicios › Hoy, en «Por cobrar». Si el cliente ya pagó, cóbralo ahí; si no se va a cobrar, cancélalo con el motivo.',
            primary: 'Ir a Servicios',
            onPrimary: () => _go(context, AppPlace.servicios),
          ),
        ],
      AttentionKind.chargedTwice => [
          const _Reason(
            icon: '?',
            tone: AppTone.info,
            title: 'Qué pasó',
            text: 'Dos equipos cobraron el mismo trabajo sin internet. Ventas, la caja y las comisiones lo están contando dos veces.',
          ),
          _Solution(
            title: 'Anular el cobro que sobra',
            detail: 'Mira los dos y anula uno. Si el cliente pagó dos veces, devuélvele esa plata.',
            primary: 'Ver los dos cobros',
            onPrimary: () {
              Navigator.of(context).maybePop();
              TwiceSoldSheet.showCharges(host, businessId: business.id, code: item.name, workOrderId: item.refId);
            },
          ),
        ],
      AttentionKind.bookings => [
          const _Reason(
            icon: '?',
            tone: AppTone.info,
            title: 'Qué es',
            text: 'Clientes que pidieron una cita desde tu tienda en línea. Confírmala para que el cliente sepa que lo esperas.',
          ),
          _Solution(
            title: 'Confirmar las citas',
            detail: 'Ábrelas en Servicios › Agenda y toca «Confirmar».',
            primary: 'Ir a Servicios',
            onPrimary: () => _go(context, AppPlace.servicios),
          ),
        ],
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: children);
  }

  List<Widget> _stock(BuildContext context) {
    final out = item.kind == AttentionKind.outOfStock;
    final entry = item.lastEntry == null ? null : DateFormat("d 'de' MMMM", 'es_CO').format(item.lastEntry!);
    final why = [
      if (item.soldThisWeek > 0) 'Esta semana vendiste ${item.soldThisWeek}.' else 'Esta semana no se ha vendido.',
      if (entry != null) 'La última entrada fue el $entry.' else 'No tiene entradas de mercancía registradas.',
      'El mínimo es ${item.minText}.',
    ].join(' ');
    // Si se vende más de lo que alcanza el mínimo, sugerir subirlo
    final suggestedMin = item.soldThisWeek > item.minStock ? item.soldThisWeek : null;
    return [
      _pills([
        StatusPill(out ? 'Alta' : 'Media', tone: out ? AppTone.danger : AppTone.warning),
        if (item.soldThisWeek > 0) StatusPill('Lo vendes ${item.soldThisWeek} veces por semana', tone: AppTone.warning),
      ]),
      // Al agotarse, la pregunta (0.18.12). «No lo voy a reponer» apaga sus avisos
      if (out && !item.reminded) _RestockQuestion(item: item, business: business),
      _Reason(icon: '?', tone: AppTone.info, title: 'Por qué pasó', text: why),
      if (out && item.soldThisWeek > 0)
        _Reason(
          icon: '!',
          tone: AppTone.warning,
          title: 'Si nadie hace nada',
          text: 'Mientras no llegue, cada cliente que lo pida se va sin él. Esta semana lo pidieron ${item.soldThisWeek} veces.',
        ),
      FutureBuilder<Supplier?>(
        future: item.supplierId == null ? Future.value() : SupplierRepository.instance.getSupplier(item.supplierId!),
        builder: (context, snap) {
          final s = snap.data;
          final visit = (s?.visitDay ?? '').isEmpty ? null : 'pasa los ${s!.visitDay!.toLowerCase()}';
          return _Solution(
            title: s == null ? 'Pedirlo a tu proveedor' : 'Pedir a ${s.name}',
            detail: s == null
                ? 'Arma el pedido con lo que falta y envíalo por WhatsApp.'
                : 'Arma el pedido con lo que falta y envíalo por WhatsApp${visit == null ? '' : ' · $visit'}.',
            footer: suggestedMin == null
                ? null
                : 'Para que no se repita: sube el mínimo a ${item.alertPackUnits == null ? suggestedMin : Pack.packsText((suggestedMin / item.alertPackUnits!).ceil())}, porque se vende más que antes. Se cambia en el producto.',
            primary: 'Pedir al proveedor',
            onPrimary: () {
              Navigator.of(context).maybePop();
              if (host.mounted) RestockOrderModal.show(host, business: business, userName: userName, supplier: s);
            },
            secondary: 'Ver en Stock',
            onSecondary: () => _go(context, AppPlace.stock),
          );
        },
      ),
      // Los interruptores del diseño (0.16.0, fase 7)
      if (out) _SoldOutSwitches(businessId: business.id, productId: item.refId),
    ];
  }

  List<Widget> _debt(BuildContext context) {
    final message = DebtReminder.message(customerName: item.name, debtAmount: item.amount, businessName: business.name);
    final hasPhone = DebtReminder.normalizePhone(item.phone) != null;
    return [
      _pills([
        const StatusPill('Vencido', tone: AppTone.warning),
        StatusPill('Debe ${CurrencyFormatter.format(item.amount)}', tone: AppTone.neutral),
      ]),
      _Reason(
        icon: '?',
        tone: AppTone.info,
        title: 'Por qué pasó',
        text: item.neverPaid
            ? 'Fió hace ${item.days} días y todavía no ha abonado.'
            : 'Su último abono fue hace ${item.days} días. Pasados ${HomeRepository.overdueDays} días se considera vencido.',
      ),
      _Solution(
        title: 'Recordarle por WhatsApp',
        detail: hasPhone ? 'Le llega este mensaje a su celular:' : 'No tiene celular guardado: elige a quién enviarlo en WhatsApp.',
        quote: message,
        primary: 'Enviar cobro por WhatsApp',
        onPrimary: () {
          Navigator.of(context).maybePop();
          DebtReminder.send(customerName: item.name, debtAmount: item.amount, businessName: business.name, phone: item.phone);
        },
        secondary: 'Ver cliente',
        onSecondary: () => _go(context, AppPlace.personas),
      ),
    ];
  }

  List<Widget> _cash(BuildContext context) => [
        _Reason(
          icon: '?',
          tone: AppTone.info,
          title: 'Por qué pasó',
          text: 'El turno se abrió ${item.detail.toLowerCase()} y no se cerró. Mientras siga abierto, lo que se venda hoy se suma a ese turno y el cuadre no sale.',
        ),
        _Solution(
          title: 'Cerrar ese turno',
          detail: 'Cuenta el efectivo, ciérralo y abre la caja de hoy.',
          primary: 'Ir a la caja',
          onPrimary: () => _go(context, AppPlace.caja),
        ),
      ];

  List<Widget> _orders(BuildContext context) => [
        const _Reason(
          icon: '?',
          tone: AppTone.info,
          title: 'Qué es',
          text: 'Clientes que hicieron un pedido en tu tienda en línea. Cada uno tiene su código (T-0001) y te llega '
              'también por WhatsApp. Si nadie lo confirma, vence a los 7 días.',
        ),
        _Solution(
          title: 'Confirmar y cobrar',
          detail: 'Ábrelos en «Pedidos de la tienda» y pásalos a venta con un toque.',
          primary: 'Ver pedidos',
          onPrimary: () => _go(context, AppPlace.pedidos),
        ),
      ];

  List<Widget> _deliveries(BuildContext context) => [
        const _Reason(
          icon: '?',
          tone: AppTone.info,
          title: 'Qué es',
          text: 'Pedidos vendidos que el cliente recoge después o van por domicilio. El stock ya se descontó.',
        ),
        _Solution(
          title: 'Marcar lo entregado',
          detail: 'Cuando el cliente lo recoja o le llegue el envío, márcalo como entregado.',
          primary: 'Ver por entregar',
          onPrimary: () {
            Navigator.of(context).maybePop();
            DeliveriesSheet.show(host, businessId: business.id);
          },
        ),
      ];

  Widget _pills(List<Widget> pills) => Padding(
        padding: const EdgeInsets.only(bottom: AppSpace.lg),
        child: Wrap(spacing: AppSpace.sm, runSpacing: AppSpace.sm, children: pills),
      );
}

/// «¿Lo vas a volver a pedir?» (0.18.12): «Sí, avísame» deja el aviso y recuerda si
/// no llega; «No lo voy a reponer» apaga «Avisar cuando quede poco» del producto.
class _RestockQuestion extends StatelessWidget {
  final AttentionItem item;
  final Business business;
  const _RestockQuestion({required this.item, required this.business});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      key: const ValueKey('restock-question'),
      margin: const EdgeInsets.only(bottom: AppSpace.lg),
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: c.paper,
        borderRadius: BorderRadius.circular(AppRadius.control),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('¿Lo vas a volver a pedir?', style: AppText.body(context, weight: FontWeight.w700)),
          const SizedBox(height: AppSpace.sm),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            children: [
              FilledButton(
                onPressed: () async {
                  await SoldOutPrefs.setReminder(business.id, item.refId, true);
                  if (!context.mounted) return;
                  AppToast.showInfo(context,
                      'Listo. Si en ${SoldOutPrefs.remindAfterDays} días sigue agotado, te lo recordamos en Inicio.');
                  Navigator.of(context).maybePop();
                },
                child: const Text('Sí, avísame'),
              ),
              OutlinedButton(
                onPressed: () async {
                  await ProductRepository.instance.setProductStockAlert(item.refId, business.id, false);
                  if (!context.mounted) return;
                  AppToast.showInfo(
                      context, 'Listo, no te avisaremos más de ${item.name}. Puedes encenderlo en el producto.');
                  Navigator.of(context).maybePop();
                },
                child: const Text('No lo voy a reponer'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// «Recordarme si no llega» y «Ocultarlo en Vender»
class _SoldOutSwitches extends StatefulWidget {
  final String businessId;
  final String productId;
  const _SoldOutSwitches({required this.businessId, required this.productId});

  @override
  State<_SoldOutSwitches> createState() => _SoldOutSwitchesState();
}

class _SoldOutSwitchesState extends State<_SoldOutSwitches> {
  bool _remind = false;
  bool _hide = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final remind = (await SoldOutPrefs.reminders(widget.businessId)).containsKey(widget.productId);
    final hide = (await SoldOutPrefs.hidden(widget.businessId)).contains(widget.productId);
    if (mounted) setState(() => (_remind = remind, _hide = hide));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Recordarme si no llega', style: AppText.body(context)),
          subtitle: Text('Si en ${SoldOutPrefs.remindAfterDays} días sigue agotado, te avisa en Inicio', style: AppText.small(context)),
          value: _remind,
          onChanged: (v) async {
            await SoldOutPrefs.setReminder(widget.businessId, widget.productId, v);
            if (mounted) setState(() => _remind = v);
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Ocultarlo en Vender', style: AppText.body(context)),
          subtitle: Text('No sale en Vender hasta que vuelva el stock', style: AppText.small(context)),
          value: _hide,
          onChanged: (v) async {
            await SoldOutPrefs.setHidden(widget.businessId, widget.productId, v);
            if (mounted) setState(() => _hide = v);
          },
        ),
      ],
    );
  }
}

/// «Por qué pasó» / «Si nadie hace nada»
class _Reason extends StatelessWidget {
  final String icon;
  final AppTone tone;
  final String title;
  final String text;

  const _Reason({required this.icon, required this.tone, required this.title, required this.text});

  @override
  Widget build(BuildContext context) {
    final t = ToneColors.of(context, tone);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: Container(
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: t.soft, shape: BoxShape.circle),
              child: Text(icon, style: AppText.small(context, weight: FontWeight.w700, color: t.text)),
            ),
          ),
          const SizedBox(width: AppSpace.md - 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: AppText.body(context, weight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(text, style: AppText.body(context, color: context.colors.inkMuted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Recuadro «Solución sugerida» con el borde del color del negocio y sus botones
class _Solution extends StatelessWidget {
  final String title;
  final String detail;
  final String? quote;
  final String? footer;
  final String primary;
  final VoidCallback onPrimary;
  final String? secondary;
  final VoidCallback? onSecondary;

  const _Solution({
    required this.title,
    required this.detail,
    this.quote,
    this.footer,
    required this.primary,
    required this.onPrimary,
    this.secondary,
    this.onSecondary,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(AppSpace.md + 2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.control + 2),
            border: Border.all(color: c.accent, width: 2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionLabel('SOLUCIÓN SUGERIDA', padding: EdgeInsets.zero),
              const SizedBox(height: AppSpace.sm),
              Text(title, style: AppText.title(context)),
              const SizedBox(height: 2),
              Text(detail, style: AppText.small(context)),
              if (quote != null) ...[
                const SizedBox(height: AppSpace.md - 2),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(AppSpace.md),
                  decoration: BoxDecoration(color: c.paper, borderRadius: BorderRadius.circular(AppRadius.control)),
                  child: Text(quote!, style: AppText.body(context)),
                ),
              ],
            ],
          ),
        ),
        if (footer != null) ...[
          const SizedBox(height: AppSpace.md),
          Text(footer!, style: AppText.small(context)),
        ],
        const SizedBox(height: AppSpace.lg),
        Wrap(
          spacing: AppSpace.md - 2,
          runSpacing: AppSpace.sm,
          alignment: WrapAlignment.end,
          children: [
            if (secondary != null) OutlinedButton(onPressed: onSecondary, child: Text(secondary!)),
            FilledButton(onPressed: onPrimary, child: Text(primary)),
          ],
        ),
      ],
    );
  }
}
