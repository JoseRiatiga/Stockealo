import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:stockealo/core/services/supabase_service.dart';
import 'package:stockealo/core/services/sync_issue_text.dart';
import 'package:stockealo/core/services/sync_queue.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException, PostgrestException;

void main() {
  sqfliteFfiInit();

  late Database db;
  late SyncQueue queue;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute('''
      CREATE TABLE pending_sync (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        operation TEXT NOT NULL,
        payload TEXT NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0,
        last_error TEXT,
        created_at TEXT NOT NULL
      )
    ''');
    queue = SyncQueue(() async => db);
  });

  tearDown(() => db.close());

  test('envía en orden y vacía la cola', () async {
    await queue.enqueue('upsert_sale', {'id': 's1'});
    await queue.enqueue('update_stock', {'id': 'p1', 'stock': 4});

    final sent = <String>[];
    final left = await queue.flush((op, payload) async => sent.add('$op:${payload['id']}'));

    expect(sent, ['upsert_sale:s1', 'update_stock:p1']);
    expect(left, 0);
  });

  /// Como responde la nube cuando no acepta algo
  Exception rejected([String message = 'branch_inactive']) => PostgrestException(message: message, code: 'P0001');

  test('un cambio rechazado se aparta y los demás suben en el mismo envío (0.18.24)', () async {
    for (final id in ['mala1', 'mala2', 'mala3', 'buena']) {
      await queue.enqueue('upsert_sale', {'id': id});
    }
    final sent = <String>[];
    final left = await queue.flush((op, p) async {
      if ('${p['id']}'.startsWith('mala')) throw rejected();
      sent.add(p['id'] as String);
    });

    expect(sent, ['buena']);
    expect(left, 0, reason: 'el equipo puede seguir bajando lo de los demás');
    expect(queue.status.value, const SyncStatus(failed: 3));
    expect(await queue.unsentCount(), 3);
    expect(queue.lastUpload.value, isNull, reason: 'no está todo arriba');
    expect((await queue.issues()).first.error, contains('branch_inactive'));
    expect(await queue.heldRecords(), {'sales:mala1', 'sales:mala2', 'sales:mala3'});
  });

  test('lo del mismo registro espera detrás: una venta borrada no revive', () async {
    await queue.enqueue('upsert_sale', {'id': 's1'});
    await queue.enqueue('delete_sale', {'id': 's1'});
    final cloud = <String>{};
    var open = false;
    Future<void> send(String op, Map<String, dynamic> p) async {
      if (op == 'upsert_sale') {
        if (!open) throw rejected();
        cloud.add(p['id'] as String);
      } else {
        cloud.remove(p['id']);
      }
    }

    for (var i = 0; i < 25; i++) {
      await queue.retryFailed();
      await queue.flush(send);
    }
    expect(queue.status.value.failed, 2);
    expect((await queue.issues()).last.error, isNull, reason: 'solo espera');

    open = true;
    await queue.retryFailed();
    await queue.flush(send);
    expect(cloud, isEmpty);
    expect(queue.status.value, const SyncStatus());
  });

  test('lo apartado se reintenta solo, cada vez más espaciado', () async {
    var now = DateTime(2026, 12, 24, 10);
    queue.clock = () => now;
    await queue.enqueue('upsert_sale', {'id': 's1'});
    var tries = 0;
    var open = false;
    Future<void> send(String op, Map<String, dynamic> p) async {
      tries++;
      if (!open) throw rejected();
    }

    await queue.flush(send);
    await queue.flush(send);
    expect(tries, 1, reason: 'todavía no le toca');
    now = now.add(const Duration(minutes: 6));
    await queue.flush(send);
    expect(tries, 2);
    now = now.add(const Duration(minutes: 6));
    await queue.flush(send);
    expect(tries, 2, reason: 'ahora espera 10 minutos');
    open = true;
    now = now.add(const Duration(minutes: 5));
    await queue.flush(send);
    expect(tries, 3);
    expect(queue.status.value, const SyncStatus());
    expect([for (final n in [1, 2, 3, 4, 5, 19]) SyncQueue.retryDelay(n).inMinutes], [5, 10, 20, 40, 60, 60]);
  });

  test('nube caída o sesión vencida: se espera sin apartar nada', () async {
    for (final e in <Object>[
      const PostgrestException(message: 'JWT expired', code: 'PGRST301'),
      const PostgrestException(message: 'Bad gateway', code: '502'),
      const AuthException('Invalid Refresh Token'),
    ]) {
      expect(SyncQueue.isTemporaryError(e), isTrue, reason: '$e');
    }
    for (final code in ['P0001', '42501', '23503', '23514', 'PGRST204', '40001']) {
      expect(SyncQueue.isTemporaryError(PostgrestException(message: 'x', code: code)), isFalse, reason: code);
    }
    await queue.enqueue('upsert_sale', {'id': 's1'});
    await queue.enqueue('upsert_sale', {'id': 's2'});
    var calls = 0;
    for (var i = 0; i < 30; i++) {
      await queue.flush((op, p) async {
        calls++;
        throw const PostgrestException(message: 'JWT expired', code: 'PGRST301');
      });
    }
    expect(calls, 30, reason: 'no insiste con los demás');
    expect(queue.status.value, const SyncStatus(pending: 2));
  });

  test('un cambio que siempre da error interno no frena para siempre', () async {
    await queue.enqueue('upsert_sale', {'id': 'mala'});
    await queue.enqueue('upsert_sale', {'id': 'buena'});
    final sent = <String>[];
    for (var i = 0; i < SyncQueue.maxStalls; i++) {
      await queue.flush((op, p) async {
        if (p['id'] == 'mala') throw const PostgrestException(message: 'Internal', code: '500');
        sent.add(p['id'] as String);
      });
    }
    expect(sent, ['buena']);
    expect(queue.status.value, const SyncStatus(failed: 1));
  });

  test('el stock espera a un producto nuevo rechazado, pero no a una edición', () async {
    Future<List<String>> run(bool inCloud) async {
      await db.delete('pending_sync');
      await queue.retryFailed();
      await queue.enqueue('upsert_product', {'id': 'p1'});
      await queue.enqueue('adjust_stock', {'id': 'p1', 'delta': -1});
      final sent = <String>[];
      await queue.flush((op, p) async {
        if (op == 'upsert_product') throw rejected('perm_denied:productsEdit');
        sent.add(op);
      }, exists: (table, id) async => inCloud && table == 'products' && id == 'p1');
      return sent;
    }

    expect(await run(true), ['adjust_stock']);
    expect(await run(false), isEmpty, reason: 'la nube no avisa: el movimiento se perdería');
    expect(queue.status.value.failed, 2);
  });

  test('las tallas apartadas frenan solo su propio stock', () async {
    await queue.enqueue('replace_variants', {
      'id': 'p1', 'product_id': 'p1', 'variants': [{'id': 'v1', 'stock': 5}],
    });
    await queue.enqueue('adjust_variant_stock', {'id': 'v1', 'delta': -1});
    await queue.enqueue('adjust_variant_stock', {'id': 'v2', 'delta': -1});
    final sent = <Object?>[];
    await queue.flush((op, p) async {
      if (op == 'replace_variants') throw rejected();
      sent.add(p['id']);
    });
    expect(sent, ['v2']);
  });

  test('un dato dañado en la cola no frena a los demás', () async {
    await db.insert('pending_sync', {'operation': 'upsert_sale', 'payload': '{', 'attempts': 0, 'created_at': ''});
    await queue.enqueue('upsert_sale', {'id': 'buena'});
    final sent = <Object?>[];
    await queue.flush((op, p) async => sent.add(p['id'] as String));
    expect(sent, ['buena']);
    expect(queue.status.value, const SyncStatus(failed: 1));
  });

  test('reintenta lo que quedó pendiente en el siguiente envío', () async {
    await queue.enqueue('upsert_sale', {'id': 's1'});
    await queue.flush((op, payload) async => throw Exception('SocketException'));

    final sent = <String>[];
    final left = await queue.flush((op, payload) async => sent.add(op));

    expect(sent, ['upsert_sale']);
    expect(left, 0);
  });

  test('lo que quedó con error en versiones viejas no sube solo: espera «Reintentar»', () async {
    await queue.enqueue('upsert_sale', {'id': 'vieja'});
    await queue.enqueue('upsert_sale', {'id': 'vieja', 'voided_at': 'x'});
    await db.update('pending_sync', {'attempts': SyncQueue.legacyAttempts}, where: 'id = 1');
    final sent = <String>[];
    Future<void> send(String op, Map<String, dynamic> p) async => sent.add('${p['voided_at']}');

    expect(await queue.flush(send), 0);
    expect(sent, ['x'], reason: 'y no frena a las siguientes');
    expect(queue.status.value.failed, 1);
    expect(await queue.pendingIds('upsert_sale'), {'vieja'});

    await queue.retryFailed();
    await queue.flush(send);
    expect(sent, ['x', 'null']);
    expect(queue.status.value, const SyncStatus());
  });

  test('sin conexión no gasta intentos y avisa que está sin conexión', () async {
    await queue.enqueue('upsert_sale', {'id': 'v1'});
    for (var i = 0; i < 25; i++) {
      await queue.flush((op, payload) async => throw Exception('SocketException: Failed host lookup'));
    }
    expect(await queue.failedCount(), 0);
    expect(queue.status.value.offline, isTrue);
    expect(queue.status.value.pending, 1);
    await queue.flush((op, payload) async {});
    expect(queue.status.value.offline, isFalse);
    expect(queue.status.value.pending, 0);
  });

  test('dos envíos simultáneos no mandan la misma operación dos veces', () async {
    await queue.enqueue('upsert_sale', {'id': 's1'});
    final gate = Completer<void>();
    var calls = 0;
    Future<void> send(String op, Map<String, dynamic> p) async {
      calls++;
      await gate.future;
    }

    final first = queue.flush(send);
    final second = queue.flush(send);
    gate.complete();
    await Future.wait([first, second]);

    expect(calls, 1);
  });

  group('cada movimiento de stock o deuda se cuenta una sola vez (0.18.25)', () {
    const moves = {
      'adjust_stock': {'id': 'p1', 'delta': -1},
      'adjust_variant_stock': {'id': 'v1', 'delta': -1},
      'adjust_branch_stock': {'branch_id': 'b1', 'product_id': 'p1', 'variant_key': '', 'delta': -1},
      'adjust_debt': {'id': 'c1', 'delta': 35000.0},
    };

    for (final MapEntry(key: operation, value: payload) in moves.entries) {
      test('$operation: si se pierde la respuesta, el reintento lleva el mismo número', () async {
        await queue.enqueue(operation, payload);
        final applied = <String>{};
        var total = 0.0;
        var lost = true;
        Future<void> send(String op, Map<String, dynamic> p) async {
          // La nube solo suma los números que no conoce
          if (applied.add(p[SyncQueue.moveIdKey] as String)) total += p['delta'] as num;
          if (lost) throw TimeoutException('se perdió la respuesta');
        }

        await queue.flush(send);
        lost = false;
        await queue.flush(send);
        expect(total, payload['delta']);
        expect(await queue.unsentCount(), 0);
      });
    }

    test('dos movimientos iguales llevan números distintos', () async {
      await queue.enqueue('adjust_stock', {'id': 'p1', 'delta': -1});
      await queue.enqueue('adjust_stock', {'id': 'p1', 'delta': -1});
      final ids = <Object?>{};
      await queue.flush((op, p) async => ids.add(p[SyncQueue.moveIdKey]));
      expect(ids, hasLength(2));
      expect(ids, isNot(contains(null)));
    });

    test('lo que ya estaba en la cola recibe su número antes de enviarse, y se queda con él', () async {
      await db.insert('pending_sync', {
        'operation': 'adjust_stock',
        'payload': '{"id":"p1","delta":-1}',
        'attempts': 0,
        'created_at': '2026-12-24T10:00:00',
      });
      final ids = <Object?>[];
      await queue.flush((op, p) async {
        ids.add(p[SyncQueue.moveIdKey]);
        throw TimeoutException('se perdió la respuesta');
      });
      // Se cierra y se abre la app
      queue = SyncQueue(() async => db);
      await queue.flush((op, p) async => ids.add(p[SyncQueue.moveIdKey]));
      expect(ids.first, isNotNull);
      expect(ids, [ids.first, ids.first]);
    });

    test('los demás cambios viajan igual que antes', () async {
      await queue.enqueue('upsert_sale', {'id': 's1'});
      await queue.enqueue('update_stock', {'id': 'p1', 'stock': 4});
      final sent = <Map<String, dynamic>>[];
      await queue.flush((op, p) async => sent.add(p));
      expect(sent, [
        {'id': 's1'},
        {'id': 'p1', 'stock': 4},
      ]);
    });
  });

  test('las 4 funciones de la nube reciben el número del movimiento (0.18.25)', () {
    void check(String operation, Map<String, dynamic> payload, String function, Map<String, dynamic> params) {
      final (name, sent) = SupabaseService.movementCall(operation, {...payload, SyncQueue.moveIdKey: 'm1'});
      expect(name, function);
      expect(sent, {...params, 'p_move_id': 'm1'});
    }

    check('adjust_stock', {'id': 'p1', 'delta': -1}, 'adjust_product_stock', {'p_product_id': 'p1', 'p_delta': -1});
    check('adjust_variant_stock', {'id': 'v1', 'delta': 2}, 'adjust_variant_stock', {'p_variant_id': 'v1', 'p_delta': 2});
    check('adjust_branch_stock', {'branch_id': 'b1', 'product_id': 'p1', 'delta': -1}, 'adjust_branch_stock',
        {'p_branch_id': 'b1', 'p_product_id': 'p1', 'p_variant_key': '', 'p_delta': -1});
    check('adjust_debt', {'id': 'c1', 'delta': 5.0}, 'adjust_customer_debt', {'p_customer_id': 'c1', 'p_delta': 5.0});
    check('adjust_debt', {'id': 'c1', 'delta': 5.0, 'auth_request_id': 'a1', 'branch_id': 'b1'}, 'adjust_customer_debt',
        {'p_customer_id': 'c1', 'p_delta': 5.0, 'p_auth_request_id': 'a1', 'p_branch_id': 'b1'});
  });

  test('qué no subió y por qué, en palabras simples', () {
    SyncIssue issue(String op, Map<String, dynamic> p, [String? error]) => SyncIssue(operation: op, payload: p, error: error);
    expect(SyncIssueText.title(issue('upsert_sale', {'total': 35000})), 'Venta de \$35.000');
    expect(SyncIssueText.title(issue('upsert_sale', {'total': -35000})), 'Devolución de \$35.000');
    expect(SyncIssueText.title(issue('upsert_sale', {'total': 35000, 'voided_at': 'x'})), 'Venta anulada de \$35.000');
    expect(SyncIssueText.title(issue('upsert_product', {'name': 'Camiseta'})), 'Producto «Camiseta»');
    expect(SyncIssueText.title(issue('algo_nuevo', {})), 'Un cambio');
    expect(SyncIssueText.reason(issue('upsert_sale', {}, 'message: branch_inactive'), branchName: 'Norte'),
        'La sede Norte está cerrada o no tiene cupo en tu plan.');
    expect(SyncIssueText.reason(issue('upsert_sale', {}, 'perm_denied:sell')), 'Esta cuenta no tiene permiso para hacerlo.');
    expect(SyncIssueText.reason(issue('upsert_sale', {}, 'raro')), 'La nube no lo aceptó.');
    expect(SyncIssueText.reason(issue('delete_sale', {})), 'Sube cuando se arregle el cambio de antes.');
  });
}
