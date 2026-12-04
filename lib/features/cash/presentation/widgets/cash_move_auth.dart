import 'package:flutter/material.dart';

import '../../../../core/permissions/permissions.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../team/presentation/widgets/authorization_gate.dart';
import '../../models/cash_session.dart';

/// Permiso para una entrada o salida de caja (0.15.0): sin el permiso del rol o con una
/// salida por encima de su límite, pide autorización. Es LA forma de pedirla: la usan
/// la pantalla Caja y el abono a un proveedor con plata de la caja (0.18.15).
/// Devuelve '' si no hace falta, el id de la autorización, o null si no se autorizó.
Future<String?> authorizeCashMove(
  BuildContext context, {
  required String businessId,
  required String kind,
  required double amount,
  String? action,
}) async {
  final limit = Permissions.myLimit(RoleLimit.cashOutMax);
  final needs = <String>[
    if (!Permissions.mine(Perm.cashMoves)) 'Tu rol no permite registrar entradas o salidas de dinero.',
    if (kind == CashMovement.exit && limit != null && amount > limit + 0.5)
      'La salida es de ${CurrencyFormatter.format(amount)} y tu límite es ${CurrencyFormatter.format(limit)}.',
  ];
  if (needs.isEmpty) return '';
  return AuthorizationGate.allow(
    context,
    businessId: businessId,
    action: action ?? '${kind == CashMovement.exit ? 'Salida' : 'Entrada'} de caja de ${CurrencyFormatter.format(amount)}',
    reasons: needs,
    amount: amount,
  );
}
