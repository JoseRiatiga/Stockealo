import '../../../../core/utils/join_names.dart';
import 'package:flutter/material.dart';
import '../../../../core/utils/business_clock.dart';
import '../../../../core/utils/clock_text.dart';
import 'package:intl/intl.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/danger_button.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../products/models/pack.dart';
import '../../../products/presentation/widgets/product_image_view.dart';
import '../../models/payment_method.dart';
import '../../models/transfer_info.dart';
import '../../models/sale.dart';
import 'digital_ticket_modal.dart';
import 'return_pieces.dart';
import '../../../business/data/branch_repository.dart';

/// Con «Todas las sedes», de qué sede es la venta (0.18.14); si no, nada
String? _branchOf(String? branchId) {
  final b = BranchRepository.instance;
  return b.viewAll.value && b.hasBranches ? b.nameOf(branchId) : null;
}

/// De qué venta viene una devolución (0.18.26): «de la venta de las 2:10 p. m.» si fue el
/// mismo día; si no, con el día.
@visibleForTesting
String returnOriginText(Sale back, Sale origin, {DateTime? now}) {
  final at = origin.date;
  final hour = clockText(at);
  final article = at.hour % 12 == 1 ? 'la' : 'las';
  final sameDay = at.year == back.date.year && at.month == back.date.month && at.day == back.date.day;
  if (sameDay) return 'de la venta de $article $hour';
  final day = dayTitle(at, now: now ?? appNow());
  return day == 'Hoy' || day == 'Ayer' ? 'de la venta de ${day.toLowerCase()}, $hour' : 'de la venta del $day, $hour';
}

/// La fila de una venta en la lista (0.18.26): la hora primero, porque el día va en el
/// título del grupo. En el computador, en columnas; en el celular, en dos renglones.
class _SaleRow extends StatelessWidget {
  final String title;
  final DateTime date;

  /// Forma de pago, cliente, sede y de qué venta viene
  final List<String> details;
  final double amount;
  final String? photo;
  final bool credit;
  final bool voided;
  final bool isReturn;

  /// Una de las dos filas de un cambio de talla (0.18.29)
  final bool isExchange;
  final bool pendingDelivery;
  final bool pendingUpload;
  final VoidCallback onTap;

  const _SaleRow({
    required this.title,
    required this.date,
    required this.details,
    required this.amount,
    required this.photo,
    required this.credit,
    required this.voided,
    this.isReturn = false,
    this.isExchange = false,
    required this.pendingDelivery,
    required this.pendingUpload,
    required this.onTap,
  });

  /// Desde este ancho caben las columnas (con letra más grande, hace falta más)
  static const _wideFrom = 760.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final total = CurrencyFormatter.format(amount);
    final meta = details.join(' · ');
    List<Widget> pills({required bool wide}) => [
          if (voided) const StatusPill('Anulada', tone: AppTone.danger, compact: true),
          if (isExchange && !voided) const StatusPill('Cambio', tone: AppTone.info, compact: true),
          if (isReturn && !isExchange && !voided) const StatusPill('Devolución', tone: AppTone.info, compact: true),
          // En el celular el fiado ya se nota por el color del renglón
          if (wide && credit && !isReturn && !voided) const StatusPill('Fiado', tone: AppTone.warning, compact: true),
          if (pendingDelivery) const StatusPill('Por entregar', tone: AppTone.warning, compact: true),
          if (pendingUpload) const StatusPill('Pendiente de subir', tone: AppTone.warning, compact: true),
        ];
    Widget image(double size) =>
        ProductImageView(imagePath: photo, width: size, height: size, borderRadius: BorderRadius.circular(AppRadius.tile));
    Widget name(int lines) => Text(title, maxLines: lines, overflow: TextOverflow.ellipsis, style: AppText.bodyLarge(context, weight: FontWeight.w600));
    final money = Text(total, style: AppText.amount(context).copyWith(decoration: voided ? TextDecoration.lineThrough : null));

    Widget wide() => Row(
          children: [
            SizedBox(
              width: 84 * scale,
              child: Text(clockText(date), style: AppText.body(context, weight: FontWeight.w600, color: c.inkMuted)),
            ),
            const SizedBox(width: AppSpace.sm),
            image(40),
            const SizedBox(width: AppSpace.lg),
            Expanded(flex: 6, child: name(2)),
            const SizedBox(width: AppSpace.lg),
            Expanded(flex: 5, child: Text(meta, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppText.body(context, color: c.inkMuted))),
            const SizedBox(width: AppSpace.md),
            SizedBox(width: 132 * scale, child: Wrap(spacing: AppSpace.xs, runSpacing: 2, children: pills(wide: true))),
            const SizedBox(width: AppSpace.sm),
            // Una cifra muy larga se achica en vez de correr las columnas
            SizedBox(
              width: 112 * scale,
              child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight, child: money),
            ),
            const SizedBox(width: AppSpace.sm),
            Icon(Icons.chevron_right_outlined, size: 18, color: c.inkFaint),
          ],
        );

    Widget narrow() => Row(
          children: [
            image(44),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  name(1),
                  const SizedBox(height: 2),
                  Text(
                    '${clockText(date)} · $meta',
                    // La devolución dice de qué venta viene: no cabe en un renglón
                    maxLines: isReturn || isExchange ? 4 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.small(context, color: credit && !voided ? c.warning : c.inkMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                money,
                for (final p in pills(wide: false)) ...[const SizedBox(height: 2), p],
              ],
            ),
          ],
        );

    return Semantics(
      button: true,
      label: '$title, $total, ${whenText(date, now: appNow())} · $meta${voided ? ', anulada' : ''}',
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: Opacity(
          opacity: voided ? 0.6 : 1,
          child: LayoutBuilder(
            builder: (context, box) => box.maxWidth >= _wideFrom * scale
                ? Padding(padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: 10), child: wide())
                : Padding(padding: const EdgeInsets.all(AppSpace.md), child: narrow()),
          ),
        ),
      ),
    );
  }
}

/// Las ventas de un día: su título («Hoy», «Ayer», «22 dic») y una sola tarjeta con las
/// filas, de la más nueva a la más vieja (0.18.26). Sin total: un día puede quedar partido
/// entre dos páginas y no cuadraría con Reportes.
class SaleDaySection extends StatelessWidget {
  final DateTime day;
  final List<Widget> rows;

  const SaleDaySection({super.key, required this.day, required this.rows});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(AppSpace.xs, AppSpace.md, AppSpace.xs, AppSpace.sm),
          child: Semantics(
            header: true,
            child: Text(dayTitle(day, now: appNow()), style: AppText.body(context, weight: FontWeight.w700)),
          ),
        ),
        Material(
          color: c.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.card), side: BorderSide(color: c.line)),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) Divider(height: 1, color: c.line),
                rows[i],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Venta en una fila (hora, foto, producto, forma de pago, total). Al
/// tocarla se abre el detalle con cantidades, ganancia, comprobante y anular.
/// Una venta anulada se ve tachada, con la pastilla «Anulada» y su motivo.
class SaleCard extends StatelessWidget {
  final Sale sale;

  /// Mostrar ganancia y costo (solo dueño y admin)
  final bool showProfit;

  /// Anular la venta; null oculta el botón (cajeros, o ya anulada)
  final VoidCallback? onCancel;

  /// Devolver unidades de esta venta (0.15.0); null = el rol no puede devolver
  final VoidCallback? onReturn;

  /// Todavía no sube a la nube (se hizo sin conexión): «Pendiente de subir»
  final bool pendingUpload;

  /// En una devolución o un cambio, el renglón de la venta original (si está en la lista)
  final Sale? origin;

  /// Cambiar por otra talla (0.18.29); null = el rol no puede
  final VoidCallback? onExchange;

  /// En un cambio, la otra fila: la que volvió o la que se llevó
  final Sale? exchangedFor;

  const SaleCard({
    super.key,
    required this.sale,
    required this.showProfit,
    this.onCancel,
    this.onReturn,
    this.onExchange,
    this.pendingUpload = false,
    this.origin,
    this.exchangedFor,
  });

  String get _title {
    final variant = sale.variantName;
    final name = withPlate(sale, variant == null || variant.isEmpty ? sale.listName : '${sale.listName} · $variant');
    // Una devolución se nombra como tal (0.16.4): antes parecía otra venta en negativo
    return sale.isReturn && !sale.isExchange ? 'Devolución · $name' : name;
  }

  /// «Se la llevó por la M» o «Volvió · de la venta del 24 dic»
  String? get _exchangeText {
    if (!sale.isExchange) return null;
    if (!sale.isReturn) return exchangedFor?.variantName == null ? 'Se la llevó en un cambio' : 'Se la llevó por la ${exchangedFor!.variantName}';
    return origin == null ? 'Volvió' : 'Volvió · ${returnOriginText(sale, origin!)}';
  }

  /// Dentro del detalle: qué trajo y qué se llevó
  Widget _exchangeNote(BuildContext context) {
    const bold = TextStyle(fontWeight: FontWeight.w700);
    final other = exchangedFor?.variantName;
    final bought = origin == null ? '' : ', comprada el ${DateFormat("d 'de' MMMM", 'es_CO').format(origin!.date)}';
    return SaleNote(
      tone: AppTone.info,
      icon: Icons.swap_horiz_outlined,
      child: Text.rich(
        TextSpan(children: sale.isReturn
            ? [
                TextSpan(text: 'Volvió en un cambio$bought.'),
                if (other != null) ...[const TextSpan(text: ' Se llevó la '), TextSpan(text: other, style: bold), const TextSpan(text: '.')],
              ]
            : [
                const TextSpan(text: 'Se la llevó a cambio de la '),
                TextSpan(text: other ?? 'que trajo', style: bold),
                TextSpan(text: '$bought.'),
              ]),
        style: AppText.body(context),
      ),
    );
  }

  Future<void> showDetail(BuildContext context) async {
    final c = context.colors;
    final split = PaymentMethod.decodeSplit(sale.paymentSplit);
    Widget row(String label, String value, {Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            children: [
              Expanded(child: Text(label, style: AppText.body(context, color: c.inkMuted))),
              Text(value, style: AppText.amount(context, size: AppText.sizeBody, weight: FontWeight.w600, color: color)),
            ],
          ),
        );

    await AppSheet.show<void>(
      context: context,
      title: _title,
      subtitle: DateFormat("d 'de' MMMM, h:mm a", 'es_CO').format(sale.date),
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (sale.isVoided) ...[
            AnulledNotice(sale: sale),
            const SizedBox(height: AppSpace.md),
          ],
          if (sale.isExchange) ...[
            _exchangeNote(ctx),
            const SizedBox(height: AppSpace.md),
          ],
          if (sale.isPack) ...[
            row('Cantidad', '${Pack.packsText(sale.packCount)} de ${sale.packUnits}'),
            row('Precio del paquete', CurrencyFormatter.format(sale.asSold('').unitPrice)),
          ] else ...[
            row('Cantidad', '${sale.quantity}'),
            row('Precio unitario', CurrencyFormatter.format(sale.unitPrice)),
          ],
          row('Forma de pago', PaymentMethod.label(sale.paymentMethod)),
          // Banco y referencia de la transferencia (0.18.12)
          if (TransferInfo.describe(sale.transferBank, sale.transferRef) != null)
            row('Banco', TransferInfo.describe(sale.transferBank, sale.transferRef)!),
          for (final e in split.entries) row('   ${PaymentMethod.label(e.key)}', CurrencyFormatter.format(e.value)),
          if (sale.customerName != null && sale.customerName!.trim().isNotEmpty) row('Cliente', sale.customerName!),
          if (sale.sellerName != null && sale.sellerName!.trim().isNotEmpty) row('Vendió', sale.sellerName!),
          if ((sale.invoiceNumber ?? '').isNotEmpty) row('Venta', sale.invoiceNumber!),
          if (sale.isExchange && !sale.isReturn && exchangedFor != null)
            row('Diferencia', CurrencyFormatter.format(sale.totalAmount + exchangedFor!.totalAmount)),
          if (showProfit && !sale.isVoided)
            row('Ganancia', CurrencyFormatter.format(sale.netProfit), color: sale.netProfit < 0 ? c.danger : c.success),
          Divider(height: AppSpace.xl, color: c.line),
          Row(
            children: [
              Expanded(child: Text('Total', style: AppText.title(ctx))),
              Text(
                CurrencyFormatter.format(sale.totalAmount),
                style: AppText.amount(ctx, size: AppText.sizeHeading).copyWith(
                  decoration: sale.isVoided ? TextDecoration.lineThrough : null,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.xl),
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              DigitalTicketModal.open(context, sale);
            },
            icon: const Icon(Icons.receipt_long_outlined),
            label: const Text('Ver comprobante'),
          ),
          if (onExchange != null && sale.variantId != null && !sale.isVoided && !sale.isReturn && !sale.isService && !sale.fullyReturned) ...[
            const SizedBox(height: AppSpace.sm),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                onExchange!();
              },
              icon: const Icon(Icons.swap_horiz_outlined),
              label: const Text('Cambiar por otra talla'),
            ),
          ],
          if (onReturn != null && !sale.isVoided && !sale.isReturn && !sale.isService) ...[
            const SizedBox(height: AppSpace.sm),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                onReturn!();
              },
              icon: const Icon(Icons.assignment_return_outlined),
              label: const Text('Devolver'),
            ),
          ],
          if (onCancel != null && !sale.isVoided) ...[
            const SizedBox(height: AppSpace.sm),
            DangerButton(
              label: 'Anular venta',
              icon: Icons.block_outlined,
              onPressed: () {
                Navigator.pop(ctx);
                onCancel!();
              },
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final credit = PaymentMethod.creditPart(sale.paymentMethod, sale.totalAmount, sale.paymentSplit) != 0;
    return _SaleRow(
      title: switch (sale.asSold(_title)) { final l => l.count.abs() > 1 ? '${l.name}  ×${l.count.abs()}' : l.name },
      date: sale.date,
      details: [
        if (_exchangeText case final text?) text,
        TransferInfo.paymentLabel(sale.paymentMethod, sale.transferBank, null),
        if (credit && (sale.customerName ?? '').trim().isNotEmpty) sale.customerName!,
        if (_branchOf(sale.branchId) case final b?) b,
        if (sale.isReturn && !sale.isExchange && origin != null) returnOriginText(sale, origin!),
      ],
      amount: sale.totalAmount,
      photo: sale.productPhotoPath,
      credit: credit,
      voided: sale.isVoided,
      isReturn: sale.isReturn,
      isExchange: sale.isExchange,
      pendingDelivery: sale.pendingDelivery,
      pendingUpload: pendingUpload,
      onTap: () => showDetail(context),
    );
  }
}

/// El nombre con la placa adelante, si es un servicio de un vehículo
@visibleForTesting
String withPlate(Sale sale, String name) => !sale.isService || (sale.plate ?? '').trim().isEmpty ? name : '${sale.plate!.trim()} · $name';

/// Una venta con varios productos en una sola tarjeta (0.16.4): «Arroz y 3 más».
/// Antes cada producto salía como una venta aparte y la lista decía «9 ventas»
/// cuando eran 4. Al tocarla se ven sus productos; cada uno abre su detalle
/// (devolver, ganancia) y abajo están el comprobante y anular.
class SaleGroupCard extends StatelessWidget {
  /// Las líneas de un mismo comprobante, la primera es la más reciente
  final List<Sale> lines;
  final bool showProfit;

  /// Arma la tarjeta de una línea para abrir su detalle (devolver, anular)
  final SaleCard Function(Sale line) lineCard;

  /// Anular toda la venta; null oculta el botón
  final VoidCallback? onCancel;
  final bool pendingUpload;

  const SaleGroupCard({
    super.key,
    required this.lines,
    required this.showProfit,
    required this.lineCard,
    this.onCancel,
    this.pendingUpload = false,
  });

  Sale get _first => lines.first;
  bool get _voided => lines.every((l) => l.isVoided);
  double get _total => lines.where((l) => !l.isVoided || _voided).fold(0.0, (s, l) => s + l.totalAmount);
  int get _units => lines.fold(0, (s, l) => s + l.quantity);
  bool get _services => lines.every((l) => l.workOrderId != null && l.isService);

  /// «3 productos · 5 unidades»; los servicios no son productos ni tienen unidades (0.18.30)
  @visibleForTesting
  String get detailTitle => _services ? '${lines.length} servicios' : '${lines.length} productos · $_units unidades';

  /// «Arroz y 3 más»; un servicio, con su placa y lo que se hizo (0.18.22):
  /// «XYZ123 · Lavado completo y Aspirado»
  @visibleForTesting
  String get title => _first.workOrderId == null || !_first.isService
      ? '${_first.listName} y ${lines.length - 1} más'
      : withPlate(_first, joinNames([for (final l in lines) l.listName], max: 3));

  Future<void> _showDetail(BuildContext context) async {
    final c = context.colors;
    await AppSheet.show<void>(
      context: context,
      title: detailTitle,
      subtitle: '${DateFormat("d 'de' MMMM, h:mm a", 'es_CO').format(_first.date)}'
          '${(_first.invoiceNumber ?? '').isEmpty ? '' : ' · ${_first.invoiceNumber}'}',
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_voided) ...[
            AnulledNotice(sale: _first),
            const SizedBox(height: AppSpace.md),
          ],
          Text(_services ? 'Toca un servicio para ver su detalle.' : 'Toca un producto para ver su detalle o devolverlo.', style: AppText.caption(ctx)),
          const SizedBox(height: AppSpace.sm),
          for (final l in lines)
            InkWell(
              borderRadius: BorderRadius.circular(AppRadius.control),
              onTap: () {
                Navigator.pop(ctx);
                lineCard(l).showDetail(context);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${l.listName}${(l.variantName ?? '').isEmpty ? '' : ' · ${l.variantName}'}'
                        '${l.isPack ? ' · paquete de ${l.packUnits}' : ''}'
                        '${switch (l.isPack ? l.packCount : l.quantity) { final n => n > 1 ? '  ×$n' : '' }}',
                        style: AppText.body(ctx, color: l.isVoided ? c.inkMuted : null),
                      ),
                    ),
                    Text(CurrencyFormatter.format(l.totalAmount), style: AppText.amount(ctx, size: AppText.sizeBody, weight: FontWeight.w600)),
                    const SizedBox(width: AppSpace.xs),
                    Icon(Icons.chevron_right_outlined, size: 18, color: c.inkFaint),
                  ],
                ),
              ),
            ),
          Divider(height: AppSpace.xl, color: c.line),
          Row(
            children: [
              Expanded(child: Text('Total', style: AppText.title(ctx))),
              Text(
                CurrencyFormatter.format(_total),
                style: AppText.amount(ctx, size: AppText.sizeHeading).copyWith(decoration: _voided ? TextDecoration.lineThrough : null),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.xl),
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              DigitalTicketModal.open(context, _first, lines: lines);
            },
            icon: const Icon(Icons.receipt_long_outlined),
            label: const Text('Ver comprobante'),
          ),
          if (onCancel != null && !_voided) ...[
            const SizedBox(height: AppSpace.sm),
            DangerButton(
              label: 'Anular venta',
              icon: Icons.block_outlined,
              onPressed: () {
                Navigator.pop(ctx);
                onCancel!();
              },
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final customer = lines.map((l) => l.customerName ?? '').firstWhere((n) => n.trim().isNotEmpty, orElse: () => '');
    final credit = PaymentMethod.creditPart(_first.paymentMethod, _first.totalAmount, _first.paymentSplit) != 0;
    return _SaleRow(
      title: title,
      date: _first.date,
      details: [
        TransferInfo.paymentLabel(_first.paymentMethod, _first.transferBank, null),
        if (credit && customer.isNotEmpty) customer,
        if (_branchOf(_first.branchId) case final b?) b,
      ],
      amount: _total,
      photo: _first.productPhotoPath,
      credit: credit,
      voided: _voided,
      pendingDelivery: lines.any((l) => l.pendingDelivery),
      pendingUpload: pendingUpload,
      onTap: () => _showDetail(context),
    );
  }
}

/// «Anulada el 11 nov por Carlos: se equivocó de producto»
class AnulledNotice extends StatelessWidget {
  final Sale sale;

  const AnulledNotice({super.key, required this.sale});

  @override
  Widget build(BuildContext context) {
    final t = ToneColors.of(context, AppTone.danger);
    final when = DateFormat("d MMM, h:mm a", 'es_CO').format(sale.voidedAt!);
    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(color: t.soft, borderRadius: BorderRadius.circular(AppRadius.control)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.block_outlined, size: 18, color: t.strong),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Text(
              'Anulada el $when${sale.voidedBy == null ? '' : ' por ${sale.voidedBy}'}'
              '${(sale.voidReason ?? '').isEmpty ? '' : ': ${sale.voidReason}'}. '
              'No cuenta en los totales, la caja ni los reportes.',
              style: AppText.small(context, color: t.text),
            ),
          ),
        ],
      ),
    );
  }
}
