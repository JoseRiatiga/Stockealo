import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/design/status_pill.dart';
import '../core/theme/app_tokens.dart';
import '../features/pro/data/pro_admin_service.dart';
import 'admin_businesses_page.dart';
import 'admin_cloud_page.dart';
import 'admin_codes_screen.dart';
import 'admin_config_page.dart';
import 'admin_errors_page.dart';
import 'admin_feedback_page.dart';
import 'admin_home_page.dart';
import 'admin_inbox.dart';
import 'admin_log_page.dart';
import 'admin_maintenance_page.dart';
import 'admin_payments_page.dart';
import 'admin_search_dialog.dart';
import 'admin_section.dart';
import 'admin_subscriptions_page.dart';
import 'admin_team_page.dart';
import 'admin_users_page.dart';

/// Marco del panel: menú lateral (o desplegable en pantallas angostas) y la pestaña abierta
class AdminShell extends StatefulWidget {
  final String email;
  final VoidCallback onSignOut;

  const AdminShell({super.key, required this.email, required this.onSignOut});

  @override
  State<AdminShell> createState() => _AdminShellState();
}

class _AdminShellState extends State<AdminShell> {
  AdminTab _tab = AdminTab.home;

  void _go(AdminTab t) => setState(() => _tab = t);

  Widget _page() => switch (_tab) {
        AdminTab.home => AdminHomePage(onOpen: _go),
        AdminTab.businesses => const AdminBusinessesPage(),
        AdminTab.people => const AdminUsersPage(),
        AdminTab.payments => const AdminPaymentsPage(),
        AdminTab.subscriptions => const AdminSubscriptionsPage(),
        AdminTab.plans => const AdminPlansPage(),
        AdminTab.codes => const AdminCodesPage(),
        AdminTab.messages => const AdminFeedbackPage(),
        AdminTab.errors => const AdminErrorsPage(),
        AdminTab.maintenance => const AdminMaintenancePage(),
        AdminTab.cloud => const AdminCloudPage(),
        AdminTab.contact => const AdminContactPage(),
        AdminTab.team => const AdminTeamPage(),
        AdminTab.log => const AdminLogPage(),
      };

  @override
  void initState() {
    super.initState();
    // El rol decide qué botones se ven (el servidor igual lo hace cumplir)
    ProAdminService.instance.loadMe();
    AdminInbox.instance.load();
    // Ctrl K en cualquier parte (prueba del 24 nov): con el atajo atado al foco, tras
    // tocar una zona sin foco (el fondo de una lista) no hacía nada
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _searching = false;

  bool _onKey(KeyEvent e) {
    final k = HardwareKeyboard.instance;
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.keyK || !(k.isControlPressed || k.isMetaPressed)) return false;
    if (!mounted || _searching) return true;
    _search();
    return true;
  }

  Future<void> _search() async {
    _searching = true;
    try {
      await AdminSearchDialog.show(context);
    } finally {
      _searching = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return ListenableBuilder(
      listenable: AdminInbox.instance,
      builder: (context, _) {
        final inbox = AdminInbox.instance;
        final menu = Builder(
          builder: (context) => _Menu(
            selected: _tab.section,
            email: widget.email,
            pending: inbox.count,
            onSelect: (s) {
              if (!wide) Navigator.of(context).maybePop();
              // Tocar la sección donde ya estás no te saca de tu pestaña
              if (s != _tab.section) _go(s.tabs.first);
            },
            onSignOut: widget.onSignOut,
            onSearch: () {
              if (!wide) Navigator.of(context).maybePop();
              _search();
            },
          ),
        );
        final page = AdminTabScope(
          tab: _tab,
          onOpen: _go,
          pending: {AdminTab.messages: inbox.messages?.length ?? 0, AdminTab.errors: inbox.errors?.length ?? 0},
          child: KeyedSubtree(key: ValueKey(_tab), child: _page()),
        );
        return Scaffold(
          backgroundColor: c.paper,
          appBar: wide
              ? null
              : AppBar(
                  backgroundColor: c.paper,
                  title: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_tab.section.label, style: AppText.title(context)),
                      Text('Panel de administración', style: AppText.caption(context, color: c.inkMuted)),
                    ],
                  ),
                  actions: [
                    IconButton(tooltip: 'Buscar', onPressed: _search, icon: const Icon(Icons.search_outlined)),
                  ],
                ),
          drawer: wide ? null : Drawer(backgroundColor: c.surface, child: SafeArea(child: menu)),
          body: wide
              ? Row(
                  children: [
                    Container(
                      width: 248,
                      decoration: BoxDecoration(color: c.surface, border: Border(right: BorderSide(color: c.line))),
                      child: SafeArea(child: menu),
                    ),
                    Expanded(child: page),
                  ],
                )
              : page,
        );
      },
    );
  }
}

class _Menu extends StatelessWidget {
  final AdminSection selected;
  final String email;

  /// Mensajes y errores sin revisar, junto a «Ayuda»
  final int pending;
  final ValueChanged<AdminSection> onSelect;
  final VoidCallback onSignOut;
  final VoidCallback onSearch;

  const _Menu({
    required this.selected,
    required this.email,
    required this.pending,
    required this.onSelect,
    required this.onSignOut,
    required this.onSearch,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.xl, AppSpace.lg, AppSpace.lg),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(AppRadius.control)),
                child: Icon(Icons.admin_panel_settings_outlined, size: 20, color: c.onAccent),
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Stockealo', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.bodyLarge(context, weight: FontWeight.w800)),
                    Text('Panel de administración', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.caption(context)),
                  ],
                ),
              ),
            ],
          ),
        ),
        // Búsqueda global: correo, negocio, código Pro o referencia de pago
        Padding(
          padding: const EdgeInsets.fromLTRB(AppSpace.sm, 0, AppSpace.sm, AppSpace.sm),
          child: Material(
            color: c.surfaceMuted,
            borderRadius: BorderRadius.circular(AppRadius.control),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.control),
              onTap: onSearch,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm + 2),
                child: Row(
                  children: [
                    Icon(Icons.search_outlined, size: 18, color: c.inkMuted),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(child: Text('Buscar', style: AppText.small(context, color: c.inkMuted))),
                    // El atajo solo sirve con teclado
                    if (MediaQuery.sizeOf(context).width >= 900) Text('Ctrl K', style: AppText.caption(context, color: c.inkFaint)),
                  ],
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
        for (final s in AdminSection.values) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: 1),
            child: Material(
              color: s == selected ? c.accent : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadius.tile),
              child: InkWell(
                borderRadius: BorderRadius.circular(AppRadius.tile),
                onTap: () => onSelect(s),
                child: SizedBox(
                  height: 42,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: AppSpace.md - 2),
                    child: Row(
                      children: [
                        Icon(s.icon, size: 20, color: s == selected ? c.onAccent : c.inkMuted),
                        const SizedBox(width: AppSpace.md - 2),
                        Expanded(
                          child: Text(s.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.body(context,
                                  weight: s == selected ? FontWeight.w600 : FontWeight.w500,
                                  color: s == selected ? c.onAccent : c.ink)),
                        ),
                        if (s == AdminSection.help && pending > 0)
                          Semantics(
                            label: '$pending sin revisar',
                            excludeSemantics: true,
                            child: StatusPill('$pending', tone: AppTone.warning, compact: true),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
            ],
          ),
        ),
        Divider(height: 1, color: c.line),
        Padding(
          padding: const EdgeInsets.all(AppSpace.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(email, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkMuted)),
              ValueListenableBuilder<String>(
                valueListenable: ProAdminService.instance.role,
                builder: (context, role, _) => Text(
                  switch (role) { 'OWNER' => 'Dueño', 'SUPPORT' => 'Soporte', _ => 'Solo lectura' },
                  style: TextStyle(fontSize: AppText.sizeCaption, fontWeight: FontWeight.w600, color: c.inkFaint),
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              OutlinedButton.icon(
                onPressed: onSignOut,
                icon: const Icon(Icons.logout_outlined, size: 18),
                label: const Text('Cerrar sesión'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
