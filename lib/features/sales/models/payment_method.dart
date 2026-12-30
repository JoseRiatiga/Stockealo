import 'dart:convert';

import 'package:flutter/material.dart';

/// LAS formas de pago de Stockealo. Todo nombre, ícono o lista de formas de pago
/// sale de aquí (Vender, Ventas, Caja, reportes, actividad y comprobantes).
abstract final class PaymentMethod {
  static const cash = 'EFECTIVO';
  static const nequi = 'NEQUI';
  static const transfer = 'TRANSFERENCIA';
  static const card = 'TARJETA';
  static const credit = 'FIADO';

  /// Parte en una forma y parte en otra. En Vender, una parte puede quedar fiada
  /// (0.16.8, #19): esa parte se suma a la deuda del cliente
  static const mixed = 'MIXTO';

  /// «Paga al recibir» (0.18.22): pedido que se cobra al entregarlo. Es venta del día en
  /// que se vende, pero no entra a la caja hasta que se marca «Entregado» y se dice cómo
  /// pagó. Solo en pedidos por entregar; no es fiado ni toca la deuda del cliente
  static const onDelivery = 'PAGA AL RECIBIR';

  /// Con lo que se puede cobrar un pedido, ya o al entregarlo
  static const forOrders = [cash, nequi, transfer, card];

  /// En el orden en que se ofrecen al cobrar
  static const forSale = [cash, nequi, transfer, card, credit, mixed];

  /// Las que se pueden combinar en un pago mixto (abonos y servicios: sin fiado)
  static const forMixed = [cash, nequi, transfer, card];

  /// El pago mixto de Vender: además, una parte fiada (0.16.8, #19)
  static const forMixedSale = [...forMixed, credit];

  /// Lo que una venta deja fiado: todo si es fiado, la parte fiada si es mixto
  static double creditPart(String method, double total, String? split) => switch (method.toUpperCase()) {
        credit => total,
        mixed => decodeSplit(split)[credit] ?? 0,
        _ => 0,
      };

  /// Cuáles son los otros bancos, debajo de «Otro banco»
  static const banksHint = 'Bancolombia, Davivienda, Daviplata…';

  /// En lo que recibe el cliente: ahí «Transferencia» se entiende mejor
  static String receiptLabel(String? code) => (code ?? '').toUpperCase() == transfer ? 'Transferencia' : label(code);

  static String label(String? code) => switch ((code ?? '').toUpperCase()) {
        cash || '' => 'Efectivo',
        nequi => 'Nequi',
        // Nequi también es una transferencia: para no confundirlos, las demás van como
        // «Otro banco» (0.18.35). En el recibo del cliente, [receiptLabel]
        transfer => 'Otro banco',
        card => 'Tarjeta',
        credit => 'Fiado',
        onDelivery => 'Paga al recibir',
        mixed => 'Mixto',
        final other => other[0] + other.substring(1).toLowerCase(),
      };

  /// En minúscula, para frases («pagó en efectivo», «por transferencia»)
  static String phrase(String? code) => switch ((code ?? '').toUpperCase()) {
        cash || '' => 'en efectivo',
        nequi => 'por Nequi',
        transfer => 'por transferencia',
        card => 'con tarjeta',
        credit => 'fiado',
        onDelivery => 'por cobrar al entregar',
        mixed => 'en pago mixto',
        final other => other.toLowerCase(),
      };

  static IconData icon(String? code) => switch ((code ?? '').toUpperCase()) {
        nequi => Icons.phone_iphone_outlined,
        transfer => Icons.account_balance_outlined,
        card => Icons.credit_card_outlined,
        credit => Icons.assignment_outlined,
        onDelivery => Icons.local_shipping_outlined,
        mixed => Icons.call_split_outlined,
        _ => Icons.payments_outlined,
      };

  /// Cuánto entró por cada medio en un pago mixto, guardado como texto
  static String encodeSplit(Map<String, double> split) =>
      jsonEncode({for (final e in split.entries) if (e.value > 0) e.key: e.value});

  static Map<String, double> decodeSplit(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return {for (final e in map.entries) e.key: (e.value as num).toDouble()};
    } catch (_) {
      return const {};
    }
  }

  /// Lo que una venta aportó a cada medio (el mixto se reparte según su detalle)
  static Map<String, double> amounts(String method, double total, String? split) {
    if (method.toUpperCase() != mixed) return {method.toUpperCase(): total};
    final parts = decodeSplit(split);
    return parts.isEmpty ? {mixed: total} : parts;
  }
}
