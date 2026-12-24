import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../design/app_dialog.dart';
import '../design/status_pill.dart';
import '../database/app_database.dart';
import '../services/supabase_service.dart';
import '../services/sync_issue_text.dart';
import '../services/sync_queue.dart';
import '../theme/app_tokens.dart';
import 'app_toast.dart';

/// La nube siempre a la vista (0.16.0, fase 5): «Al día», «Subiendo 3», «Sin conexión ·
/// 5 por subir» o «2 no subieron». Al tocarla, qué falta y «Sincronizar ahora».
/// No se ve si la nube está apagada (los datos viven solo en el celular).
class SyncPill extends StatefulWidget {
  /// Solo el ícono con su color (la barra del celular)
  final bool iconOnly;

  /// Para las pruebas: la nube encendida o no (por defecto, el ajuste guardado)
  final bool? cloudEnabled;

  const SyncPill({super.key, this.iconOnly = false, this.cloudEnabled});

  /// Texto, tono e ícono del estado
  static ({String label, AppTone tone, IconData icon}) describe(SyncStatus s) {
    if (s.failed > 0 && !s.offline) {
      return (label: '${s.failed} no ${s.failed == 1 ? 'subió' : 'subieron'}', tone: AppTone.danger, icon: Icons.cloud_sync_outlined);
    }
    if (s.offline) {
      return (
        label: s.pending > 0 ? 'Sin conexión · ${s.pending} por subir' : 'Sin conexión',
        tone: AppTone.warning,
        icon: Icons.cloud_off_outlined,
      );
    }
    if (s.pending > 0) return (label: 'Subiendo ${s.pending}', tone: AppTone.warning, icon: Icons.cloud_upload_outlined);
    return (label: 'Al día', tone: AppTone.success, icon: Icons.cloud_done_outlined);
  }

  /// «La nube»: cómo va, qué no subió y por qué, y «Sincronizar ahora»
  static Future<void> showDetails(BuildContext context) => _SyncPillState._details(context);

  @override
  State<SyncPill> createState() => _SyncPillState();
}

class _SyncPillState extends State<SyncPill> {
  bool? _enabled;

  @override
  void initState() {
    super.initState();
    _enabled = widget.cloudEnabled;
    if (_enabled == null) _checkCloud();
  }

  @override
  void didUpdateWidget(covariant SyncPill old) {
    super.didUpdateWidget(old);
    if (widget.cloudEnabled != null && widget.cloudEnabled != _enabled) setState(() => _enabled = widget.cloudEnabled);
  }

  /// Si no se puede saber (sin base de datos todavía), la pastilla no se muestra
  Future<void> _checkCloud() async {
    try {
      final v = await SupabaseService.instance.isCloudSyncEnabled();
      if (mounted) setState(() => _enabled = v);
    } catch (_) {}
  }

  static Future<void> _details(BuildContext context) async {
    await AppSheet.show<void>(
      context: context,
      title: 'La nube',
      builder: (ctx) => ValueListenableBuilder<SyncStatus>(
        valueListenable: SyncQueue.instance.status,
        builder: (ctx, s, _) {
          final d = SyncPill.describe(s);
          final last = SyncQueue.instance.lastUpload.value;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [StatusPill(d.label, tone: d.tone, icon: d.icon)]),
              const SizedBox(height: AppSpace.md),
              Text(
                s.failed > 0 && !s.offline
                    ? '${s.failed == 1 ? 'Un cambio no subió. No se borra: sigue guardado' : '${s.failed} cambios no subieron. No se borran: siguen guardados'} en este equipo y se ${s.failed == 1 ? 'vuelve a intentar solo' : 'vuelven a intentar solos'}.'
                    : s.offline
                        ? 'Tus ventas y cambios se guardan en este equipo y suben solos cuando vuelva el internet.'
                        : s.pending > 0
                            ? 'Subiendo tus últimos cambios a la nube.'
                            : 'Todo lo de este equipo ya está en la nube.',
                style: AppText.body(ctx),
              ),
              if (s.failed > 0) SyncIssueList(status: s),
              if (last != null) ...[
                const SizedBox(height: AppSpace.xs),
                Text('Última subida: ${DateFormat("d 'de' MMM, h:mm a", 'es_CO').format(last)}',
                    style: AppText.small(ctx, color: ctx.colors.inkMuted)),
              ],
              const SizedBox(height: AppSpace.lg),
              FilledButton.icon(
                icon: const Icon(Icons.sync_outlined),
                label: const Text('Sincronizar ahora'),
                onPressed: () async {
                  if (s.failed > 0) await SyncQueue.instance.retryFailed();
                  await SupabaseService.instance.flushPendingSync();
                  final now = SyncQueue.instance.status.value;
                  if (ctx.mounted) {
                    AppToast.show(
                      ctx,
                      message: now.pending == 0 && now.failed == 0
                          ? 'Todo al día'
                          : (now.offline ? 'Sin conexión: se intentará solo' : 'Quedan ${now.pending + now.failed} por subir'),
                      type: now.pending == 0 && now.failed == 0 ? ToastType.success : ToastType.warning,
                    );
                  }
                },
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_enabled != true) return const SizedBox.shrink();
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: SyncQueue.instance.status,
      builder: (context, s, _) {
        final d = SyncPill.describe(s);
        final tone = ToneColors.of(context, d.tone);
        if (widget.iconOnly) {
          return IconButton(
            tooltip: 'La nube: ${d.label}',
            onPressed: () => _details(context),
            icon: Icon(d.icon, size: 20, color: tone.strong),
          );
        }
        return Tooltip(
          message: 'La nube: ${d.label}',
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            onTap: () => _details(context),
            child: StatusPill(d.label, tone: d.tone, icon: d.icon),
          ),
        );
      },
    );
  }
}

/// Los cambios que no subieron, cada uno con su motivo (0.18.24)
class SyncIssueList extends StatefulWidget {
  /// Al cambiar, se vuelve a leer la cola
  final SyncStatus status;

  /// Para las pruebas
  final Future<List<SyncIssue>> Function()? load;

  const SyncIssueList({super.key, required this.status, this.load});

  /// Los demás se resumen en «Y N más»
  static const maxShown = 5;

  @override
  State<SyncIssueList> createState() => _SyncIssueListState();
}

class _SyncIssueListState extends State<SyncIssueList> {
  List<SyncIssue> _issues = const [];
  Map<String, String> _branches = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant SyncIssueList old) {
    super.didUpdateWidget(old);
    if (old.status != widget.status) _load();
  }

  Future<void> _load() async {
    final issues = await (widget.load ?? SyncQueue.instance.issues)();
    var branches = const <String, String>{};
    try {
      final db = await AppDatabase.instance.database;
      branches = {for (final b in await db.query('branches', columns: ['id', 'name'])) b['id'] as String: b['name'] as String};
    } catch (_) {}
    if (mounted) {
      setState(() {
        _issues = issues;
        _branches = branches;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final more = _issues.length - SyncIssueList.maxShown;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final i in _issues.take(SyncIssueList.maxShown)) ...[
          const SizedBox(height: AppSpace.md),
          Text(SyncIssueText.title(i), style: AppText.body(context, weight: FontWeight.w600)),
          Text(SyncIssueText.reason(i, branchName: _branches[i.payload['branch_id']]),
              style: AppText.small(context, color: context.colors.inkMuted)),
        ],
        if (more > 0) ...[
          const SizedBox(height: AppSpace.md),
          Text('Y $more más', style: AppText.small(context, color: context.colors.inkMuted)),
        ],
        const SizedBox(height: AppSpace.md),
      ],
    );
  }
}
