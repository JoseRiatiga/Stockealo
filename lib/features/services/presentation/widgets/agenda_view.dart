import 'dart:math' as math;

import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/business_clock.dart';
import '../../../business/models/ticket_info.dart';
import '../../../store/data/online_store_service.dart';
import 'package:flutter/material.dart';
import '../../../../core/utils/clock_text.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/design/app_dialog.dart';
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
import 'service_picker_sheet.dart';
import 'services_actions.dart';
import '../../models/work_schedule.dart';

/// Servicios › Agenda (0.14.0): las citas del día por hora. Se agendan aquí o llegan
/// como reserva en línea; cuando el cliente llega, la cita pasa al tablero.
class AgendaView extends StatefulWidget {
  final Business business;

  /// Lleva al tablero (después de «Llegó»)
  final VoidCallback? onOpenBoard;

  /// Día que se abre (para pruebas); null = hoy
  final DateTime? initialDay;

  /// Rediseño 0.18.15: «+ Nueva cita» está en la pestaña Servicios y llega por aquí.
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

  /// La primera hora libre de [day] para proponer en «Nueva cita» (0.18.27): dentro del
  /// horario, sin el almuerzo, que no haya empezado y con alguien desocupado. null si no
  /// queda ninguna o ese día no se abre.
  ///
  /// El horario propio de un empleado reemplaza al del negocio; sin ninguno, de 8 a 6.
  /// [only]: solo esa persona.
  static DateTime? freeHour(
    DateTime day, {
    required DateTime now,
    required WorkSchedule? business,
    required Map<String, WorkSchedule?> staff,
    required Iterable<Appointment> list,
    String? only,
  }) {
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
      if (free.length > loose) return at;
    }
    return null;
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
    final list = await _repo.forDay(widget.business.id, _day);
    final repo = ServicesRepository.instance;
    final staff = (await repo.getStaff(widget.business.id)).where((s) => s.isActive);
    final schedule = await repo.globalSchedule(widget.business.id);
    if (!mounted) return;
    setState(() {
      _list = list;
      _staff = {for (final s in staff) s.id: s};
      _businessSchedule = schedule;
      if (_only != null && !_staff.containsKey(_only)) _only = null;
    });
  }

  void _move(int days) {
    setState(() {
      _day = _day.add(Duration(days: days));
      _list = null;
    });
    _load();
  }

  Future<void> _pickDay() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _day,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked == null) return;
    setState(() {
      _day = picked;
      _list = null;
    });
    _load();
  }

  /// La hora que propone «Nueva cita»: la primera libre del día que se está viendo; si ya
  /// no queda, la del siguiente día que se abra (0.18.27)
  Future<DateTime> _proposed() async {
    final now = appNow();
    final today = DateTime(now.year, now.month, now.day);
    final viewed = DateTime(_day.year, _day.month, _day.day);
    final first = viewed.isBefore(today) ? today : viewed;
    final staff = {for (final s in _staff.values) s.id: WorkSchedule.decode(s.schedule)};
    for (var i = 0; i < 31; i++) {
      final day = DateTime(first.year, first.month, first.day + i);
      final at = AgendaView.freeHour(day,
          now: now, business: _businessSchedule, staff: staff, list: await _repo.forDay(widget.business.id, day), only: _only);
      if (at != null) return at;
    }
    return DateTime(now.year, now.month, now.day, now.hour + 1);
  }

  /// Nueva cita: a la hora que se tocó («Libre · tocar para agendar») o la que se propone
  Future<void> _new({int? hour, String? staffId}) async {
    final start = hour == null ? await _proposed() : DateTime(_day.year, _day.month, _day.day, hour);
    if (!mounted) return;
    final saved = await AppointmentEditor.show(context, business: widget.business, startsAt: start, staffId: staffId ?? _only);
    if (saved == null || !mounted) return;
    // Quedó para otro día: la Agenda pasa a ese día y la cita se ve
    if (!DateUtils.isSameDay(saved, _day)) {
      setState(() {
        _day = saved;
        _list = null;
      });
    }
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
      subtitle: 'El precio se cobra en el tablero cuando llegue.',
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

  /// Llegó: si la cita no tiene servicios (o en el salón, que se elige el largo), se
  /// eligen aquí antes de pasarla al tablero
  Future<void> _arrive(Appointment a) async {
    final known = await _repo.servicesOf(a);
    if (!mounted) return;
    ServicePick? pick;
    final lengths = _template.usesVehicleKinds && !_template.kindsAreVehicles && known.any((s) => s.prices.isNotEmpty);
    if (known.isEmpty || lengths) {
      pick = await ServicePickerSheet.show(
        context,
        businessId: widget.business.id,
        template: _template,
        title: '${a.customerName} llegó',
        subtitle: known.isEmpty ? 'Elige los servicios que se va a hacer.' : 'Elige el largo para cobrar el precio que es.',
        selected: {for (final s in known) s.id},
        action: 'Pasar al tablero',
      );
      if (pick == null || !mounted) return;
    }
    await _run(() async {
      await _repo.arrive(a, services: pick?.services, kind: pick?.kind);
      widget.onOpenBoard?.call();
    }, done: '${a.customerName} pasó al tablero.');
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

  /// Cómo se le dice al equipo en la línea del día
  String get _people => _template.code == 'BARBERIA' ? 'barberos' : 'empleados';

  List<Appointment> get _shown => [
        for (final a in _list ?? const <Appointment>[])
          if (_only == null || a.staffId == _only) a,
      ];

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final list = _list;
    final isToday = DateUtils.isSameDay(_day, appNow());
    final open = list?.where((a) => a.isOpen).length ?? 0;
    return ColoredBox(
      color: c.paper,
      child: LayoutBuilder(builder: (context, constraints) {
        // En el computador, una columna por empleado (boceto 0.18.15)
        final wide = constraints.maxWidth >= 900 && _staff.isNotEmpty;
        return RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.xs, AppSpace.lg, AppSpace.xxl),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: wide ? 1400 : 760),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          IconButton(tooltip: 'Día anterior', onPressed: () => _move(-1), icon: const Icon(Icons.chevron_left_outlined)),
                          Expanded(
                            child: InkWell(
                              onTap: _pickDay,
                              borderRadius: BorderRadius.circular(AppRadius.control),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
                                child: Column(
                                  children: [
                                    Text(isToday ? 'Hoy, ${_dayFmt.format(_day)}' : _dayFmt.format(_day),
                                        textAlign: TextAlign.center, style: AppText.title(context)),
                                    Text(
                                      '$open ${open == 1 ? 'cita' : 'citas'}'
                                      '${_staff.isEmpty ? '' : ' · ${_staff.length} ${_staff.length == 1 ? _people.substring(0, _people.length - 1) : _people}'}',
                                      style: AppText.small(context),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          IconButton(tooltip: 'Día siguiente', onPressed: () => _move(1), icon: const Icon(Icons.chevron_right_outlined)),
                          if (widget.actions == null) ...[
                            const SizedBox(width: AppSpace.sm),
                            FilledButton.icon(
                              onPressed: _new,
                              icon: const Icon(Icons.add_outlined, size: 18),
                              label: const Text('Nueva cita'),
                            ),
                          ],
                        ],
                      ),
                      if (_staff.length > 1 && !wide) ...[
                        const SizedBox(height: AppSpace.xs),
                        Wrap(
                          spacing: AppSpace.xs,
                          runSpacing: AppSpace.xs,
                          children: [
                            ChoiceChip(label: const Text('Todos'), selected: _only == null, onSelected: (_) => setState(() => _only = null)),
                            for (final s in _staff.values)
                              ChoiceChip(
                                label: Text(s.name.split(' ').first),
                                selected: _only == s.id,
                                onSelected: (_) => setState(() => _only = s.id),
                              ),
                          ],
                        ),
                      ],
                      const SizedBox(height: AppSpace.md),
                      if (list == null)
                        const Padding(padding: EdgeInsets.all(AppSpace.xl), child: Center(child: CircularProgressIndicator()))
                      else if (wide)
                        _columns(list)
                      else
                        ..._hours(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      }),
    );
  }

  (int, int) get _range => AgendaView.hourRange(
        [_businessSchedule, for (final s in _staff.values) if (_only == null || s.id == _only) WorkSchedule.decode(s.schedule)],
        _day,
        _shown,
      );

  /// «1:00 p. m.»: sin la parte del día no se sabía si era mañana o tarde (0.18.22)
  static String _hourLabel(int h) => clockText(DateTime(2000, 1, 1, h));

  /// La hora ya terminó: ahí no se agenda (0.18.22)
  bool _isPast(int h) => !DateTime(_day.year, _day.month, _day.day, h + 1).isAfter(appNow());

  Widget _pastHour() => SizedBox(
        height: 44,
        child: Center(child: Text('Ya pasó', style: AppText.small(context, color: context.colors.inkFaint))),
      );

  /// Celular: una fila por hora; la cita en su hora, y las horas sin cita «Libre»
  List<Widget> _hours() {
    final c = context.colors;
    final (from, to) = _range;
    final shown = _shown;
    return [
      for (var h = from; h < to; h++)
        Builder(builder: (context) {
          final here = [for (final a in shown) if (a.startsAt.hour == h) a];
          // Con citas, cada tarjeta trae su hora y usa todo el ancho (0.18.26)
          final cards = [for (final a in here) _row(a)];
          // Si todas se cancelaron o no vinieron, la hora quedó libre: se puede agendar
          final lost = here.every((a) => a.status == Appointment.cancelled || a.status == Appointment.noShow);
          if (here.isNotEmpty && (!lost || _isPast(h))) return Column(children: cards);
          final free = Container(
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.line))),
            padding: const EdgeInsets.only(top: AppSpace.xs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 76,
                  child: Padding(
                    padding: const EdgeInsets.only(top: AppSpace.xs),
                    child: Text(_hourLabel(h), style: AppText.small(context)),
                  ),
                ),
                Expanded(
                  child: _isPast(h)
                      ? _pastHour()
                      : Padding(
                          padding: const EdgeInsets.only(bottom: AppSpace.xs),
                          child: OutlinedButton(
                            onPressed: () => _new(hour: h),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(44),
                              foregroundColor: c.inkMuted,
                              side: BorderSide(color: c.line),
                            ),
                            child: const Text('Libre · tocar para agendar'),
                          ),
                        ),
                ),
              ],
            ),
          );
          return cards.isEmpty ? free : Column(children: [...cards, free]);
        }),
    ];
  }

  /// Computador: una columna por empleado (y «Cualquiera» si hay citas sin asignar)
  Widget _columns(List<Appointment> list) {
    final c = context.colors;
    final (from, to) = _range;
    final loose = list.any((a) => a.staffId == null || !_staff.containsKey(a.staffId));
    final cols = <(String?, String)>[
      for (final s in _staff.values) (s.id, s.name.trim()),
      if (loose) (null, 'Cualquiera'),
    ];
    List<Appointment> at(String? id, int h) => [
          for (final a in list)
            if (a.startsAt.hour == h && (id == null ? a.staffId == null || !_staff.containsKey(a.staffId) : a.staffId == id)) a,
        ];
    Widget cell(Widget child) => Padding(padding: const EdgeInsets.all(4), child: child);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: c.line),
      ),
      // Columns share the full width; with many employees it scrolls sideways
      child: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: math.max(box.maxWidth, 72.0 + cols.length * 200),
          child: Table(
            defaultColumnWidth: const FlexColumnWidth(),
            columnWidths: const {0: FixedColumnWidth(92)},
            border: TableBorder(horizontalInside: BorderSide(color: c.line)),
            children: [
              TableRow(children: [
                const SizedBox(),
                for (final (_, name) in cols)
                  Padding(padding: const EdgeInsets.all(AppSpace.sm), child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppText.body(context, weight: FontWeight.w700))),
              ]),
              for (var h = from; h < to; h++)
                TableRow(children: [
                  Padding(padding: const EdgeInsets.all(AppSpace.sm), child: Text(_hourLabel(h), style: AppText.small(context))),
                  for (final (id, _) in cols)
                    cell(Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final a in at(id, h)) _cell(a),
                        if (at(id, h).isEmpty && _isPast(h))
                          _pastHour()
                        else if (at(id, h).isEmpty)
                          TextButton(
                            onPressed: () => _new(hour: h, staffId: id),
                            style: TextButton.styleFrom(foregroundColor: c.inkFaint, minimumSize: const Size.fromHeight(44)),
                            child: const Text('Libre · agendar'),
                          ),
                      ],
                    )),
                ]),
            ],
          ),
        ),
      ),
      ),
    );
  }

  /// Una cita en la columna: corta; al tocarla se abre con todas sus acciones
  Widget _cell(Appointment a) {
    final c = context.colors;
    final online = a.source == Appointment.sourceOnline;
    final (bg, fg) = switch (a.status) {
      Appointment.pending => (c.warningSoft, c.warning),
      Appointment.arrived => (c.successSoft, c.success),
      _ when !a.isOpen => (c.surfaceMuted, c.inkMuted),
      _ => (online ? c.accent.withValues(alpha: 0.14) : c.infoSoft, c.ink),
    };
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(AppRadius.control),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.control),
        onTap: () => _open(a),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${a.customerName} · ${a.servicesLabel}',
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: AppText.small(context, weight: FontWeight.w700, color: c.ink)),
              Text('${clockText(a.startsAt)}–${clockText(a.endsAt)}${online ? ' · en línea' : ''} · ${a.statusLabel}',
                  style: AppText.caption(context, color: fg)),
            ],
          ),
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

  Future<void> _confirm(Appointment a) => _run(() => _repo.setStatus(a, Appointment.confirmed), done: 'Cita confirmada.');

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

  /// Celular: la cita en corto, con su botón principal a la mano. Al tocarla se abre el
  /// mismo panel del computador (0.18.26)
  Widget _row(Appointment a) {
    final c = context.colors;
    final online = a.source == Appointment.sourceOnline;
    final pending = a.status == Appointment.pending;
    final Widget action = a.isOpen
        ? FilledButton(
            onPressed: _busy ? null : () => pending ? _confirm(a) : _arrive(a),
            child: Text(pending ? 'Confirmar' : 'Llegó'),
          )
        : StatusPill(a.statusLabel, tone: _tone(a), compact: true);
    final Widget hour = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(clockText(a.startsAt), style: AppText.body(context, weight: FontWeight.w700)),
        Text('${a.durationMin} min', style: AppText.caption(context)),
      ],
    );
    final Widget who = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(a.customerName, style: AppText.bodyLarge(context, weight: FontWeight.w700)),
        Text(a.servicesLabel, style: AppText.small(context)),
        Text('${_staffLabel(a)}${online ? ' · en línea' : ''}', style: AppText.small(context)),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.sm),
      child: Material(
        color: c.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.card),
          side: BorderSide(color: pending ? c.warning : c.line),
        ),
        child: InkWell(
          onTap: () => _open(a),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.md),
            child: Opacity(
              opacity: a.isOpen ? 1 : 0.6,
              child: LayoutBuilder(builder: (context, box) {
                // Con letra grande o pantalla angosta, el botón baja para no apretar el nombre
                final scale = MediaQuery.textScalerOf(context).scale(1);
                final hourWidth = 78.0 * math.max(1, scale);
                if (box.maxWidth < 310 * scale) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        SizedBox(width: hourWidth, child: hour),
                        const SizedBox(width: AppSpace.sm),
                        Expanded(child: who),
                      ]),
                      const SizedBox(height: AppSpace.sm),
                      if (a.isOpen) action else Align(alignment: Alignment.centerLeft, child: action),
                    ],
                  );
                }
                return Row(children: [
                  SizedBox(width: hourWidth, child: hour),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(child: who),
                  const SizedBox(width: AppSpace.sm),
                  action,
                ]);
              }),
            ),
          ),
        ),
      ),
    );
  }

  /// La cita completa: la hora manda y hay UN botón principal. «No vino» y «Cancelar
  /// cita» van aparte y preguntan antes, porque no se pueden deshacer (0.18.26).
  Widget _panel(BuildContext panel, Appointment a) {
    final c = panel.colors;
    final phone = a.customerPhone ?? '';
    final notes = a.notes ?? '';
    final pending = a.status == Appointment.pending;

    // El panel se cierra al actuar: su cita queda vieja y otro «Llegó» crearía otra orden
    VoidCallback? act(Future<void> Function() run) => _busy
        ? null
        : () {
            Navigator.pop(panel);
            run();
          };

    Future<void> ask(String status) async {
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
      Navigator.pop(panel);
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
        line(_template.usesVehicleKinds && _template.kindsAreVehicles ? Icons.local_car_wash_outlined : Icons.content_cut_outlined, a.servicesLabel),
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
            phone.isEmpty
                ? null
                : OutlinedButton.icon(
                    style: tight,
                    onPressed: () => _remind(a),
                    icon: const Icon(Icons.chat_outlined, size: 18),
                    label: const Text('Recordar'),
                  ),
          ),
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
        title: 'Nueva cita',
        subtitle: 'Cuando el cliente llegue, la pasas al tablero con «Llegó».',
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
          Text('Primero agrega servicios en Catálogo y precios.', style: AppText.small(context))
        else
          Wrap(
            spacing: AppSpace.xs,
            runSpacing: AppSpace.xs,
            children: [
              for (final s in _all)
                FilterChip(
                  // Con su precio (0.18.14); con precio por largo, «desde» el más bajo: el
                  // largo se acuerda en el local
                  label: Text('${s.name} · ${s.prices.isEmpty ? '' : 'desde '}'
                      '${CurrencyFormatter.format(s.prices.isEmpty ? s.price : s.prices.values.reduce((a, b) => a < b ? a : b))}'),
                  selected: _services.contains(s.id),
                  onSelected: (v) => setState(() => v ? _services.add(s.id) : _services.remove(s.id)),
                ),
            ],
          ),
        const SizedBox(height: AppSpace.md),
        DropdownButtonFormField<String?>(
          initialValue: _staffId,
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
