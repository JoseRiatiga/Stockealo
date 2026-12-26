import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/database/app_database.dart';
import 'package:stockealo/features/home/data/app_functions.dart';
import 'package:stockealo/features/home/navigation/app_places.dart';
import 'package:stockealo/features/store/data/store_in_use.dart';
import 'package:stockealo/features/store/data/store_orders_repository.dart';

/// 0.18.27: «Pedidos de la tienda» se ve con la tienda activa o con pedidos guardados
void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = await Directory.systemTemp.createTemp('stockealo_in_use_');
    await databaseFactory.setDatabasesPath(dir.path);
  });

  setUp(() async {
    StoreInUse.reset();
    final db = await AppDatabase.instance.database;
    await db.delete('quotations');
    await db.delete('app_settings');
    await db.delete('businesses');
    await db.delete('users');
    await db.insert('users', {
      'id': 'u1', 'email': 'ana@x.com', 'password': 'x', 'created_at': '2026-12-01T08:00:00',
    });
    for (final id in ['b1', 'b2']) {
      await db.insert('businesses', {'id': id, 'user_id': 'u1', 'name': id, 'created_at': '2026-12-01T08:00:00'});
    }
  });
  tearDown(StoreInUse.reset);

  /// Se ve igual en el menú, en el buscador y en los accesos rápidos
  bool shown() {
    final menu = AppPlace.visible(role: 'OWNER', services: false).any((p) => p.id == AppPlace.pedidos);
    expect(findFunctions('', role: 'OWNER', services: false).any((f) => f.id == 'store_orders'), menu);
    expect(resolveShortcuts(['store_orders', 'new_sale'], role: 'OWNER', services: false).any((f) => f.id == 'store_orders'), menu);
    return menu;
  }

  Future<void> order(String businessId) => StoreOrdersRepository.instance.saveOrders(businessId, [
        {
          'id': 'o-$businessId', 'code': 'T-0001', 'customer_name': 'Ana', 'total': 35000, 'status': 'PENDIENTE',
          'created_at': '2026-12-26T15:00:00Z',
          'lines': [
            {'product_id': 'p1', 'name': 'Camiseta', 'quantity': 1, 'unit_price': 35000, 'subtotal': 35000},
          ],
        },
      ]);

  test('sin saber todavía se ve; apagada se quita y prendida vuelve', () async {
    await StoreInUse.open('b1');
    expect(shown(), isTrue);
    await StoreInUse.remember('b1', enabled: false);
    expect(shown(), isFalse);
    // Lo demás de la tienda y del menú sigue: ahí es donde se prende
    expect(AppPlace.visible(role: 'OWNER', services: false).map((p) => p.id), containsAll([AppPlace.tienda, AppPlace.ventas]));
    await StoreInUse.remember('b1', enabled: true);
    expect(shown(), isTrue);
  });

  test('apagada pero con un pedido guardado se sigue viendo, y si llega uno aparece', () async {
    await StoreInUse.open('b1');
    await StoreInUse.remember('b1', enabled: false);
    expect(shown(), isFalse);
    await order('b1');
    await StoreOrdersRepository.instance.pull('b1');
    expect(shown(), isTrue);
  });

  test('cada negocio con lo suyo, y se acuerda sin internet', () async {
    await StoreInUse.open('b1');
    await StoreInUse.remember('b1', enabled: false);
    await order('b2');
    // Lo que se sepa de otro negocio no cambia el que está abierto
    await StoreInUse.remember('b2', enabled: true);
    expect(shown(), isFalse);
    await StoreInUse.open('b2');
    expect(shown(), isTrue);
    await StoreInUse.open('b1');
    expect(shown(), isFalse);
  });
}
