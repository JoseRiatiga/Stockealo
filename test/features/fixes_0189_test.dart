import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/admin/admin_errors_page.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/products/data/product_templates.dart';
import 'package:stockealo/features/products/presentation/widgets/variant_editor.dart';

/// 0.18.9 (docs/plan-0.18.9.md)
void main() {
  group('1. Ajustes y Pro se abren en el panel', () {
    test('las secciones de Ajustes, Datos del negocio y Pro usan AppPane', () {
      final cards = File('lib/features/profile/presentation/widgets/settings_cards.dart').readAsStringSync();
      final open = cards.substring(cards.indexOf('static Future<void> open('));
      expect(open.substring(0, 500), contains('AppPane.push('));
      final profile = File('lib/features/profile/presentation/screens/profile_screen.dart').readAsStringSync();
      final info = profile.substring(profile.indexOf('Future<void> _openBusinessInfo()'));
      expect(info.substring(0, 300), contains('AppPane.open('));
      final pro = File('lib/features/pro/presentation/screens/pro_screen.dart').readAsStringSync();
      final proOpen = pro.substring(pro.indexOf('static Future<void> open('));
      expect(proOpen.substring(0, 300), contains('AppPane.open('));
    });
  });

  group('2. Botones de tallas según el tipo de negocio', () {
    List<String> labels(String? kind) {
      final q = VariantPreset.quickFor(kind);
      return [
        for (final p in q.presets) ...[p.label, if (identical(p, VariantPreset.clothes) && q.pants) 'Pantalón'],
      ];
    }

    test('una boutique no ve Nicotina', () {
      expect(labels('ropa'), ['Ropa', 'Pantalón', 'Calzado']);
      expect(labels(null), ['Ropa', 'Pantalón', 'Calzado', 'Presentación'], reason: 'sin tipo: todo menos Nicotina');
      expect(labels('tienda'), isNot(contains('Nicotina · sabor')));
    });

    test('vapers y licores ven lo suyo', () {
      expect(labels('vapers'), ['Nicotina · sabor']);
      expect(labels('licores'), ['Presentación']);
      expect(labels('bar'), ['Presentación']);
    });

    testWidgets('el editor muestra los botones del tipo de negocio', (tester) async {
      tester.view.physicalSize = const Size(400, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = VariantEditorController();
      addTearDown(c.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(body: SingleChildScrollView(child: VariantEditor(controller: c, businessKind: 'ropa'))),
      ));
      expect(find.text('Pantalón'), findsOneWidget);
      expect(find.text('Nicotina · sabor'), findsNothing);
      expect(find.text('Presentación'), findsNothing);
    });
  });

  group('4. Papelera en todos los equipos', () {
    final source = File('lib/core/services/supabase_service.dart').readAsStringSync();
    final trash = source.substring(source.indexOf('Future<void> _downloadTrashedBusinesses('));

    test('baja los borrados de los últimos 7 días y solo el dueño los ve en su papelera', () {
      expect(source, contains('await _downloadTrashedBusinesses(db, userId, userEmail);'));
      expect(trash, contains("CloudPages.all(client!, 'businesses', eq: {'is_deleted': 1}, since: since)"));
      expect(trash, contains(".eq('role', 'OWNER')"));
      // Un miembro que no es dueño: se le oculta, pero no le sale en su papelera
      expect(trash, contains("'user_id': mine ? userId.trim() : 'remote_owner'"));
    });

    test('la nube borra a los 7 días y conserva los que tienen pagos', () {
      final sql = File('supabase/migrations/20261217000000_business_trash_purge.sql').readAsStringSync();
      expect(sql, contains("interval '7 days'"));
      expect(sql, contains('not exists (select 1 from public.pro_payments'));
      expect(sql, contains('revoke all on function public.purge_deleted_businesses() from public, anon, authenticated'));
      expect(sql, contains("cron.schedule('stockealo-purge-deleted-businesses'"));
    });
  });

  group('5. Estado de los errores del panel', () {
    test('lee el estado, la versión y si volvió a pasar', () {
      final g = AppErrorGroup.fromJson({
        'fingerprint': 'a',
        'message': 'x',
        'count': 1,
        'last_at': '2026-11-24T10:00:00Z',
        'status': 'CORREGIDO',
        'fixed_in': '0.18.8',
        'reopened': false,
      });
      expect(g.statusLabel, 'Corregido en 0.18.8');
      expect(g.done, isTrue);
      final back = AppErrorGroup.fromJson({'fingerprint': 'b', 'status': 'CORREGIDO', 'fixed_in': '0.18.8', 'reopened': true});
      expect(back.statusLabel, 'Volvió a pasar');
      expect(back.done, isFalse);
      expect(AppErrorGroup.fromJson({'fingerprint': 'c'}).statusLabel, 'Nuevo', reason: 'sin estado: nuevo');
    });

    testWidgets('por defecto solo se ve lo que falta revisar; «Corregidos» muestra lo arreglado', (tester) async {
      tester.view.physicalSize = const Size(1200, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final saved = <String>[];
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(
          body: AdminErrorsPage(
            loader: (_) async => [
              AppErrorGroup(fingerprint: 'f1', message: 'Copiar falló', count: 1, lastAt: DateTime(2026, 11, 24), status: 'CORREGIDO', fixedIn: '0.18.8'),
              AppErrorGroup(fingerprint: 'f2', message: 'Otro error', count: 3, lastAt: DateTime(2026, 11, 27)),
              AppErrorGroup(fingerprint: 'f3', message: 'Volvió', count: 2, lastAt: DateTime(2026, 11, 27), status: 'CORREGIDO', fixedIn: '0.18.8', reopened: true),
            ],
            saver: (f, s, v) async => saved.add('$f:$s:$v'),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Copiar falló'), findsNothing, reason: 'corregido: no se ve por defecto');
      expect(find.text('Otro error'), findsOneWidget);
      expect(find.text('Volvió a pasar'), findsOneWidget);
      await tester.tap(find.text('Corregidos'));
      await tester.pumpAndSettle();
      expect(find.text('Copiar falló'), findsOneWidget);
      expect(find.text('Corregido en 0.18.8'), findsOneWidget);
      // Marcar un error desde su hoja
      await tester.tap(find.text('Todos'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Otro error'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('En proceso'));
      await tester.pumpAndSettle();
      expect(saved, ['f2:EN_PROCESO:null']);
      expect(tester.takeException(), isNull);
    });
  });
}
