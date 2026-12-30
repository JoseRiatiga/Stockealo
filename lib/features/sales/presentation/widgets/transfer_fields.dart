import 'package:flutter/material.dart';

import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/money_input.dart';
import '../../models/payment_method.dart';
import '../../models/transfer_info.dart';

/// Lo que se va llenando en «¿Desde dónde?» y «Referencia» (0.18.12)
class TransferController extends ChangeNotifier {
  /// Banco elegido con un botón o de «Más bancos»; null = ninguno
  String? bank;

  /// «Otro»: el nombre se escribe en [otherBank]
  bool other = false;
  final TextEditingController otherBank = TextEditingController();
  final TextEditingController ref = TextEditingController();

  TransferInfo? get info => TransferInfo.of(other ? otherBank.text : bank, ref.text);

  /// Escribieron «Nequi» como otro banco: Nequi es su propio medio (0.18.35). Al guardar, si
  /// esto dice que sí, el cobro pasa a Nequi y aquí no queda nada.
  bool takeNequi() {
    if (!other || otherBank.text.trim().toLowerCase() != 'nequi') return false;
    reset();
    return true;
  }

  /// Lo mismo en un pago mixto: esa parte se suma a la de Nequi
  static void moveToNequi(Map<String, TextEditingController> split) {
    final from = split[PaymentMethod.transfer]!, to = split[PaymentMethod.nequi]!;
    to.text = MoneyInput.text(MoneyInput.parse(to.text) + MoneyInput.parse(from.text));
    from.clear();
  }

  void pick(String? value) {
    // Tocar otra vez el elegido lo quita
    bank = bank == value ? null : value;
    other = false;
    notifyListeners();
  }

  void pickOther() {
    other = !other;
    bank = null;
    notifyListeners();
  }

  void reset() {
    bank = null;
    other = false;
    otherBank.clear();
    ref.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    otherBank.dispose();
    ref.dispose();
    super.dispose();
  }
}

/// «¿Desde dónde?» con los bancos más usados, «Más bancos», «Otro» y «Referencia».
/// Todo opcional: se puede cobrar sin tocar nada. Es el único bloque de bancos de
/// la app (Vender, pago mixto, abonos y Cobrar un trabajo).
class TransferFields extends StatelessWidget {
  final TransferController controller;
  const TransferFields({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final bank = controller.bank;
        final fromMore = bank != null && !TransferInfo.mainBanks.contains(bank);
        return Column(
          key: const ValueKey('transfer-fields'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text.rich(
              TextSpan(children: [
                TextSpan(text: '¿Desde dónde? ', style: AppText.small(context, weight: FontWeight.w600)),
                TextSpan(text: '(opcional)', style: AppText.small(context, color: c.inkMuted)),
              ]),
            ),
            const SizedBox(height: AppSpace.xs),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final b in TransferInfo.mainBanks)
                  _Pill(label: b, selected: bank == b, onTap: () => controller.pick(b)),
                PopupMenuButton<String>(
                  tooltip: 'Más bancos',
                  onSelected: controller.pick,
                  itemBuilder: (_) => [for (final b in TransferInfo.moreBanks) PopupMenuItem(value: b, child: Text(b))],
                  child: _Pill(label: fromMore ? bank : 'Más bancos', selected: fromMore, trailing: Icons.expand_more),
                ),
                _Pill(label: 'Otro', selected: controller.other, onTap: controller.pickOther),
              ],
            ),
            if (controller.other) ...[
              const SizedBox(height: AppSpace.sm),
              TextField(
                key: const ValueKey('transfer-other'),
                controller: controller.otherBank,
                autofocus: true,
                maxLength: 60,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(isDense: true, counterText: '', hintText: 'Nombre del banco o app (opcional)'),
              ),
            ],
            const SizedBox(height: AppSpace.sm),
            TextField(
              key: const ValueKey('transfer-ref'),
              controller: controller.ref,
              maxLength: 60,
              decoration: const InputDecoration(
                isDense: true,
                counterText: '',
                labelText: 'Referencia (opcional)',
                hintText: 'ej. últimos números del comprobante',
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Pill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? trailing;
  const _Pill({required this.label, required this.selected, this.onTap, this.trailing});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: AppText.small(context, weight: FontWeight.w600, color: selected ? c.surface : c.ink)),
          if (trailing != null) ...[const SizedBox(width: 2), Icon(trailing, size: 16, color: selected ? c.surface : c.inkMuted)],
        ],
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? c.ink : c.surface,
        shape: StadiumBorder(side: BorderSide(color: selected ? c.ink : c.line)),
        child: onTap == null ? content : InkWell(customBorder: const StadiumBorder(), onTap: onTap, child: content),
      ),
    );
  }
}
