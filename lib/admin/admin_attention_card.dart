import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/design/status_pill.dart';
import '../core/theme/app_tokens.dart';
import '../core/widgets/app_toast.dart';
import '../features/feedback/data/feedback_service.dart' show AppFeedback;
import '../features/pro/data/pro_admin_service.dart';
import '../features/pro/data/pro_service.dart' show proKindLabel;
import 'admin_errors_page.dart' show AppErrorGroup;
import 'admin_inbox.dart';
import 'admin_payment_sheets.dart' show adminMoney;
import 'admin_section.dart';
import 'admin_user_detail.dart';
import 'admin_widgets.dart';

/// Inicio › Por atender: lo más urgente arriba. Tocar un aviso muestra a quién escribirle,
/// o abre la pestaña donde se resuelve.
class AdminAttentionCard extends StatefulWidget {
  /// null = no se pudo leer
  final AdminHealth? health;

  /// correo → {at, by}: a quién ya se le escribió (para no hacerlo dos veces)
  final Map<String, Map<String, dynamic>> contacts;
  final bool missingPaymentData;
  final ValueChanged<AdminTab> onOpen;
  final Future<void> Function() onContacted;

  const AdminAttentionCard({
    super.key,
    required this.health,
    this.contacts = const {},
    this.missingPaymentData = false,
    required this.onOpen,
    required this.onContacted,
  });

  @override
  State<AdminAttentionCard> createState() => _AdminAttentionCardState();
}

class _AdminAttentionCardState extends State<AdminAttentionCard> {
  /// El aviso abierto; al entrar, el primero que tenga a quién escribirle
  String? _open;
  bool _touched = false;
  String? _saving;

  static DateTime? _date(Object? v) => DateTime.tryParse('${v ?? ''}')?.toLocal();
  static String _s(int n, String one, String many) => '$n ${n == 1 ? one : many}';

  List<_Alert> _alerts() {
    final h = widget.health;
    final inbox = AdminInbox.instance;
    final messages = inbox.messages ?? const [];
    final errors = inbox.errors ?? const <AppErrorGroup>[];
    int kind(String k) => messages.where((m) => m['kind'] == k).length;
    return [
      if (widget.missingPaymentData)
        const _Alert('config', Icons.info_outline, AppTone.danger, 'Faltan los datos de pago',
            'Los clientes no saben a dónde pagar Pro', tab: AdminTab.contact),
      if (h != null && h.expiring.isNotEmpty)
        _Alert('expiring', Icons.hourglass_bottom_outlined, AppTone.warning,
            '${h.expiring.length} Pro se vence${h.expiring.length == 1 ? '' : 'n'} esta semana', 'Escríbeles para que renueven', rows: [
          for (final s in h.expiring)
            _Client(
              '${s['business'] ?? s['owner_email']}',
              [if (s['kind'] != null) proKindLabel('${s['kind']}'), 'vence el ${adminDay(_date(s['ends_at']))}'].join(' · '),
              s['owner_email'] as String?,
              s['phone'] as String?,
            ),
        ]),
      if (h != null && h.failedPayments.isNotEmpty)
        _Alert('failed', Icons.credit_card_off_outlined, AppTone.warning,
            '${_s(h.failedPayments.length, 'pago', 'pagos')} no ${h.failedPayments.length == 1 ? 'pasó' : 'pasaron'}',
            'Pregúntales si necesitan ayuda para pagar', rows: [
          for (final p in h.failedPayments)
            _Client(
              '${p['business'] ?? p['user_email']}',
              '${adminMoney(((p['amount_in_cents'] as num?) ?? 0) / 100)} por Wompi, ${adminWhen(_date(p['created_at']))}',
              p['user_email'] as String?,
              p['phone'] as String?,
            ),
        ]),
      if (messages.isNotEmpty)
        _Alert(
          'messages',
          Icons.forum_outlined,
          AppTone.info,
          _s(messages.length, 'mensaje sin responder', 'mensajes sin responder'),
          [
            for (final (k, one, many) in const [('FALLO', 'fallo', 'fallos'), ('IDEA', 'idea', 'ideas'), ('PREGUNTA', 'pregunta', 'preguntas')])
              if (AppFeedback.kinds.containsKey(k) && kind(k) > 0) _s(kind(k), one, many),
          ].join(', '),
          tab: AdminTab.messages,
        ),
      if (errors.isNotEmpty)
        _Alert('errors', Icons.bug_report_outlined, AppTone.info, _s(errors.length, 'error nuevo', 'errores nuevos'),
            '${errors.first.message.split('\n').first} · ${_s(errors.first.count, 'vez', 'veces')}', tab: AdminTab.errors),
      if (h != null && h.noCloud.isNotEmpty)
        _Alert('cloud', Icons.cloud_off_outlined, AppTone.neutral, _s(h.noCloud.length, 'cuenta sin negocio en la nube', 'cuentas sin negocio en la nube'),
            'No han empezado, o tienen sus datos solo en su equipo y pueden perderlos', rows: [
          for (final u in h.noCloud)
            _Client(
              (u['name'] as String?)?.trim().isNotEmpty == true ? u['name'] as String : '${u['email']}',
              'se registró el ${adminDay(_date(u['created_at']))}',
              u['email'] as String?,
              u['phone'] as String?,
            ),
        ]),
      // 0.17.0: crearon productos y no han vendido
      if (h != null && h.firstSalePending.isNotEmpty)
        _Alert('sale', Icons.point_of_sale_outlined, AppTone.neutral,
            _s(h.firstSalePending.length, 'negocio sin primera venta', 'negocios sin primera venta'), 'Ya tienen productos: ayúdales a empezar', rows: [
          for (final b in h.firstSalePending)
            _Client(
              '${b['name']}',
              '${_s((b['products'] as num?)?.toInt() ?? 0, 'producto', 'productos')} · creado el ${adminDay(_date(b['created_at']))}',
              b['owner_email'] as String?,
              b['phone'] as String?,
            ),
        ]),
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AdminInbox.instance,
        builder: (context, _) {
          final c = context.colors;
          final alerts = _alerts();
          final open = _touched ? _open : alerts.where((a) => a.rows.isNotEmpty).firstOrNull?.id;
          return AdminCard(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.xs, AppSpace.lg, AppSpace.sm),
                  child: Row(children: [
                    Expanded(child: Text('Por atender', style: AppText.title(context))),
                    if (alerts.length > 1) Text('lo más urgente arriba', style: AppText.small(context, color: c.inkMuted)),
                  ]),
                ),
                for (final (i, a) in alerts.indexed) ...[
                  if (i > 0) Divider(height: 1, color: c.line),
                  _alert(c, a, a.id == open),
                ],
                if (widget.health == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.sm),
                    child: Text('No se pudo revisar a quién escribirle. Toca «Actualizar».', style: AppText.small(context, color: c.warning)),
                  )
                else if (alerts.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.sm),
                    child: Row(children: [
                      Icon(Icons.check_circle_outline_outlined, color: c.success),
                      const SizedBox(width: AppSpace.md),
                      Expanded(child: Text('Todo en orden: no hay nada por atender.', style: AppText.body(context))),
                    ]),
                  ),
              ],
            ),
          );
        },
      );

  Widget _alert(StockealoColors c, _Alert a, bool open) {
    final t = ToneColors.of(context, a.tone);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: a.rows.isEmpty ? null : open,
          child: InkWell(
            onTap: a.tab != null
                ? () => widget.onOpen(a.tab!)
                : () => setState(() {
                      _touched = true;
                      _open = open ? null : a.id;
                    }),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
              child: Row(children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(color: t.soft, borderRadius: BorderRadius.circular(AppRadius.tile)),
                  child: Icon(a.icon, size: 18, color: t.strong),
                ),
                const SizedBox(width: AppSpace.md),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(a.title, style: AppText.body(context, weight: FontWeight.w600)),
                    Text(a.detail, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppText.small(context, color: c.inkMuted)),
                  ]),
                ),
                const SizedBox(width: AppSpace.sm),
                Icon(
                  a.tab != null ? Icons.chevron_right_outlined : (open ? Icons.expand_less_outlined : Icons.expand_more_outlined),
                  size: 20,
                  color: c.inkFaint,
                ),
              ]),
            ),
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final r in a.rows.take(10)) _client(c, r),
                if (a.rows.length > 10)
                  Text('y ${a.rows.length - 10} más en Clientes', style: AppText.caption(context, color: c.inkMuted)),
              ],
            ),
          ),
      ],
    );
  }

  Widget _client(StockealoColors c, _Client r) {
    final at = r.email == null ? null : _date(widget.contacts[r.email!.toLowerCase()]?['at']);
    // Haberle escrito hace un mes no cuenta para lo de hoy
    final recent = at != null && DateTime.now().difference(at) < const Duration(days: 7);
    final wa = whatsappDigits(r.phone);
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpace.sm),
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
      decoration: BoxDecoration(color: c.surfaceMuted, borderRadius: BorderRadius.circular(AppRadius.control)),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppSpace.sm,
        runSpacing: AppSpace.xs,
        children: [
          InkWell(
            onTap: r.email == null ? null : () => AdminUserDetailDialog.show(context, r.email!),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(spacing: AppSpace.sm, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text(r.title, style: AppText.body(context, weight: FontWeight.w600)),
                  if (recent) const StatusPill('Contactado', tone: AppTone.success, compact: true),
                ]),
                Text([r.detail, if (recent) 'le escribiste ${adminWhen(at).split(' ').first}'].join(' · '),
                    style: AppText.small(context, color: c.inkMuted)),
              ],
            ),
          ),
          Wrap(spacing: AppSpace.xs, children: [
            if (!recent && r.email != null && ProAdminService.instance.canSupport)
              TextButton(
                onPressed: _saving == null ? () => _markContacted(r.email!) : null,
                child: Text(_saving == r.email ? 'Guardando…' : 'Ya le escribí'),
              ),
            if (wa != null)
              OutlinedButton.icon(
                onPressed: () => launchUrl(Uri.parse('https://wa.me/$wa'), webOnlyWindowName: '_blank'),
                icon: const Icon(Icons.chat_outlined, size: 18),
                label: const Text('WhatsApp'),
              ),
          ]),
        ],
      ),
    );
  }

  Future<void> _markContacted(String email) async {
    setState(() => _saving = email);
    try {
      await ProAdminService.instance.setContacted(email, true);
      await widget.onContacted();
    } catch (e) {
      if (mounted) AppToast.showError(context, '$e');
    } finally {
      if (mounted) setState(() => _saving = null);
    }
  }
}

class _Alert {
  final String id;
  final IconData icon;
  final AppTone tone;
  final String title;
  final String detail;

  /// A quién escribirle, o la pestaña donde se resuelve
  final List<_Client> rows;
  final AdminTab? tab;

  const _Alert(this.id, this.icon, this.tone, this.title, this.detail, {this.rows = const [], this.tab});
}

class _Client {
  final String title;
  final String detail;
  final String? email;
  final String? phone;

  const _Client(this.title, this.detail, this.email, this.phone);
}
