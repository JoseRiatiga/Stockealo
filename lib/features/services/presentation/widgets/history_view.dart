import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/models/business.dart';
import '../../../sales/data/sales_repository.dart';
import '../../../sales/models/sale.dart';
import '../../../../core/utils/join_names.dart';
import '../../data/services_repository.dart';
import '../../models/service_models.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/danger_button.dart';
import '../../../../core/design/stat_card.dart';

/// Servicios › Historial: búsqueda en vivo por placa o serial, nombre o teléfono.
/// Muestra las visitas, lo gastado, los servicios y quién atendió. Un trabajo ya
/// cobrado se puede reabrir anulando el cobro.
class HistoryView extends StatefulWidget {
  final Business business;
  final ServiceTemplate template;

  const HistoryView({super.key, required this.business, required this.template});

  @override
  State<HistoryView> createState() => _HistoryViewState();
}

class _HistoryViewState extends State<HistoryView> {
  final _repo = ServicesRepository.instance;
  final _query = TextEditingController();
  Timer? _debounce;
  List<WorkOrder> _orders = const [];
  Map<String, String> _staffNames = const {};
  bool _loading = true;

  ServiceTemplate get _t => widget.template;

  @override
  void initState() {
    super.initState();
    _repo.getStaff(widget.business.id, includeInactive: true, where: StaffWhere.all).then((list) {
      if (mounted) setState(() => _staffNames = {for (final s in list) s.id: s.name});
    });
    _search('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _onChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () => _search(v));
  }

  Future<void> _search(String v) async {
    final found = await _repo.searchHistory(widget.business.id, v);
    if (mounted) {
      setState(() {
        _orders = found;
        _loading = false;
      });
    }
  }

  Future<void> _reopen(WorkOrder o) async {
    // Lo que se anula con el cobro se dice antes (0.18.30)
    final products = await SalesRepository.instance.productSalesOf(o.id);
    final loose = await SalesRepository.instance.looseProductSalesOf(o);
    if (!mounted) return;
    String names(List<Sale> sales) => joinNames([for (final s in sales) '${s.quantity} × ${s.listName}'], max: 3);
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
title: '¿Anular el cobro de ${o.title}?',
content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Se anulan sus ventas (y el fiado, si lo hubo) y vuelve al tablero como listo para cobrar.'),
            if (products.isNotEmpty) ...[
              const SizedBox(height: AppSpace.sm),
              Text('También se anula y vuelve al inventario: ${names(products)}.'),
            ],
            if (loose.isNotEmpty) ...[
              const SizedBox(height: AppSpace.sm),
              Text('Esto se cobró en otra venta y no se anula aquí: ${names(loose)}. Anúlalo en Ventas.'),
            ],
            const SizedBox(height: AppSpace.md),
            TextField(
              controller: note,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Motivo (queda en la actividad)'),
            ),
          ],
        ),
actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Volver')),
          DangerButton(label: 'Anular cobro', icon: Icons.block_outlined, onPressed: () => Navigator.pop(ctx, true)),
        ],
),
    );
    final text = note.text;
    note.dispose();
    if (ok != true) return;
    try {
      await _repo.reopenPaid(o, note: text);
      if (mounted) AppToast.showSuccess(context, 'Cobro anulado. ${o.title} volvió al tablero.');
      await _search(_query.text);
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e'.replaceFirst('Bad state: ', '').replaceFirst('Exception: ', ''));
    }
  }

  /// Historial del cliente: visitas, gasto, cada cuánto viene, qué pide y con quién
  Future<void> _openProfile(WorkOrder o) async {
    final profile = await _repo.customerProfile(widget.business.id, o);
    if (!mounted) return;
    await AppSidePanel.show<void>(
      context: context,
      title: 'Historial de ${o.title}',
      subtitle: [
        if ((o.customerName ?? '').isNotEmpty && o.customerName != o.title) o.customerName!,
        if ((o.customerPhone ?? '').isNotEmpty) o.customerPhone!,
      ].join(' · ').ifEmptyNull,
      builder: (ctx) {
        final c = ctx.colors;
        final p = profile;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(child: StatCard(title: 'Visitas', value: '${p.visits.length}', compact: true)),
                const SizedBox(width: AppSpace.sm),
                Expanded(child: StatCard(title: 'Ha gastado', value: CurrencyFormatter.format(p.spent), compact: true)),
              ],
            ),
            const SizedBox(height: AppSpace.sm),
            if (p.everyDays != null)
              Text(
                p.everyDays! <= 1 ? 'Viene casi todos los días.' : 'Viene cada ${p.everyDays} días, más o menos.',
                style: AppText.body(ctx, weight: FontWeight.w600),
              ),
            if (p.topServices.isNotEmpty)
              Text('Lo que más pide: ${p.topServices.join(', ')}', style: AppText.small(ctx)),
            if (p.topStaffIds.isNotEmpty)
              Text('Lo atiende más: ${p.topStaffIds.map((id) => _staffNames[id] ?? 'Empleado').join(', ')}',
                  style: AppText.small(ctx)),
            const SizedBox(height: AppSpace.md),
            for (final v in p.visits.take(30))
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpace.xs),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 70,
                      child: Text('${v.createdAt.day}/${v.createdAt.month}/${v.createdAt.year % 100}', style: AppText.small(ctx)),
                    ),
                    Expanded(
                      child: Text(
                        [
                          for (final l in v.lines)
                            '${l.name}${l.staffIds.isEmpty ? '' : ' (${l.staffIds.map((id) => _staffNames[id] ?? 'Empleado').join(', ')})'}',
                        ].join(', '),
                        style: AppText.small(ctx, color: c.ink),
                      ),
                    ),
                    Text(CurrencyFormatter.format(v.isPaid ? v.total : v.subtotal), style: AppText.small(ctx, weight: FontWeight.w600)),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final paid = _orders.where((o) => o.status == WorkOrder.delivered);
    final spent = paid.fold(0.0, (s, o) => s + o.total);
    final hint = [
      if (_t.identifierLabel != null) _t.identifierLabel!.toLowerCase(),
      'nombre',
      'teléfono',
    ].join(', ');

    return ContentListView(
        padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.xs, AppSpace.lg, AppSpace.xxl),
        children: [
          TextField(
            controller: _query,
            onChanged: _onChanged,
            decoration: InputDecoration(hintText: 'Buscar por $hint', prefixIcon: const Icon(Icons.search_outlined)),
          ),
          const SizedBox(height: AppSpace.md),
          if (_query.text.trim().isNotEmpty && _orders.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.sm),
              child: Text(
                '${_orders.length} ${_orders.length == 1 ? 'visita' : 'visitas'} · gastó ${CurrencyFormatter.format(spent)}',
                style: TextStyle(fontWeight: FontWeight.w600, color: c.ink),
              ),
            ),
          if (_loading)
            const Center(child: CircularProgressIndicator())
          else if (_orders.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.xxl),
              child: Text(
                _query.text.trim().isEmpty ? 'Aún no hay trabajos.' : 'No encontramos nada con esa búsqueda.',
                textAlign: TextAlign.center,
                style: TextStyle(color: c.inkMuted),
              ),
            ),
          for (final o in _orders) ...[
            AppCard(
              padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.sm, AppSpace.md),
              // Toda la tarjeta abre el historial del cliente (0.14.0)
              onTap: () => _openProfile(o),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          [
                            o.title,
                            if (o.vehicleKind != null) _t.vehicleLabel(o.vehicleKind),
                            if ((o.customerName ?? '').isNotEmpty && o.customerName != o.title) o.customerName!,
                          ].join(' · '),
                          style: TextStyle(fontWeight: FontWeight.w700, color: c.ink),
                        ),
                        Text(
                          '${o.createdAt.day}/${o.createdAt.month}/${o.createdAt.year} · ${o.statusLabelFor(_t)}',
                          style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkMuted),
                        ),
                        const SizedBox(height: 2),
                        for (final l in o.lines)
                          Text(
                            '${l.name}${l.staffIds.isEmpty ? '' : ' · ${l.staffIds.map((id) => _staffNames[id] ?? 'Empleado').join(', ')}'}',
                            style: TextStyle(fontSize: AppText.sizeSmall, color: c.ink),
                          ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(CurrencyFormatter.format(o.isPaid ? o.total : o.subtotal),
                          style: TextStyle(fontWeight: FontWeight.w700, color: c.ink)),
                      if (o.isPaid && o.status == WorkOrder.delivered)
                        Padding(
                          padding: const EdgeInsets.only(top: AppSpace.xs),
                          child: DangerButton(label: 'Anular cobro', icon: Icons.block_outlined, compact: true, onPressed: () => _reopen(o)),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpace.sm),
          ],
        ],
      );
  }
}

extension on String {
  String? get ifEmptyNull => isEmpty ? null : this;
}
