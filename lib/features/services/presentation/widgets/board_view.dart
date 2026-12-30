import 'dart:async';

import '../../../../core/services/data_events.dart';
import '../../../../core/utils/business_clock.dart';
import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/choice_box.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/design/primary_action_button.dart';
import '../../../../core/permissions/permissions.dart';
import '../../../../core/permissions/permission_guard.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/models/business.dart';
import '../../data/order_whatsapp.dart';
import '../../../business/data/branch_repository.dart';
import '../../data/service_board.dart';
import '../../data/service_cloud.dart';
import '../../data/services_repository.dart';
import '../../data/services_sync.dart';
import '../../models/phase_messages.dart';
import '../../models/service_models.dart';
import '../../../sales/data/sales_repository.dart';
import 'service_receipt.dart';
import 'checkout_form.dart';
import 'correct_data_sheet.dart';
import 'order_tag.dart';
import 'receive_form.dart';
import 'service_picker_sheet.dart';
import 'services_plan.dart';
import 'services_actions.dart';
import 'split_view.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/status_pill.dart';
import '../../../sales/presentation/widgets/sale_document.dart';
import '../../models/order_extra.dart';
import '../../models/work_schedule.dart';

/// Servicios › Hoy (0.18.31): la lista de lo que hay en el local, en tres grupos (por
/// cobrar, en proceso y en espera), y el detalle del que se elige: al lado en el
/// computador, ahí mismo en el celular. Aplica las reglas de [ServiceBoard].
class ServiceBoardView extends StatefulWidget {
  final Business business;
  final ServiceTemplate template;
  final VoidCallback? onOpenAttendance;

  /// Rediseño 0.18.15: el botón principal («+ Recibir cliente») está en la pestaña
  /// Servicios y llega por aquí. Sin esto, Hoy muestra su propio botón.
  final ServicesActions? actions;

  /// Recibir o Cobrar se abrió (o se cerró) al lado de la lista
  final ValueChanged<bool>? onFormOpen;

  const ServiceBoardView(
      {super.key, required this.business, required this.template, this.onOpenAttendance, this.actions, this.onFormOpen});

  @override
  State<ServiceBoardView> createState() => _ServiceBoardViewState();
}

class _ServiceBoardViewState extends State<ServiceBoardView> {
  final _repo = ServicesRepository.instance;
  ServiceBoard? _board;
  bool _busy = false;

  /// El trabajo elegido: abierto en la lista (celular) o en el detalle (computador)
  String? _selectedId;

  /// Computador: la lista a la izquierda y el detalle a la derecha
  bool _wide = false;

  /// Recibir o Cobrar abiertos al lado de la lista; null = se ve el detalle
  bool _receiving = false;
  WorkOrder? _charging;
  bool _formBusy = false;

  /// El servicio del cobro abierto ya quedó cobrado (puede faltar un producto)
  bool _paid = false;

  final _receiveKey = GlobalKey<ReceiveFormState>();

  bool get _formOpen => _receiving || _charging != null;

  void _setForm({bool receiving = false, WorkOrder? charging}) {
    setState(() {
      _receiving = receiving;
      _charging = charging;
      _formBusy = false;
      _paid = false;
    });
    widget.onFormOpen?.call(_formOpen);
  }

  ServiceTemplate get _t => widget.template;

  @override
  void initState() {
    super.initState();
    widget.actions?.addListener(_onAction);
    _load();
    // Al día entre equipos (0.18.33)
    DataEvents.instance.servicesVersion.addListener(_onRemote);
    ServicesSync.instance.listen(widget.business.id);
    unawaited(ServicesSync.instance.pull(widget.business.id));
    // «Lleva 12 min» y «¿Ya terminaste?» cambian con la hora, sin tocar nada
    _clockTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      setState(() {});
      _publishTimes();
    });
    // Una acción pedida justo antes de abrir Hoy no se pierde
    WidgetsBinding.instance.addPostFrameCallback((_) => _onAction());
  }

  @override
  void dispose() {
    widget.actions?.removeListener(_onAction);
    DataEvents.instance.servicesVersion.removeListener(_onRemote);
    _clockTimer?.cancel();
    super.dispose();
  }

  Timer? _clockTimer;
  int _loads = 0;

  /// Mientras se guarda algo aquí no hace falta: al terminar se recarga
  void _onRemote() {
    if (mounted && !_busy) _load();
  }

  /// Deslizar para actualizar trae lo de los otros equipos
  Future<void> _refresh() async {
    await ServicesSync.instance.pull(widget.business.id);
    await _load();
  }

  void _onAction() {
    if (mounted && (widget.actions?.take(ServicesAction.receive) ?? false)) _receive();
  }

  Future<void> _load() async {
    final load = ++_loads;
    final board = await _repo.loadBoard(widget.business.id);
    // Dos recargas seguidas: manda la última
    if (!mounted || load != _loads) return;
    setState(() => _board = board);
    _publishTimes();
    // Lo que se estaba cobrando aquí ya se cobró o se canceló en otro equipo
    final charging = _charging;
    if (charging != null && !_paid && !_formBusy && !board.orders.any((o) => o.id == charging.id && o.isOpen)) {
      _setForm();
      AppToast.showWarning(context, '${charging.title} ya se cerró en otro equipo.');
    }
  }

  /// Las horas que ven el cliente y el televisor son las de este tablero (0.18.34)
  void _publishTimes() {
    if (_board case final board?) {
      unawaited(ServiceCloud.instance.publishTimes(widget.business, board, branchId: BranchRepository.active));
    }
  }

  String _names(List<String> ids) =>
      ids.map((id) => _board?.staffOf(id)?.name.split(' ').first ?? 'Alguien').join(' y ');

  /// Ejecuta una acción, muestra el motivo si las reglas no la permiten y recarga
  Future<T?> _run<T>(Future<T> Function() action) async {
    if (_busy) return null;
    setState(() => _busy = true);
    try {
      return await action();
    } on StateError catch (e) {
      if (mounted) AppToast.showWarning(context, e.message);
      return null;
    } catch (e) {
      if (mounted) AppToast.showError(context, e.toString().replaceFirst('Exception: ', ''));
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
      await _load();
    }
  }

  Map<String, String> get _staffNames => {for (final s in _board?.staff ?? const <StaffMember>[]) s.id: s.name};

  /// Ofrece enviar el mensaje de la fase por WhatsApp (si está encendida y hay número)
  Future<void> _offerPhase(WorkOrder order, MessagePhase phase, {bool askEvenWithoutPhone = false}) async {
    if (!mounted) return;
    if (!askEvenWithoutPhone && (order.customerPhone ?? '').trim().isEmpty) return;
    final board = _board;
    final text = OrderWhatsApp.phaseText(
      phase,
      order,
      widget.business,
      staffNames: _staffNames,
      turn: board?.turnOf(order),
      waitMinutes: board?.estimatedWait(order),
    );
    if (text == null) {
      if (askEvenWithoutPhone) AppToast.showWarning(context, 'El mensaje «${phase.label}» está apagado en Mensajes.');
      return;
    }
    final send = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
title: '¿Le escribes por WhatsApp? · ${phase.label}',
content: Text(text),
actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Enviar')),
        ],
),
    );
    if (send == true) await OrderWhatsApp.send(order, widget.business, text);
  }

  /// Menú «Enviar mensaje»: elegir la fase
  Future<void> _chooseMessage(WorkOrder order) async {
    final enabled = [
      for (final p in MessagePhase.values)
        if (PhaseMessages.of(widget.business.serviceMessages, _t).phases[p]!.enabled) p,
    ];
    if (enabled.isEmpty) {
      AppToast.showWarning(context, 'Todos los mensajes están apagados. Enciéndelos en Servicios › Mensajes.');
      return;
    }
    final phase = await showModalBottomSheet<MessagePhase>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final p in enabled)
              ListTile(
                leading: const Icon(Icons.chat_outlined),
                title: Text(p.label),
                subtitle: Text(p.when),
                onTap: () => Navigator.pop(ctx, p),
              ),
          ],
        ),
      ),
    );
    if (phase != null) await _offerPhase(order, phase, askEvenWithoutPhone: true);
  }

  Future<void> _receive() async {
    if (!PermissionGuard.check(context, Perm.servicesWork)) return;
    if (!await ServicesPlan.ensure(context, widget.business) || !mounted) return;
    if (_wide) return _setForm(receiving: true);
    await _received(await ReceiveForm.open(context, business: widget.business, template: _t));
  }

  Future<void> _received(ReceiveResult? result) async {
    if (!mounted) return;
    if (_formOpen) _setForm();
    if (result == null) return;
    setState(() => _selectedId = result.order.id);
    await _load();
    if (result.created) await _showOrderTicket(result.order);
  }

  /// La orden de servicio como tiquete (0.14.0): número, placa o cliente, servicios y
  /// sello RECIBIDO. Se comparte como imagen o se envía el mensaje «Recibido».
  Future<void> _showOrderTicket(WorkOrder o) async {
    if (!mounted) return;
    final doc = SaleDocument(
      title: 'Orden de servicio',
      number: o.number,
      date: o.createdAt,
      lines: [
        for (final l in o.lines)
          SaleDocumentLine(quantity: 1, name: l.quantityLabel == null ? l.name : '${l.name} (${l.quantityLabel})', unitPrice: l.price, total: l.price),
      ],
      total: o.subtotal,
      totalLabel: 'Total estimado',
      customerName: (o.customerName ?? '').isEmpty ? null : o.customerName,
      notes: [
        if ((o.plate ?? '').isNotEmpty) '${_t.identifierLabel ?? 'Placa'}: ${o.plate}',
        if (o.vehicleKind != null) _t.vehicleLabel(o.vehicleKind),
        if ((o.notes ?? '').isNotEmpty) o.notes!,
        if (o.extra.dueAt != null) 'Entrega: ${o.extra.dueAt!.day}/${o.extra.dueAt!.month}/${o.extra.dueAt!.year}',
        if ((o.extra.accessories ?? '').isNotEmpty) 'Deja: ${o.extra.accessories}',
        if ((o.extra.warrantyDays ?? 0) > 0) 'Garantía: ${o.extra.warrantyDays} días desde la entrega',
        if (o.extra.awaitingApproval) 'Presupuesto por aprobar',
      ].join(' · '),
      closing: 'Te avisamos cuando esté listo.',
      stamp: TicketStamp('RECIBIDO', detail: '${o.createdAt.day}/${o.createdAt.month} ${o.createdAt.hour}:${o.createdAt.minute.toString().padLeft(2, '0')}', tone: AppTone.info),
    );
    await TicketViewer.show(
      context,
      business: widget.business,
      businessName: widget.business.name,
      doc: doc,
      headline: 'Orden recibida',
      headlineTone: AppTone.info,
      subline: o.title,
      primary: (o.customerPhone ?? '').trim().isEmpty
          ? null
          : (label: 'Avisar «Recibido» por WhatsApp', icon: Icons.chat_outlined, onTap: () => _offerPhase(o, MessagePhase.received)),
    );
  }

  /// Empezar: con [who] (el botón «Empezar con ANDRÉS», 0.18.15) o eligiendo quién
  Future<void> _start(WorkOrder order, int index, {String? who}) async {
    if (!PermissionGuard.check(context, Perm.servicesWork)) return;
    final board = _board;
    if (board == null) return;
    final chosen = who != null ? [who] : await _pickStaff(order, index, board);
    if (chosen == null || chosen.isEmpty) return;
    final updated = await _run(() => _repo.startLine(order, index, chosen, board: board));
    // El primer servicio que empieza: mensaje «En proceso»
    if (updated != null && order.status == WorkOrder.waiting && !order.lines.any((l) => !l.isPending)) {
      await _offerPhase(updated, MessagePhase.inProgress);
    }
  }

  Future<void> _finish(WorkOrder order, int index, {bool late = false}) async {
    if (!PermissionGuard.check(context, Perm.servicesWork)) return;
    final freed = order.lines[index].staffIds;
    final updated = await _run(() => _repo.finishLine(order, index, late: late));
    if (updated == null || !mounted) return;
    if (updated.status == WorkOrder.ready) await _offerReadyMessage(updated);
    // Quien terminó queda libre: se le sugiere lo siguiente de la cola
    for (final id in freed) {
      final board = _board;
      final next = board?.suggestionFor(id);
      if (board == null || next == null || !mounted) continue;
      final line = next.order.lines[next.index];
      final turn = board.turnOf(next.order);
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AppDialog(
title: '${board.staffOf(id)?.name ?? 'Alguien'} quedó libre',
content: Text('¿Empieza ${line.name} de ${next.order.title}${turn == null ? '' : ' (turno $turn)'}?'),
actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ahora no')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Empezar')),
          ],
),
      );
      if (go == true) await _run(() => _repo.startLine(next.order, next.index, [id], board: board));
    }
  }

  Future<void> _offerReadyMessage(WorkOrder order) async {
    if ((order.customerPhone ?? '').trim().isEmpty) {
      AppToast.showSuccess(context, '${order.title} está ${_t.readyLabel.toLowerCase()} para cobrar.');
      return;
    }
    await _offerPhase(order, MessagePhase.ready);
  }

  Future<void> _revert(WorkOrder order) async {
    if (!PermissionGuard.check(context, Perm.servicesWork)) return;
    final board = _board;
    if (board == null) return;
    final candidates = [
      for (var i = 0; i < order.lines.length; i++)
        if (!order.lines[i].isPending) i,
    ];
    if (candidates.isEmpty) {
      AppToast.showWarning(context, 'Ningún servicio ha empezado todavía.');
      return;
    }
    var index = candidates.last;
    // Si quien lo hizo ya está ocupado, se propone la espera (0.18.32)
    bool fits(int i) => order.lines[i].staffIds.every(board.hasRoom);
    var toPending = !fits(index);
    var note = '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AppDialog(
title: 'Retroceder un servicio',
content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RadioGroup<int>(
                groupValue: index,
                onChanged: (v) => setLocal(() {
                  index = v ?? index;
                  toPending = !fits(index);
                }),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final i in candidates)
                      RadioListTile<int>(
                        contentPadding: EdgeInsets.zero,
                        value: i,
                        title: Text(order.lines[i].name),
                        subtitle: Text(order.lines[i].isDone ? _t.readyLabel : 'En proceso: vuelve a la espera'),
                      ),
                  ],
                ),
              ),
              if (order.lines[index].isDone) ...[
                Text('¿A dónde vuelve?', style: AppText.small(ctx, weight: FontWeight.w600, color: ctx.colors.ink)),
                const SizedBox(height: AppSpace.sm),
                ChoiceBoxes<bool>(
                  neutral: true,
                  options: [
                    (value: false, label: 'En proceso', detail: order.lines[index].staffIds.isEmpty ? null : 'Con ${_names(order.lines[index].staffIds)}'),
                    (value: true, label: 'A la espera', detail: 'Lo toma quien esté libre'),
                  ],
                  value: toPending,
                  onChanged: (v) => setLocal(() => toPending = v),
                ),
                const SizedBox(height: AppSpace.md),
              ],
              TextField(
                onChanged: (v) => note = v,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Motivo (queda en la actividad)'),
              ),
            ],
          ),
actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Retroceder')),
          ],
),
      ),
    );
    if (ok == true) await _run(() => _repo.revertLine(order, index, board: board, note: note, toPending: toPending));
  }

  /// Agregar, quitar o cambiar servicios de un trabajo que ya llegó (0.18.15). Lo que ya
  /// empezó no se quita; precio y estado se recalculan. En el salón aquí se elige el largo.
  Future<void> _changeServices(WorkOrder order) async {
    if (!PermissionGuard.check(context, Perm.servicesWork)) return;
    final pick = await ServicePickerSheet.show(
      context,
      businessId: widget.business.id,
      template: _t,
      title: 'Servicios de ${order.title}',
      subtitle: 'Lo que ya empezó no se puede quitar.',
      selected: {for (final l in order.lines) l.serviceId},
      locked: {for (final l in order.lines) if (!l.isPending) l.serviceId},
      kind: order.vehicleKind,
    );
    if (pick == null || !mounted) return;
    final updated = await _run(() => _repo.changeServices(order, pick.services, kind: pick.kind));
    if (updated != null && mounted) AppToast.showSuccess(context, 'Servicios de ${order.title} actualizados.');
  }

  /// Placa, tipo, nombre o WhatsApp mal escritos al recibir (0.18.32)
  Future<void> _correct(WorkOrder order) async {
    if (!PermissionGuard.check(context, Perm.servicesWork)) return;
    final saved = await CorrectDataSheet.show(context, order: order, template: _t, others: _board?.orders ?? const []);
    if (saved == null) return;
    await _load();
    if (mounted) AppToast.showSuccess(context, 'Datos de ${saved.title} corregidos.');
  }

  Future<void> _cancel(WorkOrder order) async {
    if (!PermissionGuard.check(context, Perm.servicesWork)) return;
    if (order.lines.any((l) => l.isInProgress)) {
      AppToast.showWarning(context, 'Hay un servicio en proceso: termínalo o retrocédelo primero.');
      return;
    }
    final done = [for (final l in order.lines) if (l.isDone) l.name];
    var reason = '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AppDialog(
          title: '¿Cancelar ${order.title}?',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(done.isEmpty
                  ? 'Sale de Hoy sin cobrar nada.'
                  : 'Ya se hizo ${done.join(' y ')}. Si lo cancelas, no se cobra ni deja comisión.'),
              // Con algo ya hecho hay que decir por qué (0.18.32)
              if (done.isNotEmpty) ...[
                const SizedBox(height: AppSpace.md),
                TextField(
                  key: const ValueKey('cancel-reason'),
                  autofocus: true,
                  maxLength: 150,
                  textCapitalization: TextCapitalization.sentences,
                  onChanged: (v) => setLocal(() => reason = v),
                  decoration: const InputDecoration(labelText: '¿Por qué se cancela?', helperText: 'Queda en Historial con tu nombre'),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Volver')),
            FilledButton(
              onPressed: done.isNotEmpty && reason.trim().isEmpty ? null : () => Navigator.pop(ctx, true),
              child: const Text('Cancelar trabajo'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) await _run(() => _repo.cancel(order, reason: reason));
  }

  Future<void> _checkout(WorkOrder order) async {
    // Ya estaba cobrado y no se había marcado (0.18.30): no se cobra otra vez
    if (await _repo.settleIfCharged(order) != null) {
      await _load();
      if (mounted) AppToast.showInfo(context, '${order.title} ya estaba cobrado. Quedó en el historial.');
      return;
    }
    if (!mounted) return;
    setState(() => _selectedId = order.id);
    if (_wide) return _setForm(charging: order);
    final paid = await CheckoutForm.open(context, order: order, business: widget.business, staffNames: _staffNames);
    if (paid) await _charged(order);
  }

  /// Quedó cobrado: sale el recibo; desde ahí se le escribe al cliente (0.18.29)
  Future<void> _charged(WorkOrder order) async {
    await _load();
    final delivered = await _repo.getOrder(order.id);
    final sale = delivered == null || delivered.saleIds.isEmpty ? null : await SalesRepository.instance.getSaleById(delivered.saleIds.first);
    final receipt = sale == null ? null : await ServiceReceipt.of(sale);
    if (!mounted) return;
    if (receipt == null) return AppToast.showSuccess(context, 'Cobrado. ${order.title} se entregó.');
    await receipt.show(context, justPaid: true);
  }

  /// Elegir quién hace el servicio: solo quienes vinieron, están libres y lo hacen
  Future<List<String>?> _pickStaff(WorkOrder order, int index, ServiceBoard board) async {
    final eligible = board.eligibleFor(order, index);
    final line = order.lines[index];
    if (eligible.isEmpty) {
      final reasons = [
        for (final s in board.staff.where((s) => s.isActive))
          if (board.whyNotStart(order, index, s.id) case final why?) why,
      ];
      await showDialog<void>(
        context: context,
        builder: (ctx) => AppDialog(
title: 'Nadie libre para este servicio',
content: Text(
            reasons.isEmpty
                ? 'Agrega a los empleados en Servicios › Empleados.'
                : '${line.name} queda en cola y se le sugiere a quien se libere primero.\n\n${reasons.join('\n')}',
          ),
actions: [
            if (widget.onOpenAttendance != null)
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  widget.onOpenAttendance!();
                },
                child: const Text('Ir a Empleados'),
              ),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido')),
          ],
),
      );
      return null;
    }
    final selected = <String>{if (eligible.length == 1) eligible.first.id};
    return showModalBottomSheet<List<String>>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final c = ctx.colors;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.lg),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('¿Quién hace ${line.name}?', style: TextStyle(fontSize: AppText.sizeTitle, fontWeight: FontWeight.w700, color: c.ink)),
                  Text('Solo aparecen quienes vinieron, están libres y hacen este servicio.',
                      style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
                  const SizedBox(height: AppSpace.sm),
                  for (final s in eligible)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: selected.contains(s.id),
                      onChanged: (v) => setLocal(() => v == true ? selected.add(s.id) : selected.remove(s.id)),
                      title: Text(s.name),
                    ),
                  const SizedBox(height: AppSpace.sm),
                  FilledButton(
                    onPressed: selected.isEmpty ? null : () => Navigator.pop(ctx, selected.toList()),
                    child: const Text('Empezar'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        _wide = box.maxWidth >= SplitView.wideFrom;
        final board = _board;
        // Recibir se abre sin esperar la lista
        if (board == null && !_receiving) return const Center(child: CircularProgressIndicator());
        return Stack(
          children: [
            RefreshIndicator(
              onRefresh: _refresh,
              child: ContentListView(
                maxWidth: SplitView.maxWidth,
                padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.lg, AppSpace.lg, 120),
                children: board == null ? [_form()] : _content(board),
              ),
            ),
            if (widget.actions == null && !_formOpen)
              Positioned(
                left: AppSpace.lg,
                bottom: MediaQuery.of(context).padding.bottom + AppSpace.lg,
                child: PrimaryActionButton(label: 'Recibir', onPressed: _busy ? null : _receive),
              ),
          ],
        );
      },
    );
  }

  /// Recibir o Cobrar, al lado de la lista
  Widget _form() {
    final order = _charging;
    if (order == null) {
      return ReceiveForm(
        key: _receiveKey,
        business: widget.business,
        template: _t,
        embedded: true,
        onDone: _received,
      );
    }
    return CheckoutForm(
      key: ValueKey('form-charge-${order.id}'),
      order: order,
      business: widget.business,
      staffNames: _staffNames,
      embedded: true,
      onBusy: (busy) => setState(() => _formBusy = busy),
      onCharged: () => _paid = true,
      onDone: () {
        final paid = _paid;
        _setForm();
        if (paid) _charged(order);
      },
    );
  }

  List<Widget> _content(ServiceBoard board) {
    final open = board.orders.where((o) => o.isOpen).toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final ready = [for (final o in open) if (o.status == WorkOrder.ready) o];
    final working = [for (final o in open) if (o.status == WorkOrder.inProgress) o];
    final waiting = [for (final o in open) if (o.status != WorkOrder.ready && o.status != WorkOrder.inProgress) o];
    final starts = board.nextStarts;
    final deliveredToday = board.orders.where((o) => o.status == WorkOrder.delivered).length;

    final list = ListCard(
          children: [
            for (final (title, value, orders) in [
              (_t.feminine ? 'Listas para cobrar' : 'Listos para cobrar', CurrencyFormatter.format(ready.fold(0.0, (t, o) => t + o.subtotal)), ready),
              (_t.inProgress, '${working.length}', working),
              (_t.waitingLabel, '${waiting.length}', waiting),
            ])
              if (orders.isNotEmpty) ...[
                GroupTitle(title, value),
                for (final o in orders) _row(board, o, starts),
              ],
          ],
    );
    final empty = EmptyList('No hay ${_t.unitPlural.toLowerCase()} por ahora', detail: 'Toca «Recibir» cuando llegue un cliente.');
    final left = open.isEmpty ? empty : list;
    final selected = open.where((o) => o.id == _selectedId).firstOrNull;

    return [
      ..._notices(board),
      for (final ref in board.overdue(appNow()).take(3)) _askDone(board, ref),
      if (!_wide || (open.isEmpty && !_formOpen))
        _formOpen ? _form() : left
      else
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Mientras se guarda un cobro no se cambia de trabajo
            SizedBox(width: 400, child: IgnorePointer(ignoring: _formBusy, child: left)),
            const SizedBox(width: AppSpace.lg),
            Expanded(
              child: _formOpen
                  ? _form()
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (open.isNotEmpty) _panel(board, selected ?? _first(ready, working, waiting)),
                        for (final s in starts.where((s) => s.ref.order.id != (selected ?? _first(ready, working, waiting)).id).take(3))
                          Padding(padding: const EdgeInsets.only(top: AppSpace.md), child: _freeCard(s)),
                      ],
                    ),
            ),
          ],
        ),
      if (deliveredToday > 0)
        Padding(
          padding: const EdgeInsets.only(top: AppSpace.md),
          child: Text('Hoy se entregaron $deliveredToday. Míralos en Historial.', style: AppText.small(context)),
        ),
    ];
  }

  WorkOrder _first(List<WorkOrder> ready, List<WorkOrder> working, List<WorkOrder> waiting) =>
      [...ready, ...working, ...waiting].first;

  /// Sin empleados o sin asistencia nadie puede empezar: se dice y lleva a Empleados
  List<Widget> _notices(ServiceBoard board) {
    final c = context.colors;
    final text = !board.staff.any((s) => s.isActive)
        ? 'Aún no hay empleados. Toca aquí para agregarlos.'
        : board.attendance.isEmpty
            ? 'Marca quién vino hoy en Empleados: sin eso nadie puede empezar servicios.'
            : null;
    if (text == null) return const [];
    return [
      AppCard(
        color: c.warningSoft,
        onTap: widget.onOpenAttendance,
        child: Row(
          children: [
            Icon(Icons.how_to_reg_outlined, color: c.warning),
            const SizedBox(width: AppSpace.md),
            Expanded(child: Text(text, style: AppText.body(context))),
            if (widget.onOpenAttendance != null) Icon(Icons.chevron_right_outlined, color: c.inkFaint),
          ],
        ),
      ),
      const SizedBox(height: AppSpace.md),
    ];
  }

  /// «¿Ya terminaste MNB307?» (0.18.33): se pasó bastante de su tiempo. La app no lo marca sola
  Widget _askDone(ServiceBoard board, LineRef ref) {
    final c = context.colors;
    final o = ref.order, l = o.lines[ref.index];
    final minutes = appNow().difference(l.startedAt!).inMinutes;
    final time = minutes < 60 ? '$minutes min' : '${minutes ~/ 60} h${minutes % 60 == 0 ? '' : ' ${minutes % 60} min'}';
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.md),
      child: AppCard(
        color: c.warningSoft,
        child: Wrap(
          spacing: AppSpace.lg,
          runSpacing: AppSpace.md,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('¿Ya terminaste ${o.title}?', style: AppText.bodyLarge(context, weight: FontWeight.w600)),
                Text([l.name, if (l.staffIds.isNotEmpty) _names(l.staffIds), 'lleva $time'].join(' · '),
                    style: AppText.small(context, color: c.ink)),
              ],
            ),
            Wrap(
              spacing: AppSpace.sm,
              children: [
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: c.ink, foregroundColor: c.surface),
                  onPressed: _busy ? null : () => _finish(o, ref.index, late: true),
                  child: const Text('Sí, terminé'),
                ),
                OutlinedButton(
                  onPressed: _busy ? null : () => _run(() => _repo.askLater(o, ref.index)),
                  child: const Text('Falta un poco'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// «Termina entre las 10:55 a. m. y las 11:10 a. m.»; null si no se puede decir
  String? _finishText(ServiceBoard board, WorkOrder o) {
    final range = board.finishRange(o);
    if (range == null) return null;
    String clock(DateTime d) => ShiftTime.clock(d.hour * 60 + d.minute);
    return 'Termina entre las ${clock(range.from)} y las ${clock(range.to)}';
  }

  /// Un trabajo en la lista: cómo se reconoce, de quién es, qué se le hace y cuánto falta
  Widget _row(ServiceBoard board, WorkOrder o, List<({StaffMember staff, LineRef ref})> starts) {
    final c = context.colors;
    final on = o.id == _selectedId;
    final expanded = !_wide && on;
    final name = (o.customerName ?? '').trim();
    final pills = _extraPills(o);
    final (value, color) = _progress(board, o, starts);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: on ? (_wide ? c.accent.withValues(alpha: 0.1) : c.infoSoft) : c.surface,
          child: Semantics(
            button: true,
            selected: on,
            child: InkWell(
              onTap: () => _tap(o),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
                child: Row(
                  children: [
                    OrderTag(order: o, template: _t),
                    const SizedBox(width: AppSpace.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(name.isEmpty ? ((o.plate ?? '').isEmpty ? o.title : 'Sin nombre') : name,
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.body(context, weight: FontWeight.w600)),
                          Text(o.servicesText,
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.small(context)),
                          if (pills.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: AppSpace.xs),
                              child: Wrap(spacing: AppSpace.xs, runSpacing: AppSpace.xs, children: pills),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Text(value, style: AppText.body(context, weight: FontWeight.w700, color: color)),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (expanded)
          Container(
            color: c.infoSoft,
            padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.lg),
            child: _detail(board, o),
          ),
        Divider(height: 1, color: c.line),
      ],
    );
  }

  /// En el computador, tocar uno que está listo abre el cobro de una
  Future<void> _tap(WorkOrder o) async {
    if (_paid) return AppToast.showWarning(context, 'Primero termina el cobro que está abierto.');
    if (_receiving && (_receiveKey.currentState?.hasContent ?? false)) {
      final leave = await AppDialog.confirm(
        context: context,
        title: '¿Dejar de recibir?',
        message: 'Lo que escribiste en Recibir se pierde.',
        confirmText: 'Sí, dejarlo',
      );
      if (!leave || !mounted) return;
    }
    if (_formOpen) _setForm();
    setState(() => _selectedId = !_wide && _selectedId == o.id ? null : o.id);
    if (_wide && o.status == WorkOrder.ready && Permissions.mine(Perm.servicesCharge)) _checkout(o);
  }

  /// Lo de la derecha de la fila: lo que se cobra, cuánto lleva o cuándo empieza
  (String, Color) _progress(ServiceBoard board, WorkOrder o, List<({StaffMember staff, LineRef ref})> starts) {
    final c = context.colors;
    final now = appNow();
    if (o.status == WorkOrder.ready) return (CurrencyFormatter.format(o.subtotal), c.success);
    if (o.status == WorkOrder.inProgress) {
      final late = [for (final l in o.lines) board.delayOf(l, now, kind: o.vehicleKind) ?? 0].fold(0, (a, b) => a > b ? a : b);
      if (late > 0) return ('Demorado $late min', c.danger);
      final since = [for (final l in o.lines) if (l.isInProgress && l.startedAt != null) l.startedAt!]..sort();
      final minutes = since.isEmpty ? 0 : now.difference(since.first).inMinutes;
      return (minutes < 1 ? 'Recién empezó' : 'Lleva $minutes min', c.info);
    }
    if (o.extra.awaitingApproval) return ('Por aprobar', c.warning);
    if (starts.any((s) => s.ref.order.id == o.id)) return ('Ya puede', c.ink);
    final wait = board.estimatedWait(o, now: now);
    return (wait == null ? 'Turno ${board.turnOf(o) ?? 1}' : (wait == 0 ? 'Pronto' : 'En $wait min'), c.ink);
  }

  static String _clock(DateTime at) {
    final now = appNow();
    final hour = ShiftTime.clock(at.hour * 60 + at.minute);
    return at.year == now.year && at.month == now.month && at.day == now.day ? 'a las $hour' : 'el ${at.day}/${at.month}, $hour';
  }

  /// Computador: el trabajo elegido, con su encabezado
  Widget _panel(ServiceBoard board, WorkOrder o) {
    final name = (o.customerName ?? '').trim();
    return AppCard(
      padding: const EdgeInsets.all(AppSpace.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              OrderTag(order: o, template: _t, large: true),
              const SizedBox(width: AppSpace.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name.isEmpty ? ((o.plate ?? '').isEmpty ? o.title : 'Sin nombre') : name, style: AppText.heading(context)),
                    Text(_arrived(o), style: AppText.body(context, color: context.colors.inkMuted)),
                  ],
                ),
              ),
              _menu(o),
            ],
          ),
          const SizedBox(height: AppSpace.lg),
          _detail(board, o, header: false),
        ],
      ),
    );
  }

  String _arrived(WorkOrder o) {
    final kind = o.vehicleKind == null ? '' : _t.vehicleLabel(o.vehicleKind);
    return kind.isEmpty ? 'Llegó ${_clock(o.createdAt)}' : '$kind, llegó ${_clock(o.createdAt)}';
  }

  PopupMenuButton<String> _menu(WorkOrder o) => PopupMenuButton<String>(
        tooltip: 'Más opciones',
        onSelected: (v) => switch (v) {
          'correct' => _correct(o),
          'revert' => _revert(o),
          'cancel' => _cancel(o),
          _ => _onExtra(o, v),
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'correct', child: Text('Corregir datos')),
          ..._extraMenu(o),
          const PopupMenuItem(value: 'revert', child: Text('Retroceder un servicio')),
          PopupMenuItem(value: 'cancel', child: Text('Cancelar ${o.title}')),
        ],
      );

  /// Los servicios de un trabajo, cada uno con quién lo hace y su botón, y lo que sigue
  Widget _detail(ServiceBoard board, WorkOrder o, {bool header = true}) {
    final c = context.colors;
    final done = o.lines.where((l) => l.isDone).length;
    // Lo que anota la app al anular o retroceder se ve en Historial, no como nota del cliente
    final notes = {
      for (final n in (o.notes ?? '').split('\n'))
        if (n.trim().isNotEmpty && !WorkOrder.appNotePrefixes.any(n.startsWith)) n.trim(),
    };
    final turn = board.turnOf(o);
    final wait = board.estimatedWait(o);
    final (status, tone, soft) = switch (o.status) {
      WorkOrder.ready => ('${_t.readyLabel} para cobrar desde ${_clock(o.since)}'.replaceFirst('desde a las', 'desde las'), c.success, c.successSoft),
      WorkOrder.inProgress => ('$done de ${o.lines.length} ${o.lines.length == 1 ? 'servicio listo' : 'servicios listos'}', c.info, c.infoSoft),
      _ => (
          [
            if (turn != null) 'Turno $turn',
            if (done > 0) '$done de ${o.lines.length} listos',
            if (wait != null && wait > 0) 'empieza en unos $wait min',
          ].join(', '),
          c.ink,
          c.surfaceMuted
        ),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (header)
          Row(children: [Expanded(child: Text(_arrived(o), style: AppText.small(context, color: c.ink))), _menu(o)]),
        Container(
          padding: const EdgeInsets.all(AppSpace.md),
          decoration: BoxDecoration(color: header ? c.surface : soft, borderRadius: BorderRadius.circular(AppRadius.control)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(status, style: AppText.body(context, weight: FontWeight.w700, color: tone)),
              if (_finishText(board, o) case final text?)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpace.xs),
                  child: Text(text, style: AppText.small(context, color: c.ink)),
                ),
              if (o.status == WorkOrder.inProgress) ...[
                const SizedBox(height: AppSpace.sm),
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: LinearProgressIndicator(value: done / o.lines.length, minHeight: 6, color: c.info, backgroundColor: c.line),
                ),
              ],
            ],
          ),
        ),
        for (var i = 0; i < o.lines.length; i++) ...[
          if (i > 0) Divider(height: 1, color: c.line),
          _line(board, o, i),
        ],
        if (notes.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.md),
            child: Text('Nota: ${notes.join('\n')}', style: AppText.small(context, color: c.ink)),
          ),
        Divider(height: 1, color: c.lineStrong),
        const SizedBox(height: AppSpace.md),
        Row(
          children: [
            Expanded(child: Text('Total', style: AppText.body(context, color: c.inkMuted))),
            Text(CurrencyFormatter.format(o.subtotal), style: AppText.amount(context, size: AppText.sizePage)),
          ],
        ),
        const SizedBox(height: AppSpace.md),
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: [
            // Por kilos (lavandería) los servicios se ponen al recibir
            if (!_t.byWeight) OutlinedButton(onPressed: _busy ? null : () => _changeServices(o), child: const Text('Cambiar servicios')),
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _chooseMessage(o),
              icon: const Icon(Icons.chat_outlined, size: 18),
              label: const Text('WhatsApp'),
            ),
          ],
        ),
        if (o.status == WorkOrder.ready) ...[
          const SizedBox(height: AppSpace.md),
          FilledButton(
            onPressed: _busy ? null : () => _checkout(o),
            child: Text('Cobrar ${CurrencyFormatter.format(o.subtotal)}'),
          ),
        ],
      ],
    );
  }

  /// UN servicio (0.14.0: cada uno avanza solo): quién lo hace, su precio y su botón
  Widget _line(ServiceBoard board, WorkOrder o, int i) {
    final c = context.colors;
    final l = o.lines[i];
    final delay = board.delayOf(l, appNow(), kind: o.vehicleKind);
    final who = l.staffIds.isEmpty ? null : _names(l.staffIds);
    final status = switch (l.status) {
      WorkOrderLine.inProgress =>
        '${who ?? _t.inProgress}${l.startedAt == null ? '' : ', desde ${_clock(l.startedAt!)}'.replaceFirst('desde a las', 'desde las')}',
      WorkOrderLine.done => '${who ?? 'Terminado'}${l.finishedAt == null ? '' : ', terminó ${_clock(l.finishedAt!)}'}',
      _ => 'Pendiente',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (who != null) ...[
                PersonTag(name: who, size: 34, background: l.isDone ? c.successSoft : c.surfaceMuted, color: l.isDone ? c.success : c.ink),
                const SizedBox(width: AppSpace.md),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l.quantityLabel == null ? l.name : '${l.name} · ${l.quantityLabel}',
                        style: AppText.bodyLarge(context, weight: FontWeight.w600)),
                    Text(status, style: AppText.small(context)),
                    if (delay != null)
                      Text('Lleva $delay min más de lo normal', style: AppText.small(context, weight: FontWeight.w600, color: c.danger)),
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Text(CurrencyFormatter.format(l.price), style: AppText.amount(context)),
              if (l.isInProgress) ...[
                const SizedBox(width: AppSpace.md),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: c.ink, foregroundColor: c.surface),
                  onPressed: _busy ? null : () => _finish(o, i),
                  child: const Text('Terminar'),
                ),
              ],
              if (l.isDone) ...[const SizedBox(width: AppSpace.md), StatusPill(_t.readyLabel, tone: AppTone.success, compact: true)],
            ],
          ),
          if (l.isPending) Padding(padding: const EdgeInsets.only(top: AppSpace.sm), child: _startButtons(board, o, i)),
        ],
      ),
    );
  }

  /// «Empezar con ANDRÉS» cuando alguien que vino está libre y lo hace (boceto 0.18.15);
  /// «Otro» para elegir a otra persona. Si nadie puede, «Empezar» explica por qué.
  Widget _startButtons(ServiceBoard board, WorkOrder o, int i) {
    final eligible = board.eligibleFor(o, i);
    if (eligible.isEmpty) {
      return OutlinedButton(onPressed: _busy ? null : () => _start(o, i), child: const Text('Empezar'));
    }
    final first = eligible.first;
    return Wrap(
      spacing: AppSpace.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: context.colors.ink, foregroundColor: context.colors.surface),
          onPressed: _busy ? null : () => _start(o, i, who: first.id),
          child: Text('Empezar con ${first.name.split(' ').first}'),
        ),
        if (eligible.length > 1) TextButton(onPressed: _busy ? null : () => _start(o, i), child: const Text('Otro')),
      ],
    );
  }

  /// «Luis está libre: le toca FGT26E»
  Widget _freeCard(({StaffMember staff, LineRef ref}) s) {
    final c = context.colors;
    final first = s.staff.name.split(' ').first;
    final o = s.ref.order;
    final busy = _board?.activeLineOf(s.staff.id) != null;
    return AppCard(
      child: Row(
        children: [
          PersonTag(name: first, background: c.successSoft, color: c.success),
          const SizedBox(width: AppSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(busy ? '$first puede tomar otro' : '$first está libre', style: AppText.bodyLarge(context, weight: FontWeight.w600)),
                Text('Le toca ${o.lines[s.ref.index].name} de ${o.title}', style: AppText.small(context)),
              ],
            ),
          ),
          const SizedBox(width: AppSpace.sm),
          OutlinedButton(
            onPressed: _busy ? null : () => _start(o, s.ref.index, who: s.staff.id),
            child: Text('Empezar con $first'),
          ),
        ],
      ),
    );
  }

  /// Opciones del taller en el menú: presupuesto y estado propio (0.14.0)
  List<PopupMenuEntry<String>> _extraMenu(WorkOrder o) => [
        if (o.extra.awaitingApproval) ...[
          if ((o.customerPhone ?? '').isNotEmpty) const PopupMenuItem(value: 'quote_send', child: Text('Enviar presupuesto por WhatsApp')),
          const PopupMenuItem(value: 'quote_ok_local', child: Text('Presupuesto aprobado en el local')),
          const PopupMenuItem(value: 'quote_ok_wa', child: Text('Presupuesto aprobado por WhatsApp')),
          const PopupMenuItem(value: 'quote_no', child: Text('Presupuesto rechazado')),
        ],
        for (final (code, label) in _t.stages)
          if (o.extra.stage != code) PopupMenuItem(value: 'stage:$code', child: Text('Marcar «$label»')),
        if (o.extra.stage != null) const PopupMenuItem(value: 'stage_clear', child: Text('Quitar el estado')),
      ];

  Future<void> _onExtra(WorkOrder o, String v) async {
    if (!PermissionGuard.check(context, Perm.servicesWork)) return;
    final now = appNow();
    final when = '${now.day}/${now.month} ${now.hour}:${now.minute.toString().padLeft(2, '0')}';
    if (v == 'quote_send') {
      final lines = [for (final l in o.lines) '• ${l.name}${l.quantityLabel == null ? '' : ' (${l.quantityLabel})'}: ${CurrencyFormatter.format(l.price)}'];
      final text = 'Hola ${(o.customerName ?? '').split(' ').first}, este es el presupuesto de ${o.title} en ${widget.business.name}:\n'
          '${lines.join('\n')}\nTotal: ${CurrencyFormatter.format(o.subtotal)}\n\n¿Lo aprobamos? Responde SÍ para empezar.';
      await OrderWhatsApp.send(o, widget.business, text);
      return;
    }
    final extra = switch (v) {
      'quote_ok_local' || 'quote_ok_wa' => o.extra.copyWith(
          quoteStatus: OrderExtra.quoteApproved,
          quoteNote: '${v == 'quote_ok_wa' ? 'Aprobado por WhatsApp' : 'Aprobado en el local'} · $when',
          clearStage: o.extra.stage == 'ESPERANDO_APROBACION',
        ),
      'quote_no' => o.extra.copyWith(quoteStatus: OrderExtra.quoteRejected, quoteNote: 'Rechazado · $when'),
      'stage_clear' => o.extra.copyWith(clearStage: true),
      _ when v.startsWith('stage:') => o.extra.copyWith(stage: v.substring(6)),
      _ => null,
    };
    if (extra == null) return;
    await _run(() => _repo.setExtra(o, extra,
        note: v.startsWith('quote') ? (extra.quoteNote ?? '') : null));
    if (v == 'quote_no' && mounted) {
      AppToast.showWarning(context, 'Presupuesto rechazado. Puedes cancelar el trabajo desde el menú si el cliente no sigue.');
    }
  }

  /// Etiquetas del taller: presupuesto, estado propio y entrega
  List<Widget> _extraPills(WorkOrder o) {
    final x = o.extra;
    final now = appNow();
    return [
      if (x.awaitingApproval) const StatusPill('Presupuesto por aprobar', tone: AppTone.warning, compact: true),
      if (x.quoteStatus == OrderExtra.quoteRejected) const StatusPill('Presupuesto rechazado', tone: AppTone.danger, compact: true),
      if (x.stage != null && x.stage != 'ESPERANDO_APROBACION') StatusPill(_t.stageLabel(x.stage), tone: AppTone.warning, compact: true),
      if (x.dueAt != null)
        StatusPill(
          x.isLate(now) && o.status != WorkOrder.ready ? 'Entrega atrasada' : 'Entrega ${x.dueAt!.day}/${x.dueAt!.month}',
          tone: x.isLate(now) && o.status != WorkOrder.ready ? AppTone.danger : AppTone.info,
          compact: true,
        ),
    ];
  }
}
