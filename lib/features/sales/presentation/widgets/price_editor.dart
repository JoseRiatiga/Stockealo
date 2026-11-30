import 'package:flutter/material.dart';

import '../../../../core/design/filter_tabs.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/money_input.dart';

/// Lo que se eligió en la tarjeta: un precio (o total) nuevo, o un descuento en pesos
sealed class PriceEdit {
  const PriceEdit();
}

/// «Nuevo precio» de la línea (por unidad) o «Total a cobrar» de toda la venta
class PriceSet extends PriceEdit {
  final double value;
  const PriceSet(this.value);
}

/// Descuento en pesos (0 lo quita)
class DiscountSet extends PriceEdit {
  final double amount;
  const DiscountSet(this.amount);
}

/// Quitar lo que había (precio a mano o descuento)
class PriceCleared extends PriceEdit {
  const PriceCleared();
}

enum _Tab { price, discount }

/// La tarjeta de precio y descuento de Vender (0.18.11). Se abre DENTRO de la cuenta,
/// debajo del producto o del subtotal; no es una ventana aparte. Sin atajos de
/// teclado: se aplica y se cierra solo con sus botones (Enter y Esc no hacen nada).
class PriceEditor extends StatefulWidget {
  /// «Nuevo precio» (una línea) o «Total a cobrar» (toda la venta)
  final String priceLabel;

  /// Lo que vale sin descuento: el subtotal de la línea o de la venta
  final double base;

  /// Unidades de la línea (1 para toda la venta): el precio nuevo es por unidad
  final int quantity;

  /// Se puede poner otro precio (permiso «Cambiar precio en la venta»)
  final bool allowPrice;

  /// Toda la venta: el total nuevo solo puede bajar
  final bool onlyLower;

  /// Descuento máximo sin perder; null = no se sabe el costo (no sale el botón)
  final double? maxSafe;

  /// Lo que hay puesto ahora: abre en esa pestaña y con ese valor
  final double? currentPrice;
  final double currentDiscount;

  final ValueChanged<PriceEdit> onApply;
  final VoidCallback onCancel;

  const PriceEditor({
    super.key,
    required this.priceLabel,
    required this.base,
    this.quantity = 1,
    required this.allowPrice,
    this.onlyLower = false,
    this.maxSafe,
    this.currentPrice,
    this.currentDiscount = 0,
    required this.onApply,
    required this.onCancel,
  });

  /// Lo que hay puesto ahora (para mostrar «Quitar»)
  bool get hasValue => currentPrice != null || currentDiscount > 0;

  @override
  State<PriceEditor> createState() => _PriceEditorState();
}

class _PriceEditorState extends State<PriceEditor> {
  late _Tab _tab = widget.allowPrice && (widget.currentPrice != null || widget.currentDiscount <= 0) ? _Tab.price : _Tab.discount;
  late final _field = TextEditingController(text: _initialText());
  final _focus = FocusNode();
  bool _percent = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // El cursor queda listo en el campo. autofocus solo no bastaba en la web: el toque
    // en «Precio» terminaba después y el foco se perdía (prueba del 30 nov)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  String _initialText() {
    if (_tab == _Tab.price) return MoneyInput.text(widget.currentPrice ?? 0);
    return MoneyInput.text(widget.currentDiscount);
  }

  @override
  void dispose() {
    _focus.dispose();
    _field.dispose();
    super.dispose();
  }

  /// El descuento en pesos que resulta de lo escrito
  double? get _discount {
    final raw = MoneyInput.parse(_field.text);
    if (_field.text.trim().isEmpty) return null;
    if (_tab == _Tab.discount) return _percent ? (widget.base * raw / 100).roundToDouble() : raw;
    return widget.base - raw * widget.quantity;
  }

  void _switch(_Tab tab) {
    if (tab == _tab) return;
    setState(() {
      _tab = tab;
      _percent = false;
      _error = null;
      _field.clear();
    });
  }

  void _usePercent(int pct) => setState(() {
        _tab = _Tab.discount;
        _percent = true;
        _error = null;
        _field.text = '$pct';
      });

  void _useAmount(double amount) => setState(() {
        _tab = _Tab.discount;
        _percent = false;
        _error = null;
        _field.text = MoneyInput.text(amount);
      });

  void _apply() {
    final raw = MoneyInput.parse(_field.text);
    if (_tab == _Tab.price) {
      if (_field.text.trim().isEmpty || raw <= 0) {
        setState(() => _error = 'Escribe el precio.');
        return;
      }
      if (widget.onlyLower && raw > widget.base + 0.5) {
        setState(() => _error = 'El total solo puede bajar: máximo ${CurrencyFormatter.format(widget.base)}.');
        return;
      }
      widget.onApply(PriceSet(raw));
      return;
    }
    final d = _discount ?? 0;
    if (_percent && raw > 100) {
      setState(() => _error = 'El porcentaje no puede pasar de 100.');
      return;
    }
    if (d > widget.base + 0.5) {
      setState(() => _error = 'El descuento no puede pasar de ${CurrencyFormatter.format(widget.base)}.');
      return;
    }
    widget.onApply(DiscountSet(d));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final d = _discount;
    final left = d == null ? null : (widget.base - d);
    final perUnit = widget.quantity > 1 && left != null ? ' (${CurrencyFormatter.format(left / widget.quantity)} c/u)' : '';
    final chip = AppText.caption(context, weight: FontWeight.w600, color: c.ink);

    Widget option(String text, VoidCallback onTap) => OutlinedButton(
          onPressed: onTap,
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: AppSpace.sm),
            minimumSize: const Size(0, 36),
            side: BorderSide(color: c.lineStrong),
          ),
          child: Text(text, style: chip, maxLines: 1, overflow: TextOverflow.ellipsis),
        );

    final percents = [
      for (final pct in const [5, 10, 15, 20])
        option('$pct % · ${CurrencyFormatter.format((widget.base * pct / 100).roundToDouble())}', () => _usePercent(pct)),
    ];

    return Container(
      margin: const EdgeInsets.only(top: AppSpace.sm),
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: c.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.control + 2),
        border: Border.all(color: c.lineStrong),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.allowPrice) ...[
            FilterTabs<_Tab>(
              options: {_Tab.price: widget.priceLabel, _Tab.discount: 'Descuento'},
              value: _tab,
              onChanged: _switch,
            ),
            const SizedBox(height: AppSpace.sm),
          ],
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _field,
                  focusNode: _focus,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  inputFormatters: MoneyInput.formatters,
                  onChanged: (_) => setState(() => _error = null),
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: _tab == _Tab.price
                        ? (widget.quantity > 1 ? '${widget.priceLabel} por unidad' : widget.priceLabel)
                        : (_percent ? 'Descuento en %' : 'Descuento en pesos'),
                    prefixText: _percent && _tab == _Tab.discount ? null : '\$ ',
                    suffixText: _percent && _tab == _Tab.discount ? '%' : null,
                    errorText: _error,
                  ),
                ),
              ),
              if (_tab == _Tab.discount) ...[
                const SizedBox(width: AppSpace.sm),
                // $ / %: cómo se escribe el descuento
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: const [
                    ButtonSegment(value: false, label: Text('\$')),
                    ButtonSegment(value: true, label: Text('%')),
                  ],
                  selected: {_percent},
                  onSelectionChanged: (v) => setState(() {
                    _percent = v.first;
                    _error = null;
                    _field.clear();
                  }),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpace.xs),
          Text(
            left == null
                ? 'Antes: ${CurrencyFormatter.format(widget.base)}'
                : left < 0
                    ? 'No puede quedar en menos de \$0'
                    : (_tab == _Tab.discount
                        ? '−${CurrencyFormatter.format(d!)} · Queda en ${CurrencyFormatter.format(left)}$perUnit'
                        : (d! >= 0
                            ? 'Queda en ${CurrencyFormatter.format(left)} · ${CurrencyFormatter.format(d)} menos'
                            : 'Queda en ${CurrencyFormatter.format(left)} · ${CurrencyFormatter.format(-d)} más')),
            style: AppText.caption(context, weight: FontWeight.w600, color: left != null && left < 0 ? c.danger : c.inkMuted),
          ),
          const SizedBox(height: AppSpace.sm),
          // Los porcentajes dicen cuánta plata es antes de tocarlos (en dos filas)
          Row(children: [Expanded(child: percents[0]), const SizedBox(width: AppSpace.sm), Expanded(child: percents[1])]),
          const SizedBox(height: AppSpace.sm),
          Row(children: [Expanded(child: percents[2]), const SizedBox(width: AppSpace.sm), Expanded(child: percents[3])]),
          if (widget.maxSafe != null && widget.maxSafe! > 0) ...[
            const SizedBox(height: AppSpace.sm),
            option(
              'Máximo sin perder · ${CurrencyFormatter.format(widget.maxSafe!.floorToDouble())} · '
              'queda en ${CurrencyFormatter.format(widget.base - widget.maxSafe!.floorToDouble())}',
              () => _useAmount(widget.maxSafe!.floorToDouble()),
            ),
          ],
          const SizedBox(height: AppSpace.md),
          Row(
            children: [
              Expanded(child: OutlinedButton(onPressed: widget.onCancel, child: const Text('Cancelar'))),
              if (widget.hasValue) ...[
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => widget.onApply(const PriceCleared()),
                    style: OutlinedButton.styleFrom(foregroundColor: c.danger),
                    child: const Text('Quitar'),
                  ),
                ),
              ],
              const SizedBox(width: AppSpace.sm),
              Expanded(child: FilledButton(onPressed: _apply, child: const Text('Aplicar'))),
            ],
          ),
        ],
      ),
    );
  }
}
