import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/danger_button.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/business_clock.dart';
import '../../../../core/utils/clock_text.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../cash/data/cash_register_repository.dart';
import '../../../team/presentation/widgets/authorization_gate.dart';
import '../../data/sales_repository.dart';
import '../../models/sale.dart';
import 'hand_back_notice.dart';

/// Anular una venta: el límite del rol, el motivo y qué se anula. Lo usan Ventas y el
/// aviso de un pedido vendido dos veces (0.18.27).
abstract final class VoidSale {
  /// Devuelve true si se anuló. [onExchange] abre la que se llevó el cliente si esta venta
  /// tiene un cambio vigente (0.18.29)
  static Future<bool> run(BuildContext context, Sale sale, {void Function(Sale taken)? onExchange}) async {
    final taken = await SalesRepository.instance.liveExchangeOf(sale);
    if (!context.mounted) return false;
    if (taken != null) {
      await _showExchanged(context, sale, taken, onExchange);
      return false;
    }
    // Anular solo ventas recientes (límite del rol, 0.15.0)
    final hours = Permissions.myLimit(RoleLimit.voidHours);
    final age = appNow().difference(sale.date).inMinutes / 60;
    String? voidAuth;
    if (hours != null && age > hours) {
      voidAuth = await AuthorizationGate.allow(
        context,
        businessId: sale.businessId,
        action: 'Anular una venta de ${CurrencyFormatter.format(sale.totalAmount)}',
        reasons: ['La venta es de hace ${age.floor()} horas y tu rol solo anula las de las últimas ${hours.round()} horas.'],
        amount: sale.totalAmount,
      );
      if (voidAuth == null || !context.mounted) return false;
    }
    const reasons = ['Se equivocó de producto', 'El cliente devolvió', 'Cobro repetido', 'Prueba'];
    final other = TextEditingController();
    String? picked;
    // 0.18.15: anular una venta en efectivo de otro turno no saca la plata de la caja de hoy
    final otherShift = await CashRegisterRepository.instance.cashFromAnotherShift(sale);
    if (!context.mounted) return false;
    final reason = await AppSheet.show<String>(
      context: context,
      title: 'Anular esta venta',
      subtitle: otherShift
          ? 'El stock vuelve al inventario y deja de contar en los totales y los reportes. La venta queda '
              'en el historial como «Anulada». Fue en efectivo en un turno que ya se cerró: la caja de hoy no '
              'cambia. Si le devuelves la plata al cliente, mejor usa «Devolver» para que la caja cuadre.'
          : 'El stock vuelve al inventario y deja de contar en los totales, la caja y los reportes. '
              'La venta queda en el historial como «Anulada».',
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('¿Por qué la anulas?', style: AppText.body(ctx, weight: FontWeight.w600)),
            const SizedBox(height: AppSpace.sm),
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
              children: [
                for (final r in reasons)
                  ChoiceChip(label: Text(r), selected: picked == r, showCheckmark: false, onSelected: (_) => setLocal(() => picked = r)),
              ],
            ),
            const SizedBox(height: AppSpace.md),
            TextField(
              controller: other,
              textCapitalization: TextCapitalization.sentences,
              onChanged: (_) => setLocal(() => picked = null),
              decoration: const InputDecoration(labelText: 'Otro motivo'),
            ),
            const SizedBox(height: AppSpace.lg),
            Row(
              children: [
                Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Volver'))),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: DangerButton(
                    label: 'Anular venta',
                    icon: Icons.block_outlined,
                    onPressed: (picked ?? other.text.trim()).isEmpty ? null : () => Navigator.pop(ctx, picked ?? other.text.trim()),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    other.dispose();
    if (reason == null || !context.mounted) return false;
    // 0.14.0: si es un servicio de una orden con más cosas, se pregunta qué anular
    var onlyThis = false;
    final lines = await SalesRepository.instance.linesOf(sale);
    if (sale.serviceId != null && lines.where((l) => !l.isVoided).length > 1 && context.mounted) {
      final choice = await AppDialog.show<bool>(
        context: context,
        icon: Icons.content_cut_outlined,
        tone: AppTone.danger,
        title: '¿Qué anulas?',
        subtitle: 'Este cobro tiene ${lines.length} líneas: servicios y propina.',
        content: Builder(
          builder: (ctx) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text('Solo «${sale.listName}»'),
              ),
              const SizedBox(height: AppSpace.sm),
              OutlinedButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Todo el cobro, con la propina'),
              ),
            ],
          ),
        ),
      );
      if (choice == null) return false;
      onlyThis = choice;
    }
    var handBack = 0.0;
    await SalesRepository.instance
        .voidSale(sale, reason: reason, onlyThisLine: onlyThis, voidAuthRequestId: voidAuth, onHandBack: (v) => handBack += v);
    if (context.mounted) {
      handBack > 0
          ? showHandBack(context, handBack, title: 'Venta anulada')
          : AppToast.showSuccess(context, 'Venta anulada. El stock volvió al inventario.');
    }
    return true;
  }

  /// Con un cambio vigente la vieja no se anula: se dice desde dónde devolver la plata
  static Future<void> _showExchanged(BuildContext context, Sale sale, Sale taken, void Function(Sale taken)? onExchange) async {
    final back = (await SalesRepository.instance.exchangePair(taken))?.back;
    if (!context.mounted) return;
    final day = dayTitle(taken.date, now: appNow());
    final when = day == 'Hoy' || day == 'Ayer' ? day.toLowerCase() : 'el $day';
    const bold = TextStyle(fontWeight: FontWeight.w700);
    final go = await AppSheet.show<bool>(
      context: context,
      title: 'Esta venta tiene un cambio',
      subtitle: '${taken.listName} · ${DateFormat("d 'de' MMMM", 'es_CO').format(sale.date)}',
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text.rich(
            TextSpan(children: [
              const TextSpan(text: 'El cliente cambió la '),
              TextSpan(text: back?.variantName ?? sale.variantName ?? 'que compró', style: bold),
              const TextSpan(text: ' por la '),
              TextSpan(text: taken.variantName ?? 'otra', style: bold),
              TextSpan(text: ' $when. Para devolverle la plata, hazlo desde la que se llevó.'),
            ]),
            style: AppText.body(ctx),
          ),
          const SizedBox(height: AppSpace.lg),
          if (onExchange != null) ...[
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Ir a la que se llevó')),
            const SizedBox(height: AppSpace.sm),
          ],
          OutlinedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Volver')),
        ],
      ),
    );
    if (go == true) onExchange!(taken);
  }
}
