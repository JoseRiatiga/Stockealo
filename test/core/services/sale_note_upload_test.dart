import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/features/sales/data/sales_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;

/// 0.18.27: la venta de un pedido de la tienda sube con su nota. Sin ella, los demás
/// equipos no saben que ese pedido ya tiene otra venta.
void main() {
  late Directory dir;
  late List<Map<String, dynamic>> sent;
  late bool hasColumn;

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    dir = await Directory.systemTemp.createTemp('stockealo_note_');
    await databaseFactory.setDatabasesPath(dir.path);
  });

  Future<Map<String, dynamic>> send(Map<String, dynamic> extra) async {
    sent = [];
    final client = SupabaseClient('https://nube.test', 'llave', httpClient: MockClient((r) async {
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      if (!hasColumn && body.containsKey('notes')) {
        return http.Response(
            jsonEncode({'code': 'PGRST204', 'message': "Could not find the 'notes' column of 'sales' in the schema cache"}), 400,
            request: r, headers: {'content-type': 'application/json'});
      }
      sent.add(body);
      return http.Response('', 201, request: r);
    }));
    await SupabaseService.instance.sendSaleForTest(client, {
      'id': 's1', 'business_id': 'b', 'product_name': 'Camiseta', 'quantity': 1, 'total_amount': 35000.0, 'discount_amount': 0,
      'invoice_number': '#INV-1', 'transfer_bank': 'Nequi', ...extra,
    });
    return sent.single;
  }

  test('sube la nota del pedido y ninguna otra', () async {
    hasColumn = true;
    expect((await send({'notes': SalesRepository.storeNote('T-0012')}))['notes'], 'Pedido T-0012 de la tienda');
    expect((await send({'notes': 'Cliente pide factura'})).containsKey('notes'), isFalse);
    expect((await send({'notes': null})).containsKey('notes'), isFalse);
    expect((await send({})).containsKey('notes'), isFalse);
  });

  test('si la nube no tiene la columna, la venta sube igual y completa', () async {
    hasColumn = false;
    final sale = await send({'notes': SalesRepository.storeNote('T-0012'), 'voided_at': '2026-12-26T10:00:00'});
    expect(sale.containsKey('notes'), isFalse);
    expect((sale['invoice_number'], sale['transfer_bank'], sale['voided_at']), ('#INV-1', 'Nequi', '2026-12-26T10:00:00'));
  });
}
