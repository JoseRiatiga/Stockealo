import 'dart:math' as math;

import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/business_clock.dart';
import '../../../business/models/ticket_info.dart';
import '../../../store/data/online_store_service.dart';
import 'package:flutter/material.dart';
import '../../../../core/utils/clock_text.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/app_time_picker.dart';
import '../../../../core/design/danger_button.dart';
import '../../../../core/design/status_pill.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/models/business.dart';
import '../../data/appointments_repository.dart';
import '../../data/services_repository.dart';
import '../../models/appointment.dart';
import '../../models/service_models.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/permissions/permission_guard.dart';
import 'order_tag.dart';
import 'service_picker_sheet.dart';
import 'services_plan.dart';
import 'services_actions.dart';
import 'split_view.dart';
import '../../models/work_schedule.dart';

/// Servicios › Agenda (0.14.0): las citas del día por hora. Se agendan aquí o llegan
/// como reserva en línea; cuando el cliente llega, la cita pasa al tablero.
class AgendaView extends StatefulWidget {
  final Business business;

  /// Lleva al tablero (después de «Llegó»)
  final VoidCallback? onOpenBoard;

  /// Día que se abre (para pruebas); null = hoy
  final DateTime? initialDay;

  /// Rediseño 0.18.15: «+ Agendar cita» está en la pestaña Servicios y llega por aquí.
  /// Sin esto, la Agenda muestra su propio botón.
  final ServicesActions? actions;

  const AgendaView({super.key, required this.business, this.onOpenBoard, this.initialDay, this.actions});

  /// Las horas que muestra la Agenda un día (0.18.15): del horario del negocio o de
  /// los empleados (la más temprana a la más tarde); sin horario, de 8 a. m. a 6 p. m.
  /// Siempre caben las citas del día. Devuelve [desde, hasta) en horas enteras.
  static (int, int) hourRange(Iterable<WorkSchedule?> schedules, DateTime day, Iterable<Appointment> list) {
    var from = 24 * 60, to = 0;
    for (final s in schedules) {
      final shift = s?.on(day);
      if (shift == null) continue;
      if (shift.start < from) from = shift.start;
      if (shift.end > to) to = shift.end;
    }
    if (to <= from) (from, to) = (8 * 60, 18 * 60);
    for (final a in list) {
      final start = a.startsAt.hour * 60 + a.startsAt.minute;
      final end = start + a.durationMin;
      if (start < from) from = start;
      if (end > to) to = end;
    }
    return (from ~/ 60, ((to + 59) ~/ 60).clamp(from ~/ 60 + 1, 24));
  }

  /// La primera de [freeHours] (0.18.27); null si no queda ninguna o ese día no se abre
  static DateTime? freeHour(
    DateTime day, {
    required DateTime now,
    required WorkSchedule? business,
    required Map<String, WorkSchedule?> staff,
    required Iterable<Appointment> list,
    String? only,
  }) =>
      freeHours(day, now: now, business: business, staff: staff, list: list, only: only).firstOrNull;

  /// Las horas libres de [day] para proponer en «Agendar cita» (0.18.27): dentro del
  /// horario, sin el almuerzo, que no hayan empezado y con alguien desocupado.
  ///
  /// El horario propio de un empleado reemplaza al del negocio; sin ninguno, de 8 a 6.
  /// [only]: solo esa persona.
  static Iterable<DateTime> freeHours(
    DateTime day, {
    required DateTime now,
    required WorkSchedule? business,
    required Map<String, WorkSchedule?> staff,
    required Iterable<Appointment> list,
    String? only,
  }) sync* {
    ShiftTime? shiftOf(WorkSchedule? own) {
      final schedule = [own, business].where((s) => s != null && !s.isEmpty).firstOrNull;
      return schedule == null ? const ShiftTime(480, 1080) : schedule.on(day);
    }

    // Sin empleados creados, el negocio atiende de a uno
    final shifts = <String?, ShiftTime?>{
      if (staff.isEmpty) null: shiftOf(null),
      for (final e in staff.entries)
        if (only == null || e.key == only) e.key: shiftOf(e.value),
    };
    for (var h = 0; h < 24; h++) {
      final at = DateTime(day.year, day.month, day.day, h);
      if (at.isBefore(now)) continue;
      final end = at.add(const Duration(hours: 1));
      final busy = [
        for (final a in list)
          if (a.isOpen && a.startsAt.isBefore(end) && a.endsAt.isAfter(at)) staff.containsKey(a.staffId) ? a.staffId : null,
      ];
      final from = h * 60, to = from + 60;
      final free = [
        for (final MapEntry(key: id, value: s) in shifts.entries)
          if (s != null &&
              s.start <= from &&
              to <= s.end &&
              (!s.hasBreak || to <= s.breakStart! || s.breakEnd! <= from) &&
              (id == null || !busy.contains(id)))
            id,
      ];
      // Una cita sin empleado ocupa a cualquiera de los que están libres
      final loose = only == null ? busy.where((id) => id == null).length : 0;
      if (free.length > loose) yield at;
    }
  }

  @override
  State<AgendaView> createState() => _AgendaViewState();
}

class _AgendaViewState extends State<AgendaView> {
  final _repo = AppointmentsRepository.instance;
  late DateTime _day = widget.initialDay ?? appNow();
  late final ServiceTemplate _template = ServiceTemplate.of(widget.business.serviceType);
  List<Appointment>? _list;
  Map<String, StaffMember> _staff = const {};
  WorkSchedule? _businessSchedule;
  bool _busy = false;
  int _request = 0;

  /// Las citas de la semana que se ve, por día (sin las canceladas)
  Map<DateTime, int> _week = const {};
  Map<String, ShopService> _catalog = const {};

  /// Computador, en la lista: la cita que se ve a la derecha
  String? _selectedId;

  /// «Ya llegaron» abierto
  bool _showArrived = false;

  /// Con placa o serial (lavadero, taller) importa el orden de llegada: lista y detalle. Donde
  /// se atiende a personas, cada empleado tiene su columna con las horas (0.18.31).
  bool get _byPerson => !_template.usesIdentifier;

  /// Filtro por empleado (boceto 0.18.15); null = todos
  String? _only;

  static final _dayFmt = DateFormat("EEEE d 'de' MMMM", 'es_CO');
  static final _hour = DateFormat('h:mm a', 'es_CO');

  @override
  void initState() {
    super.initState();
    widget.actions?.addListener(_onAction);
    _load();
  }

  @override
  void dispose() {
    widget.actions?.removeListener(_onAction);
    super.dispose();
  }

  void _onAction() {
    if (mounted && (widget.actions?.take(ServicesAction.newAppointment) ?? false)) _new();
  }

  Future<void> _load() async {
    final request = ++_request;
    final day = DateUtils.dateOnly(_day);
    final monday = DateTime(day.year, day.month, day.day - day.weekday + 1);
    final week = await _repo.between(widget.business.id, monday, DateTime(monday.year, monday.month, monday.day + 7));
    final repo = ServicesRepository.instance;
    final catalog = await repo.servicesHere(widget.business.id, includeInactive: true);
    final staff = (await repo.getStaff(widget.business.id)).where((s) => s.isActive);
    final schedule = await repo.globalSchedule(widget.business.id);
    // Se tocó otro día mientras cargaba: manda el último
    if (!mounted || request != _request) return;
    setState(() {
      _list = [for (final a in week) if (DateUtils.isSameDay(a.startsAt, day)) a];
      _week = {};
      for (final a in week.where(_counts)) {
        final d = DateUtils.dateOnly(a.startsAt);
        _week[d] = (_week[d] ?? 0) + 1;
      }
      _catalog = {for (final s in catalog) s.id: s};
      _staff = {for (final s in staff) s.id: s};
      _businessSchedule = schedule;
      if (_only != null && !_staff.containsKey(_only)) _only = null;
    });
  }

  /// Se hizo o se va a hacer
  static bool _counts(Appointment a) => a.status != Appointment.cancelled && a.status != Appointment.noShow;

  void _goTo(DateTime day) {
    setState(() {
      _day = day;
      _list = null;
      _selectedId = null;
    });
    _load();
  }

  void _moveWeek(int weeks) => _goTo(DateTime(_day.year, _day.month, _day.day + 7 * weeks));

  Future<void> _pickDay() async {
    final now = appNow();
    final picked = await showDatePicker(
      context: context,
      initialDate: _day,
      firstDate: now.subtract(const Duration(days: 365)),
      lastDate: now.add(const Duration(days: 365)),
    );
    if (picked != null) _goTo(picked);
  }

  /// La hora que propone «Agendar cita»: la primera libre del día que se está viendo; si ya
  /// no queda, la del siguiente día que se abra (0.18.27)
  Future<DateTime> _proposed() async {
    final now = appNow();
    final today = DateTime(now.year, now.month, now.day);
    final viewed = DateTime(_day.year, _day.month, _day.day);
    final first = viewed.isBefore(today) ? today : viewed;
    final staff = _schedules;
    for (var i = 0; i < 31; i++) {
      final day = DateTime(first.year, first.month, first.day + i);
      final at = AgendaView.freeHour(day,
          now: now, business: _businessSchedule, staff: staff, list: await _repo.forDay(widget.business.id, day), only: _only);
      if (at != null) return at;
    }
    return DateTime(now.year, now.month, now.day, now.hour + 1);
  }

  Map<String, WorkSchedule?> get _schedules => {for (final s in _staff.values) s.id: WorkSchedule.decode(s.schedule)};

  /// Las horas libres del día que se ve
  List<DateTime> get _free => AgendaView.freeHours(DateUtils.dateOnly(_day),
          now: appNow(), business: _businessSchedule, staff: _schedules, list: _list ?? const [], only: _only)
      .toList();

  /// «Agendar en un espacio libre»: se elige la hora y se abre la cita
  Future<void> _pickFree() async {
    final hours = _free;
    final at = await AppSidePanel.show<DateTime>(
      context: context,
      title: '¿A qué hora?',
      subtitle: 'Horas libres del ${_dayFmt.format(_day)}',
      builder: (ctx) => ChoicePills<DateTime>(
        options: {for (final h in hours) h: clockText(h)},
        value: null,
        onChanged: (h) => Navigator.pop(ctx, h),
      ),
    );
    if (at != null && mounted) await _new(at: at);
  }

  /// Nueva cita: a la hora que se tocó o la que se propone
  Future<void> _new({DateTime? at, String? staffId}) async {
    if (!PermissionGuard.check(context, Perm.appointments)) return;
    if (!await ServicesPlan.ensure(context, widget.business) || !mounted) return;
    final start = at ?? await _proposed();
    if (!mounted) return;
    final saved = await AppointmentEditor.show(context, business: widget.business, startsAt: start, staffId: staffId ?? _only);
    if (saved == null || !mounted) return;
    // Quedó para otro día: la Agenda pasa a ese día y la cita se ve
    if (!DateUtils.isSameDay(saved, _day)) return _goTo(saved);
    await _load();
  }

  Future<void> _run(Future<void> Function() action, {String? done}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted && done != null) AppToast.showSuccess(context, done);
    } on StateError catch (e) {
      if (mounted) AppToast.showWarning(context, e.message);
    } finally {
      await _load();
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Agregar, quitar o cambiar servicios antes de que llegue (0.18.15): nombres y
  /// duración se recalculan; si ahora se cruza con otra cita, se avisa
  Future<void> _changeServices(Appointment a) async {
    if (!PermissionGuard.check(context, Perm.appointments)) return;
    final pick = await ServicePickerSheet.show(
      context,
      businessId: widget.business.id,
      template: _template,
      title: 'Servicios de ${a.customerName}',
      subtitle: 'El precio se cobra cuando llegue.',
      selected: a.serviceIds.toSet(),
      allowEmpty: true,
      showKinds: false,
    );
    if (pick == null || !mounted) return;
    final updated = AppointmentsRepository.withServices(a, pick.services);
    final clash = await _repo.conflictWith(updated);
    if (clash != null && mounted) {
      final ok = await AppDialog.confirm(
        context: context,
        title: 'Ahora se cruza con otra cita',
        message: '${clash.customerName} tiene cita a las ${clockText(clash.startsAt)} con la misma persona. ¿La guardas igual?',
        confirmText: 'Guardar igual',
      );
      if (!ok) return;
    }
    await _run(() => _repo.save(updated), done: 'Servicios cambiados.');
  }

  /// Mover la cita a otro día u hora (0.18.31). Al cliente se le avisa con «Recordar».
  Future<void> _reschedule(Appointment a) async {
    if (!PermissionGuard.check(context, Perm.appointments)) return;
    final now = appNow();
    final today = DateUtils.dateOnly(now);
    final day = await showDatePicker(
      context: context,
      initialDate: a.startsAt.isBefore(today) ? today : a.startsAt,
      firstDate: today,
      lastDate: today.add(const Duration(days: 365)),
    );
    if (day == null || !mounted) return;
    final time = await showAppTimePicker(context, initialTime: TimeOfDay.fromDateTime(a.startsAt), helpText: '¿A qué hora queda?');
    if (time == null || !mounted) return;
    final updated = a.copyWith(startsAt: DateTime(day.year, day.month, day.day, time.hour, time.minute));
    if (updated.startsAt.isBefore(now)) return AppToast.showWarning(context, 'Esa hora ya pasó. Elige otra.');
    final clash = await _repo.conflictWith(updated);
    if (clash != null && mounted) {
      final ok = await AppDialog.confirm(
        context: context,
        title: 'Se cruza con otra cita',
        message: '${clash.customerName} tiene cita a ${atClockText(clash.startsAt)} con la misma persona. ¿La mueves igual?',
        confirmText: 'Mover igual',
      );
      if (!ok) return;
    }
    await _run(() => _repo.save(updated),
        done: 'Cita movida al ${_dayFmt.format(updated.startsAt)}, ${clockText(updated.startsAt)}.');
    if (mounted && !DateUtils.isSameDay(updated.startsAt, _day)) _goTo(updated.startsAt);
  }

  /// Llegó: si la cita no tiene servicios (o en el salón, que se elige el largo), se
  /// eligen aquí antes de pasarla al tablero. Con vehículos o equipos se piden siempre la
  /// placa y el tipo (0.18.32): sin el tipo se cobraba un precio que no era
  Future<void> _arrive(Appointment a) async {
    if (!PermissionGuard.check(context, Perm.servicesWork)) return;
    final known = await _repo.servicesOf(a);
    if (!mounted) return;
    ServicePick? pick;
    final vehicle = _template.usesIdentifier || _template.kindsRequired;
    WorkOrder? last;
    if (vehicle && ServicesRepository.samePhone(a.customerPhone ?? '').length >= 7) {
      // Lo de su última visita queda puesto y se puede cambiar
      final visits = await ServicesRepository.instance.exactVisits(widget.business.id, phone: a.customerPhone);
      last = visits.where((o) => (o.plate ?? '').isNotEmpty).firstOrNull;
      if (!mounted) return;
    }
    final lengths = _template.usesVehicleKinds && !_template.kindsAreVehicles && known.any((s) => s.prices.isNotEmpty);
    if (known.isEmpty || lengths || vehicle) {
      pick = await ServicePickerSheet.show(
        context,
        businessId: widget.business.id,
        template: _template,
        title: '${a.customerName} llegó',
        subtitle: known.isEmpty
            ? 'Elige los servicios que se va a hacer.'
            : vehicle
                ? (last == null
                    ? 'Revisa antes de pasarlo a Hoy.'
                    : 'Pusimos lo de su última visita. Cámbialo si trajo otro.')
                : 'Elige el largo para cobrar el precio que es.',
        askIdentifier: _template.usesIdentifier,
        plate: last?.plate,
        kind: last != null && _template.vehicleKinds.any((k) => k.code == last!.vehicleKind) ? last.vehicleKind : null,
        selected: {for (final s in known) s.id},
        action: 'Pasar a Hoy',
      );
      if (pick == null || !mounted) return;
    }
    await _run(() async {
      await _repo.arrive(a, services: pick?.services, kind: pick?.kind, plate: pick?.plate);
      widget.onOpenBoard?.call();
    }, done: '${a.customerName} pasó a Hoy.');
  }

  /// Recordatorio por WhatsApp con la hora de la cita
  Future<void> _remind(Appointment a) async {
    final phone = (a.customerPhone ?? '').replaceAll(RegExp(r'[^0-9]'), '');
    if (phone.isEmpty) return;
    // Con la dirección y el enlace para llegar (0.16.9)
    final address = TicketInfo.of(widget.business).address;
    final text = 'Hola ${a.customerName.split(' ').first}, te recordamos tu cita en ${widget.business.name} '
        'el ${_dayFmt.format(a.startsAt)} a las ${_hour.format(a.startsAt)}'
        '${a.serviceIds.isEmpty ? '' : ' (${a.serviceNames})'}. ¡Te esperamos!'
        '${address == null ? '' : '\nDirección: $address\nCómo llegar: ${PublicStore.mapsUrl(address, businessName: widget.business.name)}'}';
    final number = phone.length == 10 ? '57$phone' : phone;
    await launchUrl(Uri.parse('https://wa.me/$number?text=${Uri.encodeComponent(text)}'), mode: LaunchMode.externalApplication);
  }

  List<Appointment> get _shown => [
        for (final a in _list ?? const <Appointment>[])
          if (_only == null || a.staffId == _only) a,
      ];

  @override
  Widget build(BuildContext context) => SplitView(
        onRefresh: _load,
        builder: (context, wide) {
          final list = _list;
          final grid = wide && _byPerson && _staff.isNotEmpty;
          return [
            _weekHeader(wide),
            const SizedBox(height: AppSpace.sm),
            _weekStrip(wide),
            if (widget.actions == null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.md),
                child: FilledButton(onPressed: _new, child: const Text('Agendar cita')),
              ),
            const SizedBox(height: AppSpace.lg),
            if (_staff.length > 1 && !grid) ...[
              ChoicePills<String>(
                options: {'': 'Todos', for (final s in _staff.values) s.id: s.name.split(' ').first},
                value: _only ?? '',
                onChanged: (id) => setState(() => _only = id.isEmpty ? null : id),
              ),
              const SizedBox(height: AppSpace.lg),
            ],
            if (list == null)
              const Padding(padding: EdgeInsets.all(AppSpace.xl), child: Center(child: CircularProgressIndicator()))
            else if (grid) ...[
              _columns(list.where(_counts).toList()),
              if (!list.every(_counts)) ...[
                const SizedBox(height: AppSpace.lg),
                ListCard(children: _lost(list, wide: true, select: false)),
              ],
            ] else
              // Sin citas no hay detalle: el aviso va centrado
              SplitView.columns(wide: wide && _shown.isNotEmpty, list: _agendaList(wide), detail: () => _selectedDetail(context)),
          ];
        },
      );

  /// «Hoy, martes 29 de diciembre» (tocar para ir a otra fecha) y las flechas de semana
  Widget _weekHeader(bool wide) {
    final today = DateUtils.isSameDay(_day, appNow());
    // En el celular el día de la semana ya se ve en la tira
    final text = (wide ? _dayFmt : DateFormat("d 'de' MMMM", 'es_CO')).format(_day);
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: InkWell(
              onTap: _pickDay,
              borderRadius: BorderRadius.circular(AppRadius.control),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.sm, horizontal: AppSpace.xs),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(today ? 'Hoy, $text' : '${text[0].toUpperCase()}${text.substring(1)}',
                          maxLines: 2, overflow: TextOverflow.ellipsis, style: AppText.title(context)),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Icon(Icons.calendar_today_outlined, size: 18, color: context.colors.inkMuted),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (!today) TextButton(onPressed: () => _goTo(appNow()), child: const Text('Hoy')),
        IconButton(tooltip: 'Semana anterior', onPressed: () => _moveWeek(-1), icon: const Icon(Icons.chevron_left_outlined)),
        IconButton(tooltip: 'Semana siguiente', onPressed: () => _moveWeek(1), icon: const Icon(Icons.chevron_right_outlined)),
      ],
    );
  }

  /// Los siete días con cuántas citas tiene cada uno
  Widget _weekStrip(bool wide) {
    final c = context.colors;
    final monday = DateTime(_day.year, _day.month, _day.day - _day.weekday + 1);
    return Row(
      children: [
        for (var i = 0; i < 7; i++) ...[
          if (i > 0) SizedBox(width: wide ? AppSpace.md : AppSpace.xs),
          Expanded(
            child: Builder(builder: (context) {
              final day = DateTime(monday.year, monday.month, monday.day + i);
              final on = DateUtils.isSameDay(day, _day);
              final n = _week[day] ?? 0;
              final ink = on ? c.surface : c.ink;
              Widget line(String text, TextStyle style) => FittedBox(fit: BoxFit.scaleDown, child: Text(text, style: style));
              return Semantics(
                button: true,
                selected: on,
                label: '${_dayFmt.format(day)}, ${n == 0 ? 'libre' : '$n ${n == 1 ? 'cita' : 'citas'}'}',
                excludeSemantics: true,
                child: Material(
                  key: ValueKey('agenda-day-${day.day}'),
                  color: on ? c.ink : c.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.control),
                    side: BorderSide(color: on ? c.ink : (DateUtils.isSameDay(day, appNow()) ? c.lineStrong : c.line)),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _goTo(day),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: AppSpace.sm, horizontal: 2),
                      child: Column(
                        children: [
                          line(WorkSchedule.dayNames[i], AppText.small(context, color: ink)),
                          line('${day.day}', AppText.amount(context, size: AppText.sizeHeading, color: ink)),
                          line(n == 0 ? 'libre' : (wide ? '$n ${n == 1 ? 'cita' : 'citas'}' : '$n'),
                              AppText.caption(context, color: on ? c.surface : c.inkMuted)),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ],
      ],
    );
  }

  static String _many(int n) => '$n ${n == 1 ? 'cita' : 'citas'}';

  /// La lista del día: mañana y tarde, o (atendiendo personas, hoy) lo que falta
  Widget _agendaList(bool wide) {
    final shown = _shown;
    final alive = shown.where(_counts).toList();
    final today = DateUtils.isSameDay(_day, appNow());
    final arrived = [for (final a in alive) if (!a.isOpen) a];
    final free = _free.isNotEmpty;
    final groups = <(String, List<Appointment>)>[
      if (_byPerson && today)
        ('Siguen hoy', [for (final a in alive) if (a.isOpen) a])
      else ...[
        ('Mañana', [for (final a in alive) if (a.startsAt.hour < 12) a]),
        ('Tarde', [for (final a in alive) if (a.startsAt.hour >= 12) a]),
      ],
    ];
    if (shown.isEmpty) {
      return EmptyList(
        'No hay citas este día',
        detail: free ? null : 'Tampoco quedan horas libres.',
        action: free ? OutlinedButton(onPressed: _pickFree, child: const Text('Agendar en un espacio libre')) : null,
      );
    }
    return ListCard(
      children: [
        if (_byPerson && today && arrived.isNotEmpty) ...[
          GroupTitle('Ya llegaron', _many(arrived.length),
              open: _showArrived, onTap: () => setState(() => _showArrived = !_showArrived)),
          if (_showArrived)
            for (final a in arrived) _row(a, wide),
        ],
        for (final (title, items) in groups)
          if (items.isNotEmpty) ...[
            GroupTitle(title, _many(items.length)),
            for (final a in items) _row(a, wide),
          ],
        ..._lost(shown, wide: wide),
        if (free)
          TextButton.icon(
            style: TextButton.styleFrom(minimumSize: const Size.fromHeight(52), shape: const RoundedRectangleBorder()),
            onPressed: _pickFree,
            icon: const Icon(Icons.add_outlined, size: 18),
            label: const Text('Agendar en un espacio libre'),
          ),
      ],
    );
  }

  /// Las que se cancelaron o no vinieron: aparte, su hora ya quedó libre
  List<Widget> _lost(List<Appointment> list, {required bool wide, bool select = true}) {
    final lost = [for (final a in list) if (!_counts(a)) a];
    return [
      if (lost.isNotEmpty) GroupTitle('No se hicieron', _many(lost.length)),
      for (final a in lost) _row(a, wide, select: select),
    ];
  }

  /// La que se ve a la derecha: la elegida o la próxima
  Appointment? get _selected {
    final shown = _shown;
    return shown.where((a) => a.id == _selectedId).firstOrNull ?? shown.where((a) => a.isOpen).firstOrNull ?? shown.firstOrNull;
  }

  List<Widget> _selectedDetail(BuildContext context) {
    final a = _selected;
    if (a == null) return const [];
    return [
      AppCard(
        key: ValueKey('detail-${a.id}'),
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(a.customerName, style: AppText.heading(context)),
            if (a.source == Appointment.sourceOnline) Text('Reservó en línea', style: AppText.body(context, color: context.colors.inkMuted)),
            const SizedBox(height: AppSpace.md),
            _panel(context, a, close: () {}),
          ],
        ),
      ),
    ];
  }

  (int, int) get _range => AgendaView.hourRange(
        [_businessSchedule, for (final s in _staff.values) if (_only == null || s.id == _only) WorkSchedule.decode(s.schedule)],
        _day,
        _shown,
      );

  /// El turno de una persona ese día; el horario propio reemplaza al del negocio
  ShiftTime? _shiftOf(String? staffId) {
    final schedule = [WorkSchedule.decode(_staff[staffId]?.schedule), _businessSchedule].where((s) => s != null && !s.isEmpty).firstOrNull;
    return schedule == null ? const ShiftTime(0, 24 * 60) : schedule.on(_day);
  }

  /// Computador, donde se atienden personas: una columna por empleado con las horas de a
  /// media, y cada cita del tamaño de lo que dura. Tocar un espacio agenda ahí.
  Widget _columns(List<Appointment> list) {
    final c = context.colors;
    final (from, to) = _range;
    final loose = list.any((a) => !_staff.containsKey(a.staffId));
    final cols = <(String?, String)>[
      for (final s in _staff.values) (s.id, s.name.trim()),
      if (loose) (null, 'Cualquiera'),
    ];
    final slot = 52.0 * math.max(1, MediaQuery.textScalerOf(context).scale(1));
    final slots = (to - from) * 2;
    final start = DateTime(_day.year, _day.month, _day.day, from);
    final now = appNow();
    double y(DateTime t) => t.difference(start).inMinutes / 30 * slot;

    Widget column(String? id) {
      final own = [for (final a in list) if (id == null ? !_staff.containsKey(a.staffId) : a.staffId == id) a];
      final shift = _shiftOf(id);
      return Container(
        decoration: BoxDecoration(border: Border(left: BorderSide(color: c.line))),
        height: slots * slot,
        child: LayoutBuilder(
          builder: (context, box) => Stack(
            children: [
              for (var i = 0; i < slots; i++)
                Builder(builder: (context) {
                  final minute = from * 60 + i * 30;
                  final at = DateTime(_day.year, _day.month, _day.day, 0, minute);
                  final off = shift == null || minute < shift.start || minute >= shift.end ||
                      (shift.hasBreak && minute >= shift.breakStart! && minute < shift.breakEnd!);
                  final past = at.isBefore(now);
                  return Positioned(
                    top: i * slot,
                    left: 0,
                    right: 0,
                    height: slot,
                    child: Semantics(
                      button: !past,
                      label: past ? 'Ya pasó' : 'Agendar a ${atClockText(at)}',
                      child: Material(
                        // Fuera de su turno se ve gris, pero se puede agendar igual
                        color: off ? c.surfaceMuted : c.surface,
                        shape: Border(top: BorderSide(color: c.line)),
                        child: InkWell(
                          key: ValueKey('slot-${id ?? 'any'}-$minute'),
                          onTap: past ? null : () => _new(at: at, staffId: id),
                        ),
                      ),
                    ),
                  );
                }),
              if (DateUtils.isSameDay(_day, now) && now.isAfter(start) && y(now) < slots * slot)
                Positioned(top: y(now) - 1, left: 0, right: 0, height: 2, child: IgnorePointer(child: ColoredBox(color: c.danger))),
              for (final (a, lane, lanes) in _lanes(own))
                Positioned(
                  top: y(a.startsAt) + 2,
                  left: 4 + lane * (box.maxWidth - 8) / lanes,
                  width: (box.maxWidth - 8) / lanes - 2,
                  height: math.max(_minBlock, a.durationMin) / 30 * slot - 4,
                  child: _cell(a),
                ),
            ],
          ),
        ),
      );
    }

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: c.line),
      ),
      // Las columnas llenan el ancho; con muchos empleados se desliza de lado
      child: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: math.max(box.maxWidth, 92.0 + cols.length * 200),
            child: Column(
              children: [
                Row(
                  children: [
                    const SizedBox(width: 92),
                    for (final (id, name) in cols)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.all(AppSpace.md),
                          child: Row(
                            children: [
                              if (id != null) ...[PersonTag(name: name, size: 34), const SizedBox(width: AppSpace.sm)],
                              Expanded(
                                child: Text(name,
                                    maxLines: 2, overflow: TextOverflow.ellipsis, style: AppText.body(context, weight: FontWeight.w700)),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 92,
                      child: Column(
                        children: [
                          for (var i = 0; i < slots; i++)
                            Container(
                              height: slot,
                              alignment: Alignment.topRight,
                              padding: const EdgeInsets.only(right: AppSpace.sm, top: AppSpace.xs),
                              child: Text(clockText(DateTime(2000, 1, 1, 0, from * 60 + i * 30)),
                                  maxLines: 1, style: AppText.caption(context)),
                            ),
                        ],
                      ),
                    ),
                    for (final (id, _) in cols) Expanded(child: column(id)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Una cita más corta se dibuja de este tamaño, para que se lea
  static const _minBlock = 20;

  /// Las que se cruzan van una al lado de la otra: (cita, puesto, cuántos puestos)
  static List<(Appointment, int, int)> _lanes(List<Appointment> list) {
    DateTime end(Appointment a) => a.startsAt.add(Duration(minutes: math.max(_minBlock, a.durationMin)));
    final out = <(Appointment, int, int)>[];
    var group = <(Appointment, int)>[];
    var ends = <DateTime>[];
    void close() {
      out.addAll([for (final (a, lane) in group) (a, lane, ends.length)]);
      group = [];
      ends = [];
    }

    for (final a in [...list]..sort((a, b) => a.startsAt.compareTo(b.startsAt))) {
      if (ends.isNotEmpty && ends.every((e) => !e.isAfter(a.startsAt))) close();
      var lane = ends.indexWhere((e) => !e.isAfter(a.startsAt));
      if (lane < 0) {
        lane = ends.length;
        ends.add(end(a));
      } else {
        ends[lane] = end(a);
      }
      group.add((a, lane));
    }
    close();
    return out;
  }

  /// Una cita en su columna: corta; al tocarla se abre con todas sus acciones
  Widget _cell(Appointment a) {
    final c = context.colors;
    final (bg, line) = switch (a.status) {
      Appointment.pending => (c.warningSoft, c.warning),
      Appointment.arrived => (c.surfaceMuted, c.lineStrong),
      _ => (c.infoSoft, c.info),
    };
    final detail = [
      '${a.servicesLabel}, ${clockText(a.startsAt)}',
      if (a.status != Appointment.confirmed) a.statusLabel,
      if (a.source == Appointment.sourceOnline) 'en línea',
    ].join(' · ');
    return Material(
      color: bg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.small), side: BorderSide(color: line)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _open(a),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: 2),
          child: LayoutBuilder(builder: (context, box) {
            final scale = MediaQuery.textScalerOf(context).scale(1);
            final name = Text(a.customerName,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.small(context, weight: FontWeight.w700, color: c.ink));
            if (box.maxHeight < 42 * scale) {
              return Row(children: [
                Flexible(child: name),
                const SizedBox(width: AppSpace.sm),
                Expanded(child: Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.caption(context, color: c.ink))),
              ]);
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                name,
                Flexible(
                  child: Text(detail,
                      maxLines: box.maxHeight < 62 * scale ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.caption(context, color: c.ink)),
                ),
              ],
            );
          }),
        ),
      ),
    );
  }

  /// El panel de la cita: a la derecha en el computador, hoja en el celular
  void _open(Appointment a) => AppSidePanel.show<void>(
        context: context,
        title: a.customerName,
        subtitle: a.source == Appointment.sourceOnline ? 'Reservó en línea' : null,
        builder: (panel) => _panel(panel, a),
      ).then((_) => _load());

  Future<void> _confirm(Appointment a) async {
    if (!PermissionGuard.check(context, Perm.appointments)) return;
    await _run(() => _repo.setStatus(a, Appointment.confirmed), done: 'Cita confirmada.');
  }

  static AppTone _tone(Appointment a) => switch (a.status) {
        Appointment.pending => AppTone.warning,
        Appointment.confirmed => AppTone.info,
        Appointment.arrived => AppTone.success,
        _ => AppTone.neutral,
      };

  String _staffLabel(Appointment a) {
    final name = a.staffId == null ? null : _staff[a.staffId]?.name;
    return name == null ? 'Cualquiera la atiende' : 'Con $name';
  }

  /// «En 50 min», «En 2 h»; null si no es hoy o ya es la hora
  static String? _in(Appointment a) {
    final now = appNow();
    if (!DateUtils.isSameDay(a.startsAt, now) || !a.startsAt.isAfter(now)) return null;
    final min = a.startsAt.difference(now).inMinutes + 1;
    return min < 60 ? 'En $min min' : 'En ${(min / 60).round()} h';
  }

  /// Una cita en la lista. En el celular, si ya toca, trae su botón a la mano; en el
  /// computador el botón está al lado, en el detalle.
  Widget _row(Appointment a, bool wide, {bool select = true}) {
    final c = context.colors;
    final pending = a.status == Appointment.pending;
    final soon = !a.startsAt.isAfter(appNow().add(const Duration(minutes: 30)));
    final wait = _in(a);
    final Widget? trailing;
    if (!a.isOpen) {
      trailing = StatusPill(a.statusLabel, tone: _tone(a), compact: true);
    } else if (!wide && (pending || soon)) {
      trailing = FilledButton(
        onPressed: _busy ? null : () => pending ? _confirm(a) : _arrive(a),
        child: Text(pending ? 'Confirmar' : 'Llegó'),
      );
    } else if (pending) {
      trailing = StatusPill(a.statusLabel, tone: _tone(a), compact: true);
    } else {
      trailing = wait == null ? null : Text(wait, style: AppText.body(context, weight: FontWeight.w700, color: c.info));
    }
    final staff = _staff[a.staffId]?.name.split(' ').first;
    return SplitRow(
      leading: SizedBox(
        width: 78.0 * math.max(1, MediaQuery.textScalerOf(context).scale(1)),
        child: Text(clockText(a.startsAt), style: AppText.body(context, weight: FontWeight.w700)),
      ),
      title: a.customerName,
      subtitle: [
        '${a.servicesLabel}${staff == null ? '' : ', con $staff'}',
        if (a.source == Appointment.sourceOnline) 'en línea',
      ].join(' · '),
      trailing: trailing,
      selected: wide && select && a.id == _selected?.id,
      onTap: () => wide && select ? setState(() => _selectedId = a.id) : _open(a),
    );
  }

  /// La cita completa: la hora manda y hay UN botón principal. «No vino» y «Cancelar
  /// cita» van aparte y preguntan antes, porque no se pueden deshacer (0.18.26).
  /// [close]: qué hacer al actuar; por defecto cierra el panel
  Widget _panel(BuildContext panel, Appointment a, {VoidCallback? close}) {
    void leave() => close != null ? close() : Navigator.pop(panel);
    final c = panel.colors;
    final phone = a.customerPhone ?? '';
    final notes = a.notes ?? '';
    // Con su precio de hoy; si alguno ya no está en Precios, solo los nombres
    final known = [for (final id in a.serviceIds) _catalog[id]];
    final services = known.contains(null) ? const <ShopService>[] : known.cast<ShopService>();
    final pending = a.status == Appointment.pending;

    // El panel se cierra al actuar: su cita queda vieja y otro «Llegó» crearía otra orden
    VoidCallback? act(Future<void> Function() run) => _busy
        ? null
        : () {
            leave();
            run();
          };

    Future<void> ask(String status) async {
      if (!PermissionGuard.check(context, Perm.appointments)) return;
      final noShow = status == Appointment.noShow;
      final ok = await AppDialog.confirm(
        context: panel,
        title: noShow ? '¿${a.customerName} no vino?' : '¿Cancelar la cita de ${a.customerName}?',
        message: noShow
            ? 'La cita queda como «No vino». No se puede deshacer.'
            : 'La hora queda libre. No se puede deshacer.',
        confirmText: noShow ? 'Sí, no vino' : 'Cancelar cita',
        cancelText: 'Volver',
        destructive: !noShow,
        confirmIcon: Icons.block_outlined,
      );
      if (!ok || !panel.mounted) return;
      leave();
      await _run(() => _repo.setStatus(a, status));
    }

    final tight = OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: AppSpace.md));

    Widget line(IconData icon, String text) => Padding(
          padding: const EdgeInsets.only(bottom: AppSpace.sm + 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: c.inkMuted),
              const SizedBox(width: AppSpace.sm + 2),
              Expanded(child: Text(text, style: AppText.bodyLarge(panel))),
            ],
          ),
        );

    Widget pair(Widget first, Widget? second) => second == null
        ? first
        : LayoutBuilder(builder: (context, box) {
            // Lado a lado si caben; con letra grande, uno debajo del otro
            if (box.maxWidth < 340 * MediaQuery.textScalerOf(context).scale(1)) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [first, const SizedBox(height: AppSpace.sm), second],
              );
            }
            return Row(children: [Expanded(child: first), const SizedBox(width: AppSpace.sm), Expanded(child: second)]);
          });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpace.md,
          runSpacing: AppSpace.xs,
          children: [
            Text(clockText(a.startsAt), style: AppText.amount(panel, size: AppText.sizeDisplay, weight: FontWeight.w700)),
            StatusPill(a.statusLabel, tone: _tone(a)),
          ],
        ),
        Text('Hasta las ${clockText(a.endsAt)} · ${a.durationMin} min', style: AppText.small(panel)),
        Divider(height: AppSpace.xxl, color: c.line),
        if (services.isEmpty)
          line(Icons.list_alt_outlined, a.servicesLabel)
        else
          for (final s in services)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.sm + 2),
              child: Row(
                children: [
                  Expanded(child: Text(s.name, style: AppText.bodyLarge(panel, weight: FontWeight.w600))),
                  const SizedBox(width: AppSpace.sm),
                  Text(servicePriceFrom(s), style: AppText.amount(panel)),
                ],
              ),
            ),
        line(Icons.person_outline_outlined, _staffLabel(a)),
        if (phone.isNotEmpty) line(Icons.phone_outlined, phone),
        if (notes.isNotEmpty) line(Icons.notes_outlined, notes),
        if (a.isOpen) ...[
          const SizedBox(height: AppSpace.sm),
          FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
            onPressed: act(() => pending ? _confirm(a) : _arrive(a)),
            icon: const Icon(Icons.check_outlined, size: 18),
            label: Text(pending ? 'Confirmar la cita' : 'Llegó'),
          ),
          const SizedBox(height: AppSpace.sm),
          // Puede llegar sin que nadie la haya confirmado
          if (pending) ...[
            OutlinedButton(onPressed: act(() => _arrive(a)), child: const Text('Llegó')),
            const SizedBox(height: AppSpace.sm),
          ],
          pair(
            OutlinedButton.icon(
              style: tight,
              onPressed: act(() => _changeServices(a)),
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Cambiar servicios'),
            ),
            OutlinedButton.icon(
              style: tight,
              onPressed: act(() => _reschedule(a)),
              icon: const Icon(Icons.event_outlined, size: 18),
              label: const Text('Mover la cita'),
            ),
          ),
          if (phone.isNotEmpty) ...[
            const SizedBox(height: AppSpace.sm),
            OutlinedButton.icon(
              style: tight,
              onPressed: () => _remind(a),
              icon: const Icon(Icons.chat_outlined, size: 18),
              label: const Text('Recordar'),
            ),
          ],
          Divider(height: AppSpace.xxl, color: c.line),
          pair(
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: c.inkMuted),
              onPressed: _busy ? null : () => ask(Appointment.noShow),
              icon: const Icon(Icons.person_off_outlined, size: 18),
              label: const Text('No vino'),
            ),
            DangerButton(
              label: 'Cancelar cita',
              icon: Icons.block_outlined,
              onPressed: _busy ? null : () => ask(Appointment.cancelled),
            ),
          ),
        ],
      ],
    );
  }
}

/// Su precio, o «desde» el más bajo si cambia con el tipo o el largo
String servicePriceFrom(ShopService s) => s.prices.isEmpty
    ? CurrencyFormatter.format(s.price)
    : 'desde ${CurrencyFormatter.format(s.prices.values.reduce((a, b) => a < b ? a : b))}';

/// LA hoja para agendar una cita
class AppointmentEditor extends StatefulWidget {
  final Business business;
  final DateTime startsAt;

  /// Con quién (la columna o el filtro de la Agenda); null = cualquiera
  final String? staffId;

  const AppointmentEditor({super.key, required this.business, required this.startsAt, this.staffId});

  /// Para cuándo quedó; null si no se guardó
  static Future<DateTime?> show(BuildContext context, {required Business business, required DateTime startsAt, String? staffId}) =>
      AppSidePanel.show<DateTime>(
        context: context,
        title: 'Agendar cita',
        subtitle: 'Cuando el cliente llegue, la pasas a Hoy con «Llegó».',
        builder: (_) => AppointmentEditor(business: business, startsAt: startsAt, staffId: staffId),
      );

  @override
  State<AppointmentEditor> createState() => _AppointmentEditorState();
}

class _AppointmentEditorState extends State<AppointmentEditor> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _notes = TextEditingController();
  late DateTime _start = widget.startsAt;
  final Set<String> _services = {};
  late String? _staffId = widget.staffId;
  List<ShopService> _all = const [];
  List<StaffMember> _people = const [];
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
  }

  Future<void> _loadCatalog() async {
    final repo = ServicesRepository.instance;
    final all = await repo.servicesHere(widget.business.id);
    final people = (await repo.getStaff(widget.business.id)).where((s) => s.isActive).toList();
    if (mounted) {
      setState(() {
        _all = all;
        _people = people;
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _notes.dispose();
    super.dispose();
  }

  int get _minutes {
    final m = _all.where((s) => _services.contains(s.id)).fold<int>(0, (t, s) => t + (s.durationMin ?? 30));
    return m == 0 ? 30 : m;
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _start,
      firstDate: DateTime.now().subtract(const Duration(days: 1)),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (d != null) setState(() => _start = DateTime(d.year, d.month, d.day, _start.hour, _start.minute));
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_start));
    if (t != null) setState(() => _start = DateTime(_start.year, _start.month, _start.day, t.hour, t.minute));
  }

  Future<void> _save() async {
    if (!PermissionGuard.check(context, Perm.appointments)) return;
    final name = _name.text.trim();
    if (name.isEmpty) {
      AppToast.showWarning(context, 'Escribe el nombre del cliente.');
      return;
    }
    if (_services.isEmpty) {
      AppToast.showWarning(context, 'Elige al menos un servicio.');
      return;
    }
    final repo = AppointmentsRepository.instance;
    final base = repo.newAppointment(widget.business.id, startsAt: _start);
    final a = Appointment(
      id: base.id,
      businessId: base.businessId,
      customerName: name,
      customerPhone: _phone.text.trim().isEmpty ? null : _phone.text.trim(),
      serviceIds: _services.toList(),
      serviceNames: [for (final s in _all) if (_services.contains(s.id)) s.name].join(', '),
      staffId: _staffId,
      startsAt: _start,
      durationMin: _minutes,
      notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
      createdAt: base.createdAt,
      updatedAt: base.updatedAt,
    );
    // Mismo empleado a la misma hora: se avisa y se decide
    final clash = await repo.conflictWith(a);
    if (clash != null && mounted) {
      final ok = await AppDialog.confirm(
        context: context,
        title: 'Se cruza con otra cita',
        message: '${clash.customerName} tiene cita a las ${clockText(clash.startsAt)} con la misma persona. ¿La agendas igual?',
        confirmText: 'Agendar igual',
      );
      if (!ok) return;
    }
    setState(() => _saving = true);
    await repo.save(a);
    if (mounted) Navigator.pop(context, _start);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _name,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Cliente'),
        ),
        const SizedBox(height: AppSpace.sm),
        TextField(
          controller: _phone,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: 'Celular (para recordarle)'),
        ),
        const SizedBox(height: AppSpace.md),
        Text('Servicios', style: AppText.small(context, weight: FontWeight.w700, color: c.ink)),
        const SizedBox(height: AppSpace.xs),
        if (_all.isEmpty)
          Text('Primero agrega servicios en Precios.', style: AppText.small(context))
        else
          Wrap(
            spacing: AppSpace.xs,
            runSpacing: AppSpace.xs,
            children: [
              for (final s in _all)
                FilterChip(
                  // Con su precio (0.18.14); con precio por largo, «desde» el más bajo: el
                  // largo se acuerda en el local
                  label: Text('${s.name} · ${servicePriceFrom(s)}'),
                  selected: _services.contains(s.id),
                  onSelected: (v) => setState(() => v ? _services.add(s.id) : _services.remove(s.id)),
                ),
            ],
          ),
        const SizedBox(height: AppSpace.md),
        DropdownButtonFormField<String?>(
          // La persona llega elegida, pero la lista tarda un instante en cargar
          key: ValueKey('who-${_people.length}'),
          initialValue: _people.any((p) => p.id == _staffId) ? _staffId : null,
          decoration: const InputDecoration(labelText: '¿Con quién?'),
          items: [
            const DropdownMenuItem(value: null, child: Text('Cualquiera')),
            for (final p in _people) DropdownMenuItem(value: p.id, child: Text(p.name)),
          ],
          onChanged: (v) => setState(() => _staffId = v),
        ),
        const SizedBox(height: AppSpace.md),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _pickDate,
                icon: const Icon(Icons.event_outlined, size: 18),
                label: Text(DateFormat("d 'de' MMM", 'es_CO').format(_start)),
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _pickTime,
                icon: const Icon(Icons.schedule_outlined, size: 18),
                label: Text(clockText(_start)),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        // Solo con el servicio elegido (0.18.22): antes decía 30 y la cita quedaba de 45
        if (_services.isNotEmpty) Text('Dura unos $_minutes minutos', style: AppText.caption(context)),
        const SizedBox(height: AppSpace.md),
        TextField(
          controller: _notes,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Nota (opcional)'),
        ),
        const SizedBox(height: AppSpace.lg),
        FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Guardando…' : 'Agendar cita')),
      ],
    );
  }
}
