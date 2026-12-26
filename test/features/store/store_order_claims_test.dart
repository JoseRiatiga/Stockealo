import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:stockealo/features/store/data/store_order_claims.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;

/// 0.18.25: apartar, soltar y eliminar un pedido en la nube, con la marca del equipo
void main() {
  // La fila del pedido en la nube
  late Map<String, dynamic> row;
  // Lo que pasa justo antes de que la nube atienda cada petición
  Future<void> Function(http.Request request)? before;
  late SupabaseClient client;

  bool matches(http.Request r) => r.url.queryParameters.entries.every((e) {
        if (e.key == 'select' || e.key == 'limit') return true;
        final value = '${row[e.key]}';
        if (e.value.startsWith('eq.')) return e.value.substring(3) == value;
        if (e.value.startsWith('in.')) return e.value.substring(4, e.value.length - 1).replaceAll('"', '').split(',').contains(value);
        fail('Filtro sin simular: ${e.key}=${e.value}');
      });

  setUp(() {
    row = {'id': 'o1', 'status': 'PENDIENTE', 'claimed_by': null};
    before = null;
    client = SupabaseClient('https://nube.test', 'llave', httpClient: MockClient((r) async {
      await before?.call(r);
      final hit = matches(r);
      if (hit && r.method == 'PATCH') row.addAll(Map<String, dynamic>.from(jsonDecode(r.body) as Map));
      return http.Response(jsonEncode([if (hit) row]), 200, request: r, headers: {'content-type': 'application/json'});
    }));
  });

  test('por vender: lo aparta y deja la marca', () async {
    expect((await StoreOrderClaims.claim(client, 'o1', 'equipoA:1'))?.status, 'PENDIENTE');
    expect(row, {'id': 'o1', 'status': 'CONFIRMADO', 'claimed_by': 'equipoA:1'});
  });

  test('vendido por otro equipo, o por una app vieja: no es de aquí', () async {
    for (final other in ['equipoB:9', null]) {
      row.addAll({'status': 'CONFIRMADO', 'claimed_by': other});
      expect((await StoreOrderClaims.claim(client, 'o1', 'equipoA:1'))?.status, 'CONFIRMADO');
      expect(row['claimed_by'], other);
    }
  });

  test('apartado por este equipo con la respuesta perdida: al reintentar deja vender', () async {
    row.addAll({'status': 'CONFIRMADO', 'claimed_by': 'equipoA:1'});
    expect((await StoreOrderClaims.claim(client, 'o1', 'equipoA:2'))?.status, 'PENDIENTE');
    expect(row['claimed_by'], 'equipoA:2');
  });

  test('un intento abandonado que llega tarde no le quita el pedido al siguiente', () async {
    row.addAll({'status': 'CONFIRMADO', 'claimed_by': 'equipoA:2'});
    expect(await StoreOrderClaims.claim(client, 'o1', 'equipoA:1', abandoned: () => true), isNull);
    expect(row['claimed_by'], 'equipoA:2');
  });

  test('si se suelta justo mientras se retoma, lo aparta de nuevo', () async {
    row.addAll({'status': 'CONFIRMADO', 'claimed_by': 'equipoA:1'});
    var released = false;
    before = (r) async {
      if (r.method == 'PATCH' && r.url.queryParameters.containsKey('claimed_by') && !released) {
        released = true;
        row.addAll({'status': 'PENDIENTE', 'claimed_by': null});
      }
    };
    expect((await StoreOrderClaims.claim(client, 'o1', 'equipoA:2'))?.status, 'PENDIENTE');
    expect(row, {'id': 'o1', 'status': 'CONFIRMADO', 'claimed_by': 'equipoA:2'});
  });

  test('ya vendido se le quita la marca: ni este equipo con una copia vieja lo vende otra vez', () async {
    await StoreOrderClaims.claim(client, 'o1', 'equipoA:1');
    await StoreOrderClaims.confirm(client, 'o1');
    expect(row, {'id': 'o1', 'status': 'CONFIRMADO', 'claimed_by': null});
    expect((await StoreOrderClaims.claim(client, 'o1', 'equipoA:2'))?.status, 'CONFIRMADO');
    await StoreOrderClaims.release(client, 'o1', ['equipoA:1']);
    expect(row['status'], 'CONFIRMADO');
  });

  test('soltar solo funciona con la marca propia', () async {
    row.addAll({'status': 'CONFIRMADO', 'claimed_by': 'equipoB:9'});
    await StoreOrderClaims.release(client, 'o1', ['equipoA:1', 'equipoA:2']);
    expect(row['status'], 'CONFIRMADO');

    row['claimed_by'] = 'equipoA:2';
    await StoreOrderClaims.release(client, 'o1', ['equipoA:1', 'equipoA:2']);
    expect(row, {'id': 'o1', 'status': 'PENDIENTE', 'claimed_by': null});
  });

  test('apartado no es vendido: dice quién y desde cuándo; sin marca ya es venta (0.18.27)', () async {
    row.addAll({'status': 'CONFIRMADO', 'claimed_by': 'equipoB:9', 'claimed_email': 'juan@x.com', 'claimed_at': '2026-12-26T19:40:00+00:00'});
    final held = (status: 'CONFIRMADO', hold: (mark: 'equipoB:9', by: 'juan@x.com', at: DateTime.utc(2026, 12, 26, 19, 40)));
    expect(await StoreOrderClaims.claim(client, 'o1', 'equipoA:1'), held);
    expect(await StoreOrderClaims.reject(client, 'o1', 'equipoA'), held);
    expect(row['status'], 'CONFIRMADO');
    // El que lo apartó lo sigue viendo por vender
    expect(StoreOrderClaims.stateOf(row, 'equipoB'), (status: 'PENDIENTE', hold: null));

    await StoreOrderClaims.confirm(client, 'o1');
    expect(await StoreOrderClaims.claim(client, 'o1', 'equipoA:1'), (status: 'CONFIRMADO', hold: null));
  });

  test('eliminar: uno que apartó este equipo sí; uno que vendió otro no', () async {
    row.addAll({'status': 'CONFIRMADO', 'claimed_by': 'equipoB:9'});
    expect((await StoreOrderClaims.reject(client, 'o1', 'equipoA'))?.status, 'CONFIRMADO');
    expect(row['status'], 'CONFIRMADO');

    row['claimed_by'] = 'equipoA:1';
    expect((await StoreOrderClaims.reject(client, 'o1', 'equipoA'))?.status, 'RECHAZADO');
    expect(row['status'], 'RECHAZADO');

    row.addAll({'status': 'PENDIENTE', 'claimed_by': null});
    expect((await StoreOrderClaims.reject(client, 'o1', 'equipoA'))?.status, 'RECHAZADO');
  });
}
