import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/data/branch_repository.dart';
import '../../../business/models/business.dart';
import '../../../business/presentation/widgets/branch_picker_sheet.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/join_names.dart';
import '../../data/services_repository.dart';
import '../../models/service_models.dart';
import '../../models/work_schedule.dart';
import 'schedule_editor.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../pro/data/pro_service.dart';
import '../../../../core/design/filter_tabs.dart';

/// Ajustes › Equipo › Personas que hacen los servicios (Pro Servicios).
/// No necesitan cuenta en la app. La comisión es la de cada servicio.
class StaffSection extends StatefulWidget {
  final Business business;
  final bool canEdit;

  const StaffSection({super.key, required this.business, required this.canEdit});

  @override
  State<StaffSection> createState() => _StaffSectionState();
}

class _StaffSectionState extends State<StaffSection> {
  final _repo = ServicesRepository.instance;
  List<StaffMember> _staff = const [];
  Map<String, List<String>> _servicesOf = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final staff = await _repo.getStaff(widget.business.id, includeInactive: true, where: StaffWhere.viewed);
    final services = await _repo.getServices(widget.business.id);
    if (!mounted) return;
    setState(() {
      _staff = staff;
      _servicesOf = {
        for (final s in staff)
          s.id: [for (final sv in services) if (sv.doneBy(s.id)) sv.name],
      };
    });
  }

  Future<void> _edit([StaffMember? person]) async {
    if (await StaffEditor.show(context, business: widget.business, person: person)) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('Personas que hacen los servicios (${_staff.where((s) => s.isActive).length})',
                  style: TextStyle(fontSize: AppText.sizeBodyLarge, fontWeight: FontWeight.w700, color: c.ink)),
            ),
            if (widget.canEdit)
              TextButton.icon(
                onPressed: () => _edit(),
                icon: const Icon(Icons.person_add_alt_outlined, size: 18),
                label: const Text('Agregar'),
              ),
          ],
        ),
        Text('No necesitan cuenta en la app. Toca a una para elegir qué servicios hace.',
            style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
        const SizedBox(height: AppSpace.sm),
        if (_staff.isEmpty)
          AppCard(
            child: Text('Aún no hay nadie. Agrega a quienes lavan, cortan o reparan para asignarles trabajo.',
                style: TextStyle(color: c.inkMuted)),
          ),
        for (final s in _staff) ...[
          AppCard(
            onTap: widget.canEdit ? () => _edit(s) : null,
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
            child: Row(
              children: [
                CircleAvatar(
                  backgroundColor: c.surfaceMuted,
                  child: Text(s.initials, style: TextStyle(color: c.ink, fontWeight: FontWeight.w700)),
                ),
                const SizedBox(width: AppSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(s.name,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: s.isActive ? c.ink : c.inkFaint,
                            decoration: s.isActive ? null : TextDecoration.lineThrough,
                          )),
                      Text(
                        [
                          if (!s.isActive) 'Ya no trabaja aquí',
                          if (BranchRepository.instance.hasBranches) BranchRepository.instance.nameOf(s.branchId),
                          if ((_servicesOf[s.id] ?? const []).isEmpty)
                            'Sin servicios asignados'
                          else
                            (_servicesOf[s.id]!).join(', '),
                          if ((s.phone ?? '').isNotEmpty) s.phone!,
                        ].join(' · '),
                        style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkMuted),
                      ),
                    ],
                  ),
                ),
                if (widget.canEdit) Icon(Icons.chevron_right_outlined, color: c.inkFaint),
              ],
            ),
          ),
          const SizedBox(height: AppSpace.sm),
        ],
      ],
    );
  }
}

/// LA hoja para agregar o editar a una persona que hace los servicios. Se abre
/// desde Ajustes › Equipo y desde Servicios › Empleados (la misma, sin copias).
class StaffEditor extends StatefulWidget {
  final Business business;
  final StaffMember? person;

  const StaffEditor({super.key, required this.business, this.person});

  /// true si se guardó
  /// Empleados sin Pro Servicios (0.14.0)
  static const freeLimit = 3;

  static Future<bool> show(BuildContext context, {required Business business, StaffMember? person}) async {
    // Plan gratis: hasta 3 empleados activos
    if (person == null && !ProService.instance.status.value.services) {
      final active = (await ServicesRepository.instance.getStaff(business.id, where: StaffWhere.all)).where((s) => s.isActive).length;
      if (active >= freeLimit) {
        if (context.mounted) {
          AppToast.showWarning(context,
              'Con el plan gratis puedes tener hasta $freeLimit empleados. Con Pro Servicios, sin límite y con comisiones.');
        }
        return false;
      }
    }
    if (!context.mounted) return false;
    final saved = await AppSheet.show<bool>(
      context: context,
      title: person == null ? 'Agregar empleado' : 'Editar empleado',
      subtitle: 'No necesita cuenta en la app.',
      builder: (_) => StaffEditor(business: business, person: person),
    );
    return saved == true;
  }

  @override
  State<StaffEditor> createState() => _StaffEditorState();
}

class _StaffEditorState extends State<StaffEditor> {
  late final _name = TextEditingController(text: widget.person?.name ?? '');
  late final _phone = TextEditingController(text: widget.person?.phone ?? '');
  late final _document = TextEditingController(text: widget.person?.document ?? '');
  late bool _active = widget.person?.isActive ?? true;

  /// Horario propio; null = usa el del negocio
  late WorkSchedule? _schedule = WorkSchedule.decode(widget.person?.schedule);

  /// Alquiler de silla (0.14.0, Pro Servicios)
  late bool _rents = widget.person?.rentsChair ?? false;
  late final _rent = TextEditingController(
      text: (widget.person?.chairRent ?? 0) > 0 ? widget.person!.chairRent!.round().toString() : '');
  late String _period = widget.person?.rentPeriod ?? 'SEMANA';
  bool _saving = false;

  /// Qué servicios hace (0.18.32): el catálogo del negocio y lo que se tocó aquí
  late final StaffMember _base = widget.person ?? ServicesRepository.instance.newStaff(widget.business.id, '');
  List<ShopService> _services = const [];
  List<StaffMember> _everyone = const [];
  final Map<String, bool> _choices = {};
  String? _alone;

  @override
  void initState() {
    super.initState();
    if (widget.business.servicesEnabled && Permissions.mine(Perm.servicesSetup)) _loadServices();
  }

  Future<void> _loadServices() async {
    final repo = ServicesRepository.instance;
    final services = await repo.getServices(widget.business.id);
    final everyone = await repo.getStaff(widget.business.id, where: StaffWhere.all);
    if (mounted) setState(() => (_services = services, _everyone = everyone));
  }

  void _toggle(ShopService s, bool does) => setState(() {
        final possible = ServicesRepository.withStaff(s, _base.id, does, _everyone) != null;
        _alone = possible ? null : s.name;
        if (possible) _choices[s.id] = does;
      });

  Widget _servicePicker(BuildContext context) {
    final forOthers = [for (final s in _services) if (s.staffIds.isEmpty && _choices[s.id] == false) s.name];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: AppSpace.md),
        Text('¿Qué servicios hace?', style: AppText.small(context, weight: FontWeight.w700)),
        const SizedBox(height: AppSpace.xs),
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: [
            for (final s in _services)
              FilterChip(
                label: Text(s.name),
                selected: _choices[s.id] ?? s.doneBy(_base.id),
                onSelected: (v) => _toggle(s, v),
              ),
          ],
        ),
        if (_alone != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.xs),
            child: Text('Nadie más hace $_alone. Elige primero a otra persona en Servicios › Precios.',
                style: AppText.small(context, color: context.colors.danger)),
          ),
        if (forOthers.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.xs),
            child: Text('${joinNames(forOthers)} ${forOthers.length == 1 ? 'queda' : 'quedan'} para los demás empleados.',
                style: AppText.small(context)),
          ),
      ],
    );
  }

  Future<void> _editSchedule() async {
    final picked = await ScheduleEditor.show(
      context,
      title: 'Horario propio',
      subtitle: 'Reemplaza al horario del negocio solo para esta persona. Con almuerzo, la tienda no ofrece esas horas.',
      initial: _schedule,
      removeLabel: 'Usar el horario del negocio',
      lunch: true,
    );
    if (picked != null && mounted) setState(() => _schedule = picked.isEmpty ? null : picked);
  }

  /// Trasladar a otra sede (0.18.13; solo dueño y administradores). Se guarda de una
  /// vez y cierra la hoja.
  Future<void> _transfer() async {
    final person = widget.person!;
    final repo = ServicesRepository.instance;
    final check = await repo.checkTransfer(person);
    if (!mounted) return;
    if (check.working) {
      // En ventana: un aviso abajo quedaba tapado por esta hoja (prueba en Chrome)
      await AppDialog.show<void>(
        context: context,
        icon: Icons.info_outline,
        title: 'Todavía no se puede trasladar',
        subtitle: '${person.name} está haciendo un servicio: termínalo o pásaselo a otra persona primero.',
        actions: [
          Builder(builder: (ctx) => FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido'))),
        ],
      );
      return;
    }
    final here = BranchRepository.instance.nameOf(person.branchId);
    final choice = await BranchPickerSheet.chooseWorkplace(
      context,
      title: 'Sede de ${person.name}',
      current: person.branchId,
      notes: [
        if (check.unpaid > 0) 'Tiene ${CurrencyFormatter.format(check.unpaid)} sin pagar en $here. Se le pagan allá.',
        if (check.appointments > 0)
          '${check.appointments == 1 ? 'Su cita' : 'Sus ${check.appointments} citas'} en $here '
              '${check.appointments == 1 ? 'queda' : 'quedan'} para «cualquiera».',
        if ((person.memberEmail ?? '').isNotEmpty) 'Su cuenta en la app pasa con ella a la misma sede.',
      ],
    );
    if (choice == null || !mounted) return;
    try {
      await repo.transferStaff(person, choice.id);
    } on StateError catch (e) {
      if (mounted) AppToast.showWarning(context, e.message);
      return;
    }
    if (!mounted) return;
    AppToast.showSuccess(context, '${person.name} ahora trabaja en ${BranchRepository.instance.nameOf(choice.id)}.');
    Navigator.pop(context, true);
  }

  @override
  void dispose() {
    for (final c in [_name, _phone, _document, _rent]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      AppToast.showWarning(context, 'Escribe el nombre.');
      return;
    }
    setState(() => _saving = true);
    final repo = ServicesRepository.instance;
    final base = _base;
    final phone = _phone.text.trim();
    final doc = _document.text.trim();
    await repo.saveStaff(StaffMember(
      id: base.id,
      businessId: base.businessId,
      name: name,
      phone: phone.isEmpty ? null : phone,
      document: doc.isEmpty ? null : doc,
      // La comisión propia ya no se usa: cuenta la de cada servicio
      commissionPct: null,
      isActive: _active,
      memberEmail: base.memberEmail,
      schedule: _schedule?.encode(),
      chairRent: _rents ? double.tryParse(_rent.text.trim()) : null,
      rentPeriod: _rents ? _period : null,
      branchId: base.branchId,
      createdAt: base.createdAt,
      updatedAt: DateTime.now(),
    ));
    try {
      await repo.setStaffServices(widget.business.id, base.id, _choices);
    } on StateError catch (e) {
      // Otra persona cambió Precios mientras tanto: los datos sí quedaron guardados
      if (mounted) AppToast.showWarning(context, e.message);
    }
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            autofocus: widget.person == null,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Nombre'),
          ),
          const SizedBox(height: AppSpace.sm),
          TextField(
            controller: _phone,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(labelText: 'Celular (opcional)'),
          ),
          const SizedBox(height: AppSpace.sm),
          TextField(
            controller: _document,
            decoration: const InputDecoration(labelText: 'Documento (opcional)'),
          ),
          if (_services.isNotEmpty) _servicePicker(context),
          // Sede (0.18.13): se traslada con su botón; solo dueño y administradores
          if (widget.person != null && BranchRepository.instance.hasBranches)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.place_outlined),
              title: const Text('Sede'),
              subtitle: Text(BranchRepository.instance.nameOf(widget.person!.branchId)),
              trailing: BranchRepository.instance.canSwitch
                  ? TextButton(onPressed: _saving ? null : _transfer, child: const Text('Trasladar'))
                  : null,
            ),
          // Horario propio: Pro Servicios
          if (ProService.instance.status.value.services) ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.schedule_outlined),
            title: const Text('Horario'),
            subtitle: Text(_schedule == null ? 'Usa el horario del negocio' : _schedule!.describe()),
            trailing: TextButton(onPressed: _editSchedule, child: Text(_schedule == null ? 'Poner uno propio' : 'Cambiar')),
          ),
          // ¿Cómo gana? Comisión por servicio o alquiler de silla (Pro Servicios)
          if (ProService.instance.status.value.services) ...[
            const SizedBox(height: AppSpace.sm),
            Text('¿Cómo gana?', style: AppText.small(context, weight: FontWeight.w700)),
            const SizedBox(height: AppSpace.xs),
            FilterTabs<bool>(
              options: const {false: 'Comisión por servicio', true: 'Alquila la silla'},
              value: _rents,
              onChanged: (v) => setState(() => _rents = v),
            ),
            if (_rents) ...[
              const SizedBox(height: AppSpace.sm),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _rent,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(labelText: 'Alquiler', prefixText: '\$ '),
                    ),
                  ),
                  const SizedBox(width: AppSpace.sm),
                  FilterTabs<String>(
                    options: const {'DIA': 'Día', 'SEMANA': 'Semana', 'MES': 'Mes'},
                    value: _period,
                    onChanged: (v) => setState(() => _period = v),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.xs),
              // Cada cuánto, en palabras (0.18.22): «$100.000 por semana»
              if (double.tryParse(_rent.text.trim()) case final rent? when rent > 0)
                Text('${CurrencyFormatter.format(rent)} por ${const {'DIA': 'día', 'SEMANA': 'semana', 'MES': 'mes'}[_period]}',
                    style: AppText.body(context, weight: FontWeight.w600)),
              Text('Se queda con todo lo de sus servicios; al pagarle se descuenta el alquiler.',
                  style: AppText.caption(context)),
            ],
          ],
          if (widget.person != null)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _active,
              onChanged: (v) => setState(() => _active = v),
              title: const Text('Trabaja aquí'),
              subtitle: const Text('Apágalo si ya no trabaja; su historial se conserva'),
            ),
          const SizedBox(height: AppSpace.md),
          FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Guardando…' : 'Guardar')),
        ],
    );
  }
}
