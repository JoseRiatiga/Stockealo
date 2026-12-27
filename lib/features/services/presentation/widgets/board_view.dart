import '../../../../core/utils/business_clock.dart';
import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/primary_action_button.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/models/business.dart';
import '../../data/order_whatsapp.dart';
import '../../data/service_board.dart';
import '../../data/services_repository.dart';
import '../../models/phase_messages.dart';
import '../../models/service_models.dart';
import '../../../sales/data/sales_repository.dart';
import 'service_receipt.dart';
import 'checkout_sheet.dart';
import 'receive_sheet.dart';
import 'service_picker_sheet.dart';
import 'services_actions.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/status_pill.dart';
import '../../../sales/presentation/widgets/sale_document.dart';
import '../../models/order_extra.dart';

/// Servicios › Tablero: los trabajos del día por columna, cada servicio con su
/// estado y quién lo hace. Aplica las reglas de [ServiceBoard].
class ServiceBoardView extends StatefulWidget {
  final Business business;
  final ServiceTemplate template;
  final VoidCallback? onOpenAttendance;

  /// Rediseño 0.18.15: el botón principal («+ Recibir cliente») está en la pestaña
  /// Servicios y llega por aquí. Sin esto, el tablero muestra su propio botón.
  final ServicesActions? actions;

  const ServiceBoardView(
      {super.key, required this.business, required this.template, this.onOpenAttendance, this.actions});

  @override
  State<ServiceBoardView> createState() => _ServiceBoardViewState();
}

class _ServiceBoardViewState extends State<ServiceBoardView> {
  final _repo = ServicesRepository.instance;
  ServiceBoard? _board;
  bool _busy = false;

  ServiceTemplate get _t => widget.template;

  @override
  void initState() {
    super.initState();
    widget.actions?.addListener(_onAction);
    _load();
    // «Llegó sin cita» desde la Agenda: el tablero se abre y recibe de una
    WidgetsBinding.instance.addPostFrameCallback((_) => _onAction());
  }

  @override
  void dispose() {
    widget.actions?.removeListener(_onAction);
    super.dispose();
  }

  void _onAction() {
    if (mounted && (widget.actions?.take(ServicesAction.receive) ?? false)) _receive();
  }

  Future<void> _load() async {
    final board = await _repo.loadBoard(widget.business.id);
    if (mounted) setState(() => _board = board);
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
      AppToast.showWarning(context, 'Todos los mensajes están apagados. Enciéndelos en Servicios › Más › Mensajes.');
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
    final saved = await ReceiveSheet.show(context, business: widget.business, template: _t);
    if (saved != null) {
      await _load();
      await _showOrderTicket(saved);
    }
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

  Future<void> _finish(WorkOrder order, int index) async {
    final freed = order.lines[index].staffIds;
    final updated = await _run(() => _repo.finishLine(order, index));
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
    final note = TextEditingController();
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
                onChanged: (v) => setLocal(() => index = v ?? index),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final i in candidates)
                      RadioListTile<int>(
                        contentPadding: EdgeInsets.zero,
                        value: i,
                        title: Text(order.lines[i].name),
                        subtitle: Text(order.lines[i].isDone ? 'Vuelve a En proceso' : 'Vuelve a Pendiente'),
                      ),
                  ],
                ),
              ),
              TextField(
                controller: note,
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
    final text = note.text;
    note.dispose();
    if (ok == true) await _run(() => _repo.revertLine(order, index, board: board, note: text));
  }

  /// Agregar, quitar o cambiar servicios de un trabajo que ya llegó (0.18.15). Lo que ya
  /// empezó no se quita; precio y estado se recalculan. En el salón aquí se elige el largo.
  Future<void> _changeServices(WorkOrder order) async {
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

  Future<void> _cancel(WorkOrder order) async {
    if (order.lines.any((l) => l.isInProgress)) {
      AppToast.showWarning(context, 'Hay un servicio en proceso: termínalo o retrocédelo primero.');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
title: '¿Cancelar ${order.title}?',
content: const Text('Sale del tablero sin cobrar nada.'),
actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Volver')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Cancelar trabajo')),
        ],
),
    );
    if (ok == true) await _run(() => _repo.cancel(order));
  }

  Future<void> _checkout(WorkOrder order) async {
    // Ya estaba cobrado y no se había marcado (0.18.30): no se cobra otra vez
    if (await _repo.settleIfCharged(order) != null) {
      await _load();
      if (mounted) AppToast.showInfo(context, '${order.title} ya estaba cobrado. Quedó en el historial.');
      return;
    }
    if (!mounted) return;
    final paid = await CheckoutSheet.show(
      context,
      order: order,
      business: widget.business,
      staffNames: {for (final s in _board?.staff ?? const <StaffMember>[]) s.id: s.name},
    );
    if (paid) {
      await _load();
      // Sale el recibo; desde ahí se le escribe al cliente (0.18.29)
      final delivered = await _repo.getOrder(order.id);
      final sale = delivered == null || delivered.saleIds.isEmpty ? null : await SalesRepository.instance.getSaleById(delivered.saleIds.first);
      final receipt = sale == null ? null : await ServiceReceipt.of(sale);
      if (!mounted) return;
      if (receipt == null) return AppToast.showSuccess(context, 'Cobrado. ${order.title} se entregó.');
      await receipt.show(context, justPaid: true);
    }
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
                ? 'Agrega a los empleados en Servicios › Equipo.'
                : '${line.name} queda en cola y se le sugiere a quien se libere primero.\n\n${reasons.join('\n')}',
          ),
actions: [
            if (widget.onOpenAttendance != null)
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  widget.onOpenAttendance!();
                },
                child: const Text('Ir a Equipo'),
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
    final c = context.colors;
    final board = _board;
    if (board == null) return const Center(child: CircularProgressIndicator());

    final open = board.orders.where((o) => o.isOpen).toList();
    final deliveredToday = board.orders.where((o) => o.status == WorkOrder.delivered).length;
    final noneMarked = board.staff.isNotEmpty && board.attendance.isEmpty;

    // 0.14.0: el tablero es de SERVICIOS, no de vehículos. Cada servicio tiene su
    // tarjeta y avanza solo; el vehículo completo aparece al final, para cobrar.
    final pending = [
      for (final o in open)
        if (o.status != WorkOrder.ready)
          for (var i = 0; i < o.lines.length; i++)
            if (o.lines[i].isPending) (o, i),
    ];
    final working = [
      for (final o in open)
        for (var i = 0; i < o.lines.length; i++)
          if (o.lines[i].isInProgress) (o, i),
    ];
    final ready = open.where((o) => o.status == WorkOrder.ready).toList();
    // Servicios terminados de un vehículo que todavía tiene otros por hacer
    final doneWaiting = [
      for (final o in open)
        if (o.status != WorkOrder.ready)
          for (var i = 0; i < o.lines.length; i++)
            if (o.lines[i].isDone) (o, i),
    ];

    final columns = <(String, int, List<Widget>)>[
      (_t.waitingLabel, pending.length, [for (final (o, i) in pending) _serviceCard(board, o, i)]),
      (_t.inProgress, working.length, [for (final (o, i) in working) _serviceCard(board, o, i)]),
      (
        'Por cobrar',
        ready.length,
        [
          for (final o in ready) _orderCard(board, o),
          for (final (o, i) in doneWaiting) _serviceCard(board, o, i),
        ],
      ),
    ];

    return Stack(
      children: [
        RefreshIndicator(
          onRefresh: _load,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 900;
              return ListView(
                padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.xs, AppSpace.lg, 120),
                children: [
                  _staffStrip(board),
                  if (noneMarked) ...[
                    const SizedBox(height: AppSpace.sm),
                    AppCard(
                      color: c.warningSoft,
                      onTap: widget.onOpenAttendance,
                      child: Row(
                        children: [
                          Icon(Icons.how_to_reg_outlined, color: c.warning),
                          const SizedBox(width: AppSpace.md),
                          Expanded(
                            child: Text('Marca quién vino hoy en Equipo: sin eso nadie puede empezar servicios.',
                                style: TextStyle(color: c.ink)),
                          ),
                          Icon(Icons.chevron_right_outlined, color: c.inkFaint),
                        ],
                      ),
                    ),
                  ],
                  if (board.queueBlocked) ...[
                    const SizedBox(height: AppSpace.sm),
                    AppCard(
                      color: c.infoSoft,
                      child: Text(
                        '${board.queue.length} ${board.queue.length == 1 ? 'servicio espera' : 'servicios esperan'} en cola: '
                        'se le sugieren a quien se libere primero.',
                        style: TextStyle(color: c.ink),
                      ),
                    ),
                  ],
                  const SizedBox(height: AppSpace.md),
                  if (open.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: AppSpace.xxl),
                      child: Column(
                        children: [
                          Icon(Icons.view_kanban_outlined, size: 48, color: c.inkFaint),
                          const SizedBox(height: AppSpace.md),
                          Text('No hay ${_t.unitPlural.toLowerCase()} en el tablero',
                              style: TextStyle(color: c.ink, fontWeight: FontWeight.w600, fontSize: AppText.sizeBodyLarge)),
                          const SizedBox(height: AppSpace.xs),
                          Text('Toca «Recibir» cuando llegue un cliente.', style: TextStyle(color: c.inkMuted)),
                          if (deliveredToday > 0) ...[
                            const SizedBox(height: AppSpace.sm),
                            Text('Hoy se entregaron $deliveredToday.', style: TextStyle(color: c.inkMuted)),
                          ],
                        ],
                      ),
                    )
                  else if (wide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final (title, count, cards) in columns)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
                              child: _column(title, count, cards),
                            ),
                          ),
                      ],
                    )
                  else
                    for (final (title, count, cards) in columns)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpace.md),
                        child: _column(title, count, cards),
                      ),
                  if (open.isNotEmpty && deliveredToday > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpace.sm),
                      child: Text('Hoy se entregaron $deliveredToday. Míralos en Historial.',
                          style: TextStyle(color: c.inkMuted, fontSize: AppText.sizeSmall)),
                    ),
                ],
              );
            },
          ),
        ),
        if (widget.actions == null)
          Positioned(
            left: AppSpace.lg,
            bottom: MediaQuery.of(context).padding.bottom + AppSpace.lg,
            child: PrimaryActionButton(label: 'Recibir', onPressed: _busy ? null : _receive),
          ),
      ],
    );
  }

  Widget _staffStrip(ServiceBoard board) {
    final c = context.colors;
    final people = board.staff.where((s) => s.isActive).toList();
    if (people.isEmpty) {
      // Se puede tocar (0.18.14): lleva a Empleados
      return AppCard(
        color: c.warningSoft,
        onTap: widget.onOpenAttendance,
        child: Row(
          children: [
            Expanded(child: Text('Aún no hay empleados. Toca aquí para agregarlos en Equipo.', style: TextStyle(color: c.ink))),
            if (widget.onOpenAttendance != null) Icon(Icons.chevron_right_outlined, color: c.inkMuted),
          ],
        ),
      );
    }
    return Wrap(
      spacing: AppSpace.sm,
      runSpacing: AppSpace.sm,
      children: [
        for (final s in people)
          Builder(builder: (context) {
            final state = board.stateOf(s.id);
            final (fg, bg) = switch (state) {
              StaffState.available => (c.success, c.successSoft),
              StaffState.busy => (c.info, c.infoSoft),
              StaffState.paused => (c.warning, c.warningSoft),
              _ => (c.inkMuted, c.surfaceMuted),
            };
            final active = board.activeLinesOf(s.id);
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(AppRadius.pill)),
              child: Text(
                '${s.name.split(' ').first} · ${active.isNotEmpty && state == StaffState.available ? 'Con ${active.length}' : state.label}'
                '${active.isEmpty ? '' : ' (${{for (final r in active) r.order.title}.join(', ')})'}'
                '${board.outOfShift(s.id, appNow()) ? ' · fuera de turno' : ''}',
                style: TextStyle(fontSize: AppText.sizeSmall, fontWeight: FontWeight.w600, color: fg),
              ),
            );
          }),
      ],
    );
  }

  Widget _column(String title, int count, List<Widget> cards) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(AppSpace.xs, 0, 0, AppSpace.sm),
          child: Text('${title.toUpperCase()} · $count',
              style: TextStyle(fontSize: AppText.sizeCaption, fontWeight: FontWeight.w700, letterSpacing: 0.6, color: c.inkFaint)),
        ),
        for (final card in cards) ...[card, const SizedBox(height: AppSpace.sm)],
        if (cards.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(AppSpace.xs, 0, 0, AppSpace.sm),
            child: Text('Nada por ahora.', style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
          ),
      ],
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

  /// La tarjeta de UN servicio (0.14.0): qué es, de qué vehículo o cliente, quién lo
  /// hace y su botón. Cada servicio avanza solo, sin mover el vehículo completo.
  Widget _serviceCard(ServiceBoard board, WorkOrder o, int i) {
    final c = context.colors;
    final l = o.lines[i];
    final delay = board.delayOf(l, appNow());
    final turn = l.isPending && o.status == WorkOrder.waiting ? board.turnOf(o) : null;
    final since = l.startedAt ?? o.since;
    // Hora del negocio contra hora del negocio (0.18.14): con el reloj del equipo, un
    // equipo en otra zona veía «hace 300 min» (5 horas de diferencia con Colombia)
    final minutes = appNow().difference(since).inMinutes;
    final missing = l.isDone ? [for (final x in o.lines) if (!x.isDone) x.name] : const <String>[];
    final who = l.staffIds.isEmpty ? null : _names(l.staffIds);
    final detail = [
      if (o.vehicleKind != null) _t.vehicleLabel(o.vehicleKind),
      if ((o.customerName ?? '').isNotEmpty && o.title != o.customerName) o.customerName!,
      if (turn != null) 'turno $turn',
      if (!l.isDone) ServiceBoard.waited(minutes),
    ].join(' · ');
    final (tone, statusText) = switch (l.status) {
      WorkOrderLine.inProgress => (AppTone.info, who == null ? _t.inProgress : 'Lo hace $who'),
      WorkOrderLine.done => (AppTone.success, 'Terminado${who == null ? '' : ' · $who'}'),
      _ => (AppTone.neutral, 'Pendiente'),
    };

    return Opacity(
      opacity: l.isDone ? 0.75 : 1,
      child: AppCard(
        padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.xs, AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l.quantityLabel == null ? l.name : '${l.name} · ${l.quantityLabel}',
                          style: AppText.bodyLarge(context, weight: FontWeight.w700)),
                      // El vehículo o cliente, para saber de quién es
                      Text(o.title, style: AppText.body(context, weight: FontWeight.w600, color: c.accent)),
                      if (detail.isNotEmpty) Text(detail, style: AppText.caption(context)),
                    ],
                  ),
                ),
                Text(CurrencyFormatter.format(l.price), style: AppText.body(context, weight: FontWeight.w700)),
                PopupMenuButton<String>(
                  tooltip: 'Más opciones',
                  onSelected: (v) => switch (v) {
                    'revert' => _revert(o),
                    'services' => _changeServices(o),
                    'cancel' => _cancel(o),
                    'message' => _chooseMessage(o),
                    _ => _onExtra(o, v),
                  },
                  itemBuilder: (_) => [
                    ..._extraMenu(o),
                    // Por kilos (lavandería) los servicios se ponen al recibir
                    if (!_t.byWeight) const PopupMenuItem(value: 'services', child: Text('Cambiar servicios')),
                    const PopupMenuItem(value: 'revert', child: Text('Retroceder un servicio')),
                    const PopupMenuItem(value: 'message', child: Text('Enviar mensaje por WhatsApp')),
                    PopupMenuItem(value: 'cancel', child: Text('Cancelar ${o.title}')),
                  ],
                ),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
            Wrap(
              spacing: AppSpace.xs,
              runSpacing: AppSpace.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                StatusPill(statusText, tone: tone, compact: true),
                ..._extraPills(o),
                if (delay != null) StatusPill('Demorado $delay min', tone: AppTone.danger, compact: true),
                if (missing.isNotEmpty) StatusPill('Falta: ${missing.join(', ')}', tone: AppTone.warning, compact: true),
              ],
            ),
            if (!l.isDone)
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.sm, right: AppSpace.md),
                child: l.isPending
                    ? _startButtons(board, o, i)
                    : FilledButton.icon(
                        onPressed: _busy ? null : () => _finish(o, i),
                        icon: const Icon(Icons.check_outlined, size: 18),
                        label: const Text('Terminar'),
                      ),
              ),
          ],
        ),
      ),
    );
  }

  /// «Empezar con ANDRÉS» cuando alguien que vino está libre y lo hace (boceto 0.18.15);
  /// «Otro» para elegir a otra persona. Si nadie puede, «Empezar» explica por qué.
  Widget _startButtons(ServiceBoard board, WorkOrder o, int i) {
    final eligible = board.eligibleFor(o, i);
    if (eligible.isEmpty) {
      return Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.tonalIcon(
          onPressed: _busy ? null : () => _start(o, i),
          icon: const Icon(Icons.play_arrow_outlined, size: 18),
          label: const Text('Empezar'),
        ),
      );
    }
    final first = eligible.first;
    return Wrap(
      spacing: AppSpace.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilledButton.icon(
          onPressed: _busy ? null : () => _start(o, i, who: first.id),
          icon: const Icon(Icons.play_arrow_outlined, size: 18),
          label: Text('Empezar con ${first.name.split(' ').first}'),
        ),
        if (eligible.length > 1) TextButton(onPressed: _busy ? null : () => _start(o, i), child: const Text('Otro')),
      ],
    );
  }

  Widget _orderCard(ServiceBoard board, WorkOrder o) {
    final c = context.colors;
    final turn = o.status == WorkOrder.inProgress ? null : board.turnOf(o);
    final wait = turn == null ? null : board.estimatedWait(o);
    final minutes = appNow().difference(o.since).inMinutes;
    final subtitle = [
      if (o.vehicleKind != null) _t.vehicleLabel(o.vehicleKind),
      if ((o.customerName ?? '').isNotEmpty && o.title != o.customerName) o.customerName!,
      o.statusLabelFor(_t),
      if (turn != null) wait == null ? 'turno $turn' : 'turno $turn, unos $wait min',
      ServiceBoard.waited(minutes),
    ].join(' · ');

    return AppCard(
      padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.xs, AppSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(o.title, style: TextStyle(fontSize: AppText.sizeTitle, fontWeight: FontWeight.w700, color: c.ink)),
                    Text(subtitle, style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkMuted)),
                  ],
                ),
              ),
              Text(CurrencyFormatter.format(o.subtotal), style: TextStyle(fontWeight: FontWeight.w700, color: c.ink)),
              PopupMenuButton<String>(
                tooltip: 'Más opciones',
                onSelected: (v) => switch (v) {
                  'revert' => _revert(o),
                  'services' => _changeServices(o),
                  'cancel' => _cancel(o),
                  'message' => _chooseMessage(o),
                  _ => null,
                },
                itemBuilder: (_) => [
                  // Por kilos (lavandería) los servicios se ponen al recibir
                  if (!_t.byWeight) const PopupMenuItem(value: 'services', child: Text('Cambiar servicios')),
                  const PopupMenuItem(value: 'revert', child: Text('Retroceder un servicio')),
                  const PopupMenuItem(value: 'message', child: Text('Enviar mensaje por WhatsApp')),
                  const PopupMenuItem(value: 'cancel', child: Text('Cancelar trabajo')),
                ],
              ),
            ],
          ),
          const SizedBox(height: AppSpace.xs),
          for (var i = 0; i < o.lines.length; i++) _lineRow(board, o, i),
          if (o.status == WorkOrder.ready)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.sm, right: AppSpace.md),
              child: FilledButton.icon(
                onPressed: _busy ? null : () => _checkout(o),
                icon: const Icon(Icons.payments_outlined, size: 18),
                label: Text('Cobrar ${CurrencyFormatter.format(o.subtotal)}'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _lineRow(ServiceBoard board, WorkOrder o, int i) {
    final c = context.colors;
    final l = o.lines[i];
    final delay = board.delayOf(l, appNow());
    final (icon, color, status) = switch (l.status) {
      WorkOrderLine.inProgress => (Icons.timelapse_outlined, c.info, '${_t.inProgress} · ${_names(l.staffIds)}'),
      WorkOrderLine.done => (Icons.check_circle_outlined, c.success, 'Terminado · ${_names(l.staffIds)}'),
      _ => (Icons.radio_button_unchecked_outlined, c.inkFaint, 'Pendiente'),
    };
    return Padding(
      padding: const EdgeInsets.only(right: AppSpace.sm),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.name, style: TextStyle(fontSize: AppText.sizeBody, color: c.ink, fontWeight: FontWeight.w600)),
                Text(status, style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkMuted)),
                if (delay != null)
                  Text('Demorado: lleva $delay min más de lo estimado',
                      style: TextStyle(fontSize: AppText.sizeCaption, fontWeight: FontWeight.w600, color: c.danger)),
              ],
            ),
          ),
          if (l.isPending)
            TextButton(onPressed: _busy ? null : () => _start(o, i), child: const Text('Empezar'))
          else if (l.isInProgress)
            TextButton(onPressed: _busy ? null : () => _finish(o, i), child: const Text('Terminar')),
        ],
      ),
    );
  }
}
