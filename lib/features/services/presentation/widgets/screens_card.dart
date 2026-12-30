import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../business/data/branch_repository.dart';
import '../../../business/models/business.dart';
import '../../data/service_cloud.dart';

/// Servicios › Mensajes › Televisor del local (0.18.34): conectar el televisor con el código
/// que él mismo muestra, y desconectarlo.
class ScreensCard extends StatefulWidget {
  final Business business;
  const ScreensCard({super.key, required this.business});

  @override
  State<ScreensCard> createState() => _ScreensCardState();
}

class _ScreensCardState extends State<ScreensCard> {
  List<ServiceScreen>? _screens;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final screens = await ServiceCloud.instance.screens(widget.business.id);
      if (!mounted) return;
      setState(() {
        _screens = screens;
        _failed = false;
      });
    } catch (e) {
      debugPrint('Televisores: $e');
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _connect() async {
    final done = await AppSidePanel.show<bool>(
      context: context,
      title: 'Conectar televisor',
      builder: (_) => _ConnectForm(businessId: widget.business.id),
    );
    if (done != true || !mounted) return;
    AppToast.showSuccess(context, 'Televisor conectado');
    await _load();
  }

  Future<void> _disconnect(ServiceScreen screen) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
        title: '¿Desconectar el televisor?',
        content: const Text('Deja de mostrar los vehículos. Puedes volver a conectarlo con un código nuevo.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Desconectar')),
        ],
      ),
    );
    if (sure != true) return;
    try {
      await ServiceCloud.instance.unlinkScreen(widget.business.id, screen.id);
      if (mounted) AppToast.showSuccess(context, 'Televisor desconectado');
    } catch (e) {
      if (mounted) AppToast.showError(context, ServiceCloud.messageFor(e));
    }
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final branches = BranchRepository.instance, screens = _screens ?? const <ServiceScreen>[];
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Televisor del local', style: AppText.title(context)),
          Text('Muestra los que están listos, los que se están lavando y los que siguen.', style: AppText.small(context)),
          const SizedBox(height: AppSpace.md),
          for (final (i, s) in screens.indexed)
            Row(
              children: [
                Icon(Icons.tv_outlined, color: s.on ? context.colors.success : context.colors.inkMuted),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    '${branches.hasBranches ? branches.nameOf(s.branchId) : 'Televisor ${i + 1}'} · ${s.on ? 'encendido' : 'apagado'}',
                    style: AppText.body(context),
                  ),
                ),
                TextButton(onPressed: () => _disconnect(s), child: const Text('Desconectar')),
              ],
            ),
          if (_failed)
            Row(
              children: [
                Expanded(child: Text('No se pudo ver qué televisores hay conectados.', style: AppText.small(context))),
                TextButton(onPressed: _load, child: const Text('Reintentar')),
              ],
            ),
          ListenableBuilder(
            listenable: branches,
            builder: (context, _) => branches.viewAll.value
                ? Text('Para conectar un televisor, elige una sede.', style: AppText.small(context))
                : Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton(onPressed: _connect, child: const Text('Conectar televisor')),
                  ),
          ),
        ],
      ),
    );
  }
}

class _ConnectForm extends StatefulWidget {
  final String businessId;
  const _ConnectForm({required this.businessId});

  @override
  State<_ConnectForm> createState() => _ConnectFormState();
}

class _ConnectFormState extends State<_ConnectForm> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ServiceCloud.instance.linkScreen(widget.businessId, _code.text);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = ServiceCloud.messageFor(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('1. En el navegador del televisor abre', style: AppText.body(context)),
          const SizedBox(height: AppSpace.xs),
          SelectableText(ServiceCloud.screenAddress, style: AppText.title(context)),
          const SizedBox(height: AppSpace.lg),
          Text('2. Escribe aquí el código que muestra', style: AppText.body(context)),
          const SizedBox(height: AppSpace.sm),
          TextField(
            controller: _code,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
            decoration: InputDecoration(labelText: 'Código de 6 números', errorText: _error, errorMaxLines: 2),
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _code.text.length == 6 ? _save() : null,
          ),
          if (BranchRepository.instance.hasBranches) ...[
            const SizedBox(height: AppSpace.sm),
            Text('Va a mostrar los trabajos de ${BranchRepository.instance.nameOf(BranchRepository.active)}.', style: AppText.small(context)),
          ],
          const SizedBox(height: AppSpace.lg),
          FilledButton(onPressed: _busy || _code.text.length != 6 ? null : _save, child: Text(_busy ? 'Conectando…' : 'Conectar')),
        ],
      );
}
