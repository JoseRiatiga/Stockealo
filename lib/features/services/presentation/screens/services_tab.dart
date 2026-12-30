import '../../../business/presentation/widgets/branch_picker_sheet.dart';
import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/design/module_header.dart';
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
import '../widgets/services_plan.dart';

/// Secciones de la pestaña Servicios, cada una con su nombre (0.18.31: sin «Más»)
enum ServicesSection {
  board('Hoy'),
  agenda('Agenda'),
  history('Historial'),
  employees('Empleados'),
  commissions('Comisiones'),
  catalog('Precios'),
  messages('Mensajes');

  final String label;

  const ServicesSection(this.label);
}

/// Pestaña Servicios (Pro Servicios). La primera vez el negocio elige su tipo y
/// recibe la plantilla; después, sus secciones. Los empleados se agregan en Empleados
/// (o en Ajustes › Equipo, la misma hoja).
class ServicesTab extends StatefulWidget {
  final Business? business;
  final String userRole;

  /// Lleva a Ajustes › Equipo (para agregar personas)
  final VoidCallback? onOpenTeam;

  const ServicesTab({super.key, required this.business, required this.userRole, this.onOpenTeam});

  /// Abrir una sección desde otro lugar (Primeros pasos, 0.18.35); la pestaña lo atiende
  static final openRequest = ValueNotifier<ServicesSection?>(null);

  @override
  State<ServicesTab> createState() => _ServicesTabState();
}

class _ServicesTabState extends State<ServicesTab> {
  ServicesSection _section = ServicesSection.board;
  bool _migrating = false;

  /// Desde Empleados: de quién se abren las comisiones
  String? _commissionsOf;
  final _actions = ServicesActions();

  /// Recibir o Cobrar abierto al lado de la lista: no se ofrece otro botón principal
  /// Se guarda de qué negocio y sede es: al cambiar, ese formulario ya no existe.
  String? _formAt;
  bool get _formOpen => _formAt != null && _formAt == _boardAt;
  String get _boardAt => '${widget.business?.id}-${BranchRepository.active}-${BranchRepository.instance.viewAll.value}';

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
    ServicesActions.receiveRequest.addListener(_onReceiveRequest);
    ServicesTab.openRequest.addListener(_onOpenRequest);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _onReceiveRequest();
      _onOpenRequest();
    });
  }

  /// «Recibir» desde Inicio: abre Hoy con el formulario. Si ya hay uno abierto, se queda
  void _onReceiveRequest() {
    if (!mounted || !ServicesActions.receiveRequest.value) return;
    ServicesActions.receiveRequest.value = false;
    if (BranchRepository.instance.viewAll.value || widget.business?.serviceType == null) return;
    if (_section != ServicesSection.board) {
      _open(ServicesSection.board);
    } else if (_formOpen) {
      return;
    }
    _actions.send(ServicesAction.receive);
  }

  void _onOpenRequest() {
    final section = ServicesTab.openRequest.value;
    if (!mounted || section == null) return;
    ServicesTab.openRequest.value = null;
    // Sin el tipo de negocio todavía no hay secciones: se queda en escogerlo
    if (widget.business?.serviceType == null) return;
    if (section == ServicesSection.catalog && !_canConfigure) return;
    _open(section);
  }

  @override
  void dispose() {
    BranchRepository.instance.removeListener(_loadCash);
    DataEvents.instance.cashVersion.removeListener(_loadCash);
    ServicesActions.receiveRequest.removeListener(_onReceiveRequest);
    ServicesTab.openRequest.removeListener(_onOpenRequest);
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
    // Servicios es de Pro Servicios (0.18.36). Sin el plan: qué trae o, si ya lo usaba, lo
    // guardado y el cobro de lo abierto
    final locked = ServicesPlan.locked;
    final pro = ProService.instance.status.value.services;
    if (!b.servicesEnabled || b.serviceType == null) {
      // Un negocio recién creado todavía no tiene respuesta de la nube: tampoco tiene plan
      if (!pro) return ServicesPlanPage(business: b);
      return TemplatePicker(business: b, canConfigure: _canConfigure);
    }
    final template = ServiceTemplate.of(b.serviceType);
    final sections = [
      for (final s in ServicesSection.values)
        // Comisiones y catálogo: solo dueño o administrador
        if ((!const {ServicesSection.catalog, ServicesSection.messages}.contains(s) || _canConfigure) &&
            (s != ServicesSection.commissions || _canCommissions) &&
            // Lo que ya se ganó el equipo se puede ver y pagar aunque el plan se venza
            (pro || s != ServicesSection.messages && (locked || s != ServicesSection.commissions)))
          s,
    ];

    final phone = ModuleBottomBar.isPhone(context);
    final showActions = !BranchRepository.instance.viewAll.value && !locked;
    return Scaffold(
      backgroundColor: c.paper,
      bottomNavigationBar: phone && showActions ? _bottomActions(template) : null,
      body: Column(
        children: [
          _header(b, template, sections, phone: phone, showActions: showActions),
          if (locked) ServicesPausedNotice(business: b),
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
                  onFormOpen: (open) => setState(() => _formAt = open ? _boardAt : null),
                  onOpenAttendance: () => _open(ServicesSection.employees),
                ),
              ServicesSection.agenda => AgendaView(
                  key: ValueKey('agenda-${b.id}-$at'),
                  business: b,
                  actions: _actions,
                  onOpenBoard: () => _open(ServicesSection.board),
                ),
              ServicesSection.employees => EmployeesView(
                  key: ValueKey('employees-${b.id}-$at'),
                  business: b,
                  canEdit: _canConfigure,
                  actions: _actions,
                  onOpenCommissions: _canCommissions && (pro || locked)
                      ? (id) {
                          _commissionsOf = id;
                          _open(ServicesSection.commissions);
                        }
                      : null,
                ),
              ServicesSection.history => HistoryView(key: ValueKey('history-${b.id}-$at'), business: b, template: template),
              ServicesSection.commissions => CommissionsView(key: ValueKey('commissions-${b.id}-$at'), business: b, initialStaffId: _commissionsOf),
              ServicesSection.messages => MessagesView(key: ValueKey('messages-${b.id}-$at'), business: b, template: template),
              ServicesSection.catalog => CatalogView(key: ValueKey('catalog-${b.id}-$at'), business: b, template: template, actions: _actions),
                };
              },
            ),
          ),
        ],
      ),
    );
  }

  /// El botón principal de la sección: uno solo, siempre en el mismo sitio (0.18.31). Quien
  /// llega sin cita se recibe en Hoy.
  List<ModuleAction> _primary(ServiceTemplate t) => switch (_section) {
        ServicesSection.board when Permissions.can(widget.userRole, Perm.servicesWork) => [
            ModuleAction('+ Recibir ${t.unit.toLowerCase()}', () => _actions.send(ServicesAction.receive), primary: true),
          ],
        ServicesSection.agenda when Permissions.can(widget.userRole, Perm.appointments) => [
            ModuleAction('+ Agendar cita', () => _actions.send(ServicesAction.newAppointment), primary: true),
          ],
        ServicesSection.employees when _canConfigure => [
            ModuleAction('+ Agregar empleado', () => _actions.send(ServicesAction.addStaff), primary: true),
          ],
        ServicesSection.catalog => [
            ModuleAction('+ Agregar servicio', () => _actions.send(ServicesAction.addService), primary: true),
          ],
        _ => const [],
      };

  void _open(ServicesSection s) => setState(() {
        _section = s;
        _formAt = null;
      });

  /// Celular: el botón principal abajo, siempre a la mano
  Widget? _bottomActions(ServiceTemplate t) {
    final buttons = _primary(t);
    return buttons.isEmpty ? null : ModuleBottomBar(actions: buttons);
  }

  /// «BARBERÍA · Principal · Caja abierta» y las pestañas; en el computador los
  /// botones principales van arriba a la derecha
  Widget _header(Business b, ServiceTemplate t, List<ServicesSection> sections, {required bool phone, required bool showActions}) {
    final branches = BranchRepository.instance;
    final line = [
      b.name.toUpperCase(),
      if (branches.hasBranches) branches.viewAll.value ? 'Todas las sedes' : branches.nameOf(BranchRepository.active),
      // Sin el módulo de Caja no se habla de caja (0.18.30)
      if (b.cashRegisterEnabled && _cashOpen != null) _cashOpen! ? 'Caja abierta' : 'Caja cerrada',
    ].join(' · ');
    return ModuleHeader<ServicesSection>(
      line: line,
      tabs: [for (final s in sections) ModuleTab(s, s.label)],
      underlined: true,
      selected: _section,
      onSelect: (s) {
        _commissionsOf = null;
        _open(s);
      },
      actions: showActions && !phone && !_formOpen ? _primary(t) : const [],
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

  /// «Es otro tipo de negocio»: se muestran todos
  bool _all = false;

  Future<void> _choose(ServiceTemplate t) async {
    setState(() => _saving = true);
    try {
      final n = await ServicesRepository.instance.setupTemplate(widget.business.id, t);
      if (!mounted) return;
      AppToast.showSuccess(
        context,
        n > 0
            ? 'Listo. Agregamos $n servicios de ejemplo: ajusta los precios en Precios.'
            : 'Listo. Ya puedes usar Servicios.',
      );
      // updateBusiness avisa el cambio del negocio activo: la pestaña pasa al tablero
    } catch (e) {
      if (mounted) AppToast.showError(context, 'No se pudo guardar: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _ready(ServiceTemplate t) {
    final examples = t.examples.length;
    return Scaffold(
      backgroundColor: context.colors.paper,
      body: ContentListView(
        padding: const EdgeInsets.all(AppSpace.lg),
        children: [
          AppCard(
            padding: const EdgeInsets.all(AppSpace.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Vamos a preparar tu ${t.label.toLowerCase()}', style: AppText.heading(context)),
                const SizedBox(height: AppSpace.xs),
                Text(
                  '${examples == 0 ? 'Agregas tus servicios y sus precios' : 'Te ponemos $examples servicios de ejemplo con precios. Los cambias cuando quieras'} en Precios.',
                  style: AppText.body(context, color: context.colors.inkMuted),
                ),
                const SizedBox(height: AppSpace.lg),
                Wrap(
                  spacing: AppSpace.sm,
                  runSpacing: AppSpace.sm,
                  children: [
                    FilledButton(onPressed: _saving ? null : () => _choose(t), child: Text(_saving ? 'Preparando…' : 'Empezar')),
                    TextButton(onPressed: _saving ? null : () => setState(() => _all = true), child: const Text('Es otro tipo de negocio')),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final suggested = ServiceTemplate.suggestedFor(widget.business.icon);
    // Ya lo dijo al crear el negocio: no se vuelve a preguntar (0.18.35). No se hace solo,
    // porque después no hay dónde cambiar el tipo
    if (suggested != null && widget.canConfigure && !_all) return _ready(suggested);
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
                      'Después los cambias en Precios.'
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
