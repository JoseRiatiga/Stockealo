import 'package:flutter/material.dart';

import '../core/design/app_dialog.dart';
import '../core/design/primary_action_button.dart';
import '../core/theme/app_tokens.dart';
import '../core/utils/currency_formatter.dart';
import '../core/widgets/app_toast.dart';
import '../features/pro/data/pro_admin_service.dart';
import 'admin_widgets.dart';

/// Ingresos › Planes y precios (0.18.30): si la app muestra precios, cuánto vale cada plan
/// y el aviso que sale debajo de ellos
class AdminPlansPage extends StatefulWidget {
  const AdminPlansPage({super.key});

  @override
  State<AdminPlansPage> createState() => _AdminPlansPageState();
}

class _AdminPlansPageState extends State<AdminPlansPage> {
  AdminConfig? _config;
  bool _loading = true;
  bool _savingPricing = false;
  String? _error;

  /// «Mostrar precios y compra en la app» (pro_settings.show_pricing = 'on' / 'off')
  bool get _showPricing => _config?.settings['show_pricing'] == 'on';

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
      final config = await ProAdminService.instance.config();
      if (mounted) setState(() => _config = config);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _setShowPricing(bool on) async {
    setState(() => _savingPricing = true);
    try {
      await ProAdminService.instance.setSetting('show_pricing', on ? 'on' : 'off');
      if (mounted) {
        AppToast.showSuccess(context, on ? 'Los precios y la compra ya se ven en la app.' : 'Precios y compra ocultos en la app.');
      }
      await _load();
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e');
    } finally {
      if (mounted) setState(() => _savingPricing = false);
    }
  }

  Future<void> _editPlan(AdminPlan plan) async {
    final saved = await showDialog<bool>(context: context, builder: (_) => _PlanDialog(plan: plan));
    if (saved == true) _load();
  }

  Future<void> _editNotice(String current) async {
    final saved = await AppSheet.show<bool>(
      context: context,
      title: 'Aviso de precios',
      subtitle: 'Sale debajo de los planes. Déjalo vacío para quitarlo.',
      maxWidth: 480,
      builder: (ctx) => _SettingsForm(
        fields: const {'legal_notice': ('Aviso', null)},
        settings: {'legal_notice': current},
        onSaved: () => Navigator.pop(ctx, true),
      ),
    );
    if (saved == true && mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final owner = ProAdminService.instance.isOwner;
    final notice = (_config?.settings['legal_notice'] ?? '').trim();
    final state = AdminLoadState(loading: _loading, error: _error, empty: _config == null, emptyText: '', onRetry: _load);
    return AdminPage(
      title: 'Planes y precios',
      subtitle: 'Lo que ven los clientes en Ajustes › Stockealo Pro',
      onRefresh: _load,
      children: state.blocking
          ? [state]
          : [
              AdminCard(
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _showPricing,
                  onChanged: _savingPricing || !owner ? null : _setShowPricing,
                  title: Text('Mostrar precios y compra en la app', style: AppText.body(context, weight: FontWeight.w700)),
                  subtitle: Text(
                    _showPricing
                        ? 'Encendido: los clientes ven los planes y pueden pagar.'
                        : 'Apagado: la app muestra lo que incluye cada plan, sin precios ni pagos. '
                            'Pro se da desde la ficha del negocio o con códigos.',
                    style: AppText.small(context, color: c.inkMuted),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
                child: Text('Planes', style: AppText.title(context)),
              ),
              for (final p in _config!.plans)
                AdminCard(
                  padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.xs, AppSpace.sm),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: AppSpace.sm,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(p.name, style: AppText.body(context, weight: FontWeight.w600)),
                                AdminBadge(p.active ? 'Visible' : 'Oculto', tone: p.active ? AdminTone.good : AdminTone.neutral),
                                if (p.label != null) AdminBadge(p.label!),
                              ],
                            ),
                            Text(
                              [
                                CurrencyFormatter.formatIn(p.price, p.currency),
                                if (p.regularPrice != null) 'antes ${CurrencyFormatter.formatIn(p.regularPrice!, p.currency)}',
                                p.currency,
                              ].join(' · '),
                              style: AppText.small(context, color: c.inkMuted),
                            ),
                          ],
                        ),
                      ),
                      if (owner) TextButton(onPressed: () => _editPlan(p), child: const Text('Editar')),
                    ],
                  ),
                ),
              const SizedBox(height: AppSpace.sm),
              AdminCard(
                padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.xs, AppSpace.sm),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Aviso de precios', style: AppText.body(context, weight: FontWeight.w600)),
                      Text(notice.isEmpty ? 'Sale debajo de los planes. Hoy está vacío.' : notice, style: AppText.small(context, color: c.inkMuted)),
                    ]),
                  ),
                  if (owner) TextButton(onPressed: () => _editNotice(notice), child: const Text('Editar')),
                ]),
              ),
            ],
    );
  }
}

/// Sistema › Pago y contacto (0.18.30): a dónde pagan y escriben los clientes
class AdminContactPage extends StatefulWidget {
  const AdminContactPage({super.key});

  @override
  State<AdminContactPage> createState() => _AdminContactPageState();
}

class _AdminContactPageState extends State<AdminContactPage> {
  AdminConfig? _config;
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
      final config = await ProAdminService.instance.config();
      if (mounted) setState(() => _config = config);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AdminLoadState(loading: _loading, error: _error, empty: _config == null, emptyText: '', onRetry: _load);
    return AdminPage(
      width: AdminWidth.form,
      title: 'Pago y contacto',
      subtitle: 'A dónde pagan y escriben los clientes',
      onRefresh: _load,
      children: [
        if (state.blocking)
          state
        else
          AdminCard(
            child: _SettingsForm(
              fields: const {
                'nequi_number': ('Número de Nequi', 'Al que los clientes envían el pago'),
                'nequi_name': ('Nombre en Nequi', 'Para que confirmen a quién le pagan'),
                'whatsapp': ('WhatsApp de ventas', 'Con prefijo, ej.: +57 300 123 4567'),
                'wompi_public_key': (
                  'Llave pública de Wompi',
                  'pub_test_… solo la ven los administradores; pub_prod_… cobra de verdad',
                ),
              },
              settings: _config!.settings,
              onSaved: _load,
            ),
          ),
      ],
    );
  }
}

/// Ajustes de `pro_settings` con su botón Guardar: manda solo lo que cambió.
/// Clave → etiqueta y ayuda
class _SettingsForm extends StatefulWidget {
  final Map<String, (String, String?)> fields;
  final Map<String, String?> settings;
  final VoidCallback onSaved;

  const _SettingsForm({required this.fields, required this.settings, required this.onSaved});

  @override
  State<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends State<_SettingsForm> {
  late final _controllers = {for (final k in widget.fields.keys) k: TextEditingController(text: widget.settings[k] ?? '')};
  bool _saving = false;

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      for (final e in _controllers.entries) {
        if (e.value.text.trim() != (widget.settings[e.key] ?? '').trim()) {
          await ProAdminService.instance.setSetting(e.key, e.value.text);
        }
      }
      if (!mounted) return;
      AppToast.showSuccess(context, 'Datos guardados');
      widget.onSaved();
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final owner = ProAdminService.instance.isOwner;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final e in widget.fields.entries) ...[
          TextField(
            controller: _controllers[e.key],
            readOnly: !owner,
            maxLines: e.key == 'legal_notice' ? 3 : 1,
            minLines: 1,
            decoration: InputDecoration(labelText: e.value.$1, helperText: e.value.$2, helperMaxLines: 3),
          ),
          const SizedBox(height: AppSpace.md),
        ],
        if (owner)
          PrimaryActionButton(
            label: _saving ? 'Guardando…' : 'Guardar',
            icon: Icons.save_outlined,
            onPressed: _saving ? null : _save,
          )
        else
          Text('Solo el dueño del panel puede cambiar estos datos.', style: AppText.small(context, color: context.colors.inkMuted)),
      ],
    );
  }
}

class _PlanDialog extends StatefulWidget {
  final AdminPlan plan;

  const _PlanDialog({required this.plan});

  @override
  State<_PlanDialog> createState() => _PlanDialogState();
}

class _PlanDialogState extends State<_PlanDialog> {
  late final _price = TextEditingController(text: widget.plan.price.toStringAsFixed(0));
  late final _regular = TextEditingController(text: widget.plan.regularPrice?.toStringAsFixed(0) ?? '');
  late final _label = TextEditingController(text: widget.plan.label ?? '');
  late bool _active = widget.plan.active;
  bool _saving = false;

  @override
  void dispose() {
    _price.dispose();
    _regular.dispose();
    _label.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final price = double.tryParse(_price.text.trim());
    final regular = _regular.text.trim().isEmpty ? null : double.tryParse(_regular.text.trim());
    if (price == null || (_regular.text.trim().isNotEmpty && regular == null)) {
      AppToast.show(context, message: 'Escribe los precios solo con números.', type: ToastType.warning);
      return;
    }
    setState(() => _saving = true);
    try {
      await ProAdminService.instance.setPlan(widget.plan, price: price, regularPrice: regular, label: _label.text, active: _active);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) AppToast.show(context, message: '$e', type: ToastType.error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppDialog(
      title: widget.plan.name,
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _price,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: 'Precio (${widget.plan.currency})'),
            ),
            const SizedBox(height: AppSpace.md),
            TextField(
              controller: _regular,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Precio normal tachado (opcional)', helperText: 'Para ofertas'),
            ),
            const SizedBox(height: AppSpace.md),
            TextField(controller: _label, decoration: const InputDecoration(labelText: 'Etiqueta (opcional)', hintText: 'Fundador')),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Visible para los clientes'),
              value: _active,
              onChanged: (v) => setState(() => _active = v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
        FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Guardando…' : 'Guardar')),
      ],
    );
  }
}
