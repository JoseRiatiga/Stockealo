import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/design/app_card.dart';
import '../../../../core/design/app_dialog.dart';
import '../../../../core/design/content_width.dart';
import '../../../../core/design/pro_crown.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/services/phone_alerts_service.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../cash/data/cash_days.dart';
import '../../../pro/data/pro_service.dart';
import '../../../pro/presentation/screens/pro_screen.dart';
import '../../data/branch_repository.dart';
import '../../data/business_repository.dart';
import 'branches_screen.dart';
import '../../models/business.dart';
import '../../../home/navigation/app_pane.dart';
import '../../../home/navigation/app_places.dart';
import '../../../../core/permissions/permissions.dart';

/// Ajustes › Tu negocio › Módulos: todo lo que ofrece Stockealo, qué hace, si
/// está encendido y en qué pestaña está. Es el único lugar donde se enciende el
/// arqueo de caja. No repite las funciones de cada módulo: solo dice dónde viven y, al tocar la fila, lleva allá.
class ModulesScreen extends StatefulWidget {
  final Business business;
  final bool canEdit;

  const ModulesScreen({super.key, required this.business, required this.canEdit});

  /// Enciende o apaga la caja y avisa; false si no se pudo. La usan este interruptor y
  /// el botón «Encender la caja» del lugar Caja (0.18.22)
  static Future<bool> setCash(BuildContext context, String businessId, bool on) async {
    try {
      await BusinessRepository.instance.updateBusiness(id: businessId, cashRegisterEnabled: on);
      if (context.mounted) {
        AppToast.showSuccess(context, on ? 'Caja encendida: la encuentras en el menú, en Caja.' : 'Caja apagada.');
      }
      return true;
    } catch (e) {
      if (context.mounted) AppToast.showError(context, 'No se pudo guardar: $e');
      return false;
    }
  }

  static Future<void> open(BuildContext context, {required Business business, required bool canEdit}) =>
      AppPane.push(context, MaterialPageRoute(builder: (_) => ModulesScreen(business: business, canEdit: canEdit)));

  @override
  State<ModulesScreen> createState() => _ModulesScreenState();
}

class _ModulesScreenState extends State<ModulesScreen> {
  late bool _cash = widget.business.cashRegisterEnabled;

  /// Cada cuántos días se cierra la caja (0.18.16): 1 o 7
  late int _closeDays = widget.business.cashCloseDays;

  /// Eligió la semanal, pero se le venció el Pro: queda guardada para cuando renueve
  bool _weeklyPaused = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    ProService.instance.status.addListener(_loadCloseDays);
    ProService.instance.refresh(widget.business.id);
    _loadCloseDays();
  }

  @override
  void dispose() {
    ProService.instance.status.removeListener(_loadCloseDays);
    super.dispose();
  }

  /// La semanal es de Pro (0.18.28): sin Pro se ve elegida la diaria, que es la que vale
  Future<void> _loadCloseDays() async {
    final days = await CashDays.of(widget.business.id);
    final weekly = await CashDays.choseWeekly(widget.business.id);
    if (!mounted || _saving) return;
    setState(() {
      _closeDays = days;
      _weeklyPaused = weekly && days == 1;
    });
  }

  /// Sin Pro, «Cada semana» dice qué incluye y no cambia nada
  Future<void> _weeklyIsPro() => AppDialog.show<void>(
        context: context,
        icon: Icons.star_outline,
        title: 'La caja semanal es de Pro',
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final t in const ['Una sola caja abierta hasta 7 días', 'Resumen de la semana para mandar por WhatsApp o en PDF'])
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpace.sm),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.check_outlined, size: 18, color: context.colors.success),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(child: Text(t, style: AppText.body(context))),
                  ],
                ),
              ),
            Text('La caja diaria sigue gratis.', style: AppText.body(context, color: context.colors.inkMuted)),
          ],
        ),
        actions: [
          Builder(builder: (ctx) => OutlinedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Ahora no'))),
          Builder(
            builder: (ctx) => FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                ProScreen.open(context, widget.business);
              },
              child: const Text('Ver Stockealo Pro'),
            ),
          ),
        ],
      );

  Future<void> _setCash(bool on) async {
    setState(() {
      _cash = on;
      _saving = true;
    });
    final ok = await ModulesScreen.setCash(context, widget.business.id, on);
    if (!mounted) return;
    setState(() {
      if (!ok) _cash = !on;
      _saving = false;
    });
  }

  Future<void> _setCloseDays(int days) async {
    if (days == 7 && !ProService.instance.status.value.active) {
      // Puede que todavía no haya llegado la respuesta de la nube
      setState(() => _saving = true);
      final pro = await ProService.instance.statusOf(widget.business.id);
      if (!mounted) return;
      setState(() => _saving = false);
      if (pro?.active != true) return _weeklyIsPro();
    }
    final before = _closeDays;
    setState(() {
      _closeDays = days;
      _saving = true;
    });
    try {
      await BusinessRepository.instance.updateBusiness(id: widget.business.id, cashCloseDays: days);
      // El recordatorio de cierre cambia de día según el ajuste
      unawaited(PhoneAlertsService.instance.refreshCashReminder());
      if (mounted) {
        AppToast.showSuccess(context, days == 7 ? 'Listo: la caja se cierra cada semana.' : 'Listo: la caja se cierra cada día.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _closeDays = before);
        AppToast.showError(context, 'No se pudo guardar: $e');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Tocar la fila lleva a la función (0.16.8, #57), si la persona puede verla
  VoidCallback? _go(int place) {
    final role = Permissions.viewAs.value ?? Permissions.current;
    if (!AppPlace.byId(place).visibleFor(role: role, services: true)) return null;
    return () => AppPlace.go(place);
  }

  Widget _module({
    required IconData icon,
    required String title,
    required String what,
    required String where,
    required String status,
    bool on = true,
    bool pro = false,
    Widget? trailing,
    VoidCallback? onTap,
    // Un ajuste del módulo, dentro de su misma tarjeta (0.18.18)
    Widget? extra,
  }) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.sm),
      child: AppCard(
        onTap: onTap,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: on ? c.accent : c.inkFaint),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(child: Text(title, style: TextStyle(fontWeight: FontWeight.w700, color: c.ink))),
                      if (pro) ...[const SizedBox(width: AppSpace.xs), const ProCrown(size: 15)],
                    ],
                  ),
                  Text(what, style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
                  const SizedBox(height: 2),
                  Text('$status · $where',
                      style: TextStyle(fontSize: AppText.sizeCaption, fontWeight: FontWeight.w600, color: on ? c.success : c.inkFaint)),
                  if (extra != null) ...[const SizedBox(height: AppSpace.md), extra],
                ],
              ),
            ),
            if (trailing != null)
              trailing
            else if (onTap != null)
              Padding(
                padding: const EdgeInsets.only(left: AppSpace.sm, top: 2),
                child: Icon(Icons.chevron_right, color: c.inkFaint),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.paper,
      appBar: AppBar(title: const Text('Módulos')),
      body: ValueListenableBuilder<ProStatus>(
          valueListenable: ProService.instance.status,
          builder: (context, pro, _) => ContentListView(
            padding: const EdgeInsets.all(AppSpace.lg),
            children: [
              Text('Todo lo que puedes usar en ${widget.business.name} y dónde lo encuentras.',
                  style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
              const SizedBox(height: AppSpace.md),
              _module(
                icon: Icons.point_of_sale_outlined,
                title: 'Caja (arqueo)',
                what: 'Abre el turno con una base, registra entradas y salidas y cierra contando el dinero.',
                where: 'Caja, en el menú',
                status: _cash ? 'Encendida' : 'Apagada',
                on: _cash,
                onTap: _cash ? _go(AppPlace.caja) : null,
                trailing: Switch(
                  value: _cash,
                  onChanged: widget.canEdit && !_saving ? _setCash : null,
                ),
                // Caja diaria o semanal (0.18.16), dentro de la tarjeta de Caja (0.18.18):
                // fuera de ella no se veía que era parte de la Caja
                extra: !_cash
                    ? null
                    : Wrap(
                        spacing: AppSpace.md,
                        runSpacing: AppSpace.sm,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text('Cierro la caja', style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
                          SegmentedButton<int>(
                            segments: const [
                              ButtonSegment(value: 1, label: Text('Cada día')),
                              ButtonSegment(
                                value: 7,
                                // En un solo renglón también en el celular
                                label: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [Text('Cada semana'), SizedBox(width: AppSpace.xs), ProCrown(size: 14)],
                                  ),
                                ),
                              ),
                            ],
                            selected: {_closeDays},
                            showSelectedIcon: false,
                            // La opción elegida con el color del negocio: en gris casi no se notaba
                            style: SegmentedButton.styleFrom(
                              selectedBackgroundColor: c.accent,
                              selectedForegroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
                            ),
                            onSelectionChanged: widget.canEdit && !_saving ? (v) => _setCloseDays(v.first) : null,
                          ),
                          if (_weeklyPaused)
                            Text('Tenías la semanal. Vuelve sola al renovar Pro.', style: AppText.caption(context, color: c.inkMuted)),
                        ],
                      ),
              ),
              _module(
                icon: Icons.view_kanban_outlined,
                title: 'Servicios',
                what: 'Para lavaderos, barberías y talleres: tablero, asistencia, comisiones y precios por servicio.',
                where: pro.services ? 'Servicios, en el menú' : 'incluido en Pro Servicios',
                status: pro.services ? 'Activo' : 'No incluido en tu plan',
                on: pro.services,
                pro: true,
                onTap: pro.services ? _go(AppPlace.servicios) : () => ProScreen.open(context, widget.business),
              ),
              _module(
                icon: Icons.storefront_outlined,
                title: 'Tienda en línea',
                what: 'Tu catálogo con carrito; los pedidos te llegan por WhatsApp.',
                where: 'Tienda en línea, en el menú',
                status: pro.active ? 'Incluida en tu plan' : 'Con Stockealo Pro',
                on: pro.active,
                pro: true,
                onTap: pro.active ? _go(AppPlace.tienda) : () => ProScreen.open(context, widget.business),
              ),
              // Sedes (0.18.0): varios locales en un mismo negocio, con Pro
              _module(
                icon: Icons.place_outlined,
                title: 'Sedes',
                what: 'Varios locales en un mismo negocio: cada uno con su stock, sus ventas y su caja.',
                where: 'Aquí, en Módulos',
                status: pro.active ? 'Con tu plan' : 'Con Stockealo Pro',
                on: BranchRepository.instance.openBranches.isNotEmpty,
                pro: true,
                onTap: () => BranchesScreen.open(context, business: widget.business, isOwner: widget.canEdit && Permissions.current == Permissions.owner),
              ),
              _module(
                icon: Icons.move_to_inbox_outlined,
                title: 'Proveedores y entradas',
                what: 'Pedidos por WhatsApp, mercancía que llega y lo que debes a cada proveedor.',
                where: 'Clientes y proveedores, en el menú',
                status: 'Siempre disponible',
                onTap: _go(AppPlace.personas),
              ),
              _module(
                icon: Icons.menu_book_outlined,
                title: 'Catálogos',
                what: 'Catálogo en PDF e historias para compartir tus productos.',
                where: 'Productos › Catálogo',
                status: 'Siempre disponible',
                onTap: _go(AppPlace.productos),
              ),
              _module(
                icon: Icons.request_quote_outlined,
                title: 'Cotizaciones',
                what: 'Proformas para tus clientes que luego conviertes en venta.',
                where: 'Ventas › Cotizaciones',
                status: 'Siempre disponible',
                onTap: _go(AppPlace.ventas),
              ),
              _module(
                icon: Icons.insert_chart_outlined_outlined,
                title: 'Reportes',
                what: 'Ganancias del periodo y descargas en Excel.',
                where: 'Reportes, en el menú',
                status: 'Dueño y administradores',
                onTap: _go(AppPlace.reportes),
              ),
              if (!widget.canEdit)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpace.sm),
                  child: Text('Solo el dueño o un administrador pueden encender o apagar módulos.',
                      style: TextStyle(fontSize: AppText.sizeSmall, color: c.inkMuted)),
                ),
            ],
          ),
        ),
    );
  }
}
