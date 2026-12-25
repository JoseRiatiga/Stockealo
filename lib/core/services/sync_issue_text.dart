import '../utils/currency_formatter.dart';
import 'sync_queue.dart';

/// Qué no subió a la nube y por qué, en palabras simples (0.18.24)
abstract final class SyncIssueText {
  static const _what = {
    'upsert_product': 'Producto',
    'replace_variants': 'Tallas y colores de un producto',
    'delete_product': 'Eliminar un producto',
    'update_stock': 'Stock de un producto',
    'adjust_stock': 'Stock de un producto',
    'adjust_variant_stock': 'Stock de una talla o color',
    'adjust_branch_stock': 'Stock de un producto',
    'set_branch_stock': 'Stock de un producto',
    'set_branch_price': 'Precio de un producto en una sede',
    'upsert_supplier': 'Proveedor',
    'delete_supplier': 'Eliminar un proveedor',
    'upsert_supplier_order': 'Pedido a un proveedor',
    'upsert_purchase': 'Entrada de mercancía',
    'upsert_service': 'Servicio',
    'upsert_staff': 'Empleado',
    'upsert_attendance': 'Asistencia de un empleado',
    'upsert_commission': 'Comisión',
    'delete_commission': 'Eliminar una comisión',
    'upsert_payout': 'Pago a un empleado',
    'upsert_cash_session': 'Turno de caja',
    'upsert_cash_movement': 'Movimiento de caja',
    'update_store_order': 'Pedido de la tienda',
    'release_store_order': 'Pedido de la tienda',
    'upsert_appointment': 'Cita',
    'delete_appointment': 'Eliminar una cita',
    'upsert_promotion': 'Promoción',
    'delete_promotion': 'Eliminar una promoción',
    'upsert_work_order': 'Orden de servicio',
    'adjust_debt': 'Fiado o abono de un cliente',
    'update_sale_delivery': 'Entrega de una venta',
    'delete_sale': 'Eliminar una venta',
    'upsert_business': 'Datos del negocio',
    'update_business_deleted': 'Papelera del negocio',
    'upsert_customer': 'Cliente',
    'update_user': 'Tu perfil',
    'upsert_category': 'Categoría',
    'delete_category': 'Eliminar una categoría',
    'upsert_member': 'Persona del equipo',
    'set_member_branch': 'Sede de una persona del equipo',
    'delete_member': 'Quitar a una persona del equipo',
    'upsert_business_role': 'Rol del equipo',
    'delete_business_role': 'Eliminar un rol del equipo',
    'upsert_product_lot': 'Lote de un producto',
    'upsert_lot_exchange': 'Cambio con un proveedor',
    'upsert_sales_goal': 'Meta de ventas',
  };

  /// «Venta de $35.000», «Producto «Camiseta»»…
  static String title(SyncIssue i) {
    final p = i.payload;
    if (i.operation == 'upsert_sale') {
      final total = (p['total_amount'] as num?) ?? (p['total'] as num?) ?? 0;
      if ((p['voided_at'] as String?)?.isNotEmpty == true) return 'Venta anulada de ${CurrencyFormatter.format(total)}';
      return total < 0 ? 'Devolución de ${CurrencyFormatter.format(-total)}' : 'Venta de ${CurrencyFormatter.format(total)}';
    }
    final what = _what[i.operation] ?? 'Un cambio';
    final name = p['name'];
    return name is String && name.trim().isNotEmpty ? '$what «${name.trim()}»' : what;
  }

  /// [branchName]: el nombre de la sede del cambio, si tiene
  static String reason(SyncIssue i, {String? branchName}) {
    final e = i.error;
    if (e == null) return 'Sube cuando se arregle el cambio de antes.';
    final branch = (branchName ?? '').trim().isEmpty ? 'La sede' : 'La sede $branchName';
    if (e.contains('branch_inactive')) return '$branch está cerrada o no tiene cupo en tu plan.';
    if (e.contains('branch_not_found')) return '$branch ya no existe.';
    if (e.contains('wrong_branch')) return 'Esta persona no trabaja en esa sede.';
    if (e.contains('needs_authorization')) return 'Necesita la autorización del dueño o de un administrador.';
    if (e.contains('not_member')) return 'Esta cuenta ya no está en el equipo del negocio.';
    if (e.contains('perm_denied') || e.contains('42501') || e.contains('owner_only')) return 'Esta cuenta no tiene permiso para hacerlo.';
    if (e.contains('invalid_return')) return 'La devolución no coincide con su venta.';
    if (e.contains('23503')) return 'Le falta algo que todavía no está en la nube.';
    return 'La nube no lo aceptó.';
  }
}
