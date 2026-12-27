import 'package:flutter/material.dart';

import '../core/theme/app_tokens.dart';
import '../core/utils/clock_text.dart';
import '../features/pro/data/pro_admin_service.dart';
import '../features/pro/data/pro_service.dart' show proKindLabel, proPlanIdLabel;
import 'admin_payment_sheets.dart' show adminMoney;
import 'admin_team_page.dart' show AdminTeamPage;
import 'admin_widgets.dart';

/// Sistema › Registro: qué se hizo desde el panel, a qué negocio y cuándo
class AdminLogPage extends StatefulWidget {
  const AdminLogPage({super.key});

  @override
  State<AdminLogPage> createState() => _AdminLogPageState();
}

class _AdminLogPageState extends State<AdminLogPage> {
  List<Map<String, dynamic>> _actions = const [];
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
      final actions = await ProAdminService.instance.listActions();
      if (mounted) setState(() => _actions = actions);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final state = AdminLoadState(
      loading: _loading,
      error: _error,
      empty: _actions.isEmpty,
      emptyText: 'Todavía no hay nada en el registro',
      emptyDetail: 'Cada vez que alguien da Pro, crea códigos o cambia un ajuste, queda aquí.',
      emptyIcon: Icons.history_outlined,
      onRetry: _load,
    );
    return AdminPage(
      title: 'Registro',
      subtitle: 'Lo último que se hizo desde el panel',
      onRefresh: _load,
      children: [
        if (state.blocking)
          state
        else
          AdminCard(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, a) in _actions.indexed) ...[
                  if (_dayChanged(i))
                    Padding(
                      padding: EdgeInsets.only(top: i == 0 ? AppSpace.xs : AppSpace.md, bottom: AppSpace.xs),
                      child: Text(adminCapital(adminDayTitle(_when(a)!)), style: AppText.caption(context, color: c.inkMuted)),
                    ),
                  _row(c, a),
                ],
              ],
            ),
          ),
      ],
    );
  }

  DateTime? _when(Map<String, dynamic> a) => DateTime.tryParse('${a['created_at']}')?.toLocal();

  /// La acción [i] es la primera de su día (para poner «Hoy», «Ayer»…)
  bool _dayChanged(int i) {
    final d = _when(_actions[i]);
    if (d == null) return false;
    if (i == 0) return true;
    final prev = _when(_actions[i - 1]);
    return prev == null || prev.year != d.year || prev.month != d.month || prev.day != d.day;
  }

  Widget _row(StockealoColors c, Map<String, dynamic> a) {
    final when = _when(a);
    final who = a['mine'] == true ? 'tú' : '${a['admin_email'] ?? ''}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xs + 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(_icon('${a['action']}'), size: 18, color: c.inkMuted),
          const SizedBox(width: AppSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(adminActionLabel(a), style: AppText.small(context, color: c.ink)),
                Text([if (when != null) clockText(when), who].join(' · '), style: AppText.caption(context, color: c.inkFaint)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static IconData _icon(String action) => switch (action) {
        'grant_pro' || 'end_subscription' => Icons.workspace_premium_outlined,
        'record_payment' || 'void_payment' => Icons.payments_outlined,
        'grant_branch_slots' || 'set_branch_slot_prices' => Icons.place_outlined,
        'create_codes' || 'disable_code' || 'save_pro_coupon' || 'set_pro_coupon_active' => Icons.confirmation_number_outlined,
        'set_plan' || 'set_setting' => Icons.tune_outlined,
        'set_admin' => Icons.badge_outlined,
        'add_note' || 'delete_note' || 'set_contacted' => Icons.sticky_note_2_outlined,
        'set_maintenance' || 'end_maintenance' => Icons.construction_outlined,
        'feedback_update' => Icons.forum_outlined,
        'error_status' => Icons.bug_report_outlined,
        'set_test_business' || 'delete_test_business' => Icons.science_outlined,
        _ => Icons.history_outlined,
      };
}

/// Una acción del registro en palabras normales: «Le diste 1 mes de Pro a Taller Norte» si
/// fuiste tú, «Le dio…» si fue otra persona del equipo. El nombre del negocio lo manda la
/// nube; si ya no existe, dice «un negocio».
String adminActionLabel(Map<String, dynamic> a) {
  final d = Map<String, dynamic>.from((a['detail'] as Map?) ?? const {});
  final mine = a['mine'] == true;
  final business = '${a['business'] ?? 'un negocio'}';
  // «Cambiaste» / «Cambió»
  String v(String you, String they) => mine ? you : they;
  String length(Object? days) => switch (days) {
        null => 'sin vencimiento',
        7 => '1 semana',
        30 || 31 => '1 mes',
        90 => '3 meses',
        365 || 366 => '1 año',
        1 => '1 día',
        _ => '$days días',
      };
  String plan(Object? kind) => proKindLabel(kind as String?);
  String money(Object? n) => adminMoney((n as num?) ?? 0);
  int n(Object? x) => (x as num?)?.toInt() ?? 1;
  String many(Object? x, String one, String more) => '${n(x)} ${n(x) == 1 ? one : more}';

  switch ('${a['action']}') {
    case 'grant_pro':
      final time = d['days'] == null ? '${plan(d['kind'])} sin vencimiento' : '${length(d['days'])} de ${plan(d['kind'])}';
      return '${v('Le diste', 'Le dio')} $time a $business'
          '${d['gift'] == true ? ', de regalo' : ''}'
          '${d['amount'] == null ? '' : ' y ${v('anotaste', 'anotó')} un pago de ${money(d['amount'])}'}';
    case 'record_payment':
      return '${v('Anotaste', 'Anotó')} un pago de ${money(d['amount'])} de $business';
    case 'void_payment':
      return '${v('Anulaste', 'Anuló')} un pago de ${money(d['amount'])} de $business';
    case 'grant_branch_slots':
      return '${v('Le diste', 'Le dio')} ${many(d['slots'], 'cupo', 'cupos')} de sede a $business por ${length(d['days'])}';
    case 'end_subscription':
      return '${v('Terminaste', 'Terminó')} la suscripción de ${a['business'] ?? d['email'] ?? 'un negocio'}';
    case 'set_test_business':
      return d['test'] == true
          ? '${v('Marcaste', 'Marcó')} $business como negocio de prueba'
          : '${v('Quitaste', 'Quitó')} «De prueba» a $business';
    case 'delete_test_business':
      return '${v('Borraste', 'Borró')} el negocio de prueba ${d['name'] ?? ''}'.trim();
    case 'feedback_update':
      final from = a['business'] == null ? 'un mensaje' : 'un mensaje de $business';
      return switch (d['status']) {
        'RESUELTO' => '${v('Marcaste', 'Marcó')} como resuelto $from',
        'DESCARTADO' => '${v('Descartaste', 'Descartó')} $from',
        'REVISION' => '${v('Pusiste', 'Puso')} en revisión $from',
        _ => '${v('Cambiaste', 'Cambió')} el estado de $from',
      };
    case 'error_status':
      return switch (d['status']) {
        'CORREGIDO' => '${v('Marcaste', 'Marcó')} un error como corregido${d['fixed_in'] == null ? '' : ' en la ${d['fixed_in']}'}',
        'EN_PROCESO' => '${v('Pusiste', 'Puso')} un error en proceso',
        'REVISAR' => '${v('Dejaste', 'Dejó')} un error pendiente de revisar',
        _ => '${v('Cambiaste', 'Cambió')} el estado de un error',
      };
    case 'create_codes':
      return '${v('Creaste', 'Creó')} ${many(d['count'], 'código', 'códigos')} de ${plan(d['kind'])} (${length(d['days'])})';
    case 'disable_code':
      return '${v('Desactivaste', 'Desactivó')} el código ${d['code'] ?? ''}'.trim();
    case 'save_pro_coupon':
      return '${v('Creaste', 'Creó')} el cupón ${d['code'] ?? ''}'.trim();
    case 'set_pro_coupon_active':
      return d['active'] == true
          ? '${v('Activaste', 'Activó')} el cupón ${d['code'] ?? ''}'.trim()
          : '${v('Apagaste', 'Apagó')} el cupón ${d['code'] ?? ''}'.trim();
    case 'set_plan':
      final name = proPlanIdLabel((d['id'] ?? d['plan']) as String?);
      final before = d['before'], price = d['price'];
      if (before is num && price is num && before != price) {
        return '${v('Cambiaste', 'Cambió')} el precio de $name de ${money(before)} a ${money(price)}';
      }
      if (d['active_before'] is bool && d['active'] != d['active_before']) {
        return d['active'] == true ? '${v('Mostraste', 'Mostró')} $name en la app' : '${v('Ocultaste', 'Ocultó')} $name en la app';
      }
      return '${v('Cambiaste', 'Cambió')} el plan $name';
    case 'set_branch_slot_prices':
      return '${v('Cambiaste', 'Cambió')} el precio de las sedes extra de ${plan(d['kind'])}';
    case 'set_setting':
      return '${v('Cambiaste', 'Cambió')} ${switch (d['key']) {
        'show_pricing' => 'si la app muestra los precios',
        'nequi_number' => 'el número de Nequi',
        'nequi_name' => 'el nombre en Nequi',
        'whatsapp' => 'el WhatsApp de ventas',
        'legal_notice' => 'el aviso de precios',
        'wompi_public_key' => 'la llave de Wompi',
        _ => 'un ajuste del panel',
      }}';
    case 'set_admin':
      return d['role'] == null
          ? '${v('Quitaste', 'Quitó')} a ${d['email']} del panel'
          : '${v('Pusiste', 'Puso')} a ${d['email']} como ${AdminTeamPage.roles[d['role']]?.$1 ?? d['role']}';
    case 'add_note':
      return '${v('Escribiste', 'Escribió')} una nota sobre ${d['email'] ?? 'una persona'}';
    case 'delete_note':
      return '${v('Borraste', 'Borró')} una nota';
    case 'set_contacted':
      return d['contacted'] == true
          ? '${v('Marcaste', 'Marcó')} como contactado a ${d['email']}'
          : '${v('Quitaste', 'Quitó')} el contactado de ${d['email']}';
    case 'set_maintenance':
      return '${v('Programaste', 'Programó')} un mantenimiento';
    case 'end_maintenance':
      return '${v('Terminaste', 'Terminó')} el mantenimiento';
    default:
      return '${v('Hiciste', 'Hizo')} un cambio en el panel';
  }
}
