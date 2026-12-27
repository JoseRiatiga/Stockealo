import 'package:flutter/material.dart';

import '../core/theme/app_tokens.dart';
import '../core/widgets/app_toast.dart';
import '../features/pro/data/pro_admin_service.dart';
import 'admin_widgets.dart';
import '../core/design/app_dialog.dart';

/// Sistema › Equipo: quién administra el panel y con qué rol
class AdminTeamPage extends StatefulWidget {
  const AdminTeamPage({super.key});

  static const roles = {
    'OWNER': ('Dueño', 'Todo: Pro, precios, códigos, mantenimiento y equipo'),
    'SUPPORT': ('Soporte', 'Ve fichas, escribe notas y marca contactados. No da Pro ni cambia precios'),
    'VIEWER': ('Solo lectura', 'Ve el panel sin cambiar nada'),
  };

  @override
  State<AdminTeamPage> createState() => _AdminTeamPageState();
}

class _AdminTeamPageState extends State<AdminTeamPage> {
  List<Map<String, dynamic>> _admins = const [];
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
      final admins = await ProAdminService.instance.listAdmins();
      if (mounted) setState(() => _admins = admins);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _edit({String? email, String? role}) async {
    final result = await showDialog<(String, String?)>(
      context: context,
      builder: (_) => _AdminDialog(email: email, role: role ?? 'SUPPORT'),
    );
    if (result == null) return;
    try {
      await ProAdminService.instance.setAdmin(result.$1, result.$2);
      if (!mounted) return;
      AppToast.show(context, message: result.$2 == null ? 'Se quitó a ${result.$1}' : 'Guardado', type: ToastType.success);
      _load();
    } catch (e) {
      if (mounted) AppToast.show(context, message: '$e', type: ToastType.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final owner = ProAdminService.instance.isOwner;
    final state = AdminLoadState(loading: _loading, error: _error, empty: _admins.isEmpty, emptyText: '', onRetry: _load);
    return AdminPage(
      title: 'Equipo',
      subtitle: 'Quién administra Stockealo y qué puede hacer',
      onRefresh: _load,
      actions: [
        if (owner)
          FilledButton.icon(
            onPressed: () => _edit(),
            icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
            label: const Text('Agregar'),
          ),
      ],
      children: state.blocking
          ? [state]
          : [
              for (final a in _admins)
                AdminCard(
                  child: Row(
                    children: [
                      Icon(Icons.badge_outlined, color: c.inkMuted),
                      const SizedBox(width: AppSpace.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${a['email']}', style: TextStyle(fontWeight: FontWeight.w600, color: c.ink)),
                            Text(
                              '${AdminTeamPage.roles[a['role']]?.$1 ?? a['role']} · ${AdminTeamPage.roles[a['role']]?.$2 ?? ''}',
                              style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted),
                            ),
                          ],
                        ),
                      ),
                      if (owner)
                        TextButton(
                          onPressed: () => _edit(email: '${a['email']}', role: '${a['role']}'),
                          child: const Text('Cambiar'),
                        ),
                    ],
                  ),
                ),
            ],
    );
  }
}

class _AdminDialog extends StatefulWidget {
  final String? email;
  final String role;
  const _AdminDialog({this.email, required this.role});

  @override
  State<_AdminDialog> createState() => _AdminDialogState();
}

class _AdminDialogState extends State<_AdminDialog> {
  late final _email = TextEditingController(text: widget.email ?? '');
  late String _role = widget.role;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.email != null;
    return AppDialog(
      title: editing ? 'Cambiar rol' : 'Agregar al panel',
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _email,
              enabled: !editing,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Correo de su cuenta de Stockealo'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AppSpace.md),
            RadioGroup<String>(
              groupValue: _role,
              onChanged: (v) => setState(() => _role = v ?? _role),
              child: Column(
                children: [
                  for (final e in AdminTeamPage.roles.entries)
                    RadioListTile<String>(
                      contentPadding: EdgeInsets.zero,
                      value: e.key,
                      title: Text(e.value.$1),
                      subtitle: Text(e.value.$2),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        if (editing)
          TextButton(
            onPressed: () => Navigator.pop(context, (_email.text.trim(), null)),
            style: TextButton.styleFrom(foregroundColor: context.colors.danger),
            child: const Text('Quitar del panel'),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(
          onPressed: _email.text.trim().contains('@') ? () => Navigator.pop(context, (_email.text.trim(), _role)) : null,
          child: const Text('Guardar'),
        ),
      ],
    );
  }
}
