import 'package:flutter/material.dart';

import '../core/design/filter_tabs.dart';
import '../core/theme/app_tokens.dart';
import '../features/pro/data/pro_admin_service.dart';
import 'admin_user_detail.dart';
import 'admin_widgets.dart';

/// Clientes › Personas: las cuentas, con o sin negocio. En su ficha van el contacto y las notas
class AdminUsersPage extends StatefulWidget {
  const AdminUsersPage({super.key});

  @override
  State<AdminUsersPage> createState() => _AdminUsersPageState();
}

class _AdminUsersPageState extends State<AdminUsersPage> {
  List<AdminUser> _users = const [];
  String _search = '';

  /// all, new (esta semana) o none (sin negocio)
  String _show = 'all';
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final users = await ProAdminService.instance.listUsers(search: _search);
      if (mounted) setState(() => _users = users);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final week = DateTime.now().subtract(const Duration(days: 7));
    final visible = [
      for (final u in _users)
        if (switch (_show) { 'new' => u.createdAt?.isAfter(week) == true, 'none' => u.businesses == 0, _ => true }) u,
    ];
    final state = AdminLoadState(
      loading: _loading,
      error: _error,
      empty: visible.isEmpty,
      emptyText: _search.isNotEmpty
          ? 'No hay cuentas con «$_search»'
          : switch (_show) { 'new' => 'Nadie nuevo esta semana', 'none' => 'Todas las cuentas tienen negocio', _ => 'Todavía no hay cuentas' },
      emptyDetail: _search.isEmpty ? null : 'Busca por correo, nombre o celular.',
      emptyIcon: Icons.people_outline,
      onRetry: _load,
    );
    return AdminPage(
      width: AdminWidth.full,
      title: 'Personas',
      subtitle: _loading ? null : '${_users.length} ${_users.length == 1 ? 'cuenta' : 'cuentas'}${_search.isEmpty ? '' : ' encontradas'}',
      onRefresh: _load,
      children: [
        AdminSearchField(
          hint: 'Buscar por correo, nombre o celular',
          onSubmitted: (v) {
            _search = v;
            _load();
          },
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: FilterTabs<String>(
            options: const {'all': 'Todas', 'new': 'Nuevas esta semana', 'none': 'Sin negocio'},
            value: _show,
            onChanged: (v) => setState(() => _show = v),
          ),
        ),
        const SizedBox(height: AppSpace.md),
        if (state.blocking)
          state
        else
          for (final u in visible)
            // Toda la tarjeta abre la ficha de soporte de la cuenta
            InkWell(
              borderRadius: BorderRadius.circular(AppRadius.card),
              onTap: () => AdminUserDetailDialog.show(context, u.email),
              child: AdminCard(
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: c.surfaceMuted,
                    child: Text(
                      (u.name?.trim().isNotEmpty == true ? u.name!.trim() : u.email)[0].toUpperCase(),
                      style: TextStyle(fontWeight: FontWeight.w700, color: c.inkMuted),
                    ),
                  ),
                  const SizedBox(width: AppSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(u.name?.trim().isNotEmpty == true ? u.name! : u.email,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontWeight: FontWeight.w600, color: c.ink)),
                            ),
                            if (u.pro) ...[const SizedBox(width: AppSpace.sm), const AdminBadge('Pro', tone: AdminTone.good)],
                          ],
                        ),
                        // Sin nombre, el correo ya es el título: no se repite
                        if (u.name?.trim().isNotEmpty == true || u.phone?.isNotEmpty == true)
                          Text(
                            [if (u.name?.trim().isNotEmpty == true) u.email, if (u.phone?.isNotEmpty == true) u.phone!].join(' · '),
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted),
                          ),
                        Text(
                          '${u.businesses == 0 ? 'Sin negocio' : '${u.businesses} ${u.businesses == 1 ? 'negocio' : 'negocios'}'} · '
                          '${u.lastSignInAt == null ? 'no ha entrado' : 'entró ${adminWhen(u.lastSignInAt)}'} · se registró el ${adminDay(u.createdAt)}',
                          style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkFaint),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copiar correo',
                    onPressed: () => adminCopy(context, u.email, 'Correo'),
                    icon: Icon(Icons.copy_outlined, size: 18, color: c.inkMuted),
                  ),
                  Icon(Icons.chevron_right_outlined, color: c.inkFaint),
                ],
              ),
            ),
            ),
      ],
    );
  }
}
