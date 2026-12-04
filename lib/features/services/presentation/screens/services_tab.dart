import '../../../business/presentation/widgets/branch_picker_sheet.dart';
import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/data/branch_repository.dart';
import '../../../business/models/business.dart';
import '../../data/services_repository.dart';
import '../../models/service_models.dart';
import '../widgets/employees_view.dart';
import '../widgets/board_view.dart';
import '../widgets/catalog_view.dart';
import '../widgets/commissions_view.dart';
import '../widgets/history_view.dart';
import '../widgets/messages_view.dart';
import '../../../../core/design/status_pill.dart';
import '../widgets/agenda_view.dart';
import '../../../pro/data/pro_service.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../cash/data/cash_register_repository.dart';
import '../../../../core/services/data_events.dart';
import '../widgets/services_actions.dart';

/// Secciones de la pestaña Servicios
enum ServicesSection {
  board('Tablero', Icons.view_kanban_outlined),
  agenda('Agenda', Icons.event_outlined),
  // «Equipo» en el rediseño 0.18.15 (boceto): asistencia, horarios y quién hace qué
  employees('Equipo', Icons.badge_outlined),
  history('Historial', Icons.history_outlined),
  commissions('Comisiones', Icons.payments_outlined),
  catalog('Catálogo y precios', Icons.sell_outlined),
  messages('Mensajes', Icons.chat_outlined);

  final String label;
  final IconData icon;

  const ServicesSection(this.label, this.icon);

  /// Las tres a la vista (boceto 0.18.15); las demás van en «Más»
  static const main = [board, agenda, employees];
}

/// Pestaña Servicios (Pro Servicios). La primera vez el negocio elige su tipo y
/// recibe la plantilla; después: Tablero, Agenda y Equipo, y lo demás en «Más».
/// Los empleados se agregan en Equipo (o en Ajustes › Equipo, la misma hoja).
class ServicesTab extends StatefulWidget {
  final Business? business;
  final String userRole;

  /// Lleva a Ajustes › Equipo (para agregar personas)
  final VoidCallback? onOpenTeam;

  const ServicesTab({super.key, required this.business, required this.userRole, this.onOpenTeam});

  @override
  State<ServicesTab> createState() => _ServicesTabState();
}

class _ServicesTabState extends State<ServicesTab> {
  ServicesSection _section = ServicesSection.board;
  bool _migrating = false;
  final _actions = ServicesActions();

  /// «Caja abierta» o «Caja cerrada» en el encabezado (null = todavía no se sabe)
  bool? _cashOpen;

  bool get _canConfigure => Permissions.can(widget.userRole, Perm.servicesSetup);
  bool get _canCommissions => Permissions.can(widget.userRole, Perm.allCommissions);

  @override
  void initState() {
    super.initState();
    _migrateIfLegacy();
    _loadCash();
    BranchRepository.instance.addListener(_loadCash);
    // The tab lives in an IndexedStack: opening or closing the cash elsewhere must refresh the line
    DataEvents.instance.cashVersion.addListener(_loadCash);
  }

  @override
  void dispose() {
    BranchRepository.instance.removeListener(_loadCash);
    DataEvents.instance.cashVersion.removeListener(_loadCash);
    _actions.dispose();
    super.dispose();
  }

  Future<void> _loadCash() async {
    final b = widget.business;
    if (b == null) return;
    try {
      final open = await CashRegisterRepository.instance.getOpenSession(b.id, branchId: BranchRepository.active);
      if (mounted) setState(() => _cashOpen = open != null);
    } catch (_) {
      if (mounted) setState(() => _cashOpen = null);
    }
  }

  @override
  void didUpdateWidget(covariant ServicesTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.business?.id != widget.business?.id) {
      _section = ServicesSection.board;
      _migrateIfLegacy();
      _loadCash();
    }
  }

  /// Los lavaderos de la 0.11.0 pasan a la plantilla de motos y carros
  Future<void> _migrateIfLegacy() async {
    final b = widget.business;
    if (b == null || b.serviceType != 'LAVADERO_MOTOS' || _migrating) return;
    _migrating = true;
    try {
      await ServicesRepository.instance.migrateLegacyLavadero(b.id, b.serviceType);
    } finally {
      _migrating = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final b = widget.business;
    if (b == null) {
      return Center(child: Text('Elige un negocio para usar Servicios.', style: TextStyle(color: c.inkMuted)));
    }
    if (!b.servicesEnabled || b.serviceType == null) {
      return TemplatePicker(business: b, canConfigure: _canConfigure);
    }
    final template = ServiceTemplate.of(b.serviceType);
    // Gratis (0.14.0): catálogo, tablero, agenda, empleados (hasta 3) y cobro.
    // Comisiones y mensajes son de Pro Servicios.
    final pro = ProService.instance.status.value.services;
    final sections = [
      for (final s in ServicesSection.values)
        // Comisiones y catálogo: solo dueño o administrador
        if ((!const {ServicesSection.catalog, ServicesSection.messages}.contains(s) || _canConfigure) &&
            (s != ServicesSection.commissions || _canCommissions) &&
            (pro || !const {ServicesSection.commissions, ServicesSection.messages}.contains(s)))
          s,
    ];

    final phone = MediaQuery.sizeOf(context).width < 720;
    final showActions = !BranchRepository.instance.viewAll.value;
    return Scaffold(
      backgroundColor: c.paper,
      bottomNavigationBar: phone && showActions ? _bottomActions(template) : null,
      body: Column(
        children: [
          _header(b, template, sections, phone: phone, showActions: showActions),
          Expanded(
            // Servicios por sede (0.18.13): al cambiar de sede (o «Todas las sedes») cada
            // sección se vuelve a cargar con lo de esa sede
            child: ListenableBuilder(
              listenable: BranchRepository.instance,
              builder: (context, _) {
                final at = '${BranchRepository.active}-${BranchRepository.instance.viewAll.value}';
                // «Todas las sedes» (0.18.14): mirar sí, operar no. Antes el tablero, la
                // agenda y la asistencia eran de la última sede, sin decirlo
                if (BranchRepository.instance.viewAll.value &&
                    const {ServicesSection.board, ServicesSection.agenda, ServicesSection.employees}.contains(_section)) {
                  return const Padding(
                    padding: EdgeInsets.all(AppSpace.lg),
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: AllBranchesNotice(
                        text: 'Estás viendo todas las sedes. Para atender, agendar o marcar asistencia, elige una sede.',
                      ),
                    ),
                  );
                }
                return switch (_section) {
              ServicesSection.board => ServiceBoardView(
                  key: ValueKey('board-${b.id}-$at'),
                  business: b,
                  template: template,
                  actions: _actions,
                  onOpenAttendance: () => setState(() => _section = ServicesSection.employees),
                ),
              ServicesSection.agenda => AgendaView(
                  key: ValueKey('agenda-${b.id}-$at'),
                  business: b,
                  actions: _actions,
                  onOpenBoard: () => setState(() => _section = ServicesSection.board),
                ),
              ServicesSection.employees => EmployeesView(
                  key: ValueKey('employees-${b.id}-$at'),
                  business: b,
                  canEdit: _canConfigure,
                  onOpenCommissions: _canCommissions ? () => setState(() => _section = ServicesSection.commissions) : null,
                ),
              ServicesSection.history => HistoryView(key: ValueKey('history-${b.id}-$at'), business: b, template: template),
              ServicesSection.commissions => CommissionsView(key: ValueKey('commissions-${b.id}-$at'), business: b),
              ServicesSection.messages => MessagesView(key: ValueKey('messages-${b.id}-$at'), business: b, template: template),
              ServicesSection.catalog => CatalogView(key: ValueKey('catalog-${b.id}-$at'), business: b, template: template),
                };
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Los botones principales de la sección (boceto 0.18.15): en el Tablero «+ Recibir
  /// cliente»; en la Agenda «Llegó sin cita» y «+ Nueva cita». Las demás no tienen.
  List<(String, bool, VoidCallback)> _primary(ServiceTemplate t) => switch (_section) {
        ServicesSection.board => [('+ Recibir ${t.unit.toLowerCase()}', true, () => _actions.send(ServicesAction.receive))],
        ServicesSection.agenda => [
            ('Llegó sin cita', false, _walkIn),
            ('+ Nueva cita', true, () => _actions.send(ServicesAction.newAppointment)),
          ],
        _ => const [],
      };

  /// Llegó sin cita: se recibe en el tablero, como cualquier cliente
  void _walkIn() {
    setState(() => _section = ServicesSection.board);
    _actions.send(ServicesAction.receive);
  }

  Widget _button((String, bool, VoidCallback) b, {bool expand = false}) {
    final (label, main, onTap) = b;
    final style = expand ? const ButtonStyle(minimumSize: WidgetStatePropertyAll(Size.fromHeight(52))) : null;
    return main
        ? FilledButton(onPressed: onTap, style: style, child: Text(label))
        : OutlinedButton(onPressed: onTap, style: style, child: Text(label));
  }

  /// «Más»: Historial, Comisiones, Catálogo y precios y Mensajes, debajo del chip
  Future<void> _openMore(BuildContext chip, List<ServicesSection> more) async {
    final box = chip.findRenderObject() as RenderBox;
    final overlay = Overlay.of(chip).context.findRenderObject() as RenderBox;
    final at = box.localToGlobal(Offset(0, box.size.height), ancestor: overlay);
    final picked = await showMenu<ServicesSection>(
      context: chip,
      position: RelativeRect.fromLTRB(at.dx, at.dy, overlay.size.width - at.dx, 0),
      items: [
        for (final s in more)
          PopupMenuItem(value: s, child: Text(s.label)),
      ],
    );
    if (picked != null && mounted) setState(() => _section = picked);
  }

  /// Celular: el botón principal abajo, siempre a la mano
  Widget? _bottomActions(ServiceTemplate t) {
    final c = context.colors;
    final buttons = _primary(t);
    if (buttons.isEmpty) return null;
    return Container(
      decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.line))),
      // A la derecha queda el muñequito de Stocky
      padding: EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.lg + 72, AppSpace.sm + MediaQuery.paddingOf(context).bottom),
      child: Row(
        children: [
          for (var i = 0; i < buttons.length; i++) ...[
            if (i > 0) const SizedBox(width: AppSpace.sm),
            Expanded(flex: buttons[i].$2 ? 13 : 10, child: _button(buttons[i], expand: true)),
          ],
        ],
      ),
    );
  }

  /// «BARBERÍA · Principal · Caja abierta», las pestañas y «Más»; en el computador los
  /// botones principales van arriba a la derecha
  Widget _header(Business b, ServiceTemplate t, List<ServicesSection> sections, {required bool phone, required bool showActions}) {
    final c = context.colors;
    final branches = BranchRepository.instance;
    final line = [
      b.name.toUpperCase(),
      if (branches.hasBranches) branches.viewAll.value ? 'Todas las sedes' : branches.nameOf(BranchRepository.active),
      if (_cashOpen != null) _cashOpen! ? 'Caja abierta' : 'Caja cerrada',
    ].join(' · ');
    final more = [for (final s in sections) if (!ServicesSection.main.contains(s)) s];
    final inMore = more.contains(_section);
    final tabs = Wrap(
      spacing: AppSpace.xs,
      runSpacing: AppSpace.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final s in ServicesSection.main)
          if (sections.contains(s))
            ChoiceChip(label: Text(s.label), selected: _section == s, onSelected: (_) => setState(() => _section = s)),
        if (more.isNotEmpty)
          Builder(
            builder: (chip) => ChoiceChip(
              label: Text(inMore ? 'Más: ${_section.label}' : 'Más'),
              avatar: const Icon(Icons.expand_more, size: 18),
              showCheckmark: false,
              selected: inMore,
              tooltip: 'Más secciones',
              onSelected: (_) => _openMore(chip, more),
            ),
          ),
      ],
    );
    final buttons = showActions && !phone ? _primary(t) : const <(String, bool, VoidCallback)>[];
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
                  Expanded(child: Align(alignment: Alignment.centerLeft, child: tabs)),
                  for (final btn in buttons) ...[const SizedBox(width: AppSpace.sm), _button(btn)],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Primera vez en Servicios: elegir el tipo de negocio. Stockealo da la plantilla
/// (nombres, servicios de ejemplo con precios) y después todo se puede ajustar en el catálogo.
class TemplatePicker extends StatefulWidget {
  final Business business;
  final bool canConfigure;

  const TemplatePicker({super.key, required this.business, required this.canConfigure});

  @override
  State<TemplatePicker> createState() => _TemplatePickerState();
}

class _TemplatePickerState extends State<TemplatePicker> {
  bool _saving = false;

  Future<void> _choose(ServiceTemplate t) async {
    setState(() => _saving = true);
    try {
      final n = await ServicesRepository.instance.setupTemplate(widget.business.id, t);
      if (!mounted) return;
      AppToast.showSuccess(
        context,
        n > 0
            ? 'Listo. Agregamos $n servicios de ejemplo: ajusta los precios en Catálogo y precios.'
            : 'Listo. Ya puedes usar Servicios.',
      );
      // updateBusiness avisa el cambio del negocio activo: la pestaña pasa al tablero
    } catch (e) {
      if (mounted) AppToast.showError(context, 'No se pudo guardar: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final suggested = ServiceTemplate.suggestedFor(widget.business.icon);
    return Scaffold(
      backgroundColor: c.paper,
      body: ContentListView(
          padding: const EdgeInsets.all(AppSpace.lg),
          children: [
            Text('¿Qué tipo de negocio es?',
                style: TextStyle(fontSize: AppText.sizeHeading, fontWeight: FontWeight.w700, color: c.ink)),
            const SizedBox(height: AppSpace.xs),
            Text(
              widget.canConfigure
                  ? 'Te armamos la base con los nombres y servicios de ejemplo de tu tipo de negocio. '
                      'Después cambias precios y servicios en Catálogo y precios.'
                  : 'El dueño o un administrador debe elegir el tipo de negocio para empezar.',
              style: TextStyle(fontSize: AppText.sizeBody, height: 1.4, color: c.inkMuted),
            ),
            const SizedBox(height: AppSpace.lg),
            // La sugerida (por lo que respondió al crear el negocio) va primero y marcada
            for (final t in [
              if (suggested != null) suggested,
              for (final x in ServiceTemplate.all)
                if (x != suggested) x,
            ]) ...[
              AppCard(
                onTap: widget.canConfigure && !_saving ? () => _choose(t) : null,
                borderColor: t == suggested ? c.accent : null,
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(child: Text(t.label, style: TextStyle(fontWeight: FontWeight.w700, color: c.ink))),
                              if (t == suggested) ...[
                                const SizedBox(width: AppSpace.sm),
                                const StatusPill('Sugerida para tu negocio', tone: AppTone.accent, compact: true),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [
                              'Cada trabajo es: ${t.unit.toLowerCase()}',
                              if (t.identifierLabel != null) 'por ${t.identifierLabel!.toLowerCase()}',
                              if (t.usesVehicleKinds) 'precio según ${t.vehicleKinds.map((k) => k.label.toLowerCase()).join(', ')}',
                              if (t.examples.isNotEmpty) '${t.examples.length} servicios de ejemplo',
                            ].join(' · '),
                            style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted),
                          ),
                        ],
                      ),
                    ),
                    if (widget.canConfigure) Icon(Icons.chevron_right_outlined, color: c.inkFaint),
                  ],
                ),
              ),
              const SizedBox(height: AppSpace.sm),
            ],
          ],
        ),
    );
  }
}
