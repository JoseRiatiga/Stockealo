import 'package:flutter/material.dart';

import '../../../../core/theme/app_tokens.dart';
import '../../../auth/data/auth_repository.dart';
import '../../../business/models/business.dart';
import '../../../business/presentation/screens/modules_screen.dart';
import '../../../cash/presentation/screens/cash_register_screen.dart';
import '../../../customers/presentation/screens/customers_screen.dart';
import '../../../suppliers/presentation/screens/suppliers_screen.dart';
import '../../../../core/permissions/permissions.dart';

/// Lugar «Caja»: abrir, movimientos y cierre. Si el negocio no usa caja, explica
/// para qué sirve y la enciende.
class CashPlace extends StatelessWidget {
  final Business? business;
  final String role;

  const CashPlace({super.key, required this.business, required this.role});

  @override
  Widget build(BuildContext context) {
    final biz = business;
    if (biz == null) return const SizedBox.shrink();
    if (biz.cashRegisterEnabled) {
      return CashRegisterScreen(
        key: ValueKey('cash-place-${biz.id}'),
        businessId: biz.id,
        userName: AuthRepository.instance.currentUser?.displayName ?? '',
        role: role,
        embedded: true,
      );
    }
    final c = context.colors;
    final canEdit = Permissions.can(role, Perm.modules);
    return ColoredBox(
      color: c.paper,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xl),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.point_of_sale_outlined, size: 40, color: c.inkFaint),
                const SizedBox(height: AppSpace.md),
                Text('Tu negocio no usa caja', style: AppText.heading(context)),
                const SizedBox(height: AppSpace.xs),
                Text(
                  'Con la caja anotas con cuánto efectivo empiezas, cada entrada y salida, '
                  'y al cerrar ves si cuadra.${canEdit ? '' : ' La enciende el dueño o un administrador.'}',
                  textAlign: TextAlign.center,
                  style: AppText.body(context, color: c.inkMuted),
                ),
                if (canEdit) ...[
                  const SizedBox(height: AppSpace.lg),
                  FilledButton(
                    // La enciende de una (0.18.22): el negocio cambia y aquí mismo sale abrir la caja
                    onPressed: () => ModulesScreen.setCash(context, biz.id, true),
                    child: const Text('Encender la caja'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Lugar «Clientes y proveedores»: las personas con las que trata el negocio.
/// Clientes (fiados y abonos) para todos; Proveedores solo para dueño y administrador.
class PeoplePlace extends StatelessWidget {
  final Business? business;
  final String role;

  const PeoplePlace({super.key, required this.business, required this.role});

  @override
  Widget build(BuildContext context) {
    final biz = business;
    if (biz == null) return const SizedBox.shrink();
    final managers = Permissions.can(role, Perm.suppliers);
    final customers = CustomersScreen(key: ValueKey('people-c-${biz.id}'), businessId: biz.id, embedded: true);
    if (!managers) return customers;
    final c = context.colors;
    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          Material(
            color: c.surface,
            child: TabBar(
              labelColor: c.ink,
              unselectedLabelColor: c.inkMuted,
              indicatorColor: c.accent,
              dividerColor: c.line,
              labelStyle: AppText.body(context, weight: FontWeight.w600),
              tabs: const [Tab(text: 'Clientes y fiados'), Tab(text: 'Proveedores')],
            ),
          ),
          // Un cliente pedido desde el buscador abre la pestaña Clientes (0.16.6)
          _ShowCustomersTab(),
          Expanded(
            child: TabBarView(
              children: [
                customers,
                SuppliersScreen(
                  key: ValueKey('people-s-${biz.id}'),
                  business: biz,
                  userName: AuthRepository.instance.currentUser?.displayName,
                  embedded: true,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Pasa a la pestaña «Clientes y fiados» cuando el buscador pide un cliente
class _ShowCustomersTab extends StatefulWidget {
  @override
  State<_ShowCustomersTab> createState() => _ShowCustomersTabState();
}

class _ShowCustomersTabState extends State<_ShowCustomersTab> {
  @override
  void initState() {
    super.initState();
    CustomersScreen.focus.addListener(_show);
  }

  @override
  void dispose() {
    CustomersScreen.focus.removeListener(_show);
    super.dispose();
  }

  void _show() {
    if (CustomersScreen.focus.value != null && mounted) DefaultTabController.of(context).animateTo(0);
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
