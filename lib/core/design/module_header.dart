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
/// line («BARBERÍA · Principal · Caja abierta»), the tabs and, on the computer, the main
/// buttons at the top right.
class ModuleHeader<T> extends StatelessWidget {
  final String line;
  final List<ModuleTab<T>> tabs;
  final T selected;
  final ValueChanged<T> onSelect;

  /// Buttons at the top right (the caller passes none on the phone)
  final List<ModuleAction> actions;

  /// One row of underlined tabs that slides sideways when it does not fit (Servicios,
  /// 0.18.31: seven sections, each with its name). Otherwise, chips.
  final bool underlined;

  const ModuleHeader({
    super.key,
    required this.line,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    this.actions = const [],
    this.underlined = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final title = Text(line, style: AppText.small(context, color: c.inkMuted, weight: FontWeight.w600));
    final buttons = [
      for (final a in actions) ...[const SizedBox(width: AppSpace.sm), ModuleButton(a)],
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.lg, underlined ? 0 : AppSpace.sm),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1400),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: underlined
                ? [
                    // Computer: same height with or without buttons, so the tabs do not jump
                    ConstrainedBox(
                      constraints: BoxConstraints(minHeight: ModuleBottomBar.isPhone(context) ? 0 : 48),
                      child: Row(children: [Expanded(child: title), ...buttons]),
                    ),
                    const SizedBox(height: AppSpace.xs),
                    _UnderlinedTabs<T>(tabs: tabs, selected: selected, onSelect: onSelect),
                  ]
                : [
                    title,
                    const SizedBox(height: AppSpace.sm),
                    Row(
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: AppSpace.xs,
                            runSpacing: AppSpace.xs,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              for (final s in tabs)
                                ChoiceChip(label: Text(s.label), selected: selected == s.value, onSelected: (_) => onSelect(s.value)),
                            ],
                          ),
                        ),
                        ...buttons,
                      ],
                    ),
                  ],
          ),
        ),
      ),
    );
  }
}

class _UnderlinedTabs<T> extends StatefulWidget {
  final List<ModuleTab<T>> tabs;
  final T selected;
  final ValueChanged<T> onSelect;

  const _UnderlinedTabs({required this.tabs, required this.selected, required this.onSelect});

  @override
  State<_UnderlinedTabs<T>> createState() => _UnderlinedTabsState<T>();
}

class _UnderlinedTabsState<T> extends State<_UnderlinedTabs<T>> {
  final _current = GlobalKey();

  @override
  void didUpdateWidget(covariant _UnderlinedTabs<T> old) {
    super.didUpdateWidget(old);
    if (old.selected != widget.selected) WidgetsBinding.instance.addPostFrameCallback((_) => _show());
  }

  /// The chosen tab stays in view, with its neighbours peeking on the phone
  void _show() {
    final tab = _current.currentContext;
    if (tab == null || !tab.mounted) return;
    Scrollable.ensureVisible(tab, alignment: 0.5, duration: AppMotion.of(tab, AppMotion.quick), curve: AppMotion.curve);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.line))),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final t in widget.tabs)
              Semantics(
                key: t.value == widget.selected ? _current : null,
                button: true,
                selected: t.value == widget.selected,
                child: InkWell(
                  onTap: () => widget.onSelect(t.value),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 48),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: t.value == widget.selected ? c.ink : Colors.transparent, width: 3)),
                    ),
                    child: Text(
                      t.label,
                      style: AppText.bodyLarge(
                        context,
                        weight: t.value == widget.selected ? FontWeight.w700 : FontWeight.w500,
                        color: t.value == widget.selected ? c.ink : c.inkMuted,
                      ),
                    ),
                  ),
                ),
              ),
          ],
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
