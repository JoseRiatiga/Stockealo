import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/core/services/cloud_pages.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;

/// 0.18.35: la nube corta en 1.000 filas sin avisar; hay que bajarlas todas
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final cloud = <String, List<Map<String, dynamic>>>{};

  /// Falla la segunda página de esta tabla
  String? broken;
  late List<Uri> asked;

  /// Lo que cambia en la nube después de cada página
  void Function()? between;

  /// Una nube que respeta el tope, el orden, «después de» y la posición, como la de verdad
  SupabaseClient client() => SupabaseClient('https://nube.test', 'llave', httpClient: MockClient((r) async {
        http.Response json(Object body, [int code = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), code,
            request: r, headers: {'content-type': 'application/json; charset=utf-8'});
        final q = r.url.queryParameters;
        final table = r.url.pathSegments.last;
        asked.add(r.url);
        // La última condición de «después de» trae el valor de todas las columnas de la llave
        final last = {
          for (final m in RegExp(r'(\w+)\.(?:eq|gt)\."([^"]*)"').allMatches(q['or'] ?? '')) m.group(1)!: m.group(2)!,
        };
        if (table == broken && last.isNotEmpty) return json({'code': '500', 'message': 'se cayó'}, 500);
        final keys = [for (final o in (q['order'] ?? 'id').split(',')) o.split('.').first];
        String sortKey(Map<String, dynamic> m) => [for (final k in keys) '${m[k]}'].join('|');
        final rows = [
          for (final m in cloud[table] ?? const <Map<String, dynamic>>[])
            if (last.isEmpty || sortKey(m).compareTo(sortKey(last)) > 0) m,
        ]..sort((a, b) => sortKey(a).compareTo(sortKey(b)));
        final limit = [int.tryParse(q['limit'] ?? '') ?? 1000, 1000].reduce((a, b) => a < b ? a : b);
        final page = rows.take(limit).toList();
        between?.call();
        return json(page);
      }));

  String n(int i) => '$i'.padLeft(5, '0');

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    dir = await Directory.systemTemp.createTemp('stockealo_pages_');
    await databaseFactory.setDatabasesPath(dir.path);
    SharedPreferences.setMockInitialValues({});
  });

  setUp(() {
    cloud.clear();
    broken = null;
    between = null;
    asked = [];
    SupabaseService.debugClient = client();
    SupabaseService.instance.flushForTest = () async => 0;
  });

  tearDown(() {
    SupabaseService.debugClient = null;
    SupabaseService.instance.flushForTest = null;
  });

  test('trae todas las filas, sin repetir', () async {
    cloud['sales'] = [for (var i = 0; i < 2300; i++) {'id': n(i)}];
    final rows = await CloudPages.all(client(), 'sales');
    expect(rows.length, 2300);
    expect({for (final r in rows) r['id']}.length, 2300);
    // Justo una página llena: pregunta otra vez y termina
    cloud['sales'] = [for (var i = 0; i < CloudPages.size; i++) {'id': n(i)}];
    expect((await CloudPages.all(client(), 'sales')).length, CloudPages.size);
    cloud['sales'] = [];
    expect(await CloudPages.all(client(), 'sales'), isEmpty);
  });

  test('una tabla con llave de varias columnas también baja completa', () async {
    cloud['customer_branch_debts'] = [
      for (var i = 0; i < 700; i++)
        for (final b in ['norte', 'sur']) {'customer_id': n(i), 'branch_id': b},
    ];
    final rows = await CloudPages.all(client(), 'customer_branch_debts', key: ['customer_id', 'branch_id']);
    expect(rows.length, 1400);
  });

  test('si borran una fila mientras baja, no se salta ninguna otra', () async {
    cloud['customer_branch_debts'] = [
      for (var i = 0; i < 700; i++)
        for (final b in ['norte', 'sur']) {'customer_id': n(i), 'branch_id': b},
    ];
    between = () {
      between = null;
      cloud['customer_branch_debts']!.removeRange(0, 3);
    };
    final rows = await CloudPages.all(client(), 'customer_branch_debts', key: ['customer_id', 'branch_id']);
    expect(rows.length, 1400, reason: 'las 3 borradas ya venían en la primera página');
  });

  test('la condición de «después de» con tres columnas y comillas', () {
    expect(CloudPages.after(['id'], {'id': 'x'}), 'id.gt."x"');
    expect(
      CloudPages.after(['a', 'b', 'c'], {'a': '1', 'b': 'di"jo', 'c': ''}),
      r'a.gt."1",and(a.eq."1",b.gt."di\"jo"),and(a.eq."1",b.eq."di\"jo",c.gt."")',
    );
  });

  test('los filtros van en todas las páginas', () async {
    cloud['product_lots'] = [for (var i = 0; i < 900; i++) {'id': n(i)}];
    await CloudPages.all(client(), 'product_lots', eq: {'business_id': 'b1'});
    expect(asked.length, 2);
    expect([for (final u in asked) u.queryParameters['business_id']], everyElement('eq.b1'));
  });

  test('un equipo nuevo baja el negocio completo; si se corta a la mitad no borra nada', () async {
    const biz = 'b1';
    const day = '2026-12-30T10:00:00';
    cloud['businesses'] = [{'id': biz, 'user_id': 'u1', 'name': 'Tienda', 'is_deleted': 0, 'created_at': day}];
    cloud['products'] = [
      for (var i = 0; i < 1200; i++) {'id': n(i), 'business_id': biz, 'name': 'P$i', 'current_stock': 1, 'has_variants': i == 0},
    ];
    cloud['product_variants'] = [
      for (var i = 0; i < 1100; i++) {'id': n(i), 'business_id': biz, 'product_id': n(0), 'attribute_value': '$i', 'stock': 1},
    ];
    cloud['customers'] = [for (var i = 0; i < 1050; i++) {'id': n(i), 'business_id': biz, 'name': 'C$i', 'debt_balance': 1000}];
    cloud['customer_branch_debts'] = [
      for (var i = 0; i < 1050; i++) {'customer_id': n(i), 'branch_id': 'norte', 'business_id': biz, 'balance': 500},
    ];
    cloud['sales'] = [
      for (var i = 0; i < 1300; i++)
        {'id': n(i), 'business_id': biz, 'product_name': 'P', 'quantity': 1, 'total_amount': 1000, 'payment_method': 'EFECTIVO', 'sale_date': day},
    ];
    final db = await AppDatabase.instance.database;
    Future<int> count(String table) async => (await db.rawQuery('SELECT COUNT(*) AS n FROM $table')).first['n']! as int;

    final result = await SupabaseService.instance.syncFromCloud('u1', 'ana@prueba.test');
    expect(result.success, isTrue, reason: result.errorMessage);
    expect(
      [for (final t in ['products', 'product_variants', 'customers', 'customer_branch_debts', 'sales']) await count(t)],
      [1200, 1100, 1050, 1050, 1300],
    );

    // Se cae la segunda página: lo que ya estaba en el equipo se queda
    for (final t in ['product_variants', 'customer_branch_debts']) {
      broken = t;
      await SupabaseService.instance.syncFromCloud('u1', 'ana@prueba.test');
    }
    expect([await count('product_variants'), await count('customer_branch_debts')], [1100, 1050]);
    // Y lo que sí se borró en otro equipo se va
    broken = null;
    cloud['product_variants']!.removeLast();
    await SupabaseService.instance.syncFromCloud('u1', 'ana@prueba.test');
    expect(await count('product_variants'), 1099);
  });
}
