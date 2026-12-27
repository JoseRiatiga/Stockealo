import 'dart:async';

import 'package:flutter/material.dart';

import '../core/design/filter_tabs.dart';
import '../core/theme/app_tokens.dart';
import '../features/pro/data/pro_admin_service.dart';
import 'admin_business_detail.dart';
import 'admin_widgets.dart';

/// Clientes › Negocios: todos los negocios con su plan, sus sedes y su tienda. Tocar uno
/// abre su ficha. Nunca productos, ventas, clientes ni dinero.
class AdminBusinessesPage extends StatefulWidget {
  const AdminBusinessesPage({super.key});

  @override
  State<AdminBusinessesPage> createState() => _AdminBusinessesPageState();
}

class _AdminBusinessesPageState extends State<AdminBusinessesPage> {
  List<AdminBusiness> _businesses = const [];
  bool _loading = true;
  String? _error;
  String _query = '';

  /// all, pro, store o test
  String _show = 'all';
  Timer? _debounce;
  int _loadId = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final id = ++_loadId;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await ProAdminService.instance.findBusinesses(_query, limit: 1000);
      if (mounted && id == _loadId) setState(() => _businesses = list);
    } catch (e) {
      if (mounted && id == _loadId) setState(() => _error = '$e');
    } finally {
      if (mounted && id == _loadId) setState(() => _loading = false);
    }
  }

  void _onQuery(String q) {
    _query = q.trim();
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _load);
  }

  Future<void> _open(AdminBusiness b) async {
    await AdminBusinessPanel.show(context, b.id);
    // Desde la ficha pudo cambiar su plan, sus sedes o «De prueba»
    if (mounted) _load();
  }

  /// Los de prueba van aparte; al buscar por nombre sí salen, con su etiqueta
  List<AdminBusiness> get _visible => [
        for (final b in _businesses)
          if (switch (_show) {
            'test' => b.test,
            'pro' => b.pro && !b.test,
            'store' => b.storeSlug != null && !b.test,
            _ => !b.test || _query.isNotEmpty,
          })
            b,
      ];

  String get _count {
    final real = _businesses.where((b) => !b.test);
    final test = _businesses.length - real.length;
    return [
      '${real.length} ${real.length == 1 ? 'negocio' : 'negocios'}',
      '${real.where((b) => b.pro).length} con Pro',
      if (test > 0) '$test de prueba aparte',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final visible = _visible;
    final first = _loading && _businesses.isEmpty;
    final state = AdminLoadState(
      loading: first,
      error: _error,
      empty: visible.isEmpty,
      emptyText: _query.isNotEmpty
          ? 'Ningún negocio coincide con «$_query»'
          : switch (_show) {
              'pro' => 'Ningún negocio tiene Pro',
              'store' => 'Ningún negocio ha creado su tienda',
              'test' => 'No has marcado negocios de prueba',
              _ => 'Todavía no hay negocios en la nube',
            },
      emptyDetail: _query.isNotEmpty
          ? 'Prueba con otro nombre o con el correo del dueño.'
          : switch (_show) {
              'test' => 'Se marcan desde la ficha del negocio.',
              'all' => 'Aparecen cuando alguien activa la nube en su negocio.',
              _ => null,
            },
      emptyIcon: Icons.storefront_outlined,
      onRetry: _load,
    );
    return AdminPage(
      width: AdminWidth.full,
      title: 'Negocios',
      subtitle: first || _error != null || _query.isNotEmpty ? null : _count,
      onRefresh: _load,
      children: [
        Wrap(
          spacing: AppSpace.md,
          runSpacing: AppSpace.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 340,
              child: TextField(
                onChanged: _onQuery,
                decoration: const InputDecoration(
                  hintText: 'Buscar por negocio o correo del dueño',
                  prefixIcon: Icon(Icons.search_outlined),
                  isDense: true,
                ),
              ),
            ),
            FilterTabs<String>(
              options: const {'all': 'Todos', 'pro': 'Con Pro', 'store': 'Con tienda', 'test': 'De prueba'},
              value: _show,
              onChanged: (v) => setState(() => _show = v),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.md),
        if (state.blocking)
          state
        else
          LayoutBuilder(builder: (context, box) {
            final wide = box.maxWidth >= 720;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (wide)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.xs),
                    child: _columns([
                      for (final t in const ['Negocio', 'Plan', 'Sedes', 'Tienda']) Text(t, style: AppText.caption(context, color: c.inkMuted)),
                    ]),
                  ),
                for (final b in visible) _row(c, b, wide),
                if (_show == 'test')
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpace.xs),
                    child: Text('No suman en Inicio ni en Ingresos.', style: AppText.small(context, color: c.inkMuted)),
                  ),
              ],
            );
          }),
      ],
    );
  }

  Widget _columns(List<Widget> cells) => Row(children: [
        Expanded(flex: 4, child: cells[0]),
        Expanded(flex: 2, child: cells[1]),
        Expanded(flex: 2, child: cells[2]),
        Expanded(flex: 2, child: cells[3]),
        cells.length > 4 ? cells[4] : const SizedBox(width: 20),
      ]);

  Widget _row(StockealoColors c, AdminBusiness b, bool wide) {
    final name = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(spacing: AppSpace.sm, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(b.name, style: AppText.body(context, weight: FontWeight.w600)),
          if (b.test) const AdminBadge('De prueba'),
        ]),
        Text(
          b.ownerEmail == null ? 'Sin dueño' : [if ((b.ownerName ?? '').trim().isNotEmpty) b.ownerName!.trim(), b.ownerEmail!].join(' · '),
          overflow: TextOverflow.ellipsis,
          style: AppText.small(context, color: c.inkMuted),
        ),
      ],
    );
    final plan = Align(
      alignment: Alignment.centerLeft,
      child: AdminBadge(b.planLabel, tone: b.pro ? AdminTone.good : AdminTone.neutral),
    );
    return AdminCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.card),
        onTap: () => _open(b),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
          child: wide
              ? _columns([
                      name,
                      plan,
                      Text(b.branchesLabel, style: AppText.small(context, color: c.ink)),
                      Text(b.storeLabel, style: AppText.small(context, color: b.storeEnabled && !b.pro ? c.warning : c.ink)),
                      Icon(Icons.chevron_right, size: 20, color: c.inkFaint),
                ])
              : Row(children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        name,
                        const SizedBox(height: AppSpace.xs),
                        Text(
                          [
                            if (!b.pro) 'Gratis' else '${b.planLabel}${b.proUntil == null ? '' : ' hasta el ${adminDay(b.proUntil)}'}',
                            if (b.branchesOpen > 0) '${b.branchesLabel} de sede',
                            if (b.storeSlug != null) 'tienda: ${b.storeLabel.toLowerCase()}',
                          ].join(' · '),
                          style: AppText.small(context, color: c.ink),
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 20, color: c.inkFaint),
                ]),
        ),
      ),
    );
  }
}
