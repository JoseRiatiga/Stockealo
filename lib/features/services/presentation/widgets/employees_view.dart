import 'package:flutter/material.dart';

import '../../../../core/services/data_events.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/business_clock.dart';
import '../../../../core/utils/clock_text.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/data/business_repository.dart';
import '../../../business/models/business.dart';
import '../../../pro/data/pro_service.dart';
import '../../data/commissions_repository.dart';
import '../../data/service_board.dart';
import '../../data/services_repository.dart';
import '../../data/services_sync.dart';
import '../../models/commission_models.dart';
import '../../models/service_models.dart';
import '../../models/work_schedule.dart';
import 'order_tag.dart';
import 'schedule_editor.dart';
import 'services_actions.dart';
import 'split_view.dart';
import 'staff_section.dart';

/// Servicios › Empleados (0.18.31): quién vino hoy, con un toque, y al lado lo de cada
/// persona: qué hace ahora, sus servicios, su horario y lo que se le debe. Se agregan aquí
/// mismo (la misma hoja de Ajustes › Equipo).
class EmployeesView extends StatefulWidget {
  final Business business;

  /// Dueño o administrador: agrega personas y cambia horarios y límites
  final bool canEdit;

  /// Lleva a las comisiones de esa persona; null = no las puede ver
  final ValueChanged<String>? onOpenCommissions;


  /// «+ Agregar empleado» está en la pestaña Servicios y llega por aquí
  final ServicesActions? actions;

  const EmployeesView(
      {super.key, required this.business, this.canEdit = false, this.onOpenCommissions, this.actions});

  @override
  State<EmployeesView> createState() => _EmployeesViewState();
}

class _EmployeesViewState extends State<EmployeesView> {
  final _repo = ServicesRepository.instance;

  /// Avisa al detalle del celular que los datos cambiaron
  final _changed = ValueNotifier<int>(0);
  ServiceBoard? _board;
  Map<String, StaffEarnings> _today = const {};
  Map<String, StaffEarnings> _pending = const {};
  bool _busy = false;
  String? _selectedId;

  late final ServiceTemplate _t = ServiceTemplate.of(widget.business.serviceType);
  bool get _pro => ProService.instance.status.value.services;

  @override
  void initState() {
    super.initState();
    widget.actions?.addListener(_onAction);
    DataEvents.instance.servicesVersion.addListener(_onRemote);
    _load();
  }

  @override
  void dispose() {
    widget.actions?.removeListener(_onAction);
    DataEvents.instance.servicesVersion.removeListener(_onRemote);
    _changed.dispose();
    super.dispose();
  }

  /// Otro equipo marcó una llegada o movió un trabajo (0.18.33)
  void _onRemote() {
    if (mounted && !_busy) _load();
  }

  Future<void> _refresh() async {
    await ServicesSync.instance.pull(widget.business.id);
    if (mounted) await _load();
  }

  void _onAction() {
    if (mounted && (widget.actions?.take(ServicesAction.addStaff) ?? false)) _edit();
  }

  Future<void> _load() async {
    final id = widget.business.id;
    final board = await _repo.loadBoard(id);
    final now = appNow();
    final commissions = CommissionsRepository.instance;
    final earned = await commissions.earnedBetween(id, DateTime(now.year, now.month, now.day), now.add(const Duration(seconds: 1)));
    final pending = widget.onOpenCommissions == null ? const <StaffEarnings>[] : await commissions.pending(id);
    if (!mounted) return;
    setState(() {
      _board = board;
      _today = {for (final e in earned) e.staffId: e};
      _pending = {for (final e in pending) e.staffId: e};
    });
    _changed.value++;
  }

  void _setBusy(bool value) {
    if (!mounted) return;
    setState(() => _busy = value);
    _changed.value++;
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    _setBusy(true);
    try {
      await action();
    } on StateError catch (e) {
      if (mounted) AppToast.showWarning(context, e.message);
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e');
    } finally {
      if (mounted) await _load();
      _setBusy(false);
    }
  }

  Future<void> _editGlobalSchedule(WorkSchedule? current) async {
    final picked = await ScheduleEditor.show(
      context,
      title: 'Horario del negocio',
      subtitle: 'Vale para todos los empleados que no tengan un horario propio. Fuera de turno solo se avisa.',
      initial: current,
    );
    if (picked == null || !mounted) return;
    await _run(() async {
      await BusinessRepository.instance
          .updateBusiness(id: widget.business.id, servicesSchedule: picked.isEmpty ? '' : picked.encode());
    });
  }

  Future<void> _edit([StaffMember? person]) async {
    if (await StaffEditor.show(context, business: widget.business, person: person)) await _load();
  }

  static bool _here(StaffState s) => s == StaffState.available || s == StaffState.busy || s == StaffState.paused;

  /// El interruptor: vino, o ya no está
  void _toggle(ServiceBoard board, String staffId, bool on) => _run(() => on
      ? _repo.markArrived(widget.business.id, staffId)
      : _repo.markLeft(widget.business.id, staffId, board: board));

  /// «Lavando MNB307», «Libre ahora», «No ha llegado»
  (String, Color, Color) _status(ServiceBoard board, String staffId) {
    final c = context.colors;
    final active = board.activeLinesOf(staffId);
    if (active.isNotEmpty) {
      return ('${_t.inProgress} ${{for (final r in active) r.order.title}.join(' y ')}', c.info, c.infoSoft);
    }
    return switch (board.stateOf(staffId)) {
      StaffState.available || StaffState.busy => ('Libre ahora', c.success, c.successSoft),
      StaffState.paused => ('En pausa', c.warning, c.warningSoft),
      StaffState.left => ('Ya se fue', c.inkMuted, c.surfaceMuted),
      StaffState.absent => ('No vino hoy', c.inkMuted, c.surfaceMuted),
      StaffState.notMarked => ('No ha llegado', c.inkMuted, c.surfaceMuted),
    };
  }

  Widget _switch(ServiceBoard board, StaffMember s) => Semantics(
        label: '${s.name} vino hoy',
        child: Switch(
          value: _here(board.stateOf(s.id)),
          onChanged: _busy ? null : (on) => _toggle(board, s.id, on),
        ),
      );

  void _open(StaffMember s, bool wide) {
    setState(() => _selectedId = s.id);
    if (wide) return;
    DetailPage.open(
      context,
      DetailPage(
        title: s.name,
        refresh: _changed,
        children: (ctx) => _board?.staffOf(s.id) == null ? const [] : _detail(ctx, _board!, _board!.staffOf(s.id)!, page: true),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SplitView(
        onRefresh: _refresh,
        builder: (context, wide) {
          final board = _board;
          if (board == null) {
            return const [Padding(padding: EdgeInsets.all(AppSpace.xl), child: Center(child: CircularProgressIndicator()))];
          }
          final people = board.staff.where((s) => s.isActive).toList();
          if (people.isEmpty) {
            return [
              EmptyList(
                'Aún no hay empleados',
                detail: widget.canEdit
                    ? 'Toca «Agregar empleado» para empezar.'
                    : 'El dueño o un administrador los agrega aquí.',
                action: widget.canEdit && widget.actions == null
                    ? FilledButton(onPressed: _edit, child: const Text('Agregar empleado'))
                    : null,
              ),
              ..._settings(board),
            ];
          }
          final selected = people.where((s) => s.id == _selectedId).firstOrNull ?? people.first;
          return [
            SplitView.columns(
              wide: wide,
              list: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ListCard(
                    children: [
                      GroupTitle('Quién vino hoy', '${people.where((s) => _here(board.stateOf(s.id))).length} de ${people.length}'),
                      for (final s in people) _person(board, s, selected: wide && s.id == selected.id, wide: wide),
                    ],
                  ),
                  ..._settings(board),
                ],
              ),
              detail: () => _detail(context, board, selected),
            ),
          ];
        },
      );

  Widget _person(ServiceBoard board, StaffMember s, {required bool selected, required bool wide}) {
    final (text, color, soft) = _status(board, s.id);
    final warning = board.shiftWarning(s.id, appNow());
    return SplitRow(
      leading: PersonTag(name: s.name, background: soft, color: color),
      title: s.name,
      // Quien va tarde o sigue fuera de turno se nota en la lista
      subtitle: warning == null ? text : (board.stateOf(s.id) == StaffState.notMarked ? warning : '$text · $warning'),
      subtitleColor: warning == null ? color : context.colors.warning,
      trailing: _switch(board, s),
      selected: selected,
      onTap: () => _open(s, wide),
    );
  }

  /// Lo que vale para todos: horario del negocio y cuántos servicios a la vez
  List<Widget> _settings(ServiceBoard board) {
    if (!_pro) return const [];
    final multi = board.maxPerStaff == null;
    final schedule = board.globalSchedule;
    Widget card(String title, String detail, Widget? action) => Padding(
          padding: const EdgeInsets.only(top: AppSpace.md),
          child: AppCard(
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: AppText.bodyLarge(context, weight: FontWeight.w600)),
                      Text(detail, style: AppText.small(context)),
                    ],
                  ),
                ),
                if (action != null) ...[const SizedBox(width: AppSpace.md), action],
              ],
            ),
          ),
        );
    return [
      if (widget.canEdit || schedule != null)
        card(
          'Horario del negocio',
          schedule?.describe() ?? 'Ponlo para saber quién llega tarde o sigue fuera de turno.',
          widget.canEdit
              ? OutlinedButton(
                  onPressed: _busy ? null : () => _editGlobalSchedule(schedule),
                  child: Text(schedule == null ? 'Poner' : 'Cambiar'),
                )
              : null,
        ),
      if (widget.canEdit)
        card(
          'Más de dos servicios a la vez',
          multi
              ? 'Encendido: cada empleado puede tener los que haga falta.'
              : 'Apagado: máximo ${ServiceBoard.defaultMax} por empleado.',
          Semantics(
            label: 'Más de dos servicios a la vez',
            child: Switch(value: multi, onChanged: _busy ? null : (v) => _run(() => _repo.setMultipleServices(widget.business.id, v))),
          ),
        ),
    ];
  }

  /// Todo lo de una persona
  List<Widget> _detail(BuildContext context, ServiceBoard board, StaffMember s, {bool page = false}) {
    final c = context.colors;
    final id = widget.business.id;
    final state = board.stateOf(s.id);
    final a = board.attendance[s.id];
    final idle = board.activeLinesOf(s.id).isEmpty;
    final (status, color, soft) = _status(board, s.id);
    final now = appNow();
    final warning = board.shiftWarning(s.id, now);
    final times = [
      if (a?.arrivedAt != null) 'Llegó a ${atClockText(a!.arrivedAt!)}',
      if (a?.leftAt != null) 'salió a ${atClockText(a!.leftAt!)}',
    ].join(', ');

    final own = WorkSchedule.decode(s.schedule);
    final schedule = board.scheduleOf(s.id);
    final today = schedule?.on(now);
    final hasSchedule = schedule != null && !schedule.isEmpty;

    final earned = _today[s.id];
    final pending = _pending[s.id];
    final balance = pending == null ? null : CommissionsRepository.balanceFor(s, pending);
    final services = [for (final sv in board.services) if (sv.isActive && sv.doneBy(s.id)) sv];

    // Cerrar antes de ir a otra pestaña: en el celular el detalle está encima
    void go(VoidCallback open) {
      if (page) Navigator.of(context).pop();
      open();
    }

    return [
      AppCard(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                PersonTag(name: s.name, size: 52, background: soft, color: color),
                const SizedBox(width: AppSpace.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(s.name, style: AppText.heading(context)),
                      Text(status, style: AppText.body(context, weight: FontWeight.w600, color: color)),
                      if (times.isNotEmpty) Text(times, style: AppText.small(context)),
                    ],
                  ),
                ),
                if (page) _switch(board, s),
              ],
            ),
            if (warning != null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.md),
                child: Text(warning, style: AppText.body(context, weight: FontWeight.w600, color: c.warning)),
              ),
            if (idle && state != StaffState.absent || widget.canEdit) ...[
              const SizedBox(height: AppSpace.md),
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.sm,
                children: [
                  if (idle && _here(state))
                    OutlinedButton(
                      onPressed: _busy ? null : () => _run(() => _repo.togglePause(id, s.id, board: board)),
                      child: Text(state == StaffState.paused ? 'Terminar pausa' : 'Pausa'),
                    ),
                  if (state == StaffState.notMarked || state == StaffState.left)
                    OutlinedButton(
                      onPressed: _busy ? null : () => _run(() => _repo.markAbsent(id, s.id, board: board)),
                      child: const Text('No vino'),
                    ),
                  if (widget.canEdit) OutlinedButton(onPressed: () => _edit(s), child: const Text('Editar datos')),
                ],
              ),
            ],
            const SizedBox(height: AppSpace.lg),
            Divider(height: 1, color: c.line),
            DetailLine(
              label: 'Hoy',
              value: earned == null
                  ? 'Sin servicios cobrados todavía'
                  : '${earned.services} ${earned.services == 1 ? 'servicio' : 'servicios'}'
                      // «Ver lo ganado hoy» (0.18.35): apagado, solo cuántos hizo
                      '${!Permissions.mine(Perm.myCommissions) ? '' : ' · ${s.rentsChair ? 'le toca' : 'comisión'} ${CurrencyFormatter.format(earned.commissions)}'
                          '${earned.tips > 0 ? ' · propinas ${CurrencyFormatter.format(earned.tips)}' : ''}'}',
            ),
            if (widget.onOpenCommissions != null) ...[
              Divider(height: 1, color: c.line),
              DetailLine(
                label: balance?.owes ?? false ? 'Te debe' : (s.rentsChair ? 'Por pagarle' : 'Comisiones sin pagar'),
                value: CurrencyFormatter.format((balance?.balance ?? 0).abs()),
                action: OutlinedButton(
                  onPressed: () => go(() => widget.onOpenCommissions!(s.id)),
                  child: const Text('Ver comisiones'),
                ),
              ),
            ],
            if (_pro) ...[
              Divider(height: 1, color: c.line),
              DetailLine(
                label: own == null ? 'Horario' : 'Horario propio',
                value: !hasSchedule
                    ? 'Sin horario'
                    : '${own == null ? 'El mismo del negocio' : own.describe()}\n'
                        '${today == null ? 'Hoy descansa' : 'Hoy: ${today.label}'}',
                action: widget.canEdit ? OutlinedButton(onPressed: () => _edit(s), child: const Text('Cambiar')) : null,
              ),
            ],
            Divider(height: 1, color: c.line),
            const SizedBox(height: AppSpace.md),
            Text('Qué servicios hace', style: AppText.small(context)),
            const SizedBox(height: AppSpace.sm),
            if (services.isEmpty)
              Text('Ninguno todavía', style: AppText.bodyLarge(context, weight: FontWeight.w600))
            else
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.sm,
                children: [
                  for (final sv in services)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
                      decoration: BoxDecoration(color: c.surfaceMuted, borderRadius: BorderRadius.circular(AppRadius.control)),
                      child: Text(sv.name, style: AppText.small(context, weight: FontWeight.w600, color: c.ink)),
                    ),
                ],
              ),
            if (widget.canEdit) ...[
              const SizedBox(height: AppSpace.md),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(onPressed: () => _edit(s), child: const Text('Cambiar servicios')),
              ),
            ],
          ],
        ),
      ),
    ];
  }
}
