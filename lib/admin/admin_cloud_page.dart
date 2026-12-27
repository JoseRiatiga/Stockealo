import 'package:flutter/material.dart';

import '../core/design/app_dialog.dart';
import '../core/theme/app_tokens.dart';
import '../core/widgets/app_toast.dart';
import '../features/pro/data/pro_admin_service.dart';
import 'admin_backup_card.dart';
import 'admin_widgets.dart';

/// Sistema › Nube y copias (0.18.30): cuánto espacio queda, los archivos que ya nadie usa
/// y la copia diaria. Antes estaban en dos secciones distintas.
class AdminCloudPage extends StatefulWidget {
  const AdminCloudPage({super.key});

  @override
  State<AdminCloudPage> createState() => _AdminCloudPageState();
}

class _AdminCloudPageState extends State<AdminCloudPage> {
  AdminHealth? _health;
  bool _loading = true;
  String? _error;

  /// Cambia al actualizar, para que la copia diaria también se vuelva a leer
  int _version = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _version++;
    });
    try {
      final h = await ProAdminService.instance.health();
      if (mounted) setState(() => _health = h);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AdminLoadState(loading: _loading, error: _error, empty: _health == null, emptyText: 'Sin datos de la nube', onRetry: _load);
    return AdminPage(
      width: AdminWidth.form,
      title: 'Nube y copias',
      subtitle: 'El espacio que queda y la copia de cada noche',
      onRefresh: _load,
      children: [
        // La copia no depende de lo de arriba: se ve aunque el espacio falle
        if (state.blocking) state else _usage(context.colors),
        AdminBackupCard(key: ValueKey(_version)),
      ],
    );
  }

  Widget _usage(StockealoColors c) {
    Widget bar(String label, int used, int limit, double share, String extra) {
      final tone = share >= 0.85 ? c.danger : (share >= 0.6 ? c.warning : c.accent);
      return Padding(
        padding: const EdgeInsets.only(bottom: AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(child: Text(label, style: TextStyle(color: c.ink))),
              Text('${AdminHealth.bytesLabel(used)} de ${AdminHealth.bytesLabel(limit)}',
                  style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
            ]),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: LinearProgressIndicator(
                value: share.clamp(0.0, 1.0),
                minHeight: 8,
                color: tone,
                backgroundColor: c.surfaceMuted,
              ),
            ),
            const SizedBox(height: 4),
            Text('${(share * 100).toStringAsFixed(share < 0.1 ? 1 : 0).replaceAll('.', ',')} % usado$extra',
                style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkFaint)),
          ],
        ),
      );
    }

    final h = _health!;
    return AdminCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.storage_outlined, color: c.inkMuted),
            const SizedBox(width: AppSpace.md),
            Expanded(child: Text('Espacio en la nube', style: TextStyle(fontWeight: FontWeight.w700, color: c.ink))),
          ]),
          const SizedBox(height: AppSpace.md),
          bar('Base de datos', h.dbBytes, h.dbLimitBytes, h.dbUse, ''),
          bar('Fotos y logos', h.storageBytes, h.storageLimitBytes, h.storageUse,
              ' · ${h.storageObjects} ${h.storageObjects == 1 ? 'archivo' : 'archivos'}'),
          Text('Límites del plan gratis de Supabase.', style: TextStyle(fontSize: AppText.sizeCaption, color: c.inkFaint)),
          const SizedBox(height: AppSpace.sm),
          const _OrphanCleanup(),
        ],
      ),
    );
  }
}

/// Limpieza única de archivos que ya no usa nadie (0.13.4): primero cuenta y muestra
/// cuánto espacio libera; solo borra después de confirmar.
class _OrphanCleanup extends StatefulWidget {
  const _OrphanCleanup();

  @override
  State<_OrphanCleanup> createState() => _OrphanCleanupState();
}

class _OrphanCleanupState extends State<_OrphanCleanup> {
  bool _busy = false;

  static String _size(num bytes) =>
      bytes >= 1048576 ? '${(bytes / 1048576).toStringAsFixed(1)} MB' : '${(bytes / 1024).ceil()} KB';

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      final found = await ProAdminService.instance.orphanFiles();
      if (!mounted) return;
      final count = (found['count'] as num?)?.toInt() ?? 0;
      if (count == 0) {
        AppToast.show(context, message: 'No hay archivos sin uso.', type: ToastType.success);
        return;
      }
      final ok = await AppDialog.confirm(
        context: context,
        title: 'Borrar $count ${count == 1 ? 'archivo sin uso' : 'archivos sin uso'}',
        message: 'Son fotos de productos que ya no existen y facturas sin compra, con más de un día. '
            'Liberan ${_size(found['bytes'] as num? ?? 0)}. Los negocios en la papelera no se tocan. '
            'No se puede deshacer.',
        confirmText: 'Borrar',
        destructive: true,
      );
      if (!ok || !mounted) return;
      final done = await ProAdminService.instance.orphanFiles(delete: true);
      if (!mounted) return;
      AppToast.show(context, message: 'Se borraron ${done['deleted']} archivos.', type: ToastType.success);
    } on ProAdminException catch (e) {
      if (mounted) AppToast.showError(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: _busy ? null : _run,
          icon: const Icon(Icons.cleaning_services_outlined, size: 18),
          label: Text(_busy ? 'Revisando…' : 'Buscar archivos sin uso'),
        ),
      );
}
