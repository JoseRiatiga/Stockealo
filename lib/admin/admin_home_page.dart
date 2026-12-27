import 'package:flutter/material.dart';

import '../core/design/stat_card.dart';
import '../core/theme/app_tokens.dart';
import '../features/pro/data/pro_admin_service.dart';
import 'admin_attention_card.dart';
import 'admin_inbox.dart';
import 'admin_payment_sheets.dart' show adminMoney;
import 'admin_section.dart';
import 'admin_usage_section.dart';
import 'admin_widgets.dart';

/// Panel › Inicio (0.18.30): primero lo que hay que atender y la plata del mes; después
/// los números y el uso de la app. Cada parte carga aparte: si una falla, el resto se ve.
class AdminHomePage extends StatefulWidget {
  final ValueChanged<AdminTab> onOpen;

  const AdminHomePage({super.key, required this.onOpen});

  @override
  State<AdminHomePage> createState() => _AdminHomePageState();
}

class _AdminHomePageState extends State<AdminHomePage> {
  AdminSummary? _summary;
  AdminConfig? _config;
  AdminHealth? _health;
  AdminPaymentTotals? _totals;
  Map<String, Map<String, dynamic>> _contacts = const {};
  bool _loading = true;

  /// Cambia al actualizar, para que «Uso de la app» también se vuelva a leer
  int _version = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    final admin = ProAdminService.instance;
    if (refresh) {
      setState(() => _version++);
      AdminInbox.instance.load();
    }
    Future<T?> read<T>(Future<T> Function() f) async {
      try {
        return await f();
      } catch (e) {
        debugPrint('Inicio del panel: $e');
        return null;
      }
    }

    final (summary, config, health, totals, contacts) = await (
      read(admin.summary),
      read(admin.config),
      read(admin.health),
      read(admin.paymentTotals),
      read(admin.contacts),
    ).wait;
    if (!mounted) return;
    setState(() {
      _summary = summary;
      _config = config;
      _health = health;
      _totals = totals;
      _contacts = contacts ?? const {};
      _loading = false;
    });
  }

  Future<void> _reloadContacts() async {
    final contacts = await ProAdminService.instance.contacts();
    if (mounted) setState(() => _contacts = contacts);
  }

  @override
  Widget build(BuildContext context) => AdminPage(
        width: AdminWidth.full,
        title: 'Inicio',
        subtitle: adminCapital(adminLongDay(DateTime.now())),
        onRefresh: () => _load(refresh: true),
        children: _loading
            ? const [AdminLoadState(loading: true, error: null, empty: false, emptyText: '')]
            : [
                LayoutBuilder(builder: (context, box) {
                  final attention = AdminAttentionCard(
                    health: _health,
                    contacts: _contacts,
                    missingPaymentData: _config?.missingPaymentData == true,
                    onOpen: widget.onOpen,
                    onContacted: _reloadContacts,
                  );
                  final side = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [_money(), _numbers()]);
                  if (box.maxWidth < 900) {
                    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [attention, side]);
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 3, child: attention),
                      const SizedBox(width: AppSpace.lg),
                      Expanded(flex: 2, child: side),
                    ],
                  );
                }),
                AdminUsageSection(key: ValueKey(_version), inactive30d: _health?.inactive30d ?? 0),
              ],
      );

  /// La plata del mes, con lo del mes pasado para comparar. Tocarla abre Pagos
  Widget _money() {
    final c = context.colors;
    final t = _totals;
    final now = DateTime.now();
    Widget line(String label, double value) => Padding(
          padding: const EdgeInsets.only(top: AppSpace.xs),
          child: Row(children: [
            Expanded(child: Text(label, style: AppText.small(context, color: c.inkMuted))),
            Text(adminMoney(value), style: AppText.small(context, color: c.ink)),
          ]),
        );
    String count(String label, int n) => n == 0 ? label : '$label · $n ${n == 1 ? 'pago' : 'pagos'}';
    return AdminCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.card),
        onTap: () => widget.onOpen(AdminTab.payments),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(child: Text('Plata del mes', style: AppText.title(context))),
                Text(adminMonth(now), style: AppText.small(context, color: c.inkMuted)),
              ]),
              const SizedBox(height: AppSpace.sm),
              if (t == null)
                Text('No se pudo sumar. Toca «Actualizar».', style: AppText.small(context, color: c.warning))
              else ...[
                Text(adminMoney(t.monthGateway + t.monthManual), style: AppText.amount(context, size: 28, color: c.ink)),
                line(count('Por Wompi', t.monthGatewayCount), t.monthGateway),
                line(count('Por fuera', t.monthManualCount), t.monthManual),
                Padding(
                  padding: const EdgeInsets.only(top: AppSpace.sm),
                  child: Divider(height: 1, color: c.line),
                ),
                line('${adminMonth(DateTime(now.year, now.month - 1))} completo', t.prevMonth),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _numbers() {
    final c = context.colors;
    final s = _summary;
    if (s == null) {
      return AdminCard(child: Text('No se pudieron leer los números.', style: AppText.small(context, color: c.warning)));
    }
    String unit(int n, String one, String many) => '$n ${n == 1 ? one : many}';
    final tiles = [
      ('Negocios', s.businessesTotal, '${s.businessesPro} con Pro', AdminTab.businesses),
      ('Cuentas', s.usersTotal, '${s.users7d} esta semana', AdminTab.people),
      ('Tiendas', s.storesTotal, unit(s.storesLive, 'publicada', 'publicadas'), AdminTab.businesses),
      ('Códigos', s.codesUnused, 'sin usar', AdminTab.codes),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
          child: Row(children: [
            Expanded(child: Text('Números', style: AppText.title(context))),
            if (s.businessesTest > 0) Text('sin los de prueba', style: AppText.small(context, color: c.inkMuted)),
          ]),
        ),
        LayoutBuilder(
          builder: (context, box) => Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            children: [
              for (final (label, value, detail, tab) in tiles)
                SizedBox(
                  width: (box.maxWidth - AppSpace.sm) / 2,
                  child: StatCard(title: label, value: '$value', detail: detail, compact: true, onTap: () => widget.onOpen(tab)),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
