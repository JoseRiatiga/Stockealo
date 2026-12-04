import 'package:flutter/material.dart';

import '../theme/app_tokens.dart';

/// A main button of a module (0.18.15 redesign): [primary] is the filled one
class ModuleAction {
  final String label;
  final bool primary;
  final VoidCallback onTap;

  const ModuleAction(this.label, this.onTap, {this.primary = false});
}

/// A tab of a module header
class ModuleTab<T> {
  final T value;
  final String label;

  const ModuleTab(this.value, this.label);
}

/// Module header shared by Servicios and Caja (0.18.15 / 0.18.16 sketches): a small
/// line («BARBERÍA · Principal · Caja abierta»), the tabs as chips, the «Más» menu for
/// the rest and, on the computer, the main buttons at the top right.
class ModuleHeader<T> extends StatelessWidget {
  final String line;
  final List<ModuleTab<T>> tabs;

  /// Sections in «Más»; empty = no «Más» chip
  final List<ModuleTab<T>> more;
  final T selected;
  final ValueChanged<T> onSelect;

  /// Buttons at the top right (the caller passes none on the phone)
  final List<ModuleAction> actions;

  const ModuleHeader({
    super.key,
    required this.line,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    this.more = const [],
    this.actions = const [],
  });

  Future<void> _openMore(BuildContext chip) async {
    final box = chip.findRenderObject() as RenderBox;
    final overlay = Overlay.of(chip).context.findRenderObject() as RenderBox;
    final at = box.localToGlobal(Offset(0, box.size.height), ancestor: overlay);
    final picked = await showMenu<T>(
      context: chip,
      position: RelativeRect.fromLTRB(at.dx, at.dy, overlay.size.width - at.dx, 0),
      items: [for (final s in more) PopupMenuItem(value: s.value, child: Text(s.label))],
    );
    // Si la pantalla se cerró con el menú abierto, no se elige nada
    if (picked != null && chip.mounted) onSelect(picked);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final inMore = more.where((s) => s.value == selected).firstOrNull;
    final chips = Wrap(
      spacing: AppSpace.xs,
      runSpacing: AppSpace.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final s in tabs)
          ChoiceChip(label: Text(s.label), selected: selected == s.value, onSelected: (_) => onSelect(s.value)),
        if (more.isNotEmpty)
          Builder(
            builder: (chip) => ChoiceChip(
              label: Text(inMore != null ? 'Más: ${inMore.label}' : 'Más'),
              avatar: const Icon(Icons.expand_more, size: 18),
              showCheckmark: false,
              selected: inMore != null,
              tooltip: 'Más secciones',
              onSelected: (_) => _openMore(chip),
            ),
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.lg, AppSpace.sm),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1400),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(line, style: AppText.small(context, color: c.inkMuted, weight: FontWeight.w600)),
              const SizedBox(height: AppSpace.sm),
              Row(
                children: [
                  Expanded(child: Align(alignment: Alignment.centerLeft, child: chips)),
                  for (final a in actions) ...[const SizedBox(width: AppSpace.sm), ModuleButton(a)],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One main button: filled if primary, outlined if not
class ModuleButton extends StatelessWidget {
  final ModuleAction action;
  final bool expand;

  const ModuleButton(this.action, {super.key, this.expand = false});

  @override
  Widget build(BuildContext context) {
    final style = expand ? const ButtonStyle(minimumSize: WidgetStatePropertyAll(Size.fromHeight(52))) : null;
    return action.primary
        ? FilledButton(onPressed: action.onTap, style: style, child: Text(action.label))
        : OutlinedButton(onPressed: action.onTap, style: style, child: Text(action.label));
  }
}

/// Phone: the main buttons at the bottom, always at hand. Leaves room on the
/// right for Stocky's button.
class ModuleBottomBar extends StatelessWidget {
  final List<ModuleAction> actions;

  const ModuleBottomBar({super.key, required this.actions});

  /// Below this width the buttons go at the bottom
  static const phoneBelow = 720.0;

  static bool isPhone(BuildContext context) => MediaQuery.sizeOf(context).width < phoneBelow;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.line))),
      padding: EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.lg + 72, AppSpace.sm + MediaQuery.paddingOf(context).bottom),
      child: Row(
        children: [
          for (var i = 0; i < actions.length; i++) ...[
            if (i > 0) const SizedBox(width: AppSpace.sm),
            Expanded(flex: actions[i].primary ? 13 : 10, child: ModuleButton(actions[i], expand: true)),
          ],
        ],
      ),
    );
  }
}
