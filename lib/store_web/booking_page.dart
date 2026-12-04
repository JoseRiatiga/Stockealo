import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/theme/app_tokens.dart';
import '../core/utils/currency_formatter.dart';
import '../core/widgets/app_toast.dart';
import '../features/store/data/booking_service.dart';
import '../features/store/data/online_store_service.dart';
import 'clean_url_stub.dart' if (dart.library.js_interop) 'clean_url_web.dart';

/// Pide la cita. Devuelve true si quedó confirmada sola.
typedef BookingSubmit = Future<bool> Function(
    List<String> serviceIds, String? staffId, DateTime start, String name, String phone);

/// «Reservar cita» en la tienda (0.18.15, boceto aprobado el 2 dic): página propia con
/// el servicio, con quién (o «Cualquiera»), el día en un calendario y las horas por
/// mañana y tarde. En el celular va por pasos; en el computador, todo lado a lado.
class BookingPage extends StatefulWidget {
  final PublicStore store;
  final PublicBooking booking;

  /// Vuelve a pedir las horas libres (al abrir y antes de pedir la cita)
  final Future<PublicBooking?> Function() reload;

  /// Para las pruebas; por defecto, la nube
  final BookingSubmit? submit;

  /// Para las pruebas; por defecto, la hora del negocio
  final DateTime? now;

  /// Servicio ya elegido desde su tarjeta en la tienda
  final String? serviceId;

  /// «Barbería · Norte» cuando la tienda tiene sedes
  final String? subtitle;

  const BookingPage({
    super.key,
    required this.store,
    required this.booking,
    required this.reload,
    this.submit,
    this.now,
    this.serviceId,
    this.subtitle,
  });

  @override
  State<BookingPage> createState() => _BookingPageState();
}

class _BookingPageState extends State<BookingPage> {
  late PublicBooking _b = widget.booking;
  late final Set<String> _services = {if (widget.serviceId != null) widget.serviceId!};
  String? _staffId;
  late DateTime _day;
  late DateTime _month;
  DateTime? _slot;
  final _name = TextEditingController();
  final _phone = TextEditingController();
  bool _details = false;
  bool _sending = false;
  bool? _confirmed;

  static final _hour = DateFormat('h:mm a', 'es_CO');
  static final _dayLong = DateFormat("EEEE d 'de' MMMM", 'es_CO');
  static final _dayShort = DateFormat('EEE d MMM', 'es_CO');
  static final _monthName = DateFormat('MMMM y', 'es_CO');

  DateTime get _now => widget.now ?? _b.now;
  ({double total, bool from, int minutes}) get _quote => _b.quote(_services);

  @override
  void initState() {
    super.initState();
    final today = DateTime(_now.year, _now.month, _now.day);
    final first = _b.earliest(_quote.minutes, now: _now)?.start;
    _day = first == null ? today : DateTime(first.year, first.month, first.day);
    _month = DateTime(_day.year, _day.month);
    final saved = savedCustomer();
    if (saved != null) {
      _name.text = saved.name;
      _phone.text = saved.phone;
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  String _money(double v) => CurrencyFormatter.formatIn(v, widget.store.currency);

  String _firstName(String id) => (_b.staff.where((s) => s.id == id).firstOrNull?.name ?? '').split(' ').first;

  void _change(VoidCallback f) => setState(() {
        f();
        _slot = null;
      });

  void _pick(BookingSlot s) => setState(() {
        _slot = s.start;
        _day = DateTime(s.start.year, s.start.month, s.start.day);
        _month = DateTime(_day.year, _day.month);
      });

  Future<void> _send() async {
    if (_name.text.trim().isEmpty || _phone.text.trim().isEmpty) {
      AppToast.showWarning(context, 'Escribe tu nombre y tu celular para confirmarte la cita.');
      return;
    }
    final slot = _slot!;
    setState(() => _sending = true);
    try {
      // Antes de pedirla, las horas libres de ahora: otra persona pudo tomarla
      final fresh = await widget.reload();
      if (!mounted) return;
      if (fresh != null) {
        _b = fresh;
        if (!fresh.freeSlots(_day, _quote.minutes, staffId: _staffId, now: _now).contains(slot)) {
          setState(() => _slot = null);
          AppToast.showWarning(context, 'Esa hora la acaban de tomar, elige otra.');
          return;
        }
      }
      final submit = widget.submit ??
          (ids, staff, start, name, phone) => BookingService.instance.create(
                slug: widget.store.slug,
                name: name,
                phone: phone,
                serviceIds: ids,
                staffId: staff,
                // La hora elegida es la del negocio: se guarda la hora real con su zona
                startsAt: _b.instantOf(start),
                branchId: _b.branchId,
              );
      final confirmed = await submit(_services.toList(), _staffId, slot, _name.text.trim(), _phone.text.trim());
      saveCustomer(_name.text, _phone.text);
      if (mounted) setState(() => _confirmed = confirmed);
    } on BookingException catch (e) {
      if (!mounted) return;
      AppToast.showWarning(context, e.message);
      final fresh = await widget.reload();
      if (mounted && fresh != null) setState(() => _b = fresh);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  String get _serviceNames {
    final names = [
      for (final s in _b.services)
        if (_services.contains(s.id)) s.name
    ];
    return names.isEmpty ? 'Lo decido en el local' : names.join(', ');
  }

  String get _priceText {
    final q = _quote;
    if (_services.isEmpty) return 'Precio: se acuerda en el local';
    return q.from ? 'desde ${_money(q.total)}' : _money(q.total);
  }

  Future<void> _addToCalendar() async {
    final start = _b.instantOf(_slot!).toUtc();
    final end = start.add(Duration(minutes: _quote.minutes));
    String f(DateTime d) => DateFormat("yyyyMMdd'T'HHmmss'Z'").format(d);
    final uri = Uri.https('calendar.google.com', '/calendar/render', {
      'action': 'TEMPLATE',
      'text': 'Cita en ${widget.store.businessName}',
      'dates': '${f(start)}/${f(end)}',
      'details': _serviceNames,
      if (widget.store.shownAddress != null) 'location': widget.store.shownAddress!,
    });
    await launchUrl(uri, mode: LaunchMode.externalApplication, webOnlyWindowName: '_blank');
  }

  Future<void> _whatsApp() async {
    final text = 'Hola ${widget.store.businessName}, pedí una cita para el ${_dayLong.format(_slot!)} '
        'a las ${_hour.format(_slot!)} ($_serviceNames). Soy ${_name.text.trim()}.';
    await launchUrl(Uri.parse('https://wa.me/${widget.store.whatsapp}?text=${Uri.encodeComponent(text)}'),
        mode: LaunchMode.externalApplication, webOnlyWindowName: '_blank');
  }

  /// «Horas de Bogotá»: el nombre de la ciudad de la zona del negocio
  static String? cityOf(String? zone) {
    if (zone == null || !zone.contains('/')) return null;
    const names = {
      'Bogota': 'Bogotá',
      'Mexico_City': 'Ciudad de México',
      'Buenos_Aires': 'Buenos Aires',
      'New_York': 'Nueva York',
      'Los_Angeles': 'Los Ángeles',
      'Cancun': 'Cancún',
      'Merida': 'Mérida',
      'Panama': 'Panamá',
      'Asuncion': 'Asunción',
    };
    final last = zone.split('/').last;
    return names[last] ?? last.replaceAll('_', ' ');
  }

  // ---------------------------------------------------------------------------

  Widget _section(String title, Widget child, {Widget? trailing}) => Padding(
        padding: const EdgeInsets.only(top: AppSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Expanded(
                  child: Text(title, style: AppText.body(context, weight: FontWeight.w700, color: context.colors.ink))),
              if (trailing != null) trailing,
            ]),
            const SizedBox(height: AppSpace.sm),
            child,
          ],
        ),
      );

  Widget _soonest() {
    final first = _b.earliest(_quote.minutes, staffId: _staffId, now: _now);
    if (first == null) return const SizedBox.shrink();
    final c = context.colors;
    final today = DateUtils.isSameDay(first.start, _now);
    final who = _staffId != null
        ? ' con ${_firstName(_staffId!)}'
        : first.who.isEmpty
            ? ''
            : ' con ${_firstName(first.who.first)}';
    final when =
        '${today ? 'Hoy' : toBeginningOfSentenceCase(_dayShort.format(first.start))} ${_hour.format(first.start)}$who';
    return Material(
      color: c.accent.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(AppRadius.card),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.card),
        onTap: () => _pick(first),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Row(children: [
            Icon(Icons.bolt_outlined, color: c.accent),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Lo antes posible', style: AppText.body(context, weight: FontWeight.w700, color: c.ink)),
                Text(when, style: AppText.small(context)),
              ]),
            ),
            Icon(Icons.chevron_right, color: c.accent),
          ]),
        ),
      ),
    );
  }

  Widget _servicePicker() {
    final c = context.colors;
    Widget option(
            {required bool selected, required String name, required String detail, required VoidCallback onTap}) =>
        Material(
          color: selected ? c.accent.withValues(alpha: 0.10) : c.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.control),
            side: BorderSide(color: selected ? c.accent : c.line, width: selected ? 2 : 1),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.control),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
              child: Row(children: [
                Icon(selected ? Icons.check_circle : Icons.radio_button_unchecked,
                    color: selected ? c.accent : c.inkFaint, size: 22),
                const SizedBox(width: AppSpace.sm),
                Expanded(child: Text(name, style: AppText.body(context, weight: FontWeight.w600, color: c.ink))),
                Text(detail, style: AppText.small(context)),
              ]),
            ),
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final s in _b.services) ...[
          option(
            selected: _services.contains(s.id),
            name: s.name,
            detail: '${s.fromPrice != null ? 'desde ${_money(s.fromPrice!)}' : _money(s.price)} · ${s.durationMin} min',
            onTap: () => _change(() => _services.contains(s.id) ? _services.remove(s.id) : _services.add(s.id)),
          ),
          const SizedBox(height: AppSpace.xs),
        ],
        option(
          selected: _services.isEmpty,
          name: 'Lo decido en el local',
          detail: 'Apartas la hora',
          onTap: () => _change(_services.clear),
        ),
      ],
    );
  }

  Widget _staffPicker() {
    final c = context.colors;
    Widget person(String? id, String label, String initials) {
      final selected = _staffId == id;
      return Padding(
        padding: const EdgeInsets.only(right: AppSpace.md),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.card),
          onTap: () => _change(() => _staffId = id),
          child: SizedBox(
            width: 72,
            child: Column(children: [
              Container(
                width: 56,
                height: 56,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: selected ? c.accent : c.surfaceMuted,
                  border: Border.all(color: selected ? c.accent : c.line, width: 2),
                ),
                child: id == null
                    ? Icon(Icons.groups_outlined, color: selected ? c.onAccent : c.inkMuted)
                    : Text(initials,
                        style: AppText.body(context, weight: FontWeight.w700, color: selected ? c.onAccent : c.ink)),
              ),
              const SizedBox(height: AppSpace.xs),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: AppText.small(context, weight: selected ? FontWeight.w700 : FontWeight.w400, color: c.ink)),
            ]),
          ),
        ),
      );
    }

    String initials(String name) {
      final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
      if (parts.isEmpty) return '?';
      return (parts.first[0] + (parts.length > 1 ? parts[1][0] : '')).toUpperCase();
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        person(null, 'Cualquiera', ''),
        for (final s in _b.staff) person(s.id, s.name.split(' ').first, initials(s.name)),
      ]),
    );
  }

  Widget _calendar() {
    final c = context.colors;
    final minutes = _quote.minutes;
    final last = _b.lastDay(now: _now);
    final firstMonth = DateTime(_now.year, _now.month);
    final lastMonth = DateTime(last.year, last.month);
    final start = _month;
    final lead = start.weekday - 1; // lunes primero
    final days = DateUtils.getDaysInMonth(start.year, start.month);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          IconButton(
            tooltip: 'Mes anterior',
            onPressed:
                start.isAfter(firstMonth) ? () => setState(() => _month = DateTime(start.year, start.month - 1)) : null,
            icon: const Icon(Icons.chevron_left),
          ),
          Expanded(
            child: Text(toBeginningOfSentenceCase(_monthName.format(start)),
                textAlign: TextAlign.center, style: AppText.body(context, weight: FontWeight.w700, color: c.ink)),
          ),
          IconButton(
            tooltip: 'Mes siguiente',
            onPressed:
                start.isBefore(lastMonth) ? () => setState(() => _month = DateTime(start.year, start.month + 1)) : null,
            icon: const Icon(Icons.chevron_right),
          ),
        ]),
        Row(children: [
          for (final d in const ['L', 'M', 'M', 'J', 'V', 'S', 'D'])
            Expanded(child: Text(d, textAlign: TextAlign.center, style: AppText.caption(context, color: c.inkMuted))),
        ]),
        const SizedBox(height: AppSpace.xs),
        GridView.count(
          crossAxisCount: 7,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          childAspectRatio: 1,
          children: [
            for (var i = 0; i < lead; i++) const SizedBox.shrink(),
            for (var d = 1; d <= days; d++) _dayCell(DateTime(start.year, start.month, d), minutes),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        Wrap(spacing: AppSpace.md, children: [
          _legend(c.success, 'Hay horas'),
          _legend(c.warning, 'Pocas'),
          Text('Tachado: lleno o cerrado', style: AppText.caption(context, color: c.inkMuted)),
        ]),
      ],
    );
  }

  Widget _legend(Color color, String text) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 4),
        Text(text, style: AppText.caption(context, color: context.colors.inkMuted)),
      ]);

  Widget _dayCell(DateTime day, int minutes) {
    final c = context.colors;
    final level = _b.dayLevel(day, minutes, staffId: _staffId, now: _now);
    final open = level == DayLevel.open || level == DayLevel.few;
    final selected = DateUtils.isSameDay(day, _day);
    final full = level == DayLevel.full;
    return Padding(
      padding: const EdgeInsets.all(2),
      child: Semantics(
        label: '${_dayLong.format(day)}${open ? '' : full ? ', lleno' : ', cerrado'}',
        button: open,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.control),
          onTap: open ? () => _change(() => _day = day) : null,
          child: Container(
            decoration: BoxDecoration(
              color: selected ? c.accent : null,
              borderRadius: BorderRadius.circular(AppRadius.control),
            ),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text('${day.day}',
                  style: AppText.small(context,
                          weight: selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected
                              ? c.onAccent
                              : open
                                  ? c.ink
                                  : c.inkFaint)
                      .copyWith(decoration: open ? null : TextDecoration.lineThrough)),
              const SizedBox(height: 2),
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: !open
                      ? Colors.transparent
                      : selected
                          ? c.onAccent
                          : level == DayLevel.few
                              ? c.warning
                              : c.success,
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _hours() {
    final c = context.colors;
    final slots = _b.slotsOf(_day, _quote.minutes, staffId: _staffId, now: _now);
    if (slots.isEmpty) {
      return Text('Ese día no se atiende. Elige otro en el calendario.', style: AppText.small(context));
    }
    if (!slots.any((s) => s.free)) {
      return Text('Ese día ya está lleno. Elige otro.', style: AppText.small(context));
    }
    Widget group(String title, List<BookingSlot> list) {
      if (list.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: AppSpace.sm),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: AppText.small(context, weight: FontWeight.w600, color: c.inkMuted)),
          const SizedBox(height: AppSpace.xs),
          Wrap(spacing: AppSpace.xs, runSpacing: AppSpace.xs, children: [for (final s in list) _slotButton(s)]),
        ]),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      group('Mañana', [
        for (final s in slots)
          if (s.start.hour < 12) s
      ]),
      group('Tarde', [
        for (final s in slots)
          if (s.start.hour >= 12) s
      ]),
    ]);
  }

  Widget _slotButton(BookingSlot s) {
    final c = context.colors;
    final selected = s.start == _slot;
    final detail = !s.free
        ? 'Reservada'
        : _staffId != null
            ? 'Libre'
            : s.who.length > 1
                ? '${s.who.length} libres'
                : s.who.isEmpty
                    ? 'Libre'
                    : 'con ${_firstName(s.who.first)}';
    return SizedBox(
      width: 104,
      child: Material(
        color: selected
            ? c.accent
            : s.free
                ? c.surface
                : c.surfaceMuted,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.control),
          side: BorderSide(color: selected ? c.accent : c.line),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.control),
          onTap: s.free ? () => _pick(s) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
            child: Column(children: [
              Text(_hour.format(s.start),
                  style: AppText.body(context,
                          weight: FontWeight.w700,
                          color: selected
                              ? c.onAccent
                              : s.free
                                  ? c.ink
                                  : c.inkFaint)
                      .copyWith(decoration: s.free ? null : TextDecoration.lineThrough)),
              Text(detail,
                  style: AppText.caption(context,
                      color: selected
                          ? c.onAccent
                          : s.free
                              ? c.inkMuted
                              : c.inkFaint)),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _summary() {
    final c = context.colors;
    final slot = _slot;
    final who = _staffId != null ? ' · con ${_firstName(_staffId!)}' : '';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(_serviceNames,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppText.body(context, weight: FontWeight.w600, color: c.ink)),
      Text(
        slot == null
            ? 'Elige el día y la hora'
            : '${toBeginningOfSentenceCase(_dayShort.format(slot))} · ${_hour.format(slot)}$who',
        style: AppText.small(context),
      ),
      Text(_priceText, style: AppText.small(context, weight: FontWeight.w700, color: c.accent)),
    ]);
  }

  Widget _contactFields() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
          controller: _name,
          textCapitalization: TextCapitalization.words,
          autofillHints: const [AutofillHints.name],
          decoration: const InputDecoration(labelText: 'Tu nombre'),
        ),
        const SizedBox(height: AppSpace.sm),
        TextField(
          controller: _phone,
          keyboardType: TextInputType.phone,
          autofillHints: const [AutofillHints.telephoneNumber],
          decoration: const InputDecoration(labelText: 'Tu celular'),
        ),
        const SizedBox(height: AppSpace.xs),
        Text('Lo guardamos en este navegador para tu próxima cita.',
            style: AppText.caption(context, color: context.colors.inkMuted)),
      ]);

  Widget _askButton() => FilledButton(
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        onPressed: _sending || _slot == null ? null : _send,
        child: Text(_sending ? 'Pidiendo tu cita…' : 'Pedir cita'),
      );

  Widget _noSchedule() => Padding(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.schedule_outlined, size: 48, color: context.colors.inkMuted),
          const SizedBox(height: AppSpace.sm),
          Text('${widget.store.businessName} todavía no publica sus horarios.',
              textAlign: TextAlign.center, style: AppText.title(context)),
          const SizedBox(height: AppSpace.xs),
          Text('Escríbele por WhatsApp para pedir tu cita.', textAlign: TextAlign.center, style: AppText.body(context)),
          const SizedBox(height: AppSpace.lg),
          FilledButton.icon(
            onPressed: () => launchUrl(Uri.parse('https://wa.me/${widget.store.whatsapp}'),
                mode: LaunchMode.externalApplication, webOnlyWindowName: '_blank'),
            icon: const Icon(Icons.chat_outlined, size: 18),
            label: const Text('Escribir por WhatsApp'),
          ),
        ]),
      );

  Widget _done() {
    final c = context.colors;
    final address = widget.store.shownAddress;
    final confirmed = _confirmed == true;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Icon(confirmed ? Icons.event_available : Icons.schedule_send_outlined, size: 56, color: c.accent),
            const SizedBox(height: AppSpace.sm),
            Text(
                confirmed ? '¡Listo! Tu cita está confirmada' : 'Tu cita queda por confirmar; te avisamos por WhatsApp',
                textAlign: TextAlign.center,
                style: AppText.title(context)),
            const SizedBox(height: AppSpace.xs),
            Text('${toBeginningOfSentenceCase(_dayLong.format(_slot!))} a las ${_hour.format(_slot!)}',
                textAlign: TextAlign.center, style: AppText.body(context)),
            Text('$_serviceNames · $_priceText', textAlign: TextAlign.center, style: AppText.small(context)),
            if (address != null) ...[
              const SizedBox(height: AppSpace.sm),
              Text('Te esperamos en $address',
                  textAlign: TextAlign.center, style: AppText.small(context, color: c.ink)),
              TextButton.icon(
                onPressed: () => launchUrl(PublicStore.mapsUrl(address, businessName: widget.store.businessName),
                    mode: LaunchMode.externalApplication, webOnlyWindowName: '_blank'),
                icon: const Icon(Icons.place_outlined, size: 18),
                label: const Text('Cómo llegar'),
              ),
            ],
            const SizedBox(height: AppSpace.lg),
            FilledButton.icon(
              onPressed: _addToCalendar,
              icon: const Icon(Icons.calendar_month_outlined, size: 18),
              label: const Text('Agregar a mi calendario'),
            ),
            const SizedBox(height: AppSpace.xs),
            OutlinedButton.icon(
              onPressed: _whatsApp,
              icon: const Icon(Icons.chat_outlined, size: 18),
              label: const Text('Avisar por WhatsApp'),
            ),
            TextButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('Volver a la tienda')),
          ]),
        ),
      ),
    );
  }

  List<Widget> _choices({required bool wide}) {
    final city = cityOf(_b.zone);
    return [
      _soonest(),
      _section('¿Qué te vas a hacer?', _servicePicker()),
      if (_b.staff.isNotEmpty) _section('¿Con quién?', _staffPicker()),
      if (wide)
        Padding(
          padding: const EdgeInsets.only(top: AppSpace.lg),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: _section('¿Qué día?', _calendar())),
            const SizedBox(width: AppSpace.xl),
            Expanded(child: _section(city == null ? '¿A qué hora?' : '¿A qué hora? (horas de $city)', _hours())),
          ]),
        )
      else ...[
        _section('¿Qué día?', _calendar()),
        _section(city == null ? '¿A qué hora?' : '¿A qué hora? (horas de $city)', _hours()),
      ],
      const SizedBox(height: AppSpace.xl),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final title = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Reservar cita'),
      Text(widget.subtitle ?? widget.store.businessName, style: AppText.small(context)),
    ]);
    final rulesOn = _b.rules?.on ?? false;
    Widget body;
    Widget? bottom;
    if (_confirmed != null) {
      body = _done();
    } else if (rulesOn && !_b.hasSchedule) {
      body = Center(child: _noSchedule());
    } else if (wide) {
      // Todo el ancho se desplaza (la rueda del mouse funciona en cualquier parte);
      // el contenido queda centrado con relleno a los costados
      final width = MediaQuery.sizeOf(context).width;
      final side = width > 1260 ? (width - 1200) / 2 : AppSpace.xl;
      body = SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(side, AppSpace.lg, side, AppSpace.xl),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _choices(wide: true))),
          const SizedBox(width: AppSpace.xl),
          SizedBox(
            width: 360,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.lg),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text('Tu reserva', style: AppText.title(context)),
                  const SizedBox(height: AppSpace.sm),
                  _summary(),
                  const Divider(height: AppSpace.xl),
                  _contactFields(),
                  const SizedBox(height: AppSpace.lg),
                  _askButton(),
                ]),
              ),
            ),
          ),
        ]),
      );
    } else if (_details) {
      body = ListView(
        padding: const EdgeInsets.all(AppSpace.lg),
        children: [
          Text('Tu reserva', style: AppText.title(context)),
          const SizedBox(height: AppSpace.sm),
          _summary(),
          TextButton(onPressed: () => setState(() => _details = false), child: const Text('Cambiar')),
          const Divider(height: AppSpace.xl),
          _contactFields(),
          const SizedBox(height: AppSpace.lg),
          _askButton(),
        ],
      );
    } else {
      body = ListView(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
          children: _choices(wide: false));
      bottom = SafeArea(
        child: Container(
          decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.line))),
          padding: const EdgeInsets.all(AppSpace.md),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _summary(),
            const SizedBox(height: AppSpace.sm),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: _slot == null ? null : () => setState(() => _details = true),
              child: const Text('Continuar: tus datos'),
            ),
          ]),
        ),
      );
    }
    return PopScope(
      canPop: !_details || _confirmed != null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _details = false);
      },
      child: Scaffold(
        appBar: AppBar(title: title),
        body: body,
        bottomNavigationBar: bottom,
      ),
    );
  }
}
